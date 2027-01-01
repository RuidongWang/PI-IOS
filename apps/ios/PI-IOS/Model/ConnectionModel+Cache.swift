import Foundation
import PIiOSCore
import PIiOSNet

extension ConnectionModel {
    // MARK: - 离线缓存读取（AC-15.1）

    /// 该会话在缓存里的条目（新→旧）。离线时用它显示历史，并标注「可能不是最新」。
    func cachedEntries(sessionId: String) -> [SessionCacheStore.Entry] {
        cachedSession(sessionId: sessionId)?.entries ?? []
    }

    /// 会话的完整只读缓存：items、cursor、审批卡与草稿。
    func cachedSession(sessionId: String) -> OfflineCachedSession? {
        cacheStore.cachedSession(hostID: cacheHostID, sessionID: sessionId)
    }

    /// 缓存里出现过的会话 id（新→旧），离线时可以据此进入只读历史。
    func cachedSessionIds() -> [String] {
        cacheStore.sessionIDs(hostID: cacheHostID)
    }

    /// Drop cached sessions the authoritative catalog no longer lists for the
    /// active host. Only call with a freshly fetched, complete list — a partial
    /// or filtered list would purge sessions that still exist.
    func reconcileOfflineCache(with remoteSessions: [RACPSessionSummary]) {
        guard let hostID = cacheHostID else { return }
        if let index = tasks.index, index.binding.hostID == hostID {
            let visible = Set(remoteSessions.map { Data($0.id.utf8) })
            let known = index.turns.compactMap(\.sessionId) + index.submissions.map(\.sessionID)
            let removed = Set(known.map { Data($0.utf8) }).subtracting(visible)
            if !removed.isEmpty {
                tasks.cancelSync()
                tasks.index?.remove(removed)
                cacheStore.worker.clearTasks(hostID: hostID, sessionIDs: removed)
                scheduleTaskSync()
            }
        }
        cacheStore.reconcile(hostID: hostID, authoritative: remoteSessions.map(\.id))
    }

    func removeCachedSessions(_ sessionIDs: [String], hostID explicitHostID: UUID? = nil) {
        guard !sessionIDs.isEmpty else { return }
        guard let hostID = explicitHostID ?? cacheHostID else {
            PILog.warn(
                "Session",
                "cache removal skipped sessionIDs=\(sessionIDs.map { String($0.prefix(8)) }.joined(separator: ",")) reason=noCacheHost"
            )
            return
        }
        catalog.removeTasks(hostID: hostID, sessionIDs: Set(sessionIDs.map { Data($0.utf8) }))
        if tasks.binding?.hostID == hostID {
            tasks.cancelSync()
            tasks.index?.remove(Set(sessionIDs.map { Data($0.utf8) }))
        }
        cacheStore.removeSessions(hostID: hostID, sessionIDs: sessionIDs)
    }

    func removeCachedHost(_ hostID: UUID) {
        clearBootstrapState(for: hostID)
        workspaceInbox.clear(hostID)
        if tasks.binding?.hostID == hostID { selectTaskBinding(nil) }
        catalog.removeTasks(hostID: hostID)
        cacheStore.removeHost(hostID)
    }

    /// 跨主机只读缓存摘要：供工作台多主机切换条展示所有主机的离线会话与待审批计数。
    func cachedSessionIDs(for hostID: UUID) -> [String] {
        cacheStore.sessionIDs(hostID: hostID)
    }

    func cachedPendingApprovalCount(for hostID: UUID) -> Int {
        let ids = cacheStore.sessionIDs(hostID: hostID)
        return ids.reduce(into: 0) { count, sessionID in
            count += cacheStore.cachedApprovals(hostID: hostID, sessionID: sessionID).count
        }
    }

