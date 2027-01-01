import Foundation
import PIiOSCore

extension RACPClient {
    // MARK: 入站帧

    func receive(_ data: Data, from socket: any RACPSocket) async {
        // 旧 socket 的尾部帧不能在新连接上触发订阅、ack 或会话归约。
        guard self.socket === socket else { return }
        guard let header = try? jsonDecoder.decode(RACPInboundHeader.self, from: data) else {
            return
        }
        if let id = header.id, header.method == nil {
            guard let waiter = pending.removeValue(forKey: id) else { return }
            if let error = header.error {
                let code = error.normalizedCode
                if code == .conflict, waiter.method == RACPMethod.turnStart.rawValue || waiter.method == RACPMethod.sessionCreate.rawValue {
                    let reason = error.data?.value(at: ["reason"])?.stringValue
                    let conflict = reason.flatMap(RACPSubmissionConflict.init(rawValue:))
                        ?? (error.message == "idempotency key expired" ? .expired : nil)
                    if let conflict {
                        waiter.resolve(.failure(conflict))
                        return
                    }
                }
                if waiter.method == RACPMethod.providerDiscover.rawValue {
                    waiter.resolve(.failure(RACPProviderDiscoveryError(
                        code: code.rawValue,
                        upstreamStatus: error.data?.value(at: ["upstreamStatus"])?.intValue,
                        reason: error.data?.value(at: ["reason"])?.stringValue
                    )))
                } else {
                    waiter.resolve(.failure(RACPClientError.server(code: code, message: error.message)))
                }
                // 历史读取的 NOT_FOUND/页预算错误由分页入口展示，不能冒充隧道故障。
                let expiredPage = code == .cursorExpired && [RACPMethod.sessionList, .turnList].contains { $0.rawValue == waiter.method }
                if !expiredPage && ![RACPMethod.sessionHistory, .projectFiles, .projectPreview].contains(where: { $0.rawValue == waiter.method }) {
                    await emit(.error(code: code, message: error.message))
                }
            } else {
                waiter.resolveRawEnvelope(data)
            }
            return
        }
        // 通知帧：契约没有冻结事件通知的方法名，因此不按前缀判定；
        // 只要求「无 id + 载荷能解出整数 sequence」——这是契约 §3.2 归约的必需字段。
        guard header.id == nil, let method = header.method else {
            // 通知类请求（如 `notifications/initialized`）失败时，adaptor 回的是
            // `{id:null, error:{...}}`：既无 id 也无 method，以前被静默丢弃，
            // 用户只能在下一请求上看到 UNAUTHORIZED。这里补一条非秘密诊断，不改协议行为。
            if header.id == nil, header.method == nil, let error = header.error {
                Self.recordUndeliverableNotificationError(
                    error,
                    phase: status.phase,
                    intent: attemptIntent
                )
            }
            return
        }
        if let error = header.error {
            await emit(.error(code: error.normalizedCode, message: error.message))
            return
        }
        if method == "events/closed" {
            if let closed = try? jsonDecoder.decode(RACPClosedNoticeEnvelope.self, from: data),
               let notice = closed.params ?? closed.result {
                Task { [weak self] in
                    await self?.handleSubscriptionClosed(notice, from: socket)
                }
            }
            return
        }
        guard let notification = try? jsonDecoder.decode(RACPNotificationPayloadEnvelope.self, from: data) else {
            return
        }
        let payload = notification.params ?? notification.result
        // v2 PI-adaptor 把事件包成 `params.event`（见 golden 的 `events/event`）；旧 v1 PI-adaptor
        // 直接把事件放在 `params`。两种都接受，避免实时事件被静默丢弃。
        let eventPayload = payload?.value(at: ["event"]) ?? payload
        guard let eventPayload, let event = try? RACPEvent(jsonValue: eventPayload) else {
            return
        }
        // Capture the subscription lease before any await. A delayed frame from
        // the previous subscription must never be acknowledged against a newer one.
        let sessionLease = subscriptionId
        let hostLease = hostSubscription.subscriptionID
        if sessionEventsSuspended,
           event.scope?.rawValue != RACPSubscriptionScope.host.rawValue {
            return
        }
        switch RACPEventRouter.route(
            event,
            currentSessionID: sessionEventsSuspended ? nil : subscribedSessionId
        ) {
        case .host:
            guard hostLease != nil || isHostSubscriptionPending else { return }
            if let wsEvent = WorkspaceStreamEvent.parse(event) {
                if let durableSequence = event.durableSequence {
                    if let observation = hostSubscription.observe(event) {
                        if observation.change.reason == .epochChanged {
                            await emit(.hostChanged(observation.change))
                        }
                        await emit(.workspaceEvent(wsEvent))
                    }
                    if let hostLease {
                        scheduleLiveAck(.host, subscription: hostLease, sequence: durableSequence, from: socket)
                    } else if isHostSubscriptionPending {
                        pendingHostAckDuringSubscribe = max(
                            pendingHostAckDuringSubscribe ?? 0,
                            durableSequence
                        )
                    }
                } else {
                    await emit(.workspaceEvent(wsEvent))
                }
                return
            }
            if let observation = hostSubscription.observe(event),
               observation.requiresCatalogRefresh || observation.change.reason == .sessionActivityChanged {
                if event.kind == "session.changed",
                   let attachedSession,
                   let changed = event.payload.value(at: ["payload", "session"]),
                   changed.value(at: ["id"])?.stringValue == attachedSession.id,
                   let revision = changed.value(at: ["revision"])?.intValue,
                   revision >= (attachedSession.revision ?? 0),
                   let reason = changed.value(at: ["readOnlyReason"]) {
                    self.attachedSession?.readOnlyReason = reason.stringValue
                    self.attachedSession?.revision = revision
                    await emit(.sessionChanged)
                }
                await emit(.hostChanged(observation.change))
            }
            if let hostLease, let durableSequence = event.durableSequence {
                scheduleLiveAck(.host, subscription: hostLease, sequence: durableSequence, from: socket)
            } else if isHostSubscriptionPending, let durableSequence = event.durableSequence {
                pendingHostAckDuringSubscribe = max(
                    pendingHostAckDuringSubscribe ?? 0,
                    durableSequence
                )
            }
        case .session:
            if isRebuildingSnapshot {
                bufferedSessionEventsDuringAttach.append(event)
                if bufferedSessionEventsDuringAttach.count > Self.maxBufferedSessionEventsDuringAttach {
                    // Bound the attach replay buffer. If a slow consumer lets it
                    // grow this far, drop the socket so the reconnect path takes a
                    // fresh authoritative snapshot instead of exhausting memory.
                    bufferedSessionEventsDuringAttach.removeAll()
                    await socket.abort(.transportAborted)
                    return
                }
                // ACK only after installing the snapshot and reducing the buffered events.
                return
            }
            switch viewModel.applyEvents([event]) {
            case .applied:
                if !sessionChangeCoalescingEnabled || (event.kind != "item.delta" && event.kind != "tool.updated") {
                    await emit(.event(event))
                    await emit(.sessionChanged)
                } else {
                    scheduleStreamingRefresh()
                }
                if let sessionLease, let durableSequence = event.durableSequence {
                    scheduleLiveAck(.session, subscription: sessionLease, sequence: durableSequence, from: socket)
                } else if let durableSequence = event.durableSequence,
                          let attempt = pendingSubscription, attempt.receivingReplay,
                          attempt.sessionID == subscribedSessionId,
                          attempt.generation == sessionAttachGeneration {
                    pendingSubscription?.replayAck = max(attempt.replayAck ?? 0, durableSequence)
                }
            case .requiresSnapshotRebuild:
                // Freeze further session frames before yielding to the rebuild
                // task; otherwise a stale event could be applied between the
                // reducer decision and `session/attach`.
                sessionEventsSuspended = true
                Task { [weak self] in
                    guard let self else { return }
                    if await self.rebuildFromSnapshot(from: socket) == .failed {
                        await socket.abort(.transportAborted)
                    }
                }
            }
        case .ignored:
            return
        }
    }

