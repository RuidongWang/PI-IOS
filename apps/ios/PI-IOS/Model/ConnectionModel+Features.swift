import Foundation
import UIKit
import Combine
import PIiOSCore
import PIiOSNet


extension ConnectionModel {
    // MARK: - 模型服务

    /// Ad-hoc discovery uses only the active host-bound RACP client. The temporary
    /// API key is confined to that request payload and never enters SSH argv/logs.
    func discoverModels(
        record: HostRecord,
        baseURL: String,
        apiKey: String,
        protocol wireProtocol: String? = nil
    ) async throws -> [DiscoveredModel] {
        guard cacheHostID == record.id, state.isOnline, let client else {
            throw RACPClientError.notConnected
        }
        guard info?.supports(.providerDiscovery) == true else {
            throw RACPClientError.server(
                code: .capabilityUnavailable,
                message: "PI-adaptor 未声明 providerDiscovery 能力"
            )
        }
        PILog.debug(
            "Model",
            "provider/discover protocol=\(wireProtocol ?? "-") apiKey=present"
        )
        return try await RemoteProviderOperations.discoverModels(
            client: client,
            requestURL: baseURL,
            apiKey: apiKey,
            protocol: wireProtocol,
            timeout: RemoteProviderOperations.userVisibleTimeout
        )
    }

    func importProvider(
        record: HostRecord,
        payload: Data
    ) async throws -> ProviderImportReceipt {
        guard cacheHostID == record.id,
              state.isOnline,
              let client
        else { throw RACPClientError.notConnected }
        let payload = try ProviderImportEncoder.decode(payload)
        // 排查「配置的 provider 传给服务器了，key 有没有一起上传」：只记有无，
        // 不记明文、不记完整载荷。api_key 服务缺 key 时服务器会拒绝，这里先留痕。
        var keyState = "not-required"
        for entry in payload.providers where entry.input.authKind != "none" {
            guard entry.input.secretValue?.isEmpty == false else {
                keyState = "missing/partial"
                break
            }
            keyState = "present"
        }
        PILog.info(
            "Model",
            "provider/create providers=\(payload.providers.count) key=\(keyState)"
                + " default=\(payload.defaultModel?.modelId ?? "-")"
        )
        return try await RemoteProviderOperations.importProviders(
            client: client,
            payload: payload,
            timeout: RemoteProviderOperations.userVisibleTimeout
        )
    }

    // MARK: - PI-adaptor v2 additive features

    private func onlineClient() throws -> RACPClient {
        guard let client, state.isOnline else { throw RACPClientError.notConnected }
        return client
    }

    private func writeContext(_ operation: String) -> JSONValue {
        .object([
            "requestId": .string("req_\(UUID().uuidString)"),
            "idempotencyKey": .string("\(operation)_\(UUID().uuidString)")
        ])
    }

    struct AdaptorV2SkillList: Decodable {
        var skills: [RACPV2Skill]
    }

    struct AdaptorV2SkillEnvelope: Decodable {
        var skill: RACPV2Skill
    }

    struct AdaptorV2DeleteEnvelope: Decodable {
        var deleted: Bool
    }

    struct AdaptorV2ProviderList: Decodable {
        var providers: [RACPV2Provider]
    }

    struct AdaptorV2ProviderEnvelope: Decodable {
        var provider: RACPV2Provider
    }

    /// Reconnects on the same client must invalidate the previous check, even
    /// when SwiftUI renders only after the connection is already back online.
    var modelAvailabilityContextKey: [Data]? {
        guard state.isOnline, !session.isAttaching, session.openingSessionID == nil,
              let sessionID = session.attachedSessionId else { return nil }
        return [
            String(connectionGeneration),
            String(onlineGeneration),
            String(providerCatalogGeneration),
            String(session.attachmentSelectionGeneration),
            sessionID,
            session.selectedBindingKey,
        ].map { Data($0.utf8) }
    }