    /// 把权威会话快照写进离线缓存：items、cursor、pending approvals 一起替换；
    /// 草稿由输入框的 change sink 独立维护。异步读取前后都校验租约，旧连接结果不能落盘。
    func cacheSessionState() async {
        guard let client,
              let hostID = cacheHostID,
              let sessionID = session.attachedSessionId
        else { return }
        let generation = connectionGeneration
        let clientID = cacheClientID
        let lease = OfflineSessionCacheWriteLease(
            clientID: clientID,
            connectionGeneration: generation,
            hostID: hostID,
            sessionID: sessionID
        )
        guard let permit = cacheStore.permit(for: lease, draft: false) else { return }
        let view = await client.sessionView()
        guard !Task.isCancelled,
              self.client === client,
              connectionGeneration == generation,
              cacheClientID == clientID,
              isCurrentCacheWrite(lease),
              view.sessionId?.utf8.elementsEqual(sessionID.utf8) == true
        else {
            cacheStore.abandon(permit)
            return
        }

        let input = SessionCacheStore.SessionInput(
            view: view, summary: session.attachedSummary,
            mode: session.sessionMode.rawValue, permission: session.permissionMode.rawValue,
            modelID: session.selectedModelId, providerID: session.selectedProviderId,
            hostID: hostID, sessionID: sessionID
        )
        _ = await cacheStore.saveSession(input, permit: permit)
    }

    /// Coalesce streaming/history and keystroke cache writes so disk I/O is not
    /// performed on every event or character. Lengthen debounce while actively
    /// streaming, and flush immediately on turn completion.
    func scheduleCacheSessionState(immediate: Bool = false) {
        let isStreaming = session.isTurnRunning
        let shouldFlushImmediately = immediate
            || sessionCacheImmediateOnNextSave
            || (sessionCacheWriteIsStreamingDebounce && !isStreaming)
        sessionCacheImmediateOnNextSave = false
        sessionCacheWritePending = true
        if shouldFlushImmediately {
            sessionCacheWriteTask?.cancel()
            sessionCacheWriteTask = nil
            sessionCacheWriteIsStreamingDebounce = false
            sessionCacheWriteTask = Task { @MainActor [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.sessionCacheWritePending = false
                await self.cacheSessionState()
                guard !Task.isCancelled else { return }
                self.sessionCacheWriteTask = nil
                if self.sessionCacheWritePending {
                    self.scheduleCacheSessionState()
                }
            }
            return
        }
        guard sessionCacheWriteTask == nil else { return }
        let delay: Duration = isStreaming ? .milliseconds(1_500) : .milliseconds(500)
        sessionCacheWriteIsStreamingDebounce = isStreaming
        sessionCacheWriteTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            guard let self else { return }
            self.sessionCacheWriteIsStreamingDebounce = false
            self.sessionCacheWritePending = false
            await self.cacheSessionState()
            guard !Task.isCancelled else { return }
            self.sessionCacheWriteTask = nil
            if self.sessionCacheWritePending {
                self.scheduleCacheSessionState()
            }
        }
    }

