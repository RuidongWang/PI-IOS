import Foundation
import CryptoKit
import PIiOSCore
import PIiOSNet

extension SessionController {
    // MARK: - 草稿与附件

    func prepareDraft(for sessionID: String) {
        guard draftSessionID?.utf8.elementsEqual(sessionID.utf8) != true else { return }
        nextTurnBudget = nil
        nextPersistent = nil
        isReplacingDraft = true
        draftText = ""
        draftPreview = nil
        draftSessionID = sessionID
        isReplacingDraft = false
        draftNeedsRestore = true
        restoreDraftIfNeeded()
    }

    func restoreDraftIfNeeded() {
        guard draftNeedsRestore, draftText.isEmpty, let sessionID = draftSessionID,
              attachedSessionId?.utf8.elementsEqual(sessionID.utf8) == true,
              let draft = cachedDraft?(sessionID), draft.sessionId.utf8.elementsEqual(sessionID.utf8) else { return }
        draftNeedsRestore = false
        isReplacingDraft = true
        draftText = draft.text
        draftPreview = (trimmedDraft, draft.idempotencyKey)
        isReplacingDraft = false
    }

    func restoreSubmission(_ submission: TaskIndex.Submission) -> Bool {
        guard isAttachedCurrent(to: submission.sessionID), !isBusy, attachmentUploads.isEmpty,
              draftText.isEmpty || draftPreview?.key == submission.id,
              pendingAttachments.isEmpty || pendingAttachments == submission.attachments,
              submission.attachments.allSatisfy({ $0.sessionId == submission.sessionID }) else { return false }
        isReplacingDraft = true
        draftNeedsRestore = false
        draftText = submission.draft
        pendingAttachments = submission.attachments
        nextTurnBudget = submission.attempt.budget
        nextPersistent = submission.persistent
        draftPreview = (trimmedDraft, submission.id)
        isReplacingDraft = false
        onDraftChanged?(submission.sessionID, draftText, submission.id)
        notice = "提交待确认。已恢复原指令、附件引用和预算，核对会话后再决定是否重试。"
        return true
    }

    func discardConfirmedDraft(keys: [String], submission: TaskIndex.Submission? = nil) {
        guard let preview = draftPreview, keys.contains(preview.key), preview.text.utf8.elementsEqual(trimmedDraft.utf8),
              draftSessionID == attachedSessionId, !isBusy, pendingAttachments.isEmpty || pendingAttachments == submission?.attachments else { return }
        if let submission, nextTurnBudget == submission.attempt.budget { nextTurnBudget = nil }
        if let submission, nextPersistent == submission.persistent { nextPersistent = nil }
        pendingAttachments = []
        draftPreview = nil
        draftText = ""
        notice = "已找回服务器回执，未重复发送。"
    }

