import Foundation
import PIiOSCore
import PIiOSNet

extension SessionController {
    // MARK: - 历史分页与全文读取

    /// 只读历史加载独立于发送/配置的 busy 状态；失败不会断开隧道或覆盖连接错误。
    @discardableResult
    func loadEarlierHistory() async -> Bool {
        if let fixtureResult = await fixtureLoadEarlierHistoryIfApplicable() {
            return fixtureResult
        }
        guard isOnline, !isAttaching, openingSessionID == nil, !isLoadingEarlierHistory, view.hasMoreHistory,
              let sessionID = attachedSessionId, view.sessionId == sessionID,
              let client else { return false }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        let loadID = UUID()
        historyLoadID = loadID
        isLoadingEarlierHistory = true
        historyError = nil
        defer {
            if historyLoadID == loadID {
                historyLoadID = nil
                isLoadingEarlierHistory = false
            }
        }
        do {
            let inserted = try await client.loadEarlierHistory()
            guard isCurrent(client, generation: generation, selection: selection),
                  attachedSessionId == sessionID, historyLoadID == loadID else { return false }
            await refreshView()
            guard isCurrent(client, generation: generation, selection: selection),
                  attachedSessionId == sessionID, historyLoadID == loadID else { return false }
            return inserted > 0
        } catch is CancellationError {
            return false
        } catch {
            guard isCurrent(client, generation: generation, selection: selection),
                  attachedSessionId == sessionID, historyLoadID == loadID else { return false }
            historyError = ConnectionErrorText.describe(error)
            return false
        }
    }

    func resetHistoryLoad() {
        historyLoadID = nil
        isLoadingEarlierHistory = false
        historyError = nil
    }

    func copyableHistoryText(for item: RACPItem) async -> String? {
        guard let byteLength = item.historyTextByteLength else { return item.text ?? "" }
        if let text = fixtureHistoryTextIfApplicable(itemID: item.id) { return text }
        guard let client, let sessionID = attachedSessionId, isOnline, openingSessionID == nil,
              view.sessionId?.utf8.elementsEqual(sessionID.utf8) == true else {
            lastError = "连接服务器并打开这条消息所属的会话后，可以读取完整原文。"
            return nil
        }
        guard byteLength > 0, byteLength <= 16 * 1024 * 1024 else {
            lastError = "原文超过 16 MiB，请在 Host 上查看"
            return nil
        }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        do {
            let body = try await client.readHistoryText(sessionId: sessionID, itemId: item.historyItemID, byteLength: byteLength)
            guard !Task.isCancelled, isCurrent(client, generation: generation, selection: selection) else { return nil }
            return body
        } catch {
            if !Task.isCancelled, isCurrent(client, generation: generation, selection: selection) {
                lastError = ConnectionErrorText.describe(error)
            }
            return nil
        }
    }

    // MARK: - 上下文压缩与分支

    var canCompact: Bool {
        isOnline && !isTurnRunning && !isBusy && !isAttaching && openingSessionID == nil
            && queuedTurns.isEmpty && pendingApprovals.isEmpty && view.summary?.readOnlyReason == nil
            && !view.items.isEmpty && selectedProviderId != nil && selectedModelId != nil && modelAvailability.allowsSending
    }

    func compact(expected intent: SendIntent) async {
        guard canCompact, intentIsCurrent(intent), let client, let hostID = currentRequestHostID(),
              let providerID = selectedProviderId, let modelID = selectedModelId else { return }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        let busy = beginBusy()
        defer { endBusy(busy) }
        let credential = await providerCredential?(providerID)
        guard !Task.isCancelled, isCurrent(client, generation: generation, selection: selection),
              intentIsCurrent(intent), !isTurnRunning, openingSessionID == nil else { return }
        let binding = credential?.baseURL.flatMap { $0.isEmpty ? nil : RACPProviderKeyBinding(providerId: providerID, baseUrl: $0) }
        guard credential == nil || binding != nil else {
            lastError = "本机密钥没有绑定服务地址，请重新保存 API Key"
            return
        }
        lastError = nil
        notice = nil
        do {
            let (attempt, retry) = try await requestKeys.prepareAsync(SessionRequestIdentity(
                hostID: hostID, sessionID: intent.sessionID, action: .compact(providerID: providerID, modelID: modelID)
            ))
            guard isCurrent(client, generation: generation, selection: selection), intentIsCurrent(intent),
                  !isTurnRunning, openingSessionID == nil, !Task.isCancelled else { return }
            let result = try await client.compactSession(sessionID: intent.sessionID, providerID: providerID, modelID: modelID,
                apiKey: credential?.value, providerBinding: binding, idempotencyKey: attempt.idempotencyKey, isRetry: retry)
            try await requestKeys.acknowledgeAsync(attempt)
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            if result.turn.status == "failed" { lastError = Self.failureMessage(result.turn.settledReason) }
            if result.turn.status == "uncertain" { notice = "压缩结果不确定，请先核对会话历史。" }
            await refreshView()
        } catch {
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            lastError = ConnectionErrorText.describe(error)
        }
    }

