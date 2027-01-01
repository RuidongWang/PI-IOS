import Foundation
import UIKit
import PIiOSCore


extension AppModel {
    // MARK: - 导航

    func switchRoot(_ target: Root) {
        if navigation.root != target {
            navigation.root = target
            PIHaptics.selection()
        }
    }

    func openConversation() {
        if navigation.root != .conversation {
            navigation.root = .conversation
        }
        if !navigation.isShowingConversation {
            navigation.isShowingConversation = true
        }
    }

    func closeConversation() {
        if navigation.isShowingConversation {
            navigation.isShowingConversation = false
        }
    }

    func openOnboarding() {
        navigation.showingOnboarding = true
    }

    /// 切到 Bots 根页并预选指定项目（可选直达指定任务），避免从通知或项目详情叠出重复模态。
    func openWorkspace(projectID: String?, runID: String? = nil) {
        navigation.pendingWorkspaceIntent = WorkspaceNavigationIntent(projectID: projectID, runID: runID)
        if let projectID {
            rememberProject(projectID)
        }
        if runID == nil {
            navigation.workspacePopToRootToken &+= 1
        }
        switchRoot(.workspace)
    }

    /// 原子消费待交付的 Bots 项目导航意图。
    @discardableResult
    func consumePendingWorkspaceIntent(id: UUID) -> WorkspaceNavigationIntent? {
        guard let pending = navigation.pendingWorkspaceIntent, pending.id == id else { return nil }
        navigation.pendingWorkspaceIntent = nil
        return pending
    }

    /// 切换到设置根页。
    func showSettings() { switchRoot(.settings) }

    /// 跨页面深链：切到设置根，并请求设置页把自己压栈到指定子页。
    ///
    /// 为什么放在这里：恢复路径（比如「模型不可用 → 去模型服务」）不该让每个页面
    /// 自己拼路由，也不该只把用户丢到设置根页再让他找一次。
    ///
    /// 契约 §2：意图走**唯一待交付槽**。新的显式意图取代槽中尚未消费的旧意图，
    /// 延迟到达的异步回调不得覆盖较新的意图——所以槽位存的是整个意图对象，
    /// 而不是「先发布路由再切根」的两步。
    func showSettings(_ route: SettingsRoute) {
        showSettings(route, sourceDismissed: true)
    }

    /// `sourceDismissed` 为 false 时表示来源浮层还没关完：
    /// 目标根此时不得压栈，否则新页会被浮层盖住。
    func showSettings(_ route: SettingsRoute, sourceDismissed: Bool) {
        pendingSettingsIntent = SettingsNavigationIntent(
            destination: route,
            sourceDismissed: sourceDismissed
        )
        switchRoot(.settings)
    }

    /// 原子消费：只有 ID 与槽中当前意图一致时才清空并返回 true。
    ///
    /// 过期 ID、别的根的监听、重复触发都不会误清槽（契约 §2）。
    @discardableResult
    func consumePendingSettingsIntent(id: UUID) -> Bool {
        guard let pending = pendingSettingsIntent, pending.id == id else { return false }
        pendingSettingsIntent = nil
        return true
    }

    // MARK: - 主机记录

    @discardableResult
    func addHost(_ draft: HostDraft) -> HostRecord? {
        let errors = HostValidator.validate(draft)
        guard errors.isValid else { return nil }
        let host = draft.host.piTrimmed
        let record = HostRecord(
            id: UUID(),
            name: draft.name.piTrimmed.isEmpty ? host : draft.name.piTrimmed,
            host: host,
            port: Int(draft.port.piTrimmed) ?? 22,
            username: draft.username.piTrimmed,
            authKind: draft.authKind,
            createdAt: Date(),
            isCurrent: hosts.isEmpty,
            pairedAt: nil,
            tunnelUpAt: nil,
            hostPort: Int(draft.hostPort.piTrimmed),
            keyFileName: draft.keyFileName,
            connectionPreference: .sshOnly,
            directEndpoint: HostValidator.canonicalDirectEndpoint(draft.directEndpoint),
            adaptorHostId: nil
        )
        var next = snapshot
        next.hosts.append(record)
        guard persist(next) else { return nil }
        hosts = next.hosts
        return record
    }

