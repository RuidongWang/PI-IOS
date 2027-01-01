import Foundation
import PIiOSCore


extension AppModel {
    // MARK: - 本机项目元数据

    func projectBinding(hostID: UUID, projectID: String) -> StoredProjectBinding? {
        guard let index = bindings.projects.index(hostID: hostID, id: projectID) else { return nil }
        return bindings.projects[index]
    }

    func projectBinding(hostID: UUID, path: String) -> StoredProjectBinding? {
        projectBindings.first { $0.hostID == hostID && $0.path == path }
    }

    func projectDisplayName(
        hostID: UUID,
        projectID: String,
        fallback: String
    ) -> String {
        if let local = projectBinding(hostID: hostID, projectID: projectID)?.name
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !local.isEmpty {
            return local
        }
        return fallback
    }

    @discardableResult
    func recordProjectBinding(
        hostID: UUID,
        projectID: String,
        path: String?,
        name: String
    ) -> StoredProjectBinding {
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let previous = projectBindings.first { binding in
            binding.hostID == hostID
                && (binding.projectID == projectID || (path != nil && binding.path == path))
        }
        var remaining = projectBindings
        remaining.removeAll { binding in
            guard binding.hostID == hostID else { return false }
            if binding.projectID == projectID { return true }
            guard let path, let oldPath = binding.path else { return false }
            return oldPath == path
        }
        let binding = StoredProjectBinding(
            hostID: hostID,
            projectID: projectID,
            path: path,
            name: normalizedName,
            source: .local,
            isArchived: false,
            isDeleted: false,
            createdAt: previous?.createdAt ?? Date(),
            updatedAt: Date()
        )
        remaining.append(binding)
        projectBindings = remaining
        persist()
        return binding
    }

    func isProjectArchived(hostID: UUID, projectID: String) -> Bool {
        projectBinding(hostID: hostID, projectID: projectID)?.isArchived ?? false
    }

    func isProjectDeleted(hostID: UUID, projectID: String) -> Bool {
        projectBinding(hostID: hostID, projectID: projectID)?.isDeleted ?? false
    }

    func isProjectHidden(hostID: UUID, projectID: String) -> Bool {
        guard let binding = projectBinding(hostID: hostID, projectID: projectID) else { return false }
        return binding.isArchived || binding.isDeleted
    }

    func workspaceProjects(hostID: UUID) -> [RACPProjectSummary] {
        guard connection.currentCatalogHostID == hostID else { return [] }
        return connection.projects.filter { $0.archived != true && !isProjectHidden(hostID: hostID, projectID: $0.id) }
    }

    func setProjectArchived(hostID: UUID, projectID: String, archived: Bool) {
        guard let index = bindings.projects.index(hostID: hostID, id: projectID) else { return }
        var binding = bindings.projects[index]
        binding.isArchived = archived
        binding.updatedAt = Date()
        bindings.projects[index] = binding
        if archived, lastProjectID(for: hostID) == projectID {
            navigation.lastProjectByHost.removeValue(forKey: hostID.uuidString)
        }
        scheduleAutomaticPersist()
    }

