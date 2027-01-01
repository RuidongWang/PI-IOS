import Foundation
import UIKit
import PIiOSCore
import PIiOSNet

extension ConnectionModel {
#if DEBUG
    func installConnectionPiecesForTesting(
        oldClient: RACPClient,
        candidate: RACPClient? = nil,
        hostID: UUID
    ) {
        client = oldClient
        candidateClient = candidate
        cacheHostID = hostID
        state = .online
        connectionStatus = ConnectionStatus(phase: .online(.ssh), activeRoute: .ssh)
    }

    func runDirectCandidateForTesting(
        candidate: RACPClient,
        stream: AsyncStream<RACPClientUpdate>,
        record: HostRecord
    ) async {
        let token = await CredentialReader.shared.deviceToken(hostID: record.id)
        let pin = await CredentialReader.shared.directTLSTrustPin(hostID: record.id)
        await runDirectCandidate(
            candidate,
            stream: stream,
            record: record,
            endpoint: record.directEndpoint ?? "",
            adaptorHostId: record.adaptorHostId ?? "",
            token: token,
            pin: pin,
            preferenceRevision: directPreferenceRevisions[record.id, default: 0],
            intent: connectionIntentGeneration,
            expectedGeneration: connectionGeneration
        )
    }
#endif

    // MARK: - RACP 隧道