    @discardableResult
    func updateHost(id: UUID, with draft: HostDraft) -> Bool {
        if pendingHostCredentialCleanup[id] != nil { retryHostCredentialCleanup() }
        guard pendingHostCredentialCleanup[id] == nil else { return false }
        guard let index = hosts.firstIndex(where: { $0.id == id }) else { return false }
        let errors = HostValidator.validate(draft, requiresSecret: false)
        guard errors.isValid else { return false }
        let previous = hosts[index]
        let wasCurrent = currentHost?.id == id
        var edited = previous
        edited.host = draft.host.piTrimmed
        edited.name = draft.name.piTrimmed.isEmpty ? edited.host : draft.name.piTrimmed
        edited.port = Int(draft.port.piTrimmed) ?? previous.port
        edited.username = draft.username.piTrimmed
        edited.authKind = draft.authKind
        edited.hostPort = Int(draft.hostPort.piTrimmed)
        edited.keyFileName = draft.keyFileName
        edited.directEndpoint = HostValidator.canonicalDirectEndpoint(draft.directEndpoint)
        let sshAddressChanged = previous.host != edited.host || previous.port != edited.port
            || previous.username != edited.username
        let pairingChanged = sshAddressChanged || previous.hostPort != edited.hostPort
        let authChanged = previous.authKind != edited.authKind
        let endpointChanged = previous.directEndpoint != edited.directEndpoint
        if pairingChanged || endpointChanged || draft.connectionPreference != .directPreferred
            || edited.adaptorHostId == nil
            || KeychainStore.loadDirectTLSTrustPin(hostID: id)?.hostId != edited.adaptorHostId {
            edited.connectionPreference = .sshOnly
        }
        if pairingChanged {
            edited.pairedAt = nil
            edited.tunnelUpAt = nil
            edited.installReceipt = nil
            edited.adaptorHostId = nil
            edited.defaultSessionPermission = nil
            edited.persistentDefaults = nil
        }

        var next = snapshot
        next.hosts[index] = edited
        if pairingChanged {
            next.removeHostDerivedData(id, wasCurrent: wasCurrent)
            var cleanup = pendingHostCredentialCleanup
            cleanup[id] = previous.sshAccount
            next.pendingHostCredentialCleanup = cleanup
        }
        let invalidatesDirectPin = pairingChanged || endpointChanged
        guard persistHostChanges(next, invalidatingDirectPinFor: invalidatesDirectPin ? id : nil) else { return false }
        if pairingChanged || authChanged || endpointChanged { bumpInstallIdentityGeneration(id) }
        if (pairingChanged || authChanged), wasCurrent || pendingHostID == id {
            providerIdentityGeneration &+= 1
            if wasCurrent { foregroundResumeTracker.capture(nil) }
        }
        if pairingChanged {
            invalidateCachedDeviceID(for: id)
            pendingHostCredentialCleanup = next.pendingHostCredentialCleanup ?? [:]
            applyHostDataRemoval(next, hostID: id, wasCurrent: wasCurrent)
            retryHostCredentialCleanup()
            return pendingHostCredentialCleanup[id] == nil
        } else {
            hosts = next.hosts
        }
        return true
    }

    @discardableResult
    func deleteHost(id: UUID) async -> Bool {
        if pendingHostCredentialCleanup[id] != nil { retryHostCredentialCleanup() }
        guard pendingHostCredentialCleanup[id] == nil else { return false }
        guard let host = hosts.first(where: { $0.id == id }) else { return false }
        let wasCurrent = currentHost?.id == id
        if wasCurrent || pendingHostID == id {
            hostSwitchGeneration &+= 1
            let generation = hostSwitchGeneration
            if wasCurrent {
                await connection.disconnect(ifHostID: id)
            }
            guard hostSwitchGeneration == generation,
                  hosts.contains(where: { $0.id == id && $0.address == host.address && $0.hostPort == host.hostPort })
            else { return false }
        }
        var next = snapshot
        next.hosts.removeAll { $0.id == id }
        if wasCurrent, !next.hosts.isEmpty { next.hosts[0].isCurrent = true }
        next.removeHostDerivedData(id, wasCurrent: wasCurrent)
        let account = host.sshAccount
        var pending = pendingHostCredentialCleanup
        pending[id] = account
        next.pendingHostCredentialCleanup = pending
        guard await persistAsync(next) else { return false }
        pendingHostCredentialCleanup = pending
        await connection.clearBootstrapStateAsync(for: id)
        applyHostDataRemoval(next, hostID: id, wasCurrent: wasCurrent)
        if wasCurrent { connection.setCacheHostID(currentHost?.id) }
        if pendingHostID == id { pendingHostID = nil }
        await retryHostCredentialCleanupAsync()
        let cleaned = pendingHostCredentialCleanup[id] == nil
        await flushOfflineDrafts()
        await connection.flushPendingCacheWrites()
        return cleaned
    }

    private func computeRemainingHostCredentialCleanup() -> [UUID: String] {
        var remaining = pendingHostCredentialCleanup
        for (id, account) in pendingHostCredentialCleanup {
            if let record = hosts.first(where: { $0.id == id }), record.pairedAt != nil { continue }
            let shared = hosts.contains { $0.sshAccount == account }
            guard shared || (KeychainStore.deleteCredential(account: account) && KeychainStore.deleteHostKey(account: account)),
                  KeychainStore.deleteDeviceToken(hostID: id, legacyAccount: account, deleteLegacy: !shared),
                  KeychainStore.deleteDirectTLSTrustPin(hostID: id),
                  KeychainStore.deleteAllProviderKeys(hostID: id) else { continue }
            remaining[id] = nil
        }
        return remaining
    }

    func retryHostCredentialCleanup() {
        guard !pendingHostCredentialCleanup.isEmpty else { return }
        let remaining = computeRemainingHostCredentialCleanup()
        if remaining != pendingHostCredentialCleanup {
            var next = snapshot
            next.pendingHostCredentialCleanup = remaining.isEmpty ? nil : remaining
            if persist(next) { pendingHostCredentialCleanup = remaining }
        }
        if !pendingHostCredentialCleanup.isEmpty { saveError = "旧服务器凭证清理尚未完成。请解锁后重启应用重试，清理前无法重新连接或配对。" }
    }