    func deleteProjectLocally(hostID: UUID, projectID: String, name: String) -> Bool {
        guard hosts.contains(where: { $0.id == hostID }) else { return false }
        var next = snapshot
        let boundSessionIDs = next.sessionBindings
            .filter { $0.hostID == hostID && $0.projectID == projectID }
            .map(\.sessionID)
        let catalogSessionIDs = connection.currentCatalogHostID == hostID
            ? connection.sessions.filter { $0.projectId == projectID }.map(\.id)
            : []
        let removedSessionIDs = boundSessionIDs + catalogSessionIDs
        let removedSessionKeys = Set(removedSessionIDs.map { Data($0.utf8) })
        let now = Date()
        if let index = next.projectBindings.firstIndex(where: {
            $0.hostID == hostID && $0.projectID == projectID
        }) {
            next.projectBindings[index].isDeleted = true
            next.projectBindings[index].isArchived = true
            next.projectBindings[index].updatedAt = now
        } else {
            next.projectBindings.append(StoredProjectBinding(
                hostID: hostID, projectID: projectID, path: nil, name: name,
                isArchived: true, isDeleted: true, createdAt: now, updatedAt: now
            ))
        }
        for index in next.sessionBindings.indices where
            next.sessionBindings[index].hostID == hostID
                && removedSessionKeys.contains(Data(next.sessionBindings[index].sessionID.utf8)) {
            next.sessionBindings[index].markDeleted(now: now)
        }
        let hostKey = hostID.uuidString
        if next.lastProjectByHost[hostKey] == projectID {
            next.lastProjectByHost.removeValue(forKey: hostKey)
        }
        if let lastSession = next.lastSessionByHost[hostKey], removedSessionKeys.contains(Data(lastSession.utf8)) {
            next.lastSessionByHost.removeValue(forKey: hostKey)
        }
        if currentHost?.id == hostID {
            if next.lastProjectId == projectID { next.lastProjectId = nil }
            if let lastSession = next.lastSessionId, removedSessionKeys.contains(Data(lastSession.utf8)) {
                next.lastSessionId = nil
            }
        }
        let keptPositions = readingPositionsByHost[hostKey]?.filter { !removedSessionKeys.contains(Data($0.key.utf8)) }
        let remainingPositions = keptPositions?.isEmpty == false ? keptPositions : nil
        if usesUITestFixture || readingPositionMigrationPending {
            next.readingPositionsByHost[hostKey] = remainingPositions
        }
        guard persist(next) else { return false }

        projectBindings = next.projectBindings
        sessionBindings = next.sessionBindings
        readingPositionsByHost[hostKey] = remainingPositions
        persistReadingPositionsIfNeeded()
        navigation.lastProjectByHost = next.lastProjectByHost
        navigation.lastSessionByHost = next.lastSessionByHost
        navigation.lastProjectId = next.lastProjectId
        navigation.lastSessionId = next.lastSessionId
        removeOfflineDrafts(hostID: hostID, sessionIDs: removedSessionIDs)
        connection.removeCachedSessions(removedSessionIDs, hostID: hostID)
        return true
    }

    @discardableResult
    func renameProject(hostID: UUID, projectID: String, name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let duplicate = projectBindings.contains {
            $0.hostID == hostID
                && $0.projectID != projectID
                && !$0.isDeleted
                && $0.name == trimmed
        }
        guard !duplicate else { return false }
        guard let index = bindings.projects.index(hostID: hostID, id: projectID) else { return false }
        var next = snapshot
        next.projectBindings[index].name = trimmed
        next.projectBindings[index].updatedAt = Date()
        guard persist(next) else { return false }
        bindings.projects[index] = next.projectBindings[index]
        return true
    }

    func projectBrowserPath(hostID: UUID) -> String? {
        navigation.projectBrowserPaths[hostID.uuidString]
    }

    func rememberProjectBrowserPath(hostID: UUID, path: String) {
        guard projectBrowserPath(hostID: hostID) != path else { return }
        navigation.projectBrowserPaths[hostID.uuidString] = path
        scheduleAutomaticPersist()
    }

    // MARK: - 本机会话元数据

    func sessionBinding(hostID: UUID, sessionID: String) -> StoredSessionBinding? {
        guard let index = bindings.sessions.index(hostID: hostID, id: sessionID) else { return nil }
        return bindings.sessions[index]
    }

    func readingPosition(
        hostID: UUID,
        sessionID: String
    ) -> ConversationReadingPosition? {
        readingPositionsByHost[hostID.uuidString]?[sessionID]
    }

    var readingPositionsFileURL: URL? {
        if let stateFileURL {
            return stateFileURL
                .deletingLastPathComponent()
                .appendingPathComponent("reading-positions-v1.json", isDirectory: false)
        }
        return ReadingPositionStore.defaultFileURL
    }