    /// 通知帧失败没有可投递的等待者：只记录稳定分类与错误码，不记录 message/正文。
    static func recordUndeliverableNotificationError(
        _ error: RACPErrorBody,
        phase: ConnectionPhase,
        intent: String?
    ) {
        let category = connectionCategory(
            RACPClientError.server(code: error.normalizedCode, message: error.message),
            route: .ssh
        )
        ConnectionDiagnostics.shared.record(
            kind: .droppedFrame,
            intent: intent,
            phase: phase.diagnosticName,
            category: category,
            detail: error.normalizedCode.rawValue
        )
    }

    private func scheduleLiveAck(
        _ scope: RACPSubscriptionScope, subscription: String, sequence: Int, from socket: any RACPSocket
    ) {
        guard self.socket === socket,
              subscriptionID(for: scope) == subscription else { return }
        if let previous = liveAcks[scope], previous.subscriptionId == subscription, previous.sequence >= sequence { return }
        liveAcks[scope] = RACPEventsAckParams(subscriptionId: subscription, sequence: sequence)
        guard liveAckTimer == nil else { return }
        let direct = status.activeRoute == .direct || status.phase == .restoring(.direct)
        let delay = direct ? budgets.directAckCoalesceDelay : budgets.sshAckCoalesceDelay
        liveAckTimer = Task { [weak self] in
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            await self?.flushLiveAcks(from: socket)
        }
    }