    func retryHostCredentialCleanupAsync() async {
        guard !pendingHostCredentialCleanup.isEmpty else { return }
        let snapshotPending = pendingHostCredentialCleanup
        let activeAccounts = Set(hosts.map(\.sshAccount))
        let pairedHostIDs = Set(hosts.filter { $0.pairedAt != nil }.map(\.id))
        let remaining = await CredentialReader.shared.cleanupHostCredentials(
            pending: snapshotPending,
            activeAccounts: activeAccounts,
            pairedHostIDs: pairedHostIDs
        )
        let merged = pendingHostCredentialCleanup.filter { key, value in
            snapshotPending[key] != value || remaining[key] != nil
        }
        if merged != pendingHostCredentialCleanup {
            var next = snapshot
            next.pendingHostCredentialCleanup = merged.isEmpty ? nil : merged
            if await persistAsync(next) { pendingHostCredentialCleanup = merged }
        }
        if !pendingHostCredentialCleanup.isEmpty { saveError = "旧服务器凭证清理尚未完成。请解锁后重启应用重试，清理前无法重新连接或配对。" }
    }

    func migrateLegacyDeviceTokensAsync() async {
        guard !hosts.isEmpty else { return }
        let groups = Dictionary(grouping: hosts, by: \.sshAccount).mapValues { group in
            group.map {
                CredentialReader.LegacyDeviceTokenCandidate(
                    hostID: $0.id,
                    isPaired: $0.pairedAt != nil,
                    hasHostPort: $0.hostPort != nil
                )
            }
        }
        let unattributable = await CredentialReader.shared.migrateLegacyDeviceTokens(groups: groups)
        guard !unattributable.isEmpty else { return }
        var changed = false
        for hostID in unattributable {
            guard let index = hosts.firstIndex(where: { $0.id == hostID }),
                  hosts[index].pairedAt != nil
            else { continue }
            hosts[index].pairedAt = nil
            hosts[index].tunnelUpAt = nil
            invalidateCachedDeviceID(for: hostID)
            changed = true
        }
        if changed {
            _ = await persistAsync()
            if loadWarning == nil {
                loadWarning = "旧版本的部分设备令牌无法唯一归属到 PI-adaptor，已要求重新配对。"
            }
        }
    }

    func recoverPromotedInstallReceiptsAsync() async {
        let candidateIDs = hosts.map(\.id).filter { pendingHostCredentialCleanup[$0] == nil }
        guard !candidateIDs.isEmpty else { return }
        let pendingByHost = await CredentialReader.shared.pendingInstalls(hostIDs: candidateIDs)
        guard !pendingByHost.isEmpty else { return }
        for hostID in candidateIDs where pendingByHost[hostID] != nil {
            guard pendingHostCredentialCleanup[hostID] == nil,
                  let index = hosts.firstIndex(where: { $0.id == hostID })
            else { continue }
            _ = recoverPromotedInstallReceipt(at: index, afterReload: true)
        }
    }

    func applyHostDataRemoval(_ state: PersistedState, hostID id: UUID, wasCurrent: Bool) {
        invalidateCachedDeviceID(for: id)
        hosts = state.hosts
        modelProviders = state.modelProviders
        projectBindings = state.projectBindings
        sessionBindings = state.sessionBindings
        navigation.lastProjectByHost = state.lastProjectByHost
        navigation.lastSessionByHost = state.lastSessionByHost
        navigation.collapsedProjectGroups = state.collapsedProjectGroups
        navigation.projectBrowserPaths = state.projectBrowserPaths
        readingPositionsByHost[id.uuidString] = nil
        persistReadingPositionsIfNeeded()
        removeOfflineDrafts(forHostID: id)
        WorkspaceStore.clearPersistedState(forHostID: id)
        navigation.lastProjectId = state.lastProjectId
        navigation.lastSessionId = state.lastSessionId
        navigation.resumedSessionUpdates.removeHost(id)
        connection.removeCachedHost(id)
        if wasCurrent {
            foregroundResumeTracker.capture(nil)
            connection.session.detach()
        }
    }

    /// 修改连接身份前先原子关闭旧 client，避免界面显示新地址但操作仍打到旧服务器。
    func prepareHostIdentityChange(id: UUID) async -> Int? {
        guard currentHost?.id == id else { return nil }
        hostSwitchGeneration &+= 1
        let generation = hostSwitchGeneration
        pendingHostID = id
        await connection.disconnect(ifHostID: id)
        guard hostSwitchGeneration == generation else { return nil }
        return generation
    }

    func finishHostIdentityChange(id: UUID, generation: Int) {
        guard hostSwitchGeneration == generation, pendingHostID == id else { return }
        pendingHostID = nil
    }

    func canApplyHostIdentityChange(id: UUID, generation: Int) -> Bool {
        hostSwitchGeneration == generation && currentHost?.id == id
    }

    func beginHostOperation(hostID: UUID) -> Int {
        hostSwitchGeneration &+= 1
        pendingHostID = hostID
        return hostSwitchGeneration
    }