    func branch(from entryID: String, expected intent: SendIntent) async -> RACPSessionSummary? {
        guard !isBusy, !isAttaching, openingSessionID == nil, intentIsCurrent(intent),
              view.summary?.readOnlyReason == nil, let client, let hostID = currentRequestHostID() else { return nil }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        let busy = beginBusy()
        defer { endBusy(busy) }
        lastError = nil
        do {
            let (attempt, _) = try await requestKeys.prepareAsync(SessionRequestIdentity(
                hostID: hostID, sessionID: intent.sessionID, itemID: entryID, action: .branch
            ))
            guard isCurrent(client, generation: generation, selection: selection), intentIsCurrent(intent),
                  openingSessionID == nil, !Task.isCancelled else { return nil }
            let child = try await client.branchSession(sessionID: intent.sessionID, entryID: entryID, idempotencyKey: attempt.idempotencyKey)
            try await requestKeys.acknowledgeAsync(attempt)
            guard isCurrent(client, generation: generation, selection: selection), openingSessionID == nil,
                  intentIsCurrent(intent), !Task.isCancelled else { return nil }
            return child
        } catch {
            guard isCurrent(client, generation: generation, selection: selection) else { return nil }
            lastError = ConnectionErrorText.describe(error)
            return nil
        }
    }

    // MARK: - 配置与模型可用性（AC-07）

    private func setConfigurationError(_ message: String?) {
        configurationError = message
        lastError = message
    }

    /// 切换会话模式/权限模式/档位；运行中的 turn 不允许改模型（AC-07.2）。
    func configure(
        mode: RACPSessionMode? = nil,
        permissionMode: RACPPermissionMode? = nil,
        providerId: String? = nil,
        modelId: String? = nil,
        thinkingLevel requested: RACPThinkingLevel? = nil,
        thinkingSupport support: ThinkingLevelSupport? = nil
    ) async {
        guard isOnline else {
            setConfigurationError("隧道未连接：配置未提交")
            return
        }
        guard let sessionId = attachedSessionId else {
            setConfigurationError("还没有打开会话")
            return
        }
        guard !isBusy else {
            setConfigurationError("上一项操作仍在进行：请稍候再提交配置")
            return
        }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        guard !isTurnRunning else {
            setConfigurationError("当前轮次仍在运行：等它结束再切换模型或档位")
            return
        }
        let changesModel = providerId != nil || modelId != nil
        let nextSupport = support ?? thinkingSupport
        let currentThinkingLevel = thinkingLevel
        let resolution: ThinkingLevelResolution
        if changesModel || (requested != nil && !nextSupport.declared.isEmpty) {
            resolution = ThinkingLevelPolicy.resolve(current: requested ?? currentThinkingLevel, support: nextSupport)
        } else {
            resolution = ThinkingLevelResolution(level: requested ?? currentThinkingLevel, didFallback: false, fallbackSource: nil)
        }
        func applyConfiguration(_ level: String?) {
            applyConfiguredBinding(providerId: providerId, modelId: modelId, thinkingLevel: level)
            if let support { thinkingSupport = support }
            thinkingFallbackNotice = resolution.didFallback
                ? ThinkingLevelPolicy.fallbackExplanation(
                    from: currentThinkingLevel,
                    to: thinkingLevel,
                    fallbackSource: resolution.fallbackSource
                )
                : nil
            notice = "会话配置已更新"
        }
        if fixtureConfigureIfApplicable(
            sessionId: sessionId,
            mode: mode,
            permissionMode: permissionMode,
            providerId: providerId,
            modelId: modelId,
            thinkingLevel: resolution.level
        ) {
            applyConfiguration(resolution.level?.rawValue)
            lastError = nil
            return
        }
        guard let client else {
            setConfigurationError("还没有打开会话")
            return
        }
        configurationGeneration &+= 1
        let configGeneration = configurationGeneration
        let busy = beginBusy()
        defer { endBusy(busy) }
        do {
            let summary = try await client.configureSession(
                sessionId: sessionId,
                mode: mode,
                permissionMode: permissionMode,
                providerId: providerId,
                modelId: modelId,
                thinkingLevel: resolution.level
            )
            guard configGeneration == configurationGeneration,
                  isCurrent(client, generation: generation, selection: selection)
            else { return }
            attachedSummary = summary
            if let newMode = summary.mode { sessionMode = newMode }
            if let newPermission = summary.permissionMode { self.permissionMode = newPermission }
            if (permissionMode != nil && permissionMode != summary.permissionMode) || (mode != nil && mode != summary.mode) {
                setConfigurationError("服务器未应用所选模式，请检查当前会话配置。")
                notice = nil
                return
            }
            applyConfiguration(summary.thinkingLevel)
            setConfigurationError(nil)
        } catch {
            guard configGeneration == configurationGeneration,
                  isCurrent(client, generation: generation, selection: selection)
            else { return }
            setConfigurationError(ConnectionErrorText.describe(error))
        }
    }