    /// v2 equivalent of the legacy SSL `provider-binding-status` probe: read the
    /// session's pinned provider/model, then verify it against the PI-adaptor store.
    func adaptorV2BindingStatus(sessionId: String) async throws -> ProviderBindingStatus {
        if let fixtureStatus = fixtureAdaptorV2BindingStatusResult(sessionId: sessionId) {
            return fixtureStatus
        }
        switch try await RemoteProviderOperations.bindingStatus(client: onlineClient(), sessionId: sessionId) {
        case .success(let status):
            return status
        case .failure(let failure):
            switch failure {
            case .timeout:
                throw RACPClientError.timedOut(failure.displayMessage)
            case .adminUnavailable:
                throw RACPClientError.notConnected
            case .invalidRequest:
                throw RACPClientError.server(code: .invalidArgument, message: failure.displayMessage)
            case .payloadTooLarge:
                throw RACPClientError.server(code: .payloadTooLarge, message: failure.displayMessage)
            case .conflict:
                throw RACPClientError.server(code: .conflict, message: failure.displayMessage)
            case .adminBusy:
                throw RACPClientError.server(code: .agentBusy, message: failure.displayMessage)
            default:
                throw RACPClientError.server(
                    code: RACPErrorCode(raw: failure.rawValue),
                    message: failure.displayMessage
                )
            }
        case .unparseable(let reason):
            throw RACPClientError.malformedFrame(reason)
        }
    }

    func listAdaptorSkills() async throws -> [RACPV2Skill] {
        let client = try onlineClient()
        let result: AdaptorV2SkillList = try await client.request(.skillList, params: .object([:]))
        return result.skills
    }

    func installAdaptorSkill(source: JSONValue, replace: Bool = false) async throws -> RACPV2Skill {
        let client = try onlineClient()
        let result: AdaptorV2SkillEnvelope = try await client.request(
            .skillInstall,
            params: .object([
                "source": source,
                "replace": .bool(replace),
                "context": writeContext("skill_install")
            ])
        )
        return result.skill
    }

    func deleteAdaptorSkill(id: String) async throws {
        let client = try onlineClient()
        let _: AdaptorV2DeleteEnvelope = try await client.request(
            .skillDelete,
            params: .object([
                "skillId": .string(id),
                "confirmSkillId": .string(id),
                "context": writeContext("skill_delete")
            ])
        )
    }

    /// 让服务器上的 AI 根据首条指令生成会话标题。
    func suggestSessionTitle(
        sessionId: String,
        instruction: String,
        providerId: String,
        modelId: String,
        apiKey: String?,
        providerBinding: RACPProviderKeyBinding?,
        thinkingLevel: String?
    ) async throws -> String {
        try await onlineClient().suggestSessionTitle(
            sessionId: sessionId,
            instruction: instruction,
            providerId: providerId,
            modelId: modelId,
            apiKey: apiKey,
            providerBinding: providerBinding,
            thinkingLevel: thinkingLevel
        )
    }

    /// 把会话标题写回服务器，保证其他客户端看到同一个名字。
    func renameSession(sessionId: String, title: String) async throws -> RACPSessionSummary {
        try await onlineClient().renameSession(sessionId: sessionId, title: title)
    }

    func listAdaptorProviders() async throws -> [RACPV2Provider] {
        let client = try onlineClient()
        let result: AdaptorV2ProviderList = try await client.request(.providerList, params: .object([:]))
        return result.providers
    }

    func projectFiles(projectID: String, query: String = "") async throws -> RACPProjectFiles {
        if let activeClient, state.isOnline {
            return try await activeClient.projectFiles(projectID: projectID, query: query)
        }
#if DEBUG
        if let fixtureFiles = try fixtureProjectFilesIfApplicable(projectID: projectID, query: query) {
            return fixtureFiles
        }
#endif
        throw RACPClientError.notConnected
    }