    func canApplyHostOperation(_ generation: Int, hostID: UUID) -> Bool {
        hostSwitchGeneration == generation
            && hosts.contains(where: { $0.id == hostID })
    }

    /// 配对成功后更新本机记录；设备令牌本身只存 Keychain。
    func markHostPaired(id: UUID, adaptorHostId: String? = nil) {
        guard let index = hosts.firstIndex(where: { $0.id == id }) else { return }
        invalidateCachedDeviceID(for: id)
        connection.resetTaskBinding(id)
        hosts[index].pairedAt = Date()
        if let adaptorHostId, !adaptorHostId.isEmpty {
            hosts[index].adaptorHostId = adaptorHostId
        }
        persist()
        Task { [weak self] in await self?.warmDeviceIDCache() }
    }

    @discardableResult
    func setSSHOnly(id: UUID) -> Bool {
        guard let index = hosts.firstIndex(where: { $0.id == id }) else { return false }
        var next = snapshot
        next.hosts[index].connectionPreference = .sshOnly
        guard persist(next) else { return false }
        connection.directPreferenceRevisions[id, default: 0] += 1
        hosts = next.hosts
        return true
    }

    func markDirectVerified(id: UUID, endpoint: String, adaptorHostId: String) -> Bool {
        guard let index = hosts.firstIndex(where: { $0.id == id }),
              let canonical = HostValidator.canonicalDirectEndpoint(endpoint),
              hosts[index].directEndpoint == canonical,
              hosts[index].adaptorHostId == adaptorHostId,
              KeychainStore.loadDirectTLSTrustPin(hostID: id)?.hostId == adaptorHostId,
              KeychainStore.loadDeviceToken(hostID: id)?.hasPrefix("pdt2.") == true
        else { return false }
        var next = snapshot
        next.hosts[index].connectionPreference = .directPreferred
        guard persist(next) else { return false }
        hosts = next.hosts
        return true
    }

    @discardableResult
    func completeAdaptorInstallation(
        _ commit: BootstrapPairingCommit,
        promoteStaged: (() -> Bool)? = nil
    ) -> BootstrapPairingCommitResult {
        guard let index = hosts.firstIndex(where: { $0.id == commit.hostID }) else {
            saveError = "安装完成时本机服务器记录已不存在，未把旧安装结果写回当前记录"
            return .staleTarget
        }
        let current = InstallTargetSnapshot(
            record: hosts[index],
            identityGeneration: installIdentityGeneration(forHostID: commit.hostID)
        )
        guard BootstrapInstallCommitPolicy.canCommit(
            expected: commit.target,
            current: current,
            existingAdaptorHostId: hosts[index].adaptorHostId,
            committedAdaptorHostId: commit.adaptorHostId
        ) else {
            saveError = "安装完成时服务器身份已变化，未把旧安装结果写回当前记录"
            return .staleTarget
        }
        let promoted = promoteStaged?() ?? KeychainStore.promoteStagedPairing(
            hostID: commit.hostID,
            attemptId: commit.attemptId,
            pendingInstall: commit,
            previousAdaptorHostId: hosts[index].adaptorHostId
        )
        guard promoted else { return .tokenPromotionFailed }
        return writeInstallReceipt(commit, at: index)
    }

    func recoverPromotedInstallReceipts() {
        for index in hosts.indices where pendingHostCredentialCleanup[hosts[index].id] == nil {
            _ = recoverPromotedInstallReceipt(at: index, afterReload: true)
        }
    }

    func prepareHostConnection(id: UUID) -> HostRecord? {
        guard pendingHostCredentialCleanup[id] == nil,
              let index = hosts.firstIndex(where: { $0.id == id }),
              recoverPromotedInstallReceipt(at: index) else { return nil }
        return hosts[index]
    }

    func recoverPromotedInstallReceipt(at index: Int, afterReload: Bool = false) -> Bool {
        let host = hosts[index]
        guard let commit = KeychainStore.pendingInstall(hostID: host.id) else { return true }
        if host.installReceipt?.attemptId == commit.attemptId {
            KeychainStore.clearPendingInstall(hostID: host.id, attemptId: commit.attemptId)
            return true
        }
        let generation = afterReload ? commit.target.identityGeneration : installIdentityGeneration(forHostID: host.id)
        let current = InstallTargetSnapshot(record: host, identityGeneration: generation)
        guard BootstrapInstallCommitPolicy.canCommit(
            expected: commit.target,
            current: current,
            existingAdaptorHostId: host.adaptorHostId,
            committedAdaptorHostId: commit.adaptorHostId
        ), host.hostPort == commit.target.hostPort || host.hostPort == commit.port else { return false }
        if afterReload {
            installIdentityGenerations[host.id] = generation
        }
        return writeInstallReceipt(commit, at: index) == .committed
    }