    func applyConfiguredBinding(providerId: String?, modelId: String?, thinkingLevel: String?) {
        let previousBinding = selectedBindingKey
        self.thinkingLevel = thinkingLevel.flatMap(RACPThinkingLevel.init(rawValue:))
        if let providerId { selectedProviderId = providerId }
        if let modelId { selectedModelId = modelId }
        if !selectedBindingKey.utf8.elementsEqual(previousBinding.utf8) {
            modelAvailability = .checking
        }
    }

    func applyModelAvailability(_ status: ProviderBindingStatus) {
        if let providerId = status.pinnedProviderId {
            selectedProviderId = providerId
        }
        if let modelId = status.pinnedModelId {
            selectedModelId = modelId
        }
        if !status.unknownInputs.contains("session.get") {
            thinkingLevel = status.pinnedThinkingLevel.flatMap(RACPThinkingLevel.init(rawValue:))
        }
        if status.available == true {
            modelAvailabilityCheck = (Date(), selectedBindingKey, bindGeneration, sessionSelectionGeneration)
            modelAvailability = .available
            return
        }
        let reason = Self.availabilityReason(status.unavailableReason)
        if status.available == false {
            modelAvailability = .unavailable(reason: reason)
        } else {
            modelAvailability = .unknown(reason: reason)
        }
    }

    func hasRecentModelAvailability(now: Date = Date()) -> Bool {
        guard modelAvailability == .available, openingSessionID == nil,
              let check = modelAvailabilityCheck,
              check.binding.utf8.elementsEqual(selectedBindingKey.utf8),
              check.bind == bindGeneration,
              check.selection == sessionSelectionGeneration else { return false }
        let age = now.timeIntervalSince(check.date)
        return age >= 0 && age < 30
    }

    func markModelAvailabilityUnknown(_ reason: String) {
        modelAvailability = .unknown(reason: reason)
    }

    /// Mark the current model as known-unavailable with a reason the caller
    /// derived (e.g. the provider exists only in the legacy store), so the UI
    /// can show why sending is blocked and how to fix it.
    func markModelUnavailable(_ reason: String) {
        modelAvailability = .unavailable(reason: reason)
    }

    func markModelAvailabilityChecking() {
        modelAvailability = .checking
    }

    private static func availabilityReason(_ value: String?) -> String {
        switch value {
        case "provider_missing": return "模型服务不存在"
        case "provider_disabled": return "模型服务已禁用"
        case "models_empty": return "模型服务没有模型"
        case "model_removed": return "所选模型已被移除"
        case "secret_missing": return "模型服务缺少密钥"
        case "oauth_unsupported": return "不支持订阅账号型模型服务"
        case "no_candidate": return "没有可用的模型服务"
        default: return "请重新检查或选择其他模型"
        }
    }
}
