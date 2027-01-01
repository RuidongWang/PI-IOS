import Foundation
import PIiOSCore
import PIiOSNet

extension SessionController {
    // MARK: - 会话附着与生命周期

    /// Synchronous feedback before navigation or the first cache/network await.
    func prepareToOpen(sessionId: String, showPreview: Bool = true) {
        if isAttaching && pendingAttachSessionId == sessionId {
            if showPreview && openingSessionID == nil {
                openingSessionID = sessionId
            }
            return
        }
        if alreadyAttached(to: sessionId) { return }
        cancelPendingAttach()
        resetHistoryLoad()
        pendingAttachSessionId = sessionId
        openingSessionID = showPreview ? sessionId : nil
        isAttaching = true
        lastError = nil
    }

    func isAttachedCurrent(to sessionID: String) -> Bool {
        alreadyAttached(to: sessionID)
    }

    /// 打开会话：`session/attach` 拉快照并订阅。
    func attach(sessionId: String, source: String = "caller") async {
        if alreadyAttached(to: sessionId) {
            PILog.debug("Session", "attach skipped source=\(source) reason=alreadyAttached session=\(sessionId.prefix(8))")
            return
        }
        if pendingAttachSessionId?.utf8.elementsEqual(sessionId.utf8) == true, let task = attachTask {
            PILog.debug("Session", "attach reused source=\(source) session=\(sessionId.prefix(8))")
            await task.value
            return
        }
        // 断线重连/回到前台恢复同一会话时，保持当前已展示的离线缓存或实时消息列表，
        // 避免切换到 openingThread 重新渲染一份缓存历史再跳回实时线程。
        let isReconnectRestore = source == "connectionRestore" || source == "foreground"
        let keepCurrentThreadVisible = isReconnectRestore && attachedSessionId?.utf8.elementsEqual(sessionId.utf8) != false
        prepareToOpen(sessionId: sessionId, showPreview: !keepCurrentThreadVisible)
        let selection = sessionSelectionGeneration
        let generation = bindGeneration
        // Register before the first await, including the outgoing cache barrier.
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performAttach(sessionId: sessionId, generation: generation, selection: selection, source: source)
        }
        attachTask = task
        await task.value
    }

    func alreadyAttached(to sessionID: String) -> Bool {
        attachedBindGeneration == bindGeneration && openingSessionID == nil
            && attachedSessionId?.utf8.elementsEqual(sessionID.utf8) == true
            && view.sessionId?.utf8.elementsEqual(sessionID.utf8) == true && view.summary?.readOnlyReason == nil
    }

    func performAttach(sessionId: String, generation: Int, selection: Int, source: String) async {
        guard !Task.isCancelled, bindGeneration == generation, sessionSelectionGeneration == selection else { return }
        defer {
            if sessionSelectionGeneration == selection, bindGeneration == generation {
                isAttaching = false
                pendingAttachSessionId = nil
                attachTask = nil
            }
        }
        let operation = PILogOperation("Session", "attach", fields: "source=\(source) session=\(sessionId.prefix(8)) bind=\(generation) selection=\(selection)")
        PILog.info("Session", "attach start source=\(source) session=\(sessionId.prefix(8)) op=\(operation.id)")
        var outcome = "superseded"
        defer {
            operation.finish(outcome: outcome, fields: "items=\(view.items.count)")
            PILog.info("Session", "attach end source=\(source) session=\(sessionId.prefix(8)) op=\(operation.id) outcome=\(outcome) items=\(view.items.count) elapsedMs=\(operation.elapsedMilliseconds)")
        }
        if let fixtureOutcome = await fixtureAttachOutcomeIfApplicable(
            sessionId: sessionId,
            selection: selection,
            generation: generation
        ) {
            outcome = fixtureOutcome
            return
        }
        guard client != nil else {
            lastError = "隧道未连接：无法打开会话"
            outcome = "failed"
            return
        }
        // Selection was invalidated synchronously before navigation.
        // A newer tap supersedes the in-flight attach immediately. Waiting for the
        // old attach's history assembly made switching sessions look unresponsive
        // for 10–30s on long histories; `RACPClient` invalidates the stale attach
        // by generation, so its late result cannot overwrite the new candidate.
        await onSessionWillChange?()
        guard self.bindGeneration == generation,
              self.sessionSelectionGeneration == selection,
              let client else { return }
        let busy = beginBusy()
        defer { endBusy(busy) }
        do {
            try await client.attach(sessionId: sessionId)
            guard isCurrent(client, generation: generation, selection: selection) else {
                outcome = Task.isCancelled ? "cancelled" : "superseded"
                return
            }
            if attachedSessionId != sessionId {
                pendingAttachments = []
                attachmentUploads.removeAll()
            }
            attachedSessionId = sessionId
            modelAvailability = .checking
            await refreshView(source: "attach")
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            prepareDraft(for: sessionId)
            openingSessionID = nil
            attachedBindGeneration = generation
            outcome = "success"
        } catch {
            let message = ConnectionErrorText.describe(error)
            outcome = Task.isCancelled ? "cancelled" : "failed"
            PILog.warn("Session", "attach failed op=\(operation.id) session=\(sessionId.prefix(8)) error=\(message)")
            guard isCurrent(client, generation: generation, selection: selection) else {
                outcome = Task.isCancelled ? "cancelled" : "superseded"
                return
            }
            // Transport candidate invalidation may have cleared the previous attachment.
            attachedBindGeneration = nil
            lastError = message
        }
    }

    /// 只取消仍在进行的打开请求，保留当前已附着会话；成功归档/删除时用于阻止迟到导航。
    /// Also matches a failed preview retained for retry.
    func cancelPendingAttach(for sessionID: String? = nil) {
        if let sessionID, pendingAttachSessionId != sessionID, openingSessionID != sessionID { return }
        submissionReview = nil
        invalidateSelection()
        cancelRefresh()
        clearAttach()
    }

    func clearAttach() {
        attachTask?.cancel()
        attachTask = nil
        pendingAttachSessionId = nil
        openingSessionID = nil
        isAttaching = false
    }

    func detach() {
        // 日志：关闭会话（只记会话短 ID 与消息数）。
        PILog.info("Session", "detach session=\(attachedSessionId.map { String($0.prefix(8)) } ?? "-") items=\(view.items.count)")
        resetSessionWork()
        resetBusyState()
        attachedSessionId = nil
        attachedSummary = nil
        draftSessionID = nil
        nextTurnBudget = nil
        nextPersistent = nil
        draftNeedsRestore = false
        draftPreview = nil
        draftText = ""
        view = .empty
        resetTurnState(reason: "尚未打开会话")
    }
}