    func writeInstallReceipt(
        _ commit: BootstrapPairingCommit,
        at index: Int
    ) -> BootstrapPairingCommitResult {
        var next = snapshot
        let endpointChanged = next.hosts[index].directEndpoint != commit.directEndpoint
        next.hosts[index].hostPort = commit.port
        next.hosts[index].pairedAt = Date()
        next.hosts[index].adaptorHostId = commit.adaptorHostId
        next.hosts[index].directEndpoint = commit.directEndpoint
        // Direct 首验通过后，markDirectVerified 再提升连接偏好。
        next.hosts[index].connectionPreference = .sshOnly
        next.hosts[index].installReceipt = AdaptorInstallReceipt(
            version: commit.version,
            hostPort: commit.port,
            attemptId: commit.attemptId,
            completedAt: Date(),
            releaseSource: commit.releaseSource,
            directListenerPortOverride: commit.directListenerPortOverride
        )
        if persistHostChanges(next, invalidatingDirectPinFor: endpointChanged ? commit.hostID : nil) {
            invalidateCachedDeviceID(for: commit.hostID)
            connection.resetTaskBinding(commit.hostID)
            hosts = next.hosts
            KeychainStore.clearPendingInstall(hostID: commit.hostID, attemptId: commit.attemptId)
            return .committed
        }
        switch BootstrapInstallCompletionPolicy.disposition(
            persisted: false,
            saveError: saveError
        ) {
        case .succeeded:
            return .committed
        case .failed(let reason):
            return .receiptPersistenceFailed(reason)
        }
    }

    private func persistHostChanges(_ next: PersistedState, invalidatingDirectPinFor hostID: UUID?) -> Bool {
        guard let hostID else { return persist(next) }
        let previousPin = KeychainStore.loadDirectTLSTrustPin(hostID: hostID)
        guard KeychainStore.deleteDirectTLSTrustPin(hostID: hostID) else {
            saveError = "无法清除旧的直连证书授权，请重试"
            return false
        }
        guard persist(next) else {
            if let previousPin { KeychainStore.saveDirectTLSTrustPin(previousPin, hostID: hostID) }
            return false
        }
        return true
    }

    /// Read-only identity generation for a frozen install target. Kept in memory
    /// only: an app restart also terminates the in-flight install attempt.
    func installIdentityGeneration(forHostID id: UUID) -> Int {
        installIdentityGenerations[id] ?? 0
    }

    func installTargetSnapshot(for host: HostRecord) -> InstallTargetSnapshot {
        InstallTargetSnapshot(
            record: host,
            identityGeneration: installIdentityGeneration(forHostID: host.id)
        )
    }

    func bumpInstallIdentityGeneration(_ id: UUID) {
        installIdentityGenerations[id, default: 0] &+= 1
    }

    /// Write a port discovered over SSH back onto the host record (requirement:
    /// the user must not configure a host port). The device token stays valid
    /// because this is the same PI-adaptor the client just resolved.
    func applyDiscoveredHostPort(hostID: UUID, port: Int) {
        guard (1...65_535).contains(port),
              let index = hosts.firstIndex(where: { $0.id == hostID }),
              hosts[index].hostPort != port
        else { return }
        hosts[index].hostPort = port
        scheduleAutomaticPersist()
    }

    func providerOperationContext(for host: HostRecord) -> ProviderOperationContext? {
        guard let current = currentHost, current.id == host.id,
              current.host == host.host, current.port == host.port,
              current.username == host.username, current.hostPort == host.hostPort,
              current.authKind == host.authKind,
              pendingHostID == nil
        else { return nil }
        return ProviderOperationContext(
            hostID: host.id, address: host.host, sshPort: host.port, username: host.username,
            hostPort: host.hostPort, authKind: host.authKind.rawValue,
            hostGeneration: hostSwitchGeneration, identityGeneration: providerIdentityGeneration,
            connectionGeneration: providerConnectionGeneration
        )
    }

    /// The locally stored provider for a PI-adaptor-side provider id, if any. Used to
    /// carry forward the legacy mapping when the v2 record is edited in place.
    func storedProvider(hostID: UUID, providerId: String) -> StoredModelProvider? {
        modelProviders.first { $0.hostID == hostID && $0.providerId == providerId }
    }

    func providerCredentialForTurn(providerId: String, hostID: UUID) async -> KeychainStore.ProviderKeyRecord? {
        await connection.providerCredentials.credential(hostID: hostID, providerId: providerId)
    }

    func bindProviderCredentials() {
        connection.providerCredentials.bindHostState(
            isHostCleanupPending: { [weak self] hostID in
                self?.pendingHostCredentialCleanup[hostID] != nil
            },
            storedBaseURL: { [weak self] hostID, providerId in
                self?.storedProvider(hostID: hostID, providerId: providerId)?.baseURL
            }
        )
    }

    func canApplyProviderOperation(_ context: ProviderOperationContext) -> Bool {
        context.canApply(to: currentHost.flatMap { providerOperationContext(for: $0) })
    }