    /// 建立隧道并拉取 `project/list` / `session/list`。
    ///
    /// 前提是 Keychain 里已有凭证与设备令牌；缺任何一项都直接给出原因，不假装在线。
    func connect(record requested: HostRecord, preserveSessionView: Bool = false) async {
        // 日志：连接开始只落 host UUID 前 8 位与 hostPort，不落用户名/密码/私钥/令牌。
        let hostLabel = requested.id.uuidString.prefix(8)
        let logStartedAt = Date()
        PILog.info(
            "Connection",
            "connect start host=\(hostLabel) hostPort=\(requested.hostPort.map { String($0) } ?? "-")"
        )
        connectionIntentGeneration &+= 1
        let intent = connectionIntentGeneration
        await disconnectCurrent(expectedIntent: intent, preserveSessionView: preserveSessionView)
        guard intent == connectionIntentGeneration,
              cacheHostID == requested.id
        else {
            PILog.debug(
                "Connection",
                "connect cancelled host=\(hostLabel) elapsedMs=\(Int(Date().timeIntervalSince(logStartedAt) * 1000))"
            )
            return
        }
        if fixtureConnectIfApplicable(hostID: requested.id, hostLabel: hostLabel) {
            return
        }
        guard let record = prepareHostConnection(requested) else {
            state = .offline(reason: "配对记录待恢复：请重新连接以重试保存。")
            return
        }
        guard record.pairedAt != nil else {
            PILog.warn("Connection", "connect failed host=\(hostLabel) category=notPaired")
            state = .offline(reason: "本机记录尚未配对：请先完成 PI-adaptor 配对")
            return
        }
        let account = record.sshAccount
        let preference = record.connectionPreference
        let keychain = await CredentialReader.shared.connectCredentials(
            hostID: record.id,
            account: account,
            needsDirectPin: preference == .directPreferred
        )
        guard intent == connectionIntentGeneration, cacheHostID == record.id else {
            PILog.debug(
                "Connection",
                "connect cancelled host=\(hostLabel) elapsedMs=\(Int(Date().timeIntervalSince(logStartedAt) * 1000))"
            )
            return
        }
        guard let token = keychain.deviceToken else {
            PILog.warn("Connection", "connect failed host=\(hostLabel) category=missingDeviceToken")
            state = .offline(reason: "本机没有设备令牌：请到服务器页用一次性令牌完成配对")
            return
        }
        var directConfiguration: DirectRACPConfiguration?
        if preference == .directPreferred {
            guard let endpointText = record.directEndpoint,
                  let endpoint = URL(string: endpointText),
                  let adaptorHostId = record.adaptorHostId,
                  let pin = keychain.directPin,
                  pin.hostId == adaptorHostId,
                  token.hasPrefix("pdt2.")
            else {
                PILog.warn("Connection", "connect failed host=\(hostLabel) category=missingDirectConfig")
                state = .offline(reason: "direct 配置缺少已授权 pin、endpoint、hostId 或 pdt2，不能直连")
                return
            }
            directConfiguration = pin.configuration(endpoint: endpoint)
        }

        let credential = keychain.sshCredential
        if preference == .sshOnly, credential == nil {
            PILog.warn("Connection", "connect failed host=\(hostLabel) category=missingCredential")
            state = .offline(reason: "本机没有保存这台服务器的凭证：请先在服务器页「保存并测试连接」")
            return
        }
        let pinned = keychain.pinnedHostKey
        var hostPort = record.hostPort
        if preference == .sshOnly {
            guard let credential else {
                PILog.warn("Connection", "connect failed host=\(hostLabel) category=missingCredential")
                state = .offline(reason: "本机没有保存这台服务器的凭证")
                return
            }
            hostPort = await portForConnection(hostID: record.id, intent: intent) {
                await resolveHostPort(record: record, credential: credential, account: account, pinned: pinned)
            }
            guard hostPort != nil else { return }
        }
        if intent == connectionIntentGeneration, cacheHostID == record.id,
           !activeAdaptorInstalls.contains(record.id),
           let hostPort, let adaptorHostId = record.adaptorHostId {
            await recoverReplacedPairings(record: record, port: hostPort, adaptorHostId: adaptorHostId)
        }
        guard intent == connectionIntentGeneration, cacheHostID == record.id else {
            PILog.debug(
                "Connection",
                "connect cancelled host=\(hostLabel) elapsedMs=\(Int(Date().timeIntervalSince(logStartedAt) * 1000))"
            )
            return
        }
        if let directConfiguration {
            let currentPin = await CredentialReader.shared.directTLSTrustPin(hostID: record.id)
            guard intent == connectionIntentGeneration, cacheHostID == record.id else { return }
            guard let current = prepareHostConnection(record),
                  current.connectionPreference == .directPreferred,
                  current.directEndpoint == record.directEndpoint,
                  current.adaptorHostId == directConfiguration.adaptorHostId,
                  let currentPin,
                  currentPin.hostId == directConfiguration.adaptorHostId,
                  currentPin.certificateSHA256 == directConfiguration.certificateSHA256 else {
                state = .offline(reason: "直连配置已变化，请重新连接。")
                return
            }
        }
        let latestToken = await CredentialReader.shared.deviceToken(hostID: record.id)
        guard intent == connectionIntentGeneration, cacheHostID == record.id else { return }
        guard latestToken == token else {
            state = .offline(reason: "设备配对已变化，请重新连接。")
            return
        }
        let (operationID, promptBroker) = makeHostKeyBroker(
            account: account,
            address: record.address
        )
        connectionBrokerID = operationID
        let sshRequest = credential.map {
            record.sshRequest(credential: $0, pinned: pinned)
        }
        let configuration = RACPConfiguration(
            ssh: sshRequest,
            hostPort: hostPort,
            deviceToken: token,
            connectionPreference: preference,
            direct: directConfiguration,
            pairedHostID: record.adaptorHostId
        )
        // 日志计时在真正创建客户端前开始，供 apply 里首次 online/offline 计算耗时。
        connectLogStartedAt = logStartedAt
        let newClient = RACPClient(configuration: configuration, confirmer: promptBroker)
        client = newClient
        advanceHostConnectionGeneration()
        cacheClientID = UUID()
        let generation = connectionGeneration
        invalidateCatalogLoads()
        session.bind(client: newClient, online: false, preserveView: preserveSessionView)
        await newClient.enableSessionChangeCoalescing()
        let stream = await newClient.start()
        guard self.client === newClient, connectionGeneration == generation else {
            connectLogStartedAt = nil
            PILog.debug(
                "Connection",
                "connect cancelled host=\(hostLabel) elapsedMs=\(Int(Date().timeIntervalSince(logStartedAt) * 1000))"
            )
            releaseHostKeyBroker(operationID)
            _ = await newClient.stopBestEffort(timeout: 1)
            return
        }
        updateTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            for await update in stream {
                await self?.apply(update, client: newClient, generation: generation)
            }
        }
        let statusStream = await newClient.statusStream()
        statusTask = Task { [weak self] in
            for await next in statusStream {
                guard let self, self.client === newClient, self.connectionGeneration == generation else {
                    return
                }
                self.connectionStatus = next
            }
        }
        PILog.debug(
            "Connection",
            "connect setup done host=\(hostLabel) elapsedMs=\(Int(Date().timeIntervalSince(logStartedAt) * 1000))"
        )
    }

    /// Starts a direct candidate while the old SSH client remains active and readable.
    /// Only a successful final C1 replay can atomically replace the active generation.
    func retryDirect(record requested: HostRecord) async {
        guard let record = prepareHostConnection(requested) else {
            lastError = "配对记录待恢复：请重新连接以重试保存。"
            return
        }
        // 日志：直连候选属于重连尝试，只记 debug。
        PILog.debug("Connection", "direct retry start host=\(record.id.uuidString.prefix(8))")
        let token = await CredentialReader.shared.deviceToken(hostID: record.id)
        let pin = await CredentialReader.shared.directTLSTrustPin(hostID: record.id)
        guard !Task.isCancelled else { return }
        guard client != nil, state.isOnline, connectionStatus.activeRoute == .ssh,
              !activeAdaptorInstalls.contains(record.id),
              candidateClient == nil, cacheHostID == record.id,
              let brokerID = connectionBrokerID, let promptBroker = brokers[brokerID],
              let token, token.hasPrefix("pdt2."),
              let endpointText = record.directEndpoint,
              let endpoint = URL(string: endpointText),
              let adaptorHostId = record.adaptorHostId,
              let pin,
              pin.hostId == adaptorHostId
        else {
            PILog.debug("Connection", "direct retry skipped host=\(record.id.uuidString.prefix(8)) reason=precondition")
            lastError = "direct candidate 缺少已验证 endpoint、pin、hostId 或活动 SSH 连接"
            return
        }
        lastError = nil
        let candidate = pin.client(endpoint: endpoint, token: token, confirmer: promptBroker)
        let candidateIntent = connectionIntentGeneration
        let expectedGeneration = connectionGeneration
        let preferenceRevision = directPreferenceRevisions[record.id, default: 0]
        candidateClient = candidate
        await candidate.enableSessionChangeCoalescing()
        let stream = await candidate.start()
        guard !Task.isCancelled,
              connectionIntentGeneration == candidateIntent,
              connectionGeneration == expectedGeneration,
              candidateClient === candidate
        else {
            if candidateClient === candidate { candidateClient = nil }
            _ = await candidate.stopBestEffort(timeout: 1)
            return
        }
        let task = Task<Void, Never> { [weak self] in
            await self?.runDirectCandidate(
                candidate,
                stream: stream,
                record: record,
                endpoint: endpointText,
                adaptorHostId: adaptorHostId,
                token: token,
                pin: pin,
                preferenceRevision: preferenceRevision,
                intent: candidateIntent,
                expectedGeneration: expectedGeneration
            )
        }
        candidateTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func portForConnection(hostID: UUID, intent: Int, probe: () async -> Int?) async -> Int? {
        let port = await probe()
        guard intent == connectionIntentGeneration, cacheHostID == hostID else { return nil }
        if port == nil {
            PILog.warn("Connection", "connect failed host=\(hostID.uuidString.prefix(8)) category=hostPortUnresolved")
            state = .offline(reason: "无法确定 PI-adaptor 端口：SSH 探测失败且未记录端口")
        }
        return port
    }

    func prepareHostConnection(_ requested: HostRecord) -> HostRecord? {
        if let onPrepareHostConnection { return onPrepareHostConnection(requested.id) }
        return requested
    }

    func runDirectCandidate(
        _ candidate: RACPClient,
        stream: AsyncStream<RACPClientUpdate>,
        record: HostRecord,
        endpoint: String,
        adaptorHostId: String,
        token: String?,
        pin: DirectTLSTrustPin?,
        preferenceRevision: Int,
        intent: Int,
        expectedGeneration: Int
    ) async {
        guard let oldClient = client else {
            _ = await candidate.stopBestEffort(timeout: 1)
            return
        }
        // Enable coalescing before reading events so busy sessions cannot hit the
        // 512-item `.updateBacklog` cliff while direct candidate promotion runs.
        await candidate.enableSessionChangeCoalescing()
        let oldGeneration = expectedGeneration
        let oldActiveGeneration = await oldClient.connectionStatus().activeGeneration
        var didInstallCandidate = false
        do {
            var reachedInitialOnline = false
            for await update in stream {
                if case .state(.online) = update {
                    reachedInitialOnline = true
                    break
                }
                if case .state(.offline(let reason)) = update {
                    let status = await candidate.connectionStatus()
                    if let failure = status.directFailure {
                        throw RACPConnectionError(category: failure.category)
                    }
                    throw RACPClientError.protocolMismatch(reason ?? "直连未能上线")
                }
                if case .state(.updateBacklog) = update { throw RACPClientError.notConnected }
            }
            func assertCandidateContext() throws {
                guard !Task.isCancelled, client === oldClient, candidateClient === candidate,
                      connectionGeneration == oldGeneration, connectionIntentGeneration == intent,
                      cacheHostID == record.id else { throw ConnectionLifecycleError.connectionChanged }
            }
            guard reachedInitialOnline else { throw ConnectionLifecycleError.connectionChanged }
            try assertCandidateContext()

            await oldClient.setPromotionFenced(true)
            let context = await oldClient.recoveryContext()
#if DEBUG
            if !skipCandidateRestoreForTesting {
                _ = try await candidate.restoreRecoveryContext(context)
            }
#else
            _ = try await candidate.restoreRecoveryContext(context)
#endif
            try assertCandidateContext()
            let candidateInfo = await candidate.info()
            try assertCandidateContext()
            let candidateStatusStream = await candidate.statusStream()
            try assertCandidateContext()
#if DEBUG
            await beforeOldStatusCheckForTesting?()
#endif
            guard let oldActiveGeneration,
                  let candidateStatus = await candidate.adoptSSHFallback(from: oldClient, generation: oldActiveGeneration)
            else { throw ConnectionLifecycleError.connectionChanged }
            let latestToken = await CredentialReader.shared.deviceToken(hostID: record.id)
            let latestPin = await CredentialReader.shared.directTLSTrustPin(hostID: record.id)
            try assertCandidateContext()
            guard !activeAdaptorInstalls.contains(record.id),
                  directPreferenceRevisions[record.id, default: 0] == preferenceRevision,
                  let current = prepareHostConnection(record),
                  current.directEndpoint == endpoint, current.adaptorHostId == adaptorHostId,
                  latestToken == token,
                  latestPin == pin else {
                throw ConnectionLifecycleError.connectionChanged
            }
            guard onDirectVerified?(record.id, endpoint, adaptorHostId) != false else {
                throw ConnectionPairingError.directPreferenceWriteFailed
            }

            // Atomic pointer exchange: no old-view mutation happened above.
            // Same-host SSH→Direct promotion advances transport promotion generation
            // without bumping `hostConnectionGeneration`, keeping WorkspaceStore intact.
            advanceTransportPromotionGeneration()
            let generation = connectionGeneration
            updateTask?.cancel()
            statusTask?.cancel()
            cacheClientID = UUID()
            client = candidate
            candidateClient = nil
            didInstallCandidate = true
            session.bind(client: candidate, online: true, preserveView: true)
            connectionStatus = candidateStatus
            info = candidateInfo
            state = .online
            activateTasks()
            // 日志：直连候选切换成功，属于重连尝试结果，只记 debug。
            PILog.debug("Connection", "direct retry promoted host=\(record.id.uuidString.prefix(8))")
#if DEBUG
            if candidatePostPromotionDelayForTesting > 0 {
                try? await Task.sleep(for: .milliseconds(Int(candidatePostPromotionDelayForTesting * 1000)))
            }
#endif
            guard !Task.isCancelled,
                  client === candidate,
                  connectionGeneration == generation,
                  connectionIntentGeneration == intent
            else { throw ConnectionLifecycleError.connectionChanged }
            _ = await oldClient.stopBestEffort(timeout: 1)
            guard !Task.isCancelled,
                  client === candidate,
                  connectionGeneration == generation,
                  connectionIntentGeneration == intent
            else { throw ConnectionLifecycleError.connectionChanged }
            updateTask = Task { [weak self] in
                guard !Task.isCancelled else { return }
                for await update in stream {
                    await self?.apply(update, client: candidate, generation: generation)
                }
            }
            statusTask = Task { [weak self] in
                for await next in candidateStatusStream {
                    guard let self, self.client === candidate, self.connectionGeneration == generation else {
                        return
                    }
                    self.connectionStatus = next
                }
            }
            scheduleHostCatalogRefresh(client: candidate, generation: generation)
            candidateTask = nil
        } catch {
            await oldClient.setPromotionFenced(false)
            if !didInstallCandidate {
                let previousStatus = await oldClient.connectionStatus()
                if client === oldClient,
                   connectionGeneration == oldGeneration,
                   connectionIntentGeneration == intent {
                    connectionStatus = previousStatus
                    switch previousStatus.phase {
                    case .online:
                        state = .online
                        session.bind(client: oldClient, online: true, preserveView: true)
                    case .reconnecting(_, let attempt, let delay):
                        state = .reconnecting(
                            attempt: attempt,
                            delay: delay,
                            reason: error.localizedDescription
                        )
                        session.bind(client: oldClient, online: false, preserveView: true)
                    default:
                        state = .offline(reason: error.localizedDescription)
                        session.bind(client: oldClient, online: false, preserveView: true)
                    }
                    lastError = ConnectionErrorText.describe(error)
                }
            } else {
                _ = await oldClient.stopBestEffort(timeout: 1)
            }
            _ = await candidate.stopBestEffort(timeout: 1)
            if candidateClient === candidate {
                candidateClient = nil
                candidateTask = nil
            }
        }
    }

    func disconnect() async {
        // 日志：主动断开的时间轴；只落 host UUID 前 8 位，不落凭证。
        let startedAt = Date()
        PILog.info("Connection", "disconnect start host=\(cacheHostID.map { String($0.uuidString.prefix(8)) } ?? "-")")
        connectionIntentGeneration &+= 1
        await disconnectCurrent(expectedIntent: connectionIntentGeneration)
        PILog.info(
            "Connection",
            "disconnect end host=\(cacheHostID.map { String($0.uuidString.prefix(8)) } ?? "-") elapsedMs=\(Int(Date().timeIntervalSince(startedAt) * 1000))"
        )
    }

    /// Only close the connection if the PI-adaptor that requested teardown is still active.
    /// A stale PI-adaptor action must never disconnect the connection installed by a newer switch.
    func disconnect(ifHostID expectedHostID: UUID, preserveSessionView: Bool = false) async {
        guard cacheHostID == expectedHostID else {
            PILog.debug(
                "Connection",
                "disconnect skipped host=\(expectedHostID.uuidString.prefix(8)) reason=hostChanged"
            )
            return
        }
        let startedAt = Date()
        PILog.info("Connection", "disconnect start host=\(expectedHostID.uuidString.prefix(8)) reason=adaptorRequest")
        connectionIntentGeneration &+= 1
        await disconnectCurrent(
            expectedIntent: connectionIntentGeneration,
            expectedHostID: expectedHostID,
            preserveSessionView: preserveSessionView
        )
        PILog.info(
            "Connection",
            "disconnect end host=\(expectedHostID.uuidString.prefix(8)) elapsedMs=\(Int(Date().timeIntervalSince(startedAt) * 1000))"
        )
    }

    func disconnectCurrent(
        expectedIntent: Int,
        expectedHostID: UUID? = nil,
        preserveSessionView: Bool = false
    ) async {
        let generation = connectionGeneration
        guard expectedIntent == connectionIntentGeneration,
              connectionGeneration == generation,
              expectedHostID == nil || cacheHostID == expectedHostID
        else { return }

        // 日志：断开后没有待完成的 connect 计时。
        connectLogStartedAt = nil

        // The caller already fenced connection intent, so candidates cannot promote
        // while the last valid draft/session writes drain under the outgoing lease.
        let needsOutgoingFlush = client != nil || candidateClient != nil || hasPendingCacheMutations
        if needsOutgoingFlush {
            await flushPendingCacheWrites()
        } else {
            PILog.debug("Cache", "disconnect flush skipped reason=cleanStart")
        }
        guard expectedIntent == connectionIntentGeneration,
              connectionGeneration == generation,
              expectedHostID == nil || cacheHostID == expectedHostID else { return }
        advanceHostConnectionGeneration()
        let invalidatedGeneration = connectionGeneration
        cacheClientID = UUID()
        invalidateCatalogLoads()
        updateTask?.cancel()
        updateTask = nil
        statusTask?.cancel()
        statusTask = nil
        candidateTask?.cancel()
        candidateTask = nil
        let oldCandidate = candidateClient
        candidateClient = nil
        let oldClient = client
        client = nil
        for broker in brokers.values { broker.cancel() }
        hostKeyPrompt = nil
        if let connectionBrokerID {
            brokers.removeValue(forKey: connectionBrokerID)
        }
        connectionBrokerID = nil
        session.bind(client: nil, online: false, preserveView: preserveSessionView)
        connectionStatus = ConnectionStatus()
        state = .offline(reason: nil)
        let candidateStop = Task {
            if let oldCandidate { _ = await oldCandidate.stopBestEffort(timeout: 1) }
        }
        let activeStop = Task {
            if let oldClient { _ = await oldClient.stopBestEffort(timeout: 1) }
        }

#if DEBUG
        if disconnectFlushDelayForTesting > 0 {
            try? await Task.sleep(for: .milliseconds(Int(disconnectFlushDelayForTesting * 1000)))
        }
#endif
        if needsOutgoingFlush || hasPendingCacheMutations { await flushPendingCacheWrites() }
        if expectedIntent == connectionIntentGeneration,
           connectionGeneration == invalidatedGeneration {
            projects = []
            sessions = []
            info = nil
            hasLoadedCatalog = false
            catalogError = nil
        }
        _ = await candidateStop.value
        _ = await activeStop.value
    }

    func notifyOnlineWaitersIfNeeded() {
        guard state.isOnline, !onlineWaiters.isEmpty else { return }
        let waiters = onlineWaiters
        onlineWaiters.removeAll()
        for waiter in waiters.values {
            waiter.resume(returning: true)
        }
    }

    func waitUntilOnline(timeout: TimeInterval = 30) async -> Bool {
        if let fixtureResult = fixtureOnlineResult() { return fixtureResult }
        if state.isOnline { return true }
        guard !Task.isCancelled, timeout > 0 else { return false }
        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if self.state.isOnline || Task.isCancelled {
                    continuation.resume(returning: self.state.isOnline)
                    return
                }
                self.onlineWaiters[waiterID] = continuation
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(timeout))
                    guard let self, let waiter = self.onlineWaiters.removeValue(forKey: waiterID) else { return }
                    waiter.resume(returning: self.state.isOnline)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let waiter = self.onlineWaiters.removeValue(forKey: waiterID) else { return }
                waiter.resume(returning: false)
            }
        }
    }

    /// 回到前台时先做一次短预算的认证往返，确认「看起来在线」的隧道真的还能收发。
    ///
    /// iOS 挂起进程不会主动改写 `state`，但 socket 可能已被系统回收或网络切换打断。
    /// 只等 10s 心跳 + 5s 超时 ×2，用户会在「在线」界面下卡住半分钟才看到断开重连；
    /// 探测失败时调用方应立即重建连接。
    func verifyConnectionLiveness(timeout: TimeInterval = 4) async -> Bool {
        if let liveness = fixtureOnlineResult() { return liveness }
        guard state.isOnline, let client else { return false }
        do {
            try await client.ping(timeout: timeout)
            return true
        } catch {
            return false
        }
    }

    // MARK: - 主机指纹确认

    func respondHostKey(_ confirmation: HostKeyConfirmation, operationID: UUID) {
        guard let prompt = hostKeyPrompt,
              prompt.operationID == operationID,
              let broker = brokers[prompt.operationID]
        else { return }
        if confirmation == .trust, prompt.status == .firstUse {
            // 首次固定：必须先成功写入 Keychain，才能记录 pinned 审计并放行本次
            // 握手。写入失败却继续 trust 会让用户误以为指纹已固定，下次仍按首次
            // 连接处理，也失去 TOFU 的实际保护。
            guard KeychainStore.saveHostKey(prompt.key, account: prompt.account) else {
                hostKeyPrompt = nil
                lastError = "无法保存主机指纹，已拒绝本次连接；请检查设备锁与签名后重试"
                broker.respond(.reject)
                return
            }
            HostKeyAuditLog.append(
                HostKeyAuditEvent(
                    kind: .pinned,
                    hostAddress: prompt.address,
                    fingerprint: prompt.key.fingerprint
                )
            )
        }
        // DEF-R4-004：`.changed` 态 UI 不提供「信任」入口；即便收到 trust 也强制拒绝（AC-02.2），
        // 并补记 mismatchRejected 审计事件（AC-02.3）。
        if case .changed(let pinned) = prompt.status {
            HostKeyAuditLog.append(
                HostKeyAuditEvent(
                    kind: .mismatchRejected,
                    hostAddress: prompt.address,
                    fingerprint: prompt.key.fingerprint,
                    previousFingerprint: pinned.fingerprint
                )
            )
            hostKeyPrompt = nil
            broker.respond(.reject)
            return
        }
        hostKeyPrompt = nil
        broker.respond(confirmation)
    }

    /// AC-02.3 的两步操作第一步：显式移除旧指纹（第二步是重新连接并确认新指纹）。
    func removeHostKeyPin(account: String, address: String, previousFingerprint: String?) {
        KeychainStore.deleteHostKey(account: account)
        HostKeyAuditLog.append(
            HostKeyAuditEvent(
                kind: .pinRemoved,
                hostAddress: address,
                fingerprint: previousFingerprint ?? "",
                previousFingerprint: previousFingerprint
            )
        )
    }

    // MARK: - 更新流

    func apply(
        _ update: RACPClientUpdate,
        client: RACPClient,
        generation: Int
    ) async {
        guard self.client === client, connectionGeneration == generation else { return }
        switch update {
        case .state(let newState):
            let sanitizedState = Self.sanitizedForDisplay(newState)
            let needsCatalog = sanitizedState.isOnline && !catalogSnapshotDuringRestore
            if needsCatalog { startCatalogRefresh() }
            state = sanitizedState
            session.setOnline(sanitizedState.isOnline)
            if !sanitizedState.isOnline { legacySessionListActivity = nil }
            // 日志：连接时间轴。成功/失败带耗时与稳定分类；重连尝试只记 debug，避免刷屏。
            switch sanitizedState {
            case .online:
                if let startedAt = connectLogStartedAt {
                    connectLogStartedAt = nil
                    PILog.info(
                        "Connection",
                        "connect ok host=\(cacheHostID.map { String($0.uuidString.prefix(8)) } ?? "-") route=\(connectionStatus.activeRoute?.rawValue ?? "-") elapsedMs=\(Int(Date().timeIntervalSince(startedAt) * 1000))"
                    )
                }
            case .offline(let reason):
                let hostLabel = cacheHostID.map { String($0.uuidString.prefix(8)) } ?? "-"
                if let startedAt = connectLogStartedAt {
                    connectLogStartedAt = nil
                    PILog.warn(
                        "Connection",
                        "connect failed host=\(hostLabel) category=\(ConnectionFailureClassifier.classify(message: reason).rawValue) elapsedMs=\(Int(Date().timeIntervalSince(startedAt) * 1000))"
                    )
                } else {
                    PILog.warn(
                        "Connection",
                        "tunnel offline host=\(hostLabel) category=\(ConnectionFailureClassifier.classify(message: reason).rawValue)"
                    )
                }
            case .reconnecting(let attempt, let delay, let reason):
                PILog.debug(
                    "Connection",
                    "reconnect attempt=\(attempt) delayMs=\(Int(delay * 1000)) host=\(cacheHostID.map { String($0.uuidString.prefix(8)) } ?? "-") category=\(ConnectionFailureClassifier.classify(message: reason).rawValue)"
                )
            default:
                break
            }
            if sanitizedState.isOnline {
                activateTasks()
                // 新连接已经完成握手 + 身份验证：上一轮退避期间留下的「离线/通道已关闭」
                // 不能再挂在「最近一次错误」里，否则界面显示在线却同时报离线，用户会以为
                // 连接建立后立刻断开。真正的失败会在后续 refresh 或下一次状态变化时重新写入。
                lastError = nil
                catalogSnapshotDuringRestore = false
                await session.refreshView(source: "connectionOnline")
                guard self.client === client, connectionGeneration == generation else { return }
                updateLegacySessionActivity()
                scheduleCacheSessionState()
            } else {
                tasks.cancelSync()
                cancelHostCatalogRefresh()
                if let stage = catalogLoadStage {
                    let phase = stage == .projects ? "服务器项目" : "会话目录"
                    let detail = sanitizedState.detail ?? "连接已中断，请重试。"
                    catalogError = "读取\(phase)失败。\(detail)"
                }
                invalidateCatalogLoads()
            }
        case .ready(let serverInfo):
            info = serverInfo
            if state.isOnline { activateTasks() }
        case .hostCatalogLoading(let stage):
            if !state.isOnline {
                if stage == .projects { catalogActivityDuringLoad.removeAll(keepingCapacity: true) }
                catalogLoadStage = stage
            }
        case .hostSnapshot(let remoteProjects, let remoteSessions):
            catalogRefreshedAt = .now
            projects = remoteProjects
            sessions = sessionsMergingActivity(remoteSessions)
            catalogActivityDuringLoad.removeAll(keepingCapacity: true)
            hasLoadedCatalog = true
            catalogError = nil
            if !state.isOnline {
                catalogLoadStage = nil
                catalogSnapshotDuringRestore = true
            }
            reconcileOfflineCache(with: remoteSessions)
        case .hostChanged(let change):
            if change.reason == .sessionActivityChanged {
                applySessionActivity(change)
                refreshTaskActivity(change)
                if let sessionID = change.sessionId,
                   session.attachedSessionId?.utf8.elementsEqual(sessionID.utf8) == true,
                   session.isTurnRunning,
                   let payload = change.payload.value(at: ["payload"]),
                   let activity = try? RACPSessionActivity.decoded(from: payload),
                   activity.status == .idle,
                   activity.activeTurnId == nil {
                    Task { @MainActor [weak self] in
                        guard let self, self.client === client, self.connectionGeneration == generation else { return }
                        await self.session.reconcileTurnStatusWithServer(source: "hostIdleActivity")
                    }
                }
                return
            }
            let entities = change.changedEntities
            let resync = change.reason != .catalogChanged
            if resync || entities.contains("providers") {
                session.modelAvailabilityCheck = nil
                providerCatalogGeneration &+= 1
                workspaceChanges.send(WorkspaceRefreshEvent(scope: .boardAndModels, projectID: nil))
            } else if entities.contains("workspace") {
                workspaceChanges.send(WorkspaceRefreshEvent(scope: .board, projectID: change.changedProjectId))
            }
            if resync || entities.contains("workspace") { scheduleBotsUsageSync() }
            if resync || entities.contains("workspace") || entities.contains("projects") {
                workspaceInbox.refresh(self)
            }
            if !resync, !entities.isEmpty, entities.isSubset(of: ["workspace", "providers"]) { return }
            scheduleTaskSync()
            if state.isOnline {
                catalogRefreshedAt = nil
                scheduleHostCatalogRefresh(client: client, generation: generation)
            } else if change.reason != .replayIncomplete {
                catalogSnapshotDuringRestore = false
                catalogRefreshedAt = nil
            }
        case .sessionChanged:
            guard let receipt = await client.beginSessionChangeConsumption() else { return }
            await session.refreshView(source: "sessionEvent")
            if self.client === client, connectionGeneration == generation {
                updateLegacySessionActivity()
                scheduleCacheSessionState()
            }
            await client.finishSessionChangeConsumption(receipt)
        case .event(let event):
            if ["turn.completed", "turn.failed", "turn.interrupted"].contains(event.kind) {
                await recordTerminalUsage(event)
                guard self.client === client, connectionGeneration == generation else { return }
            }
            if let kind = event.kind, ["turn.completed", "turn.failed", "turn.interrupted", "turn.canceled", "turn.cancelled"].contains(kind) {
                sessionCacheImmediateOnNextSave = true
            }
            if let kind = event.kind, kind.hasPrefix("approval.") || ["turn.started", "turn.completed", "turn.failed", "turn.canceled", "turn.interrupted"].contains(kind) {
                scheduleTaskSync()
            }
            if let hostID = cacheHostID { catalog.recordTask(event, hostID: hostID) }
#if DEBUG
            if SessionController.observesUITestTurnOutcome,
               ["turn.completed", "turn.failed", "turn.interrupted", "turn.canceled"].contains(event.kind),
               let turn = event.payload.value(at: ["payload", "turn"]),
               let outcome = try? RACPTurnRef.decoded(from: turn),
               outcome.sessionId == session.attachedSessionId {
                uiTestTerminalTurn = outcome
            }
#endif
        case .workspaceEvent(let wsEvent):
            workspaceStreamEvents.send(wsEvent)
            switch wsEvent {
            case .approvalRequested, .approvalResolved:
                workspaceInbox.refresh(self)
            case .runUpdated(let update):
                if !["running", "planning"].contains(update.status) {
                    workspaceInbox.refresh(self)
                }
                if ["completed", "accepted", "canceled", "failed"].contains(update.status) {
                    scheduleBotsUsageSync()
                }
            case .actorStarted, .actorDelta, .actorTool, .actorCompleted:
                break
            }
        case .error(let code, _):
            lastError = ConnectionFailureClassifier.userMessage(forRACPCode: code)
        }
    }

    static func sanitizedForDisplay(_ state: RACPTunnelState) -> RACPTunnelState {
        switch state {
        case .offline(let reason):
            return .offline(reason: reason.map {
                ConnectionFailureClassifier.classify(message: $0).userMessage
            })
        case .reconnecting(let attempt, let delay, let reason):
            return .reconnecting(
                attempt: attempt,
                delay: delay,
                reason: ConnectionFailureClassifier.classify(message: reason).userMessage
            )
        default:
            return state
        }
    }

    // MARK: - 撤销本机配对（AC-03.1）

    enum DeviceRevocation {
        case confirmed
        case unconfirmed(String)
    }

    /// 用 `connection/pair` 保存下来的 `deviceId` 调 v2 `connection/revoke`。
    ///
    /// 只有服务器确认 `revoked == true` 才算撤销成功；离线、缺设备 ID、服务器拒绝都要如实报告，
    /// 不能因为「本机已删掉凭证」就当成服务器侧已撤销。
    ///
    /// DEF-R4-003：撤销动作与隧道状态更新存在竞态——界面显示在线时，`state`/`client`
    /// 可能正处于断开重建的中间快照。这里先等待一次稳定在线再重判，
    /// 并把「正在重连的竞态」与「真离线」两种文案区分开。
    func revokeThisDevice(host: HostRecord) async -> DeviceRevocation {
        guard cacheHostID == host.id else {
            return .unconfirmed("目标服务器不是当前连接：未发送撤销请求")
        }
        if fixtureRevokeDeviceMessageIfApplicable() != nil {
            return .confirmed
        }
        guard let deviceId = KeychainStore.loadDeviceId(hostID: host.id) else {
            return .unconfirmed("本机没有保存的 deviceId：无法向服务器撤销，本机凭证尚未改动")
        }
        var activeClient = client
        if activeClient == nil || !state.isOnline {
            // 可能是断开重建的窗口期：给一次短暂等待，避免把竞态误报成离线。
            _ = await waitUntilOnline(timeout: 3)
            activeClient = client
        }
        guard cacheHostID == host.id, let activeClient, state.isOnline,
              KeychainStore.loadDeviceId(hostID: host.id) == deviceId else {
            if isTransientDisconnect {
                return .unconfirmed("正在重新连接服务器：请稍后重试撤销，本机凭证尚未改动")
            }
            return .unconfirmed("当前处于离线状态：恢复手机网络或 VPN 后再试。")
        }
        do {
            let revoked = try await activeClient.revokeDevice(deviceId: deviceId)
            return revoked
                ? .confirmed
                : .unconfirmed("服务器返回未撤销（设备可能早已被撤销）")
        } catch {
            // 连接在响应到达前断开时，离线文案会误导用户：请求可能已经生效
            // （host 撤销成功会主动关闭设备连接），此时再「恢复网络后重试」只会
            // 得到 revoked=false。如实报告「未确认」，保留本机凭证。
            if Self.isUnconfirmedRevokeError(error) {
                return .unconfirmed(Self.deviceRevokeUnconfirmedMessage)
            }
            return .unconfirmed("撤销失败：\(ConnectionErrorText.describe(error))")
        }
    }

    /// 请求已发出、但连接在服务器回执前中断；这类失败无法从本机判断撤销结果。
    static func isUnconfirmedRevokeError(_ error: Error) -> Bool {
        if let error = error as? RACPClientError {
            switch error {
            case .notConnected, .timedOut:
                return true
            case .protocolMismatch, .server, .malformedFrame:
                return false
            }
        }
        if let error = error as? RACPWebSocketError {
            return error == .closed
        }
        if let error = error as? SSHTransportError {
            switch error {
            case .channelClosed, .closedByPeer:
                return true
            default:
                return false
            }
        }
        return false
    }

    /// 无本地原因的离线 = 链路抖动/重连窗口，而不是「未配对/缺凭证」这类稳定离线。
    /// 连接中（connecting/authenticating/handshaking）同样属于链路侧状态。
    var isTransientDisconnect: Bool {
        switch state {
        case .updateBacklog: return false
        case .offline(let reason):
            return reason == nil
        default:
            return true
        }
    }
}