    func persistReadingPositionsIfNeeded() {
        deferredReadingPositionTask?.cancel()
        deferredReadingPositionTask = nil
        readingPositionWriteGeneration &+= 1
        guard !usesUITestFixture, canPersistLoadedState else { return }
        let saved = ReadingPositionStore.save(readingPositionsByHost, to: readingPositionsFileURL)
        readingPositionsDirty = !saved
        if saved { readingPositionMigrationPending = false }
    }

    private func savePendingReadingPositions() async -> Bool {
        guard readingPositionsDirty, !usesUITestFixture else { return true }
        guard canPersistLoadedState else { return false }
        readingPositionWriteGeneration &+= 1
        let generation = readingPositionWriteGeneration
        let saved = await ReadingPositionStore.saveAsync(readingPositionsByHost, to: readingPositionsFileURL)
        if generation == readingPositionWriteGeneration {
            readingPositionsDirty = !saved
            if saved { readingPositionMigrationPending = false }
        }
        return saved
    }

    func rememberReadingPosition(
        hostID: UUID,
        sessionID: String,
        lastVisibleItemID: String?,
        isNearBottom: Bool
    ) {
        // 已删除 tombstone 不允许被迟到的滚动位置写入复活。
        if sessionBinding(hostID: hostID, sessionID: sessionID)?.isDeleted == true {
            return
        }
        let normalizedItemID = lastVisibleItemID?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let next = ConversationReadingPosition(
            lastVisibleItemID: normalizedItemID?.isEmpty == false ? normalizedItemID : nil,
            isNearBottom: isNearBottom
        )
        let hostKey = hostID.uuidString
        let current = readingPositionsByHost[hostKey]?[sessionID]
        guard current != next else { return }
        readingPositionsByHost[hostKey, default: [:]][sessionID] = next
        readingPositionWriteGeneration &+= 1
        readingPositionsDirty = true
        guard !usesUITestFixture else { return }
        deferredReadingPositionTask?.cancel()
        deferredReadingPositionTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(250))
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            self.deferredReadingPositionTask = nil
            _ = await self.savePendingReadingPositions()
        }
    }

    @discardableResult
    func flushPersistentState() async -> Bool {
        deferredReadingPositionTask?.cancel()
        deferredReadingPositionTask = nil
        automaticStatePersistenceTask?.cancel()
        automaticStatePersistenceTask = nil
        automaticStatePersistencePending = false

#if DEBUG
        if let persistenceOverrideForTesting {
            let positionsSaved = await savePendingReadingPositions()
            await HostKeyAuditLog.waitForPendingWrites()
            return persistenceOverrideForTesting() && positionsSaved
        }
#endif
        guard !usesUITestFixture else { return true }
        guard canPersistLoadedState else {
            saveError = "本机状态读取失败且原文件仍在，已暂停保存；请重启应用重试。"
            return false
        }

        // Persist the current snapshot, then inspect a real serial-queue barrier.
        // This catches a newer accepted write that fails while the first flush is
        // suspended instead of returning the first write's stale `true`.
        let attempt = await persistAsyncTracked()
        let result = await StateFile.waitForPendingWritesResult()
        let positionsSaved = await savePendingReadingPositions()
        await HostKeyAuditLog.waitForPendingWrites()
#if DEBUG
        afterPersistBarrierHookForTesting?()
#endif
        // A newer accepted write (or the cancelled background lease that owns
        // this flush) may have changed saveError after our barrier. Only the
        // generation that this flush enqueued may publish its result.
        let mayPublish = !Task.isCancelled && attempt.generation == persistenceGeneration
        switch result {
        case .committed:
            if mayPublish { saveError = positionsSaved ? nil : "阅读位置保存失败，将在下次保存时重试。" }
            return positionsSaved
        case .failed(let message):
            if mayPublish { saveError = "保存本机记录失败：\(message)" }
            return false
        }
    }

    /// Shared by the scene background path and regression tests: a state failure
    /// is observable but must never short-circuit the independent cache barrier.
    func flushForBackground() async {
        _ = await flushPersistentState()
        await flushOfflineDrafts()
        await connection.flushPendingCacheWrites()
    }

    /// Coalesce automatic (remote/tunnel/discovery) state saves onto the same
    /// 250 ms debounce used by reading positions. Only one task is retained; new
    /// changes set a pending flag instead of growing the queue.
    func scheduleAutomaticPersist() {
        guard !usesUITestFixture else { return }
        automaticStatePersistencePending = true
        guard automaticStatePersistenceTask == nil else { return }
        automaticStatePersistenceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(250))
            } catch {
                return
            }
            guard let self else { return }
            guard self.automaticStatePersistencePending else {
                self.automaticStatePersistenceTask = nil
                return
            }
            self.automaticStatePersistencePending = false
            _ = await self.persistAsync()
            guard !Task.isCancelled else { return }
            self.automaticStatePersistenceTask = nil
            if self.automaticStatePersistencePending {
                self.scheduleAutomaticPersist()
            }
        }
    }

    func sessionDisplayTitle(for session: RACPSessionSummary, hostID: UUID?) -> String {
        let fallback = session.title ?? session.id
        guard let hostID else { return fallback }
        return sessionDisplayTitle(hostID: hostID, sessionID: session.id, fallback: fallback)
    }

    func sessionDisplayTitle(
        hostID: UUID,
        sessionID: String,
        fallback: String
    ) -> String {
        let override = sessionBinding(hostID: hostID, sessionID: sessionID)?
            .titleOverride?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let override, !override.isEmpty { return override }
        return fallback
    }

    func recordCreatedSession(
        hostID: UUID,
        sessionID: String,
        projectID: String?,
        title: String?,
        now: Date = Date()
    ) {
        let binding = StoredSessionBinding(
            hostID: hostID,
            sessionID: sessionID,
            projectID: projectID,
            titleOverride: title,
            source: .local,
            isArchived: false,
            lastOpenedAt: now,
            lastActivityAt: now,
            updatedAt: now
        )
        if let index = bindings.sessions.index(hostID: hostID, id: sessionID) {
            bindings.sessions[index] = binding
        } else {
            bindings.sessions.append(binding)
        }
        scheduleAutomaticPersist()
    }

    func updateSessionActivity(
        hostID: UUID,
        sessionID: String,
        messageCount: Int,
        markRead: Bool = true
    ) {
        guard let index = bindings.sessions.index(hostID: hostID, id: sessionID) else { return }
        var binding = bindings.sessions[index]
        guard !binding.isDeleted else { return }
        binding.messageCount = messageCount
        binding.lastActivityAt = Date()
        if markRead { binding.isUnread = false }
        binding.updatedAt = binding.lastActivityAt
        bindings.sessions[index] = binding
        scheduleAutomaticPersist()
    }

    @discardableResult
    func renameSession(hostID: UUID, sessionID: String, title: String) -> Bool {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard let index = bindings.sessions.index(hostID: hostID, id: sessionID) else { return false }
        var next = snapshot
        next.sessionBindings[index].titleOverride = trimmed
        next.sessionBindings[index].sealedTitle = nil
        next.sessionBindings[index].syncedTitleRevision = nil
        next.sessionBindings[index].updatedAt = Date()
        guard persist(next) else { return false }
        bindings.sessions[index] = next.sessionBindings[index]
        return true
    }

    func syncSessionTitle(hostID: UUID, sessionID: String, title: String) async {
        let generation = connection.currentConnectionGeneration
        let title = title.piTrimmed
        func currentIndex() -> Int? {
            guard currentHost?.id == hostID, connection.currentCatalogHostID == hostID,
                  connection.currentConnectionGeneration == generation,
                  let index = bindings.sessions.index(hostID: hostID, id: sessionID),
                  bindings.sessions[index].titleOverride?.utf8.elementsEqual(title.utf8) == true,
                  !bindings.sessions[index].isDeleted else { return nil }
            return index
        }
        guard currentIndex() != nil, !usesUITestFixture else { return }
        do {
            let summary = try await connection.renameSession(sessionId: sessionID, title: title)
            guard let index = currentIndex() else { return }
            bindings.sessions[index].syncedTitleRevision = summary.revision
            scheduleAutomaticPersist()
        } catch {
            if currentIndex() != nil { showToast("标题仅保存在本机。请在会话空闲且在线时重新保存。") }
        }
    }

    func setSessionArchived(hostID: UUID, sessionID: String, archived: Bool) {
        guard let index = bindings.sessions.index(hostID: hostID, id: sessionID) else { return }
        var binding = bindings.sessions[index]
        binding.isArchived = archived
        if archived {
            binding.isPinned = false
            binding.pinOrder = nil
        }
        binding.updatedAt = Date()
        bindings.sessions[index] = binding
        scheduleAutomaticPersist()
    }

    /// Host 已明确删除目标后的本机收尾；不得把本方法当成另一个删除入口。
    func deleteSessionLocally(hostID: UUID, sessionID: String) {
        let hostKey = hostID.uuidString
        if let index = sessionBindings.firstIndex(where: {
            $0.hostID == hostID && $0.sessionID.utf8.elementsEqual(sessionID.utf8)
        }) {
            bindings.sessions[index].markDeleted()
        }
        if let storedID = readingPositionsByHost[hostKey]?.keys.first(where: { $0.utf8.elementsEqual(sessionID.utf8) }) {
            readingPositionsByHost[hostKey]?.removeValue(forKey: storedID)
        }
        if readingPositionsByHost[hostKey]?.isEmpty == true {
            readingPositionsByHost.removeValue(forKey: hostKey)
        }
        // 取消旧阅读位置的延迟持久化，并阻止后续通知继续指向已删除目标。
        deferredReadingPositionTask?.cancel()
        deferredReadingPositionTask = nil
        readingPositionsDirty = true
        navigation.resumedSessionUpdates.open(hostID: hostID, sessionID: sessionID)
        foregroundResumeTracker.open(hostID: hostID, sessionID: sessionID)
        if navigation.lastSessionByHost[hostKey]?.utf8.elementsEqual(sessionID.utf8) == true {
            navigation.lastSessionByHost.removeValue(forKey: hostKey)
        }
        if currentHost?.id == hostID, lastSessionId?.utf8.elementsEqual(sessionID.utf8) == true {
            navigation.lastSessionId = nil
        }
        removeOfflineDrafts(hostID: hostID, sessionIDs: [sessionID])
        persist()
        persistReadingPositionsIfNeeded()
    }

    func pinSession(hostID: UUID, sessionID: String) {
        guard let index = bindings.sessions.index(hostID: hostID, id: sessionID),
              !bindings.sessions[index].isPinned else { return }
        var binding = bindings.sessions[index]
        let projectID = binding.projectID
        let maxOrder = sessionBindings
            .filter {
                $0.hostID == hostID
                    && $0.projectID == projectID
                    && $0.isPinned
                    && !$0.isDeleted
            }
            .compactMap(\.pinOrder)
            .max() ?? -1
        binding.isPinned = true
        binding.pinOrder = maxOrder + 1
        binding.updatedAt = Date()
        bindings.sessions[index] = binding
        scheduleAutomaticPersist()
    }

    func unpinSession(hostID: UUID, sessionID: String) {
        guard let index = bindings.sessions.index(hostID: hostID, id: sessionID) else { return }
        var binding = bindings.sessions[index]
        binding.isPinned = false
        binding.pinOrder = nil
        binding.updatedAt = Date()
        bindings.sessions[index] = binding
        normalizePinOrders(hostID: hostID, projectID: binding.projectID)
        scheduleAutomaticPersist()
    }

    func movePinnedSession(
        hostID: UUID,
        projectID: String?,
        sessionID: String,
        before targetID: String
    ) {
        let group = sessionBindings
            .filter {
                $0.hostID == hostID
                    && $0.projectID == projectID
                    && $0.isPinned
                    && !$0.isDeleted
                    && !$0.isArchived
            }
        let orders = Dictionary(uniqueKeysWithValues: group.compactMap { item in
            item.pinOrder.map { (item.sessionID, $0) }
        })
        let moved = SessionOrderingPolicy.movePinned(
            group.map(\.sessionID),
            pinnedOrders: orders,
            sourceID: sessionID,
            before: targetID
        )
        guard moved != orders else { return }
        var updated = bindings.sessions
        for (id, order) in moved where orders[id] != order {
            guard let index = updated.index(hostID: hostID, id: id) else { continue }
            updated[index].pinOrder = order
        }
        bindings.sessions = updated
        scheduleAutomaticPersist()
    }

    func normalizePinOrders(hostID: UUID, projectID: String?) {
        let pinned = sessionBindings
            .filter {
                $0.hostID == hostID
                    && $0.projectID == projectID
                    && $0.isPinned
                    && !$0.isDeleted
            }
            .sorted { ($0.pinOrder ?? Int.max) < ($1.pinOrder ?? Int.max) }
        var updated = bindings.sessions
        for (order, item) in pinned.enumerated() where item.pinOrder != order {
            guard let index = updated.index(hostID: hostID, id: item.sessionID) else { continue }
            updated[index].pinOrder = order
        }
        bindings.sessions = updated
    }

    func isProjectGroupCollapsed(hostID: UUID, projectID: String) -> Bool {
        navigation.collapsedProjectGroups.contains("\(hostID.uuidString):\(projectID)")
    }

    func toggleProjectGroup(hostID: UUID, projectID: String) {
        let key = "\(hostID.uuidString):\(projectID)"
        if let index = navigation.collapsedProjectGroups.firstIndex(of: key) {
            navigation.collapsedProjectGroups.remove(at: index)
        } else {
            navigation.collapsedProjectGroups.append(key)
        }
        scheduleAutomaticPersist()
    }

    /// 当前服务器：`isCurrent` 优先，其次第一条（不合成「幽灵」记录）。
    var currentHost: HostRecord? {
        hosts.first(where: { $0.isCurrent }) ?? hosts.first
    }

    var isCurrentHostPaired: Bool { currentHost?.pairedAt != nil }

    var currentModelProviders: [StoredModelProvider] {
        guard let hostID = currentHost?.id else { return [] }
        return modelProviders
            .filter { $0.hostID == hostID }
            .sorted { $0.importedAt > $1.importedAt }
    }

    var currentModelGroups: [ProviderModelGroup] {
        currentModelGrouping.groups
    }

    var currentModelGrouping: ModelGroupingResult {
        groupModelsByProviderDetailed(
            currentModelProviders.map { provider in
                ProviderRecord(
                    providerId: provider.providerId,
                    name: provider.name,
                    models: provider.records(defaultModelId: provider.defaultModelId)
                )
            }
        )
    }

    var currentModelDiagnostics: [ModelGroupingDiagnostic] {
        currentModelGrouping.diagnostics
    }

    /// 当前 Host 的默认模型（host 级单选）。新会话用它作为初始绑定，
    /// 模型服务详情页的「当前」标记读的是同一份本机记录，避免两处各说各话。
    var defaultModelSelection: DefaultModelSelection? {
        guard let hostID = currentHost?.id else { return nil }
        for provider in currentModelProviders where provider.hostID == hostID {
            guard let modelId = provider.defaultModelId,
                  let binding = provider.models.first(where: { $0.id.utf8.elementsEqual(modelId.utf8) })
            else { continue }
            return DefaultModelSelection(
                providerId: provider.providerId,
                modelId: binding.id,
                displayName: "\(provider.name) · \(binding.displayName)",
                thinkingLevel: binding.defaultThinkingLevel
            )
        }
        return nil
    }

    /// 新建会话用的默认绑定。`defaultModelSelection` 已经排除仅 legacy 的服务，
    /// 这里保持单一口径：新建会话与模型详情页看到的是同一个默认模型。
    var defaultModelSelectionForNewSession: DefaultModelSelection? {
        defaultModelSelection
    }

}