    @discardableResult
    func recordImportedProvider(
        context: ProviderOperationContext,
        input: ProviderCreateInput,
        providerId: String,
        serverDefaultSet: Bool
    ) -> Bool {
        guard canApplyProviderOperation(context) else { return false }
        let hostID = context.hostID
        let previousRecord = modelProviders.first {
            $0.hostID == hostID && $0.providerId == providerId
        }
        let previousDefault = previousRecord?.defaultModelId
        let isOnlyProviderOnHost = !modelProviders.contains {
            $0.hostID == hostID && $0.providerId != providerId
        }
        let defaultModelId = ProviderDefaultModelRecorder.resolvedDefaultModelID(
            explicit: input.defaultModelId,
            previous: previousDefault,
            models: input.models,
            serverDefaultSet: serverDefaultSet,
            isOnlyProviderOnHost: isOnlyProviderOnHost
        )
        modelProviders.removeAll { $0.hostID == hostID && $0.providerId == providerId }
        modelProviders.append(
            StoredModelProvider(
                providerId: providerId,
                hostID: hostID,
                name: input.name,
                baseURL: input.baseUrl ?? "",
                apiStyle: input.apiStyle ?? "chat_completions",
                models: input.models.map(StoredModelBinding.init(spec:)),
                defaultModelId: defaultModelId,
                importedAt: Date()
            )
        )
        if defaultModelId != nil {
            // 只在新的默认项落到这台 Host 上时清掉其他 provider 的旧默认，
            // 让设置页与模型面板始终只有一个「默认模型」。
            for index in modelProviders.indices
            where modelProviders[index].hostID == hostID
                && modelProviders[index].providerId != providerId {
                modelProviders[index].defaultModelId = nil
            }
        }
        persist()
        return true
    }

    @discardableResult
    func removeLocalProvider(id: String, context: ProviderOperationContext) -> Bool {
        guard canApplyProviderOperation(context) else { return false }
        modelProviders.removeAll { $0.id == id && $0.hostID == context.hostID }
        persist()
        return true
    }

    func observeTunnelState() {
        let handleState: @MainActor (RACPTunnelState) -> Void = { [weak self] state in
            PILog.debug("Connection", "隧道状态=\(state.displayText)")
            self?.providerConnectionGeneration &+= 1
            guard state.isOnline else { return }
            Task { @MainActor in
                guard let self, let index = self.hosts.firstIndex(where: { $0.isCurrent }) else { return }
                self.hosts[index].tunnelUpAt = Date()
                self.scheduleAutomaticPersist()
            }
        }
        connection.onStateChange = handleState
        handleState(connection.state)
    }

    /// 连接错误按分类写日志：用于实机排查断线/重连失败，不记录任何凭证。
    func observeConnectionErrors() {
        connection.onLastErrorChange = { error in
            guard let error else { return }
            PILog.warn("Connection", "最近错误：\(ConnectionDiagnosticRedactor.redact(error))")
        }
        if let error = connection.lastError {
            PILog.warn("Connection", "最近错误：\(ConnectionDiagnosticRedactor.redact(error))")
        }
    }

    func observeRemoteMetadata() {
        connection.onCatalogChange = { [weak self] in self?.scheduleMetadataMerge() }
        scheduleMetadataMerge()
    }

    private func scheduleMetadataMerge() {
        guard let hostID = connection.currentCatalogHostID, pendingMetadataHostID != hostID else { return }
        pendingMetadataHostID = hostID
        Task { @MainActor [weak self] in
            guard let self, self.pendingMetadataHostID == hostID else { return }
            self.pendingMetadataHostID = nil
            guard self.currentHost?.id == hostID, self.connection.currentCatalogHostID == hostID else { return }
            self.mergeRemoteMetadata(hostID: hostID, projects: self.connection.projects, sessions: self.connection.sessions)
        }
    }

    func mergeRemoteMetadata(
        hostID: UUID,
        projects: [RACPProjectSummary],
        sessions: [RACPSessionSummary]
    ) {
        let now = Date()
        var updatedProjects = bindings.projects
        var projectsChanged = false
        for project in projects {
            if let index = updatedProjects.index(hostID: hostID, id: project.id) {
                if updatedProjects[index].isDeleted { continue }
                if updatedProjects[index].name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    updatedProjects[index].name = project.label ?? project.id
                    updatedProjects[index].updatedAt = now
                    projectsChanged = true
                }
            } else {
                updatedProjects.append(
                    StoredProjectBinding(
                        hostID: hostID,
                        projectID: project.id,
                        path: nil,
                        name: project.label ?? project.id,
                        source: .upstream,
                        isArchived: true,
                        createdAt: now,
                        updatedAt: now
                    )
                )
                projectsChanged = true
            }
        }