    private func flushLiveAcks(from socket: any RACPSocket) async {
        guard self.socket === socket, !Task.isCancelled else { return }
        liveAckTimer = nil
        let sessionAck = liveAcks.removeValue(forKey: .session)
        let hostAck = liveAcks.removeValue(forKey: .host)
        if let sessionAck, let hostAck {
            async let sessionDrain: Void = queueAck(.session, sessionAck, from: socket)
            async let hostDrain: Void = queueAck(.host, hostAck, from: socket)
            _ = await (sessionDrain, hostDrain)
        } else if let sessionAck {
            await queueAck(.session, sessionAck, from: socket)
        } else if let hostAck {
            await queueAck(.host, hostAck, from: socket)
        }
    }

    func cancelLiveAcks() {
        liveAckTimer?.cancel()
        liveAckTimer = nil
        liveAcks.removeAll()
    }

    private subscript(acks scope: RACPSubscriptionScope) -> AckQueue {
        get { scope == .host ? hostAcks : sessionAcks }
        set {
            if scope == .host { hostAcks = newValue }
            else { sessionAcks = newValue }
        }
    }

    private func subscriptionID(for scope: RACPSubscriptionScope) -> String? {
        scope == .host ? hostSubscription.subscriptionID : subscriptionId
    }

    func queueAck(_ scope: RACPSubscriptionScope, _ ack: RACPEventsAckParams, from socket: any RACPSocket) async {
        guard self.socket === socket, subscriptionID(for: scope) == ack.subscriptionId else { return }
        let pending = self[acks: scope].pending
        if pending?.subscriptionId != ack.subscriptionId || (pending?.sequence ?? 0) < ack.sequence {
            self[acks: scope].pending = ack
        }
        await drainAcks(scope, from: socket)
    }

    /// Serialize ACKs so a later event cannot overtake an earlier durable
    /// sequence. While an ACK is in flight the receive loop can still consume
    /// its response; later events simply raise the pending watermark.
    func drainAcks(_ scope: RACPSubscriptionScope, from socket: any RACPSocket) async {
        guard !self[acks: scope].draining else { return }
        self[acks: scope].draining = true
        defer { if self.socket === socket { self[acks: scope].draining = false } }

        while let ack = self[acks: scope].pending, self.socket === socket {
            self[acks: scope].pending = nil
            // A delayed task for an old subscription must never acknowledge
            // events from the replacement subscription.
            guard subscriptionID(for: scope) == ack.subscriptionId else { continue }
            do {
                _ = try await requestJSON(.eventsAck, params: ack, timeout: 10)
            } catch {
                guard self.socket === socket else { break }
                // The subscription changed while the request was in flight;
                // this result cannot poison the replacement subscription.
                guard subscriptionID(for: scope) == ack.subscriptionId else { continue }
                guard Self.requiresCursorReset(error) else {
                    if case let RACPClientError.server(code, message) = error,
                       !code.isRetryable {
                        let reason = RACPClientError.server(code: code, message: message).description
                        subscriptionTerminalReason = reason
                        await emit(.error(code: code, message: message))
                    }
                    await socket.abort(.transportAborted)
                    break
                }
                if scope == .host {
                    await resetExpiredHostCursor()
                    do {
                        try await subscribeHost()
                    } catch {
                        await socket.abort(.transportAborted)
                        break
                    }
                } else if await rebuildFromSnapshot(from: socket) == .failed {
                    await socket.abort(.transportAborted)
                    break
                }
            }
        }
    }