    func scheduleDraftCache(
        sessionID: String,
        text: String,
        idempotencyKey: String?
    ) {
        guard let lease = currentCacheWriteLease(sessionID: sessionID),
              isCurrentDraftWrite(lease)
        else { return }
        if let previous = pendingDraftWrite, previous.lease != lease {
            draftWriteTask?.cancel()
            draftWriteTask = nil
            flushPendingDraftWrite()
        }
        pendingDraftWrite = PendingDraftWrite(
            lease: lease,
            sessionID: sessionID,
            text: text,
            idempotencyKey: idempotencyKey
        )
        draftWriteTask?.cancel()
        let delay = draftWriteDebounce.delay()
        draftWriteTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            guard let self else { return }
            self.flushPendingDraftWrite()
            self.draftWriteTask = nil
        }
    }

    func flushPendingDraftWrite() {
        draftWriteDebounce.reset()
        guard let pending = pendingDraftWrite else { return }
        pendingDraftWrite = nil
        guard isCurrentDraftWrite(pending.lease) else { return }
        guard let permit = cacheStore.permit(for: pending.lease, draft: true) else { return }
        cacheStore.saveDraft(sessionID: pending.sessionID, hostID: pending.lease.hostID,
                             text: pending.text, idempotencyKey: pending.idempotencyKey, permit: permit)
    }

    /// Result of one cache flush barrier, kept together with the revision so a
    /// stale failure cannot be applied after a newer publish.
    struct CacheFlushReport: Sendable {
        let outcome: SessionCacheWorker.Outcome
        let statusRevision: UInt64
    }

    var hasPendingCacheMutations: Bool {
        pendingDraftWrite != nil || draftWriteTask != nil
            || sessionCacheWritePending || sessionCacheWriteTask != nil
            || cacheFlushTask != nil || cacheStore.hasPendingMutations
    }

    /// Flush both coalesced caches before backgrounding, disconnecting, or switching sessions.
    func flushPendingCacheWrites() async {
#if DEBUG
        beforeCacheFlushHookForTesting?()
#endif
        cacheFlushGeneration &+= 1
        let generation = cacheFlushGeneration
        let previous = cacheFlushTask
        let task: Task<CacheFlushReport?, Never> = Task { @MainActor [weak self] in
            _ = await previous?.value
            guard let self else { return nil }
            return await self.performCacheFlush()
        }
        cacheFlushTask = task
        let report = await task.value
        let isCurrent = cacheFlushGeneration == generation
        if isCurrent {
            cacheFlushTask = nil
        }
        // A cancelled/expired background lease may still finish its already
        // queued IO, but it must not publish the older result over newer state.
        guard isCurrent, !Task.isCancelled, let report else { return }
#if DEBUG
        if let afterCacheFlushBarrierHookForTesting {
            await afterCacheFlushBarrierHookForTesting()
        }
#endif
        guard cacheFlushGeneration == generation, !Task.isCancelled else { return }
        applyCacheFlushReport(report)
    }

    func performCacheFlush() async -> CacheFlushReport {
        draftWriteTask?.cancel()
        draftWriteTask = nil
        flushPendingDraftWrite()

        let hadPendingSessionWrite = sessionCacheWriteTask != nil || sessionCacheWritePending
        sessionCacheWriteTask?.cancel()
        sessionCacheWriteTask = nil
        sessionCacheWriteIsStreamingDebounce = false
        sessionCacheImmediateOnNextSave = false
        sessionCacheWritePending = false
        if hadPendingSessionWrite {
            await cacheSessionState()
        }
        let flushed = await cacheStore.flushResult()
        return CacheFlushReport(outcome: flushed.outcome, statusRevision: flushed.statusRevision)
    }

    func applyCacheFlushReport(_ report: CacheFlushReport) {
        applyCacheStatus(cacheStore.status)
        // Only fall back to the barrier failure when no newer publish (a real
        // recovery or a newer failure) has already superseded its revision.
        guard case .failed(let error) = report.outcome,
              cacheStatusRevision <= report.statusRevision,
              offlineCacheLoadError == nil
        else { return }
        offlineCacheLoadError = error.localizedDescription
    }

    func waitForOfflineCacheReady() async {
        await cacheStore.waitUntilReady()
        guard !Task.isCancelled else { return }
        applyCacheStatus(cacheStore.status)
    }

    func applyCacheStatus(_ status: SessionCacheWorker.Status) {
        guard status.revision > cacheStatusRevision else { return }
        cacheStatusRevision = max(cacheStatusRevision, status.revision)
        if offlineCacheReady != status.ready { offlineCacheReady = status.ready }
        if status.ready { session.restoreDraftIfNeeded() }
        if offlineCacheLoadError != status.error { offlineCacheLoadError = status.error }
    }

#if DEBUG
    func applyCacheStatusForTesting(_ status: SessionCacheWorker.Status) {
        applyCacheStatus(status)
    }

    func cacheLeaseForTesting(sessionID: String) -> OfflineSessionCacheWriteLease? {
        currentCacheWriteLease(sessionID: sessionID)
    }
#endif

    func updateCacheContext() {
        cacheStore.updateContext(clientID: cacheClientID, generation: connectionGeneration,
                                 hostID: cacheHostID, sessionID: session.attachedSessionId, active: client != nil)
    }

    func currentCacheWriteLease(
        sessionID: String
    ) -> OfflineSessionCacheWriteLease? {
        guard client != nil, let hostID = cacheHostID else { return nil }
        return OfflineSessionCacheWriteLease(
            clientID: cacheClientID,
            connectionGeneration: connectionGeneration,
            hostID: hostID,
            sessionID: sessionID
        )
    }

    func isCurrentCacheWrite(_ lease: OfflineSessionCacheWriteLease) -> Bool {
        client != nil
            && lease.isCurrent(
                clientID: cacheClientID,
                connectionGeneration: connectionGeneration,
                hostID: cacheHostID,
                sessionID: session.attachedSessionId
            )
    }

    func isCurrentDraftWrite(_ lease: OfflineSessionCacheWriteLease) -> Bool {
        client != nil
            && lease.isCurrentHost(
                clientID: cacheClientID,
                connectionGeneration: connectionGeneration,
                hostID: cacheHostID
            )
    }
}