        var updatedSessions = bindings.sessions
        var sessionsChanged = false
        let attached = connection.session.attachedSessionId
        for session in sessions {
            if let index = updatedSessions.index(hostID: hostID, id: session.id) {
                let stored = updatedSessions[index]
                if stored.isDeleted { continue }
                var binding = stored
                if let synced = binding.syncedTitleRevision, let revision = session.revision, revision > synced,
                   let title = session.title, !title.isEmpty {
                    binding.titleOverride = title
                    binding.syncedTitleRevision = revision
                }
                if binding.projectID != session.projectId {
                    binding.projectID = session.projectId
                }
                if binding.lastKnownRevision != session.revision {
                    if binding.lastKnownRevision != nil, attached != session.id {
                        binding.isUnread = true
                    }
                    binding.lastKnownRevision = session.revision
                    binding.lastActivityAt = now
                    binding.updatedAt = now
                }
                if attached == session.id { binding.isUnread = false }
                if binding != stored {
                    updatedSessions[index] = binding
                    sessionsChanged = true
                }
            } else {
                updatedSessions.append(
                    StoredSessionBinding(
                        hostID: hostID,
                        sessionID: session.id,
                        projectID: session.projectId,
                        source: .upstream,
                        isArchived: true,
                        lastActivityAt: now,
                        lastKnownRevision: session.revision,
                        updatedAt: now
                    )
                )
                sessionsChanged = true
            }
        }
        if projectsChanged { bindings.projects = updatedProjects }
        if sessionsChanged { bindings.sessions = updatedSessions }
        if projectsChanged || sessionsChanged { scheduleAutomaticPersist() }
    }

    func connectCurrentHostIfPaired(hostGeneration: Int, connectionIntent: Int) async {
        func isCurrentIntent() -> Bool {
            !Task.isCancelled && hostSwitchGeneration == hostGeneration
                && connection.connectionIntentGeneration == connectionIntent
        }
        guard isCurrentIntent(), let host = currentHost else { return }
        await connection.recoverStagedPairings(record: host)
        guard isCurrentIntent(), let currentHost, currentHost.id == host.id,
              currentHost.pairedAt != nil || KeychainStore.pendingInstall(hostID: host.id) != nil else { return }
        await setCurrentHost(id: host.id)
    }

    /// 切换当前服务器（AC-18.2）：关掉旧隧道、按新 host 的凭证重连，并恢复它上次的会话。
    func setCurrentHost(id: UUID, waitForOnline: Bool = true) async {
        guard hosts.contains(where: { $0.id == id }) else { return }
        let previousHostID = currentHost?.id
        let preserveSameHostSession = previousHostID == id
            && connection.session.attachedSessionId != nil
            && connection.session.view.sessionId == connection.session.attachedSessionId
        hostSwitchGeneration &+= 1
        let generation = hostSwitchGeneration
        pendingHostID = id
        PILog.info("Connection", "切换服务器 host=\(id.uuidString.prefix(8))")
        // 先清空旧连接的目录与隧道，避免旧 PI-adaptor 的列表在新 PI-adaptor 标记生效后到达本机元数据合并。
        if let previousHostID {
            if !preserveSameHostSession {
                navigation.isShowingConversation = false
            }
            await connection.disconnect(ifHostID: previousHostID, preserveSessionView: preserveSameHostSession)
        }
        guard hostSwitchGeneration == generation,
              hosts.contains(where: { $0.id == id })
        else { return }
        for index in hosts.indices {
            hosts[index].isCurrent = (hosts[index].id == id)
        }
        connection.setCacheHostID(id)
        _ = await persistAsync()
        guard hostSwitchGeneration == generation,
              let host = currentHost, host.id == id
        else { return }
        await connection.connect(record: host, preserveSessionView: preserveSameHostSession)
        if hostSwitchGeneration == generation {
            pendingHostID = nil
        }
        guard hostSwitchGeneration == generation else {
            return
        }
        if waitForOnline {
            if await connection.waitUntilOnline(),
               let lastSession = lastSessionID(for: host.id),
               hostSwitchGeneration == generation, !openingTaskNotice {
                await connection.session.attach(sessionId: lastSession, source: "connectionRestore")
                if hostSwitchGeneration == generation, currentHost?.id == host.id,
                   connection.currentCatalogHostID == host.id, connection.session.isAttachedCurrent(to: lastSession),
                   connection.session.trimmedDraft.isEmpty,
                   let offline = takeOfflineDraftIfNeeded(hostID: host.id, sessionID: lastSession) {
                    connection.session.draftText = offline
                }
            }
        }
        if hostSwitchGeneration == generation {
            pendingHostID = nil
            PILog.info("Connection", "切换服务器完成 online=\(connection.state.isOnline)")
        }
    }

    /// 撤销本机配对（AC-03.1）：先要求服务器 v2 `connection/revoke` 成功，再清本机凭证。
    ///
    /// 服务器没确认时**保留**本机凭证并如实返回结果——只删本地会让用户以为设备已被切断访问。
    @discardableResult
    func revokePairing(hostID: UUID) async -> String {
        guard let index = hosts.firstIndex(where: { $0.id == hostID }) else {
            return "这台服务器的本机记录已不存在"
        }
        let host = hosts[index]
        let revokedDeviceId = KeychainStore.loadDeviceId(hostID: hostID)
        if case let .unconfirmed(message) = await connection.revokeThisDevice(host: host) {
            showToast(message)
            return message
        }
        let outcome = ConnectionModel.deviceRevokedMessage
        guard let index = hosts.firstIndex(where: {
            $0.id == hostID
                && $0.username == host.username
                && $0.host == host.host
                && $0.port == host.port
                && $0.hostPort == host.hostPort
        }),
        KeychainStore.loadDeviceId(hostID: hostID) == revokedDeviceId
        else {
            let stale = "PI-adaptor 配置已变化：撤销回执未改动新的本机记录"
            showToast(stale)
            return stale
        }
        let account = host.sshAccount
        let anotherHostUsesAccount = hosts.contains { other in
            other.id != hostID
                && other.sshAccount == account
        }
        // 主机指纹属于服务器身份，撤销配对不删它（否则会静默失去 TOFU 保护）。
        // SSH 凭证按服务器端点共享；撤销某台 PI-adaptor 的配对不能删除其他 hostPort
        // 的 PI-adaptor 仍在使用的私钥或密码。
        KeychainStore.deleteDeviceToken(
            hostID: hostID,
            legacyAccount: account,
            deleteLegacy: !anotherHostUsesAccount
        )
        if !anotherHostUsesAccount {
            KeychainStore.deleteCredential(account: account)
        }
        hosts[index].pairedAt = nil
        invalidateCachedDeviceID(for: hostID)
        connection.resetTaskBinding(hostID)
        hosts[index].tunnelUpAt = nil
        _ = await persistAsync()
        await connection.disconnect(ifHostID: hostID)
        showToast(outcome)
        return outcome
    }

    // MARK: - 本机偏好

    func setOfflineCacheLimit(_ limit: Int) {
        let clamped = PersistedState.clampOfflineCacheLimit(limit)
        guard clamped != offlineCacheLimit else { return }
        offlineCacheLimit = clamped
        connection.updateOfflineCacheLimit(clamped)
        logStore.log(level: .info, category: "Settings", message: "离线缓存上限=\(clamped)")
        persist()
    }

    // MARK: - 日志（设置 → 日志）

    /// 打开/关闭持久日志。关闭时先记录一条再落配置，保证「关闭」这件事本身可追溯。
    func setLoggingEnabled(_ enabled: Bool) {
        guard logConfiguration.isEnabled != enabled else { return }
        if enabled {
            logConfiguration.isEnabled = true
            applyLogConfiguration()
            logStore.log(level: logConfiguration.level, category: "Settings", message: "日志已开启")
        } else {
            // 用当前生效等级记录：level=warn 时 info 会被过滤，关闭动作就不可追溯了。
            logStore.log(level: logConfiguration.level, category: "Settings", message: "日志已关闭")
            logConfiguration.isEnabled = false
            applyLogConfiguration()
            logStore.flush()
        }
        scheduleAutomaticPersist()
    }

    func setLogLevel(_ level: PILogLevel) {
        guard logConfiguration.level != level else { return }
        logConfiguration.level = level
        applyLogConfiguration()
        logStore.log(level: level, category: "Settings", message: "日志等级=\(level.label)")
        scheduleAutomaticPersist()
    }

    func setLogTimeFormat(_ format: PILogTimeFormat) {
        guard logConfiguration.timeFormat != format else { return }
        logConfiguration.timeFormat = format
        applyLogConfiguration()
        logStore.log(level: .info, category: "Settings", message: "日志时间格式=\(format.rawValue)")
        scheduleAutomaticPersist()
    }

    /// 设置页日志记录（只读内存，不读盘）；默认全部，显式 limit 可用于局部投影。
    func currentLogRecords(limit: Int? = nil) -> [PILogRecord] {
        logStore.recentRecords(limit: limit)
    }

    /// 导出 txt 全文；读取轮转文件可能到 MB 级，固定放后台线程生成。
    func exportLogText() async -> String {
        let metadata = logExportMetadata
        let store = logStore
        return await Task.detached(priority: .utility) {
            store.exportText(metadata: metadata)
        }.value
    }

    /// 清空日志：`PILogger.clear()` 是同步磁盘 API（内部用信号量等后台队列），
    /// 按「日志 IO 不在主线程」的约定放到后台任务执行；调用方 await 后再重置页面快照。
    func clearLogs() async {
        let store = logStore
        await Task.detached(priority: .utility) {
            store.clear()
        }.value
    }

    /// 前后台切换时启停卡顿监测：后台不记录（避免误报切回时的长间隔）。
    func updateLogSceneActive(_ active: Bool) {
        MainThreadStallMonitor.shared.setSceneActive(active)
    }

    /// 退后台/退出前把待写批次落盘。由 `BackgroundFlushLease` 持有后台任务断言，
    /// 避免系统立即挂起时丢掉最后 ~0.5s 的待写日志。
    func flushLogsForBackground() async {
        let store = logStore
        await Task.detached(priority: .utility) {
            store.flushSync()
        }.value
    }

    /// 重启后日志页首屏快照：默认从磁盘读取全部记录，避免「导出有内容、页面却显示暂无日志」。
    func loadStoredLogRecords(limit: Int? = nil) async -> [PILogRecord] {
        let store = logStore
        return await Task.detached(priority: .utility) {
            store.storedRecords(limit: limit)
        }.value
    }

    func applyLogConfiguration() {
        logStore.configure(logConfiguration)
        MainThreadStallMonitor.shared.setEnabled(logConfiguration.isEnabled && !usesUITestFixture)
    }

    var logExportMetadata: PILogExportMetadata {
        PILogExportMetadata(
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
            buildNumber: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?",
            systemVersion: UIDevice.current.systemVersion,
            deviceModel: UIDevice.current.model,
            configuration: logConfiguration,
            buildIdentity: PIBuildIdentity.current
        )
    }

    static var appVersionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(version)(\(build))"
    }

    // MARK: - 提示

    func showToast(_ text: String) {
        toast = PIToast(text: text)
    }

    func dismissToast() {
        toast = nil
    }

    func dismissLoadWarning() {
        loadWarning = nil
    }

    func dismissSaveError() {
        saveError = nil
    }

}