    func persistDraftIfNeeded() {
        if submissionReview != nil { submissionReview = nil }
        guard !isReplacingDraft,
              let sessionID = attachedSessionId,
              draftSessionID?.utf8.elementsEqual(sessionID.utf8) == true
        else { return }
        draftNeedsRestore = false
        let normalized = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            draftPreview = nil
            onDraftChanged?(sessionID, "", nil)
            return
        }
        if draftPreview?.text.utf8.elementsEqual(normalized.utf8) != true {
            draftPreview = (normalized, "draft_\(UUID().uuidString)")
        }
        onDraftChanged?(sessionID, draftText, draftPreview?.key)
    }

    // MARK: - 发送（AC-08 / AC-13.1）

    /// 上传一张图片。返回 false 表示没有进入待发送附件（无会话、超限或上传失败），
    /// 调用方必须把它计入失败集合，不能假定附件已就绪。
    struct ImageDestination: Equatable {
        let clientID: ObjectIdentifier
        let sessionID: Data
        let generation: Int
        let selection: Int
    }

    var imageDestination: ImageDestination? {
        guard let client, let sessionID = attachedSessionId, sendAdmission.isAllowed, !isAttaching else { return nil }
        return ImageDestination(clientID: ObjectIdentifier(client), sessionID: Data(sessionID.utf8),
                                generation: bindGeneration, selection: sessionSelectionGeneration)
    }

    @discardableResult
    func addImage(data: Data, mimeType: String, fileName: String, to destination: ImageDestination) async -> Bool {
        guard !Task.isCancelled, destination == imageDestination,
              let sessionId = attachedSessionId, let client else { return false }
        guard pendingAttachments.count + attachmentUploads.count < 10 else {
            lastError = "每条消息最多 10 张图片"
            return false
        }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        let uploadID = UUID()
        attachmentUploads.insert(uploadID)
        defer { attachmentUploads.remove(uploadID) }
        let busy = beginBusy()
        defer { endBusy(busy) }
        do {
            let attachment = try await client.uploadImage(
                sessionId: sessionId,
                data: data,
                mimeType: mimeType,
                fileName: fileName
            )
            guard !Task.isCancelled, destination == imageDestination else { return false }
            pendingAttachments.append(attachment)
            lastError = nil
            return true
        } catch {
            guard isCurrent(client, generation: generation, selection: selection),
                  attachedSessionId == sessionId else { return false }
            lastError = ConnectionErrorText.describe(error)
            return false
        }
    }

    func removeAttachment(id: String) {
        pendingAttachments.removeAll { $0.id == id }
    }

    /// 点击发送时冻结的当前发送意图（U11）。必须在模型可用性检查之前调用，
    /// 之后把返回值原样传给 `send(expected:)`；发送任务只认这份冻结值。
    func makeSendIntent() -> SendIntent? {
        guard let sessionID = attachedSessionId else { return nil }
        return SendIntent(
            hostID: attachedHostID ?? "",
            sessionID: sessionID,
            bindingKey: selectedBindingKey,
            draftText: trimmedDraft,
            attachmentIDs: pendingAttachments.map(\.id),
            selectionGeneration: sessionSelectionGeneration,
            budget: nextTurnBudget, persistent: nextPersistent
        )
    }

    /// 发送一条消息。
    ///
    /// `expected` 非空时，入口与 `refreshView()` 之后都会核对当前会话/服务器/模型绑定/
    /// 草稿/附件是否仍属于点击时冻结的意图；不匹配就取消本次发送并保留草稿，
    /// 绝不把另一会话的内容当成这次点击发出去（U11）。成功后也只有当前状态仍属于
    /// 原意图时才清草稿，提交期间的新编辑不会被旧任务清掉。
    func send(expected intent: SendIntent? = nil) async {
        guard intentIsCurrent(intent) else {
            notice = "会话、模型或草稿已变化：本次发送已取消，草稿已保留"
            return
        }
        guard let sessionId = attachedSessionId else {
            lastError = "还没有打开会话"
            return
        }
        guard !isBusy else {
            lastError = "上一条写入请求仍在处理中，请稍后重试"
            return
        }
        let text = trimmedDraft
        guard !text.isEmpty || !pendingAttachments.isEmpty else { return }
        if let options = nextPersistent, options.resumeTurnId == nil, text.isEmpty || text.utf16.count > 16_384 {
            lastError = text.isEmpty ? "请用文字说明持续任务的目标。" : "持续任务的目标过长，请缩短到 16384 个字符以内。"
            return
        }
        guard sendAdmission.isAllowed else {
            lastError = sendAdmission == .blockedReadOnly
                ? RACPErrorCode.sessionReadOnly.userMessage
                : "隧道未连接：现在发送会失败，已阻止"
            return
        }
        guard modelAvailability.allowsSending else {
            lastError = modelAvailability.displayText ?? "当前模型不可用，请重新选择模型"
            return
        }
        if await fixtureSendFailureIfApplicable(generation: bindGeneration, selection: sessionSelectionGeneration) {
            return
        }
        if let key = draftPreview?.key, confirmedSubmission?(key) == true {
            lastError = "已找到原提交的回执，未重复发送。请先核对任务中心，修改草稿后再提交。"
            return
        }
        if let key = draftPreview?.key, let pending = pendingSubmission?(sessionId, key),
           pending.attachments.map(\.id) != pendingAttachments.map(\.id) {
            lastError = "原提交尚未确认，附件已变化。请在任务中心核对原提交后再发送。"
            return
        }
        guard let client else {
            lastError = "隧道未连接"
            return
        }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        let busy = beginBusy()
        defer { endBusy(busy) }
        lastError = nil
        await refreshView()
        guard isCurrent(client, generation: generation, selection: selection),
              trimmedDraft.utf8.elementsEqual(text.utf8),
              sendAdmission.isAllowed,
              let hostID = currentRequestHostID()
        else { return }
        guard intentIsCurrent(intent) else {
            notice = "会话、模型或草稿已变化：本次发送已取消，草稿已保留"
            return
        }
        let credential: KeychainStore.ProviderKeyRecord?
        if let providerID = selectedProviderId {
            credential = await providerCredential?(providerID)
        } else {
            credential = nil
        }
        guard !Task.isCancelled, isCurrent(client, generation: generation, selection: selection),
              trimmedDraft.utf8.elementsEqual(text.utf8),
              sendAdmission.isAllowed else { return }
        guard intentIsCurrent(intent) else {
            notice = "会话、模型或草稿已变化：本次发送已取消，草稿已保留"
            return
        }
        guard let frozen = makeSendIntent() else { return }
        let providerBinding: RACPProviderKeyBinding?
        if let credential, let providerID = selectedProviderId {
            guard let baseURL = credential.baseURL, !baseURL.isEmpty else {
                lastError = "本机密钥没有绑定服务地址，请在模型服务设置中重新保存 API Key"
                return
            }
            providerBinding = RACPProviderKeyBinding(providerId: providerID, baseUrl: baseURL)
        } else {
            providerBinding = nil
        }
        var submitted: SessionRequestAttempt?
        var binding: TaskBinding?
        do {
            let attachmentIDs = pendingAttachments.map(\.id)
            let action: SessionRequestAction = attachmentIDs.isEmpty
                ? .turn(text: text)
                : .turnAttachments(text: text, attachmentIds: attachmentIDs)
            let (attempt, isRetry) = try await requestKeys.prepareAsync(
                SessionRequestIdentity(hostID: hostID, sessionID: sessionId, action: action),
                admission: sendAdmission.turnAdmission, budget: frozen.budget, persistent: frozen.persistent
            )
            guard !Task.isCancelled, isCurrent(client, generation: generation, selection: selection),
                  makeSendIntent() == frozen, sendAdmission.isAllowed, modelAvailability.allowsSending else { return }
            if let key = draftPreview?.key, confirmedSubmission?(key) == true || (key != attempt.idempotencyKey && pendingSubmission?(sessionId, key) != nil) {
                lastError = "原提交状态已变化，请在任务中心核对回执。"
                return
            }
            if isRetry, attempt.persistentDigest != (try frozen.persistent?.digest()) {
                let original = pendingSubmission?(sessionId, attempt.idempotencyKey)?.persistent
                guard attempt.persistentDigest == (try original?.digest()) else {
                    lastError = "无法还原上次的持续设置，请先在任务中心核对回执。"
                    return
                }
                nextPersistent = original
                nextTurnBudget = attempt.budget
                lastError = "上次提交尚未确认，已恢复当时的持续设置和预算。请核对后重试。"
                return
            }
            if isRetry, attempt.budget != frozen.budget {
                nextTurnBudget = attempt.budget
                lastError = "上次提交还没有确认，已恢复当时的预算。请核对后再点发送以重试。"
                return
            }
            submitted = attempt
            draftPreview = (text, attempt.idempotencyKey)
            onDraftChanged?(sessionId, draftText, attempt.idempotencyKey)
            binding = try await prepareSubmission?(hostID, sessionId, attempt)
            guard !Task.isCancelled, isCurrent(client, generation: generation, selection: selection),
                  makeSendIntent() == frozen, sendAdmission.isAllowed, modelAvailability.allowsSending else {
                if !isRetry, let binding { try? await recordReceipt?(binding, attempt, nil) }
                return
            }
            // 密钥只从本机 Keychain 取一次并随这次请求透传；不缓存、不写日志。
            // 排查「key 是否同步」时只记录有无（present/absent），绝不记录明文。
            let apiKey = credential?.value
            PILog.info(
                "Session",
                "turn/start session=\(sessionId.prefix(8)) retry=\(isRetry)"
                    + " apiKey=\(apiKey == nil ? "absent" : "present")"
            )
            let baselineItems = view.items
            let result = try await client.startTurn(
                sessionId: sessionId,
                text: text,
                attachments: attachmentIDs,
                admission: attempt.admission,
                idempotencyKey: attempt.idempotencyKey,
                budget: attempt.budget,
                persistent: frozen.persistent,
                apiKey: apiKey,
                providerBinding: providerBinding,
                isRetry: isRetry
            )
            if let binding {
                try await recordReceipt?(binding, attempt, result.accepted ? result.turn : nil)
            }
            try await requestKeys.acknowledgeAsync(attempt)
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            guard result.accepted else {
                PILog.warn("Session", "turn/start rejected session=\(sessionId.prefix(8))")
                lastError = "服务器未接收这条消息。草稿已保留，请重试。"
                return
            }
            PILog.info("Session", "turn/start accepted turn=\(result.turn.id.prefix(8))")
#if DEBUG
            if Self.observesUITestTurnOutcome { uiTestSubmittedTurnID = result.turn.id }
#endif
            let status = result.turn.status?.lowercased()
            let queued = status == "queued" || (status == nil && attempt.admission == .queue)
            if Self.shouldEchoSend(status: status, queued: queued, isRetry: isRetry) {
                let echo = PendingUserEcho(
                    id: "local-user-\(result.turn.id)",
                    sessionID: sessionId,
                    turnID: result.turn.id,
                    text: text.isEmpty ? "已发送 \(attachmentIDs.count) 个附件" : text,
                    baselineItemIDs: Set(baselineItems.map(\.id)),
                    anchorItemID: baselineItems.last?.id
                )
                pendingUserEchoes.removeAll { $0.id == echo.id }
                pendingUserEchoes.append(echo)
                var optimistic = view
                optimistic.items = Self.mergePendingUserEchoes(
                    &pendingUserEchoes,
                    into: view.items,
                    sessionID: sessionId
                )
                if optimistic != view { view = optimistic }
                PILog.debug("Session", "local echo added turn=\(echo.turnID.prefix(8)) items=\(view.items.count)")
            }
            let currentView = await client.sessionView()
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            runningTurnId = currentView.runningTurnId
            if intentIsCurrent(intent),
               trimmedDraft.utf8.elementsEqual(text.utf8),
               draftPreview?.key == attempt.idempotencyKey {
                if status == "uncertain" {
                    let previewKey = "draft_\(UUID().uuidString)"
                    draftPreview = (text, previewKey)
                    onDraftChanged?(sessionId, draftText, previewKey)
                } else {
                    draftPreview = nil
                    draftText = ""
                    pendingAttachments = []
                }
            }
            if status == "uncertain" {
                notice = "服务器无法确认上一轮执行结果。草稿已保留，请核对会话后再决定是否重新发送。"
            } else {
                let confirmedQueued = queued && currentView.queuedTurns.contains {
                    $0.id.utf8.elementsEqual(result.turn.id.utf8)
                }
                notice = confirmedQueued ? "已加入队列" : nil
            }
            if status != "uncertain", nextTurnBudget == frozen.budget { nextTurnBudget = nil }
            if status != "uncertain", nextPersistent == frozen.persistent { nextPersistent = nil }
            if status == "failed", result.turn.persistent?.phase != "needs_input", lastError == nil {
                lastError = Self.failureMessage(result.turn.settledReason)
            }
            await refreshView()
        } catch let conflict as RACPSubmissionConflict {
            guard let submitted, isCurrent(client, generation: generation, selection: selection),
                  makeSendIntent() == frozen else { return }
            submissionReview = SubmissionReview(intent: frozen, attempt: submitted, conflict: conflict, binding: binding)
            lastError = conflict.localizedDescription
        } catch {
            // 保留草稿与幂等键：重试必须复用同一个键，否则服务器会当成第二条指令。
            if let binding, let submitted, let code = Self.serverCode(from: error),
               [.invalidArgument, .agentBusy, .sessionReadOnly, .capabilityUnavailable, .forbidden, .unauthorized, .notFound, .agentUnavailable,
                .providerSecretMissing, .providerNotConfigured, .queueFull, .sessionBusy].contains(code) {
                try? await recordReceipt?(binding, submitted, nil)
            }
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            let message = ConnectionErrorText.describe(error)
            let category = ConnectionFailureClassifier.classify(message: message).rawValue
            PILog.warn("Session", "turn/start error session=\(sessionId.prefix(8)) category=\(category)")
            if let submitted, confirmedSubmission?(submitted.idempotencyKey) == true {
                notice = "服务器已接收这条指令，请在任务中心查看进度。"
            } else if let submitted, pendingSubmission?(sessionId, submitted.idempotencyKey) != nil {
                lastError = "提交待确认，草稿已保留。请在任务中心核对回执。"
            } else { lastError = message }
            modelAvailabilityCheck = nil
        }
    }

    func confirmReviewedSubmission(_ review: SubmissionReview) async {
        guard !isBusy, sendAdmission.isAllowed, makeSendIntent() == review.intent,
              submissionReview?.attempt == review.attempt else { return }
        let token = beginBusy()
        defer { endBusy(token) }
        do {
            if let binding = review.binding { try await recordReceipt?(binding, review.attempt, nil) }
            try await requestKeys.acknowledgeAsync(review.attempt)
            guard submissionReview?.attempt == review.attempt, makeSendIntent() == review.intent else { return }
            submissionReview = nil
            lastError = nil
            notice = "已保留草稿。再次点发送将作为新指令提交。"
        } catch {
            if submissionReview?.attempt == review.attempt { lastError = "未能更新本机回执，草稿已保留。" }
        }
    }

    static func shouldEchoSend(status: String?, queued: Bool, isRetry: Bool = false) -> Bool {
        // A retry can refer to a user item already in history without a turn ID.
        !isRetry && !queued && !["canceled", "cancelled", "failed", "interrupted", "uncertain"].contains(status ?? "")
    }

    /// `intent == nil` 表示调用方不冻结意图（内部兼容路径）；否则逐项核对。
    func intentIsCurrent(_ intent: SendIntent?) -> Bool {
        guard let intent else { return true }
        guard let state = makeSendIntent() else { return false }
        return intent.matches(
            hostID: state.hostID,
            sessionID: state.sessionID,
            bindingKey: state.bindingKey,
            draftText: state.draftText,
            attachmentIDs: state.attachmentIDs,
            selectionGeneration: state.selectionGeneration,
            budget: state.budget, persistent: state.persistent
        )
    }

    // MARK: - 引导 / 持续任务编辑 / 草稿增强

    static let composerActionMaxBytes = 16 * 1024

    var canSteerDraft: Bool {
        isOnline && openingSessionID == nil && !isBusy && runningTurnId != nil
            && view.activeTurn?.compact != true
            && view.activeTurn?.isFinished != true
            && view.summary?.readOnlyReason == nil && pendingAttachments.isEmpty
            && !trimmedDraft.isEmpty && trimmedDraft.utf8.count <= Self.composerActionMaxBytes
    }

    /// 主动向服务器核对当前附着会话的运行中 turn 状态，及时清理已结束但残留的运行态/引导提示。
    func reconcileTurnStatusWithServer(source: String = "reconcile") async {
        guard isOnline, openingSessionID == nil, let client, let sessionId = attachedSessionId else { return }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        _ = try? await client.getSession(id: sessionId)
        guard isCurrent(client, generation: generation, selection: selection),
              attachedSessionId == sessionId else { return }
        await refreshView(source: source)
    }

    func updatePersistent(_ target: RACPTurnRef, changes: [String: JSONValue]) async throws -> RACPTurnRef {
        guard !isBusy, openingSessionID == nil, view.summary?.readOnlyReason == nil,
              let sessionID = attachedSessionId, target.sessionId?.utf8.elementsEqual(sessionID.utf8) == true,
              let state = target.persistent, let client, let hostID = currentRequestHostID() else {
            throw RACPClientError.notConnected
        }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        let busy = beginBusy()
        defer { endBusy(busy) }
        let revision = state.revision ?? 0
        let (attempt, _) = try await requestKeys.prepareAsync(SessionRequestIdentity(
            hostID: hostID, sessionID: sessionID, itemID: target.id,
            action: .updatePersistent(revision: revision, changes: changes)
        ))
        guard isCurrent(client, generation: generation, selection: selection) else { throw RACPClientError.notConnected }
        do {
            let turn = try await client.updatePersistent(sessionID: sessionID, turnID: target.id, revision: revision,
                                                         changes: changes, idempotencyKey: attempt.idempotencyKey)
            try? await requestKeys.acknowledgeAsync(attempt)
            guard isCurrent(client, generation: generation, selection: selection) else { throw RACPClientError.notConnected }
            await refreshView(source: "persistentEdit")
            guard isCurrent(client, generation: generation, selection: selection) else { throw RACPClientError.notConnected }
            notice = turn.persistent?.canResume == true ? "检查点已更新，恢复时生效" : "持续任务已更新"
            return turn
        } catch {
            if let code = Self.serverCode(from: error), [.conflict, .notFound, .invalidArgument].contains(code) {
                try? await requestKeys.acknowledgeAsync(attempt)
                if code != .invalidArgument, isCurrent(client, generation: generation, selection: selection) {
                    await reconcileTurnStatusWithServer(source: "persistentEditConflict")
                }
            }
            throw error
        }
    }

    func steerDraft(expected intent: SendIntent, turnID: String) async {
        guard canSteerDraft, intentIsCurrent(intent),
              runningTurnId?.utf8.elementsEqual(turnID.utf8) == true,
              let client, let hostID = currentRequestHostID() else { return }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        let original = draftText
        let busy = beginBusy()
        defer { endBusy(busy) }
        lastError = nil
        do {
            let (attempt, _) = try await requestKeys.prepareAsync(SessionRequestIdentity(
                hostID: hostID, sessionID: intent.sessionID, itemID: turnID,
                action: .steer(text: intent.draftText)
            ))
            guard isCurrent(client, generation: generation, selection: selection),
                  intentIsCurrent(intent), runningTurnId == turnID, draftText.utf8.elementsEqual(original.utf8) else { return }
            try await client.steerTurn(sessionId: intent.sessionID, turnId: turnID,
                                       text: intent.draftText, idempotencyKey: attempt.idempotencyKey)
            // The Host has accepted it even if retiring the local retry key fails.
            try? await requestKeys.acknowledgeAsync(attempt)
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            if intentIsCurrent(intent), draftText.utf8.elementsEqual(original.utf8) {
                draftText = ""
            }
            notice = "引导已提交给当前任务"
        } catch {
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            if Self.serverCode(from: error) == .conflict || Self.serverCode(from: error) == .notFound {
                lastError = "当前任务已结束或尚未准备好接收引导。草稿已保留。"
                await reconcileTurnStatusWithServer(source: "steerConflict")
            } else {
                lastError = "引导未确认，草稿已保留。\(ConnectionErrorText.describe(error))"
            }
        }
    }

    func matchesComposerDraft(_ intent: SendIntent, original: String) -> Bool {
        isOnline && openingSessionID == nil && intentIsCurrent(intent) && draftText.utf8.elementsEqual(original.utf8)
    }

    static func failureMessage(_ reason: String?) -> String {
        switch reason {
        case "persistent_needs_input": return "任务正在等待补充信息。"
        case "persistent_paused": return "持续任务已暂停。"
        case "persistent_planning_failed": return "规划失败，请检查规划模型配置。"
        case "persistent_review_failed", "persistent_unverified": return "未能完成验收，已保存任务进度。"
        case "persistent_no_progress": return "连续多次未取得进展，已保存任务进度。"
        case "budget_native_deadline": return "已达到原生持续推理的时间上限，进度已保存。"
        case "persistent_native_history_changed": return "原生推理上下文已变化，请核对任务进度。"
        case "persistent_blocked": return "任务遇到阻碍，请查看下一步提示。"
        case "budget_requests": return "已达到本轮模型请求次数上限，任务已停止。"
        case "budget_tokens": return "已达到本轮 Token 上限，任务已停止。"
        case "budget_time": return "已达到本轮执行时间上限，任务已停止。"
        case "budget_usage_unavailable": return "模型没有返回用量，无法核对 Token 预算，任务已停止。"
        case "turn_start_failed": return "任务未能启动，请检查会话和模型配置。"
        case "queue_start_failed": return "排队任务未能启动，请检查会话和模型配置。"
        case "nothing_to_compact": return "当前上下文较短或刚完成压缩，暂时无需压缩。"
        case "compaction_failed": return "未能压缩上下文，请检查模型服务后重试。"
        default: return turnExecutionFailure
        }
    }

    func enhanceDraft(expected intent: SendIntent, original: String) async throws -> String? {
        guard matchesComposerDraft(intent, original: original), !intent.draftText.isEmpty,
              intent.draftText.utf8.count <= Self.composerActionMaxBytes,
              let providerID = selectedProviderId, let modelID = selectedModelId
        else { return nil }
        if let result = try await fixturePromptEnhancementIfApplicable(intent.draftText) {
            return matchesComposerDraft(intent, original: original) ? result : nil
        }
        guard let client else { throw RACPClientError.notConnected }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        let credential = await providerCredential?(providerID)
        guard !Task.isCancelled, isCurrent(client, generation: generation, selection: selection),
              matchesComposerDraft(intent, original: original) else { return nil }
        let binding: RACPProviderKeyBinding?
        if let credential {
            guard let baseURL = credential.baseURL, !baseURL.isEmpty else {
                throw RACPClientError.server(code: .unknown("PROVIDER_SECRET_MISSING"), message: nil)
            }
            binding = RACPProviderKeyBinding(providerId: providerID, baseUrl: baseURL)
        } else {
            binding = nil
        }
        let text = try await client.enhancePrompt(RACPPromptEnhanceParams(
            sessionId: intent.sessionID, providerId: providerID, modelId: modelID,
            draft: intent.draftText, apiKey: credential?.value, providerBinding: binding
        ))
        guard !Task.isCancelled, isCurrent(client, generation: generation, selection: selection),
              matchesComposerDraft(intent, original: original) else { return nil }
        return text
    }

    // MARK: - 中止 / 取消排队（AC-09.1 / AC-13.2）

    func interrupt(pausing expectedTurnID: String? = nil) async {
        guard isOnline else {
            lastError = "隧道未连接：无法中止当前 turn"
            return
        }
        guard !isInterrupting, !isAttaching, openingSessionID == nil else { return }
        let selection = sessionSelectionGeneration
        let target = expectedTurnID ?? runningTurnId
        isInterrupting = true
        defer { if sessionSelectionGeneration == selection { isInterrupting = false } }
        if await fixtureInterruptIfApplicable() {
            return
        }
        guard let client, let sessionId = attachedSessionId else {
            lastError = "没有正在运行的 turn"
            return
        }
        let generation = bindGeneration
        do {
            var turnId = runningTurnId
            do {
                // A queued turn promoted by the PI-adaptor has no local start response.
                // Resolve the authoritative active id immediately before interrupting.
                _ = try await client.getSession(id: sessionId)
                guard isCurrent(client, generation: generation, selection: selection),
                      attachedSessionId == sessionId
                else { return }
                turnId = await client.sessionView().runningTurnId
                guard isCurrent(client, generation: generation, selection: selection) else { return }
                runningTurnId = turnId
            } catch {
                // Preserve the last known id only when it exists; the interrupt
                // request will still surface the underlying transport error.
                guard turnId != nil else { throw error }
            }
            guard isCurrent(client, generation: generation, selection: selection),
                  attachedSessionId == sessionId
            else { return }
            guard let turnId else {
                lastError = "没有正在运行的 turn"
                return
            }
            if let target, target != turnId {
                notice = "任务已变化，本次操作已取消。"
                return
            }
            try await client.interruptTurn(turnId: turnId, pause: expectedTurnID != nil)
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            if runningTurnId == turnId {
                runningTurnId = nil
                view.activeTurn = nil
                view.activeItems = []
            }
            notice = expectedTurnID == nil ? "已中止" : "持续任务已暂停"
            lastError = nil
            await refreshView(source: "interrupt")
        } catch {
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            lastError = ConnectionErrorText.describe(error)
        }
    }

    func cancelQueued(turnId: String) async {
        guard isOnline else {
            lastError = "隧道未连接：无法取消排队项"
            return
        }
        guard let client else {
            lastError = "隧道未连接"
            return
        }
        guard TurnQueuePolicy.canCancel(queued: queuedTurns, id: turnId) else {
            lastError = "该排队项已不在队列里"
            return
        }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        guard !isAttaching, openingSessionID == nil, cancellingTurnIDs.insert(turnId).inserted else { return }
        defer { if sessionSelectionGeneration == selection { cancellingTurnIDs.remove(turnId) } }
        do {
            try await client.cancelTurn(turnId: turnId)
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            pendingUserEchoes.removeAll { $0.turnID == turnId }
            notice = "已取消排队项"
            await refreshView()
        } catch {
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            lastError = ConnectionErrorText.describe(error)
        }
    }

    // MARK: - 审批 / 提问（AC-10 / AC-11 / AC-12）

    func availability(for approvalId: String) -> DecisionAvailability {
        DecisionPolicy.approvalAvailability(
            id: approvalId,
            pending: pendingApprovals,
            expiredIds: view.expiredApprovalIds
        )
    }

    /// 判断这张卡是工具审批还是 Plan/Goal 契约（按卡片 `kind` 读，读不到按工具审批处理）。
    static func isContract(_ card: RACPApprovalRequest) -> Bool {
        let kind = card.payload.value(at: ["kind"])?.stringValue?.lowercased() ?? ""
        return kind.contains("plan") || kind.contains("goal") || kind.contains("contract")
    }

    func loadApprovalInput(_ card: RACPApprovalRequest) async throws -> (text: String, digest: String) {
        guard isOnline, let client, let sessionId = attachedSessionId,
              let revision = card.revision, let byteLength = card.inputByteLength,
              (1...16 * 1024 * 1024).contains(byteLength)
        else { throw RACPClientError.protocolMismatch("审批参数当前不可读取") }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        var body = Data()
        while body.count < byteLength {
            try Task.checkCancellation()
            let params = RACPApprovalReadParams(sessionId: sessionId, approvalId: card.id, revision: revision, offset: body.count)
            let chunk: RACPSessionHistoryResult.TextChunk = try await client.request(.approvalRead, params: params)
            guard isCurrent(client, generation: generation, selection: selection),
                  chunk.totalBytes == byteLength, let bytes = Data(base64Encoded: chunk.dataBase64),
                  !bytes.isEmpty, bytes.count <= min(64 * 1024, byteLength - body.count)
            else { throw RACPClientError.protocolMismatch("审批参数分段与请求不一致") }
            body.append(bytes)
        }
        guard let text = String(data: body, encoding: .utf8) else {
            throw RACPClientError.protocolMismatch("审批参数不是有效的 UTF-8")
        }
        let digest = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        return (text, digest)
    }

    func decide(approvalId: String, decision: RACPApprovalDecision, reviewedInputDigest: String? = nil, displayed: RACPApprovalRequest? = nil) async {
        if let displayed, !pendingApprovals.contains(displayed) { lastError = "审批已变化或失效，请重新核对。"; return }
        await respondApproval(approvalId: approvalId, reviewedInputDigest: reviewedInputDigest) { _ in
            .approval(decision: decision, permissionMode: decision == .allowSession ? self.permissionMode : nil)
        }
    }

    func decideContract(approvalId: String, decision: RACPContractDecision, displayed: RACPApprovalRequest? = nil) async {
        if let displayed, !pendingApprovals.contains(displayed) { lastError = "审批已变化或失效，请重新核对。"; return }
        await respondApproval(approvalId: approvalId) { card in
            try DecisionPolicy.contractAction(for: card, decision: decision, currentMode: self.permissionMode)
        }
    }

    private func respondApproval(
        approvalId: String,
        reviewedInputDigest: String? = nil,
        action makeAction: (RACPApprovalRequest) throws -> SessionRequestAction
    ) async {
        guard isOnline, let client else {
            lastError = "隧道未连接：审批现在提交会失败，已阻止"
            return
        }
        guard openingSessionID == nil, let sessionId = attachedSessionId,
              let displayed = pendingApprovals.first(where: { $0.id == approvalId }) else {
            lastError = "审批已变化或失效，请重新核对。"
            return
        }
        // A pending send, queue edit or another tool's decision must not block this approval.
        guard decidingApprovalIDs.insert(approvalId).inserted else { return }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        defer { if sessionSelectionGeneration == selection { decidingApprovalIDs.remove(approvalId) } }
        await refreshView()
        guard isCurrent(client, generation: generation, selection: selection),
              openingSessionID == nil, attachedSessionId == sessionId, view.sessionId == sessionId,
              let hostID = currentRequestHostID() else { return }
        let availability = availability(for: approvalId)
        guard case let .actionable(cardRevision) = availability, let revision = cardRevision else {
            lastError = availability.statusText ?? "未取得审批版本：请刷新后重试"
            return
        }
        do {
            guard let card = pendingApprovals.first(where: { $0.id == approvalId }), card == displayed else {
                lastError = "审批内容已变化，请重新核对。"
                return
            }
            let action = try makeAction(card)
            let (attempt, _) = try await requestKeys.prepareAsync(
                SessionRequestIdentity(hostID: hostID, sessionID: sessionId, itemID: approvalId, action: action)
            )
            guard isCurrent(client, generation: generation, selection: selection),
                  attachedSessionId == sessionId, pendingApprovals.contains(card),
                  self.availability(for: approvalId).isActionable else { return }
            var params = try RACPApprovalRespondParams(
                approvalId: approvalId, action: action,
                context: RACPContext(requestId: "req_\(UUID().uuidString)", idempotencyKey: attempt.idempotencyKey, expectedRevision: revision)
            )
            params.inputDigest = reviewedInputDigest
            let alreadyResolved = try await client.respondToApproval(params, sessionID: sessionId, displayed: card)
            try? await requestKeys.acknowledgeAsync(attempt)
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            notice = alreadyResolved ? "该审批已被处理过，未重复执行" : "已提交审批结果"
            lastError = nil
            await refreshView()
        } catch {
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            if let code = Self.serverCode(from: error), DecisionPolicy.marksCardStale(after: code) {
                await client.markApprovalExpired(id: approvalId)
                await refreshView()
                lastError = "该审批已失效：\(code.userMessage)"
            } else {
                lastError = ConnectionErrorText.describe(error)
            }
            await refreshView()
        }
    }
}
