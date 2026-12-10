import Foundation
import XCTest
import PIiOSCore
@testable import PIiOSNet

final class RealProviderImportTests: XCTestCase {
    func testProviderImportUsesRACPV2AgainstIsolatedHost() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let host = env["PI_SSH_HOST"],
              let user = env["PI_SSH_USER"],
              let keyPath = env["PI_SSH_KEY"],
              let hostPortValue = env["PI_PROVIDER_V2_HOST_PORT"],
              let hostPort = Int(hostPortValue),
              let deviceToken = env["PI_PROVIDER_V2_DEVICE_TOKEN"],
              let baseURL = env["PI_PROVIDER_IMPORT_BASE_URL"],
              let secret = env["PI_PROVIDER_IMPORT_KEY"]
        else {
            throw XCTSkip("未配置隔离 RACP v2 provider-import 环境")
        }
        let key = try String(contentsOfFile: keyPath, encoding: .utf8)
        let client = RACPClient(
            configuration: RACPConfiguration(
                ssh: SSHConnectionRequest(
                    host: host,
                    port: Int(env["PI_SSH_PORT"] ?? "22") ?? 22,
                    username: user,
                    credential: .privateKey(openSSHText: key, passphrase: nil),
                    pinnedHostKey: nil
                ),
                hostPort: hostPort,
                deviceToken: deviceToken
            ),
            confirmer: TestHostKeyPolicy()
        )
        await startAndWaitForOnline(client)
        defer { Task { await client.stopBestEffort(timeout: 2) } }

        // 每次运行用唯一模型 id：载荷一变，sourceId 与幂等键都变，
        // 服务端 24 小时幂等表里不会残留上一次的回执，测试可以反复跑。
        let runID = String(UUID().uuidString.prefix(8))
        let testModelID = "test-model-\(runID)"
        let plainModelID = "plain-model-\(runID)"

        let input = ProviderCreateInput(
            name: "PI iOS Import Test",
            vendorKey: "custom",
            type: "openai_compatible",
            protocol: "openai_compatible",
            authKind: "api_key_and_base_url",
            baseUrl: baseURL,
            models: [
                ProviderModelSpec(
                    id: testModelID,
                    contextWindow: 128_000,
                    maxTokens: 8_192,
                    thinkingLevels: ["off", "medium", "high"]
                ),
                ProviderModelSpec(
                    id: plainModelID,
                    contextWindow: 128_000,
                    maxTokens: 8_192,
                    thinkingLevels: []
                ),
            ],
            secretValue: secret,
            apiStyle: "chat_completions",
            defaultModelId: plainModelID
        )
        let payload = ProviderImportPayload.make(
            inputs: [input],
            defaultSelection: ProviderImportDefaultSelection(
                providerIndex: 0,
                modelId: plainModelID
            )
        )
        let receipt = try await RemoteProviderOperations.importProviders(
            client: client,
            payload: payload
        )
        guard case .success(let success) = receipt else {
            return XCTFail("导入失败：\(receipt)")
        }
        XCTAssertEqual(success.imported.count, 1)
        let providerID = success.imported[0].providerId
        XCTAssertFalse(providerID.isEmpty)

        // 回执必须和服务器上的真实记录对得上：ID 存在、模型一致。
        let listed = try await listProviders(client)
        let serverProvider = try XCTUnwrap(
            listed.first { $0.id == providerID },
            "回执里的 providerId 在服务端不存在：\(providerID)"
        )
        XCTAssertEqual(
            Set(serverProvider.models.map(\.id)),
            [testModelID, plainModelID]
        )
        XCTAssertEqual(serverProvider.baseUrl, baseURL)
        // 默认项由服务端状态决定（共享主机上已有别的 provider 时新导入项不是默认项），
        // 客户端回执必须与服务器一致，不能假定「导入即默认」。
        let serverDefault = listed.first { $0.isDefault }
        XCTAssertEqual(success.defaultSet, serverDefault?.id == providerID)

        // Clean up every provider this opt-in test created on the real host.
        for imported in success.imported {
            _ = try? await RemoteProviderOperations.removeProvider(
                client: client,
                providerId: imported.providerId
            )
        }
    }

    private struct ProviderListEnvelope: Decodable, Sendable {
        var providers: [RACPV2Provider]
    }

    private func listProviders(_ client: RACPClient) async throws -> [RACPV2Provider] {
        let envelope: ProviderListEnvelope = try await client.request(
            .providerList,
            params: .object([:]),
            timeout: 20
        )
        return envelope.providers
    }

    private func startAndWaitForOnline(_ client: RACPClient) async {
        // `.ready` 只代表 initialize 完成；只有进入 `.online`（认证 ping + 主机/会话恢复完成）
        // 之后客户端才允许发普通方法，否则 request 会以 notConnected 失败。
        let updates = await client.start()
        let observer = Task {
            for await update in updates {
                if case .error = update { return }
            }
        }
        defer { observer.cancel() }
        for _ in 0..<240 {
            if await client.currentState().isOnline { return }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        XCTFail("等待连接就绪超时：状态仍是 \(await client.currentState())")
    }
}