    /// `events/closed` 是订阅级的终态通知；必须只作用于原 socket，并按 lastSafeCursor 恢复，
    /// 不能把旧连接关闭时收到的通知拿来操作新连接。
    func handleSubscriptionClosed(
        _ notice: RACPSubscriptionClosedNotice,
        from socket: any RACPSocket
    ) async {
        guard self.socket === socket else { return }
        let closesHost = notice.subscriptionId == hostSubscription.subscriptionID
        let closesSession = notice.subscriptionId == subscriptionId
        guard closesHost || closesSession else { return }
        if let subscriptionError = notice.error {
            let code = subscriptionError.normalizedCode
            if code == .clientTooSlow, closesSession {
                subscriptionId = nil
                sessionAcks.pending = nil
                if await rebuildFromSnapshot(from: socket) == .failed { await socket.abort(.transportAborted) }
                return
            }
            if code.isRetryable && code != .clientTooSlow {
                await emit(.error(code: code, message: subscriptionError.message))
                await socket.abort(.transportAborted)
                return
            }
            guard Self.canRecoverClosedSubscription(code) else {
                await terminateForClosedSubscription(subscriptionError, from: socket)
                return
            }
        }

        if closesHost {
            hostSubscription.prepareForReconnect()
            if let cursor = notice.lastSafeCursor {
                hostSubscription.restoreCursor(cursor)
            }
            hostAcks.pending = nil
            await emit(.hostChanged(.init(reason: .resyncRequired, cursor: hostSubscription.cursor)))
            guard self.socket === socket else { return }
            do {
                try await subscribeHost()
            } catch {
                await socket.abort(.transportAborted)
            }
            return
        }

        subscriptionId = nil
        sessionAcks.pending = nil
        guard let sessionId = subscribedSessionId else { return }
        let after = notice.lastSafeCursor ?? viewModel.cursor
        do {
            try await subscribeSession(sessionId: sessionId, after: after)
        } catch {
            await socket.abort(.transportAborted)
        }
    }

    static func canRecoverClosedSubscription(_ code: RACPErrorCode) -> Bool {
        code == .cursorExpired || code == .clientTooSlow
    }

    func terminateForClosedSubscription(
        _ error: RACPErrorBody,
        from socket: any RACPSocket
    ) async {
        let code = error.normalizedCode
        let reason = RACPClientError.server(code: code, message: error.message).description
        subscriptionTerminalReason = reason
        await emit(.error(code: code, message: error.message))
        runTask?.cancel()
        await socket.abort(.transportAborted)
    }

    func resetExpiredHostCursor() async {
        hostSubscription.resetAfterCursorExpired()
        hostAcks.pending = nil
        await emit(.hostChanged(.init(reason: .replayIncomplete)))
    }

    /// `CURSOR_EXPIRED` / `CLIENT_TOO_SLOW` / epoch 变化 → 重新 attach 拿快照整体替换。
    ///
    /// 注意不要在此处捕获 `sessionAttachGeneration` 再与返回值比较：`attach`
    /// 自身会先递增该值，比较必然失败，导致正常的重建与失败都被误判为
    /// `.superseded`。`attach` 已经内建了 generation 校验（被取代时返回
    /// `nil`），这里改用 socket/会话身份与返回值判断。
    func rebuildFromSnapshot(from socket: any RACPSocket) async -> SnapshotRebuildOutcome {
        guard self.socket === socket, let sessionId else { return .failed }
        // Keyed by session so concurrent rebuilds for the same session collapse,
        // while a switch to another session does not block its own rebuild.
        guard rebuildingSnapshots.insert(sessionId).inserted else { return .inProgress }
        defer { rebuildingSnapshots.remove(sessionId) }
        viewModel.discardCursorForSnapshotRebuild()
        let generationBeforeAttach = viewModel.historySnapshotGeneration
        do {
            let includedSnapshot = try await attach(sessionId: sessionId, subscribe: true)
            guard self.socket === socket, self.sessionId == sessionId else { return .superseded }
            guard let includedSnapshot else { return .superseded }
            // attach's public Bool describes only its first response. A replay may
            // apply the authoritative snapshot later; prepend/live events never
            // advance this generation, so its change proves an actual replacement.
            let appliedSnapshot = viewModel.historySnapshotGeneration != generationBeforeAttach
            return (includedSnapshot || appliedSnapshot) ? .rebuilt : .failed
        } catch {
            guard self.socket === socket, self.sessionId == sessionId else { return .superseded }
            return .failed
        }
    }

    nonisolated static func requiresCursorReset(_ error: Error) -> Bool {
        guard case let RACPClientError.server(code, _) = error else { return false }
        return code == .cursorExpired || code == .clientTooSlow
    }

}