    func createAdaptorProvider(
        name: String,
        baseURL: String,
        apiKey: String,
        modelID: String
    ) async throws -> RACPV2Provider {
        let client = try onlineClient()
        let model = ProviderModelSpec(id: modelID, contextWindow: 128_000, maxTokens: 16_384, thinkingLevels: [])
        let result: AdaptorV2ProviderEnvelope = try await client.request(
            .providerCreate,
            params: .object([
                "provider": .object([
                    "name": .string(name),
                    "vendorKey": .string("v2-\(UUID().uuidString)"),
                    "type": .string("openai_compatible"),
                    "protocol": .string("openai-completions"),
                    "baseUrl": .string(baseURL),
                    "authKind": .string("api_key"),
                    "apiKey": .string(apiKey),
                    "models": .array([ProviderUpdateComposer.modelJSON(model)])
                ]),
                "context": writeContext("provider_create")
            ])
        )
        return result.provider
    }

    /// 完整替换已配置 Provider 的模型列表。
    ///
    /// 密钥语义：缺省表示「本次不改」，请求里省略 `apiKey`；服务器不落盘任何密钥，
    /// 发送时由 `turn/start` 另带本机 Keychain 明文。客户端只在用户确实改过密钥
    /// 时把新值随本次请求上传（服务器仅校验后丢弃），不把它当作长期保存。
    func updateAdaptorProvider(
        id: String,
        input: ProviderUpdateInput
    ) async throws -> RACPV2Provider {
        if let updated = try fixtureUpdateAdaptorProviderIfApplicable(id: id, input: input) {
            return updated
        }
        let client = try onlineClient()
        guard let existing = try await listAdaptorProviders().first(where: { $0.id == id }) else {
            throw RACPClientError.server(code: .notFound, message: "模型服务不存在")
        }
        let composition = ProviderUpdateComposer.compose(existing: existing, input: input)
        guard composition.isValid else {
            throw ProviderImportValidationFailure(issues: composition.issues)
        }
        logProviderUpdate(id: id, composition: composition)
        let result: AdaptorV2ProviderEnvelope = try await client.request(
            .providerUpdate,
            params: .object([
                "providerId": .string(id),
                "provider": composition.fields,
                "context": writeContext("provider_update")
            ])
        )
        return result.provider
    }

    /// 只记 `apiKey` 是「省略」还是「本次替换」，不记明文：用于回答
    /// 「provider 配置上传了，key 是否同步上传」这类排查，且满足日志不落密钥。
    func logProviderUpdate(id: String, composition: ProviderUpdateComposition) {
        PILog.info(
            "Model",
            "provider/update id=\(String(id.prefix(8)))"
                + " apiKey=\(composition.input.apiKey == nil ? "unchanged(omitted)" : "replacement(uploaded)")"
                + " models=\(composition.input.models.count)"
        )
    }

    /// 保留旧“编辑首项模型 ID”的辅助入口；主模型服务使用完整列表更新。

    func updateAdaptorProvider(
        id: String,
        name: String,
        baseURL: String,
        apiKey: String?,
        modelID: String
    ) async throws -> RACPV2Provider {
        guard let existing = try await listAdaptorProviders().first(where: { $0.id == id }) else {
            throw RACPClientError.server(code: .notFound, message: "模型服务不存在")
        }
        let models = existing.models.enumerated().map { index, model in
            var spec = ProviderUpdateComposer.modelSpec(model)
            if index == 0 && !modelID.isEmpty && !model.id.utf8.elementsEqual(modelID.utf8) {
                spec.id = modelID
                spec.alias = modelID
            } else {
                spec.alias = model.displayName
            }
            return spec
        }
        return try await updateAdaptorProvider(
            id: id,
            input: ProviderUpdateInput(
                name: name, baseURL: baseURL, apiKey: apiKey, models: models,
                defaultModelID: models.first?.id
            )
        )
    }

    func deleteAdaptorProvider(id: String) async throws {
        let client = try onlineClient()
        let _: AdaptorV2DeleteEnvelope = try await client.request(
            .providerDelete,
            params: .object([
                "providerId": .string(id),
                "confirmProviderId": .string(id),
                "context": writeContext("provider_delete")
            ])
        )
    }

