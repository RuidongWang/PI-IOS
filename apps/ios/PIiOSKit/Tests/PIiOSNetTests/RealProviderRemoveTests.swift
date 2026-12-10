import Foundation
import XCTest
import PIiOSCore
@testable import PIiOSNet

final class RealProviderRemoveTests: XCTestCase {
    func testRACPV2ProviderRemoveAndIdempotentAbsent() async throws {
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
            throw XCTSkip("未配置隔离 RACP v2 provider-remove 环境")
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

        let input = ProviderCreateInput(
            name: "PI iOS Remove Test",
            vendorKey: "custom",
            type: "openai_compatible",
            protocol: "openai_compatible",
            authKind: "api_key_and_base_url",
            baseUrl: baseURL,
            models: [
                ProviderModelSpec(
                    id: "remove-test-model-\(runID)",
                    contextWindow: 8_000,
                    maxTokens: 1_000,
                    thinkingLevels: ["off"]
                ),
            ],
            secretValue: secret,
            apiStyle: "chat_completions"
        )
        let imported = try await RemoteProviderOperations.importProviders(
            client: client,
            payload: ProviderImportPayload.make(inputs: [input])
        )
        guard case .success(let success) = imported,
              let providerID = success.imported.first?.providerId
        else {
            return XCTFail("准备 provider 失败：\(imported)")
        }

        let first = try await RemoteProviderOperations.removeProvider(
            client: client,
            providerId: providerID
        )
        guard case .success(let summary) = first else {
            _ = try? await RemoteProviderOperations.removeProvider(client: client, providerId: providerID)
            return XCTFail("删除失败：\(first)")
        }
        XCTAssertEqual(summary.effect, .deleted)
        XCTAssertTrue(summary.secretCleared)

        let second = try await RemoteProviderOperations.removeProvider(
            client: client,
            providerId: providerID
        )
        guard case .success(let absent) = second else {
            _ = try? await RemoteProviderOperations.removeProvider(client: client, providerId: providerID)
            return XCTFail("重复删除应返回 absent：\(second)")
        }
        XCTAssertEqual(absent.effect, .absent)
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