    func adaptorUnitSnapshot(record: HostRecord) async throws -> AdaptorUnitSnapshot {
        if let snapshot = try fixtureAdaptorUnitSnapshotIfApplicable() {
            return snapshot
        }
        let connection = try await connectSSH(record: record)
        defer { releaseHostKeyBroker(connection.operationID) }
        let result: SSHExecResult
        do {
            result = try await connection.transport.exec(
                "systemctl --user show pi-adaptor.service --property=LoadState,ActiveState,UnitFileState",
                timeout: 15
            )
        } catch {
            await connection.transport.close()
            throw error
        }
        await connection.transport.close()
        guard result.exitStatus == 0 else {
            throw AdaptorUnitProbeError.commandFailed(result.stderrText)
        }
        do {
            return try AdaptorUnitSnapshotParser.parse(result.stdoutText)
        } catch {
            throw RACPClientError.malformedFrame(error.localizedDescription)
        }
    }

    func makeHostKeyBroker(
        account: String,
        address: String
    ) -> (UUID, HostKeyPromptBroker) {
        for (id, broker) in brokers {
            if id == connectionBrokerID {
                broker.respond(.reject)
            } else {
                broker.cancel()
            }
        }
        hostKeyPrompt = nil
        let operationID = UUID()
        let broker = HostKeyPromptBroker(
            operationID: operationID,
            account: account,
            address: address,
            onPrompt: { [weak self] prompt in
                Task { @MainActor in
                    guard let self,
                          self.brokers[operationID]?.isCancelled == false
                    else { return }
                    self.hostKeyPrompt = prompt
                }
            }
        )
        brokers[operationID] = broker
        return (operationID, broker)
    }

    /// Resolve the loopback RACP port to tunnel to.
    ///
    /// Requirement: the user must not configure a host port. Prefer a recorded
    /// value, otherwise discover it over SSH (see `HostPortResolver`). Returns
    /// nil when the value cannot be determined so the caller reports an explicit
    /// offline reason rather than silently tunneling to a guessed port — a guess
    /// could reach a different PI-adaptor sharing the machine.
    func resolveHostPort(
        record: HostRecord,
        credential: SSHCredential,
        account: String,
        pinned: SSHHostKey?
    ) async -> Int? {
        if let port = record.hostPort, (1...65_535).contains(port) {
            return port
        }
        let (operationID, promptBroker) = makeHostKeyBroker(account: account, address: record.address)
        defer { releaseHostKeyBroker(operationID) }
        do {
            let transport = try await SSHTransport.connect(
                record.sshRequest(credential: credential, pinned: pinned),
                confirmer: promptBroker,
                timeout: 15
            )
            do {
                let result = try await transport.exec(HostPortResolver.probeCommand, timeout: 15)
                await transport.close()
                if let port = HostPortResolver.resolve(stdout: result.stdoutText) {
                    onResolvedHostPort?(record.id, port)
                    return port
                }
            } catch {
                // exec 失败也必须关闭已建立的 SSH 连接，否则反复探测会累积通道。
                await transport.close()
                return nil
            }
        } catch {
            return nil
        }
        return nil
    }

    func releaseHostKeyBroker(_ operationID: UUID) {
        brokers.removeValue(forKey: operationID)
        if connectionBrokerID == operationID {
            connectionBrokerID = nil
        }
        if hostKeyPrompt?.operationID == operationID {
            hostKeyPrompt = nil
        }
    }

    func connectSSH(
        record: HostRecord
    ) async throws -> (transport: SSHTransport, operationID: UUID, account: String) {
        let account = record.sshAccount
        guard let (credential, pinned) = await CredentialReader.shared.sshCredentials(account: account) else {
            throw ConnectionPairingError.missingCredential
        }
        try Task.checkCancellation()
        let (operationID, promptBroker) = makeHostKeyBroker(
            account: account,
            address: record.address
        )
        do {
            let transport = try await SSHTransport.connect(
                record.sshRequest(credential: credential, pinned: pinned),
                confirmer: promptBroker,
                timeout: 20
            )
            return (transport, operationID, account)
        } catch {
            releaseHostKeyBroker(operationID)
            throw error
        }
    }

}
