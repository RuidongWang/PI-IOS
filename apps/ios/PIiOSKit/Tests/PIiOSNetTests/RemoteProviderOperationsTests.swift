import Foundation
import PIHistoryTestSupport
import XCTest
import PIiOSCore
@testable import PIiOSNet

final class RemoteProviderOperationsTests: XCTestCase {
    func testProviderRequestsScopeKeysBindingsAndRetriesToTheMatchingOperation() async {
        await assertAsyncNoThrow(checkDiscoveryUsesActiveRACPAdHocSchemaWithoutIdempotencyOrSSH)
        await checkDiscoveryForwardsProtocolAndRetriesOnlyWhenOldHostRejectsIt()
        await assertAsyncNoThrow(checkDiscoveryMapsRedirectForbiddenAndTypedErrors)
        await checkCreateUsesPayloadScopedIdempotencyAndNeverTreatsConflictAsSuccess()
        await assertAsyncNoThrow(checkCreateResolvesImplicitVendorBaseURLAndRejectsEmptyBaseURL)
        await assertAsyncNoThrow(checkDeleteUsesProviderDeleteAndNeverExecutesCLI)
        await assertAsyncNoThrow(checkDeleteMapsRealClientNotFoundToAbsent)
        await assertAsyncNoThrow(checkDeleteMapsRealClientServerErrorToFailure)
        await assertAsyncNoThrow(checkDeleteUsesFreshIdempotencyKeyPerAttempt)
        await assertAsyncNoThrow(checkBindingUsesV2SessionAndProviderList)
        await assertAsyncNoThrow(checkBindingSecondRPCUsesRemainingAggregateBudget)
    }

    private func checkDiscoveryUsesActiveRACPAdHocSchemaWithoutIdempotencyOrSSH() async throws {
        XCTAssertEqual(RemoteProviderOperations.userVisibleTimeout, 10)
        let client = RecordingProviderV2Client()
        let models = try await RemoteProviderOperations.discoverModels(
            client: client,
            requestURL: "https://api.deepseek.com",
            apiKey: "sk-test"
        )
        XCTAssertEqual(models.map(\.modelId), ["model_1", "model_2"])
        XCTAssertNil(models.first?.contextWindow, "通用默认值不得冒充上游实测容量")
        XCTAssertNil(models.first?.maxTokens)
        XCTAssertEqual(models.first?.thinkingLevels, ["off", "high"])
        XCTAssertEqual(models.last?.contextWindow, 256_000)
        XCTAssertEqual(models.last?.maxTokens, 16_384)
        XCTAssertNil(models.last?.thinkingLevels)
        let recorded = await client.request(named: "provider/discover")
        let request = try XCTUnwrap(recorded)
        XCTAssertEqual(request.method, "provider/discover")
        XCTAssertEqual(request.params.value(at: ["baseUrl"])?.stringValue, "https://api.deepseek.com")
        XCTAssertEqual(request.params.value(at: ["apiKey"])?.stringValue, "sk-test")
        XCTAssertNotNil(request.params.value(at: ["context", "requestId"])?.stringValue)
        XCTAssertNil(request.params.value(at: ["context", "idempotencyKey"]))
        XCTAssertNil(request.params.value(at: ["providerId"]))
        XCTAssertEqual(request.timeout, 10)
    }

    private func checkDiscoveryForwardsProtocolAndRetriesOnlyWhenOldHostRejectsIt() async {
        let cases: [(rejectProtocol: Bool, requestProtocols: [String?])] = [
            (false, ["anthropic-messages"]), (true, ["anthropic-messages", nil]),
        ]
        for (rejectProtocol, requestProtocols) in cases {
            let label = "Host rejects protocol: \(rejectProtocol)"
            let client = RecordingProviderV2Client(rejectProtocolParam: rejectProtocol)
            do {
                let models = try await RemoteProviderOperations.discoverModels(
                    client: client,
                    requestURL: "https://api.anthropic.com",
                    apiKey: "sk-ant-test",
                    protocol: "anthropic-messages"
                )
                XCTAssertEqual(models.map(\.modelId), ["model_1", "model_2"], label)
                let requests = await client.requests()
                XCTAssertTrue(requests.allSatisfy { $0.method == "provider/discover" }, label)
                XCTAssertEqual(requests.map { $0.params.value(at: ["protocol"])?.stringValue }, requestProtocols, label)
            } catch {
                XCTFail("\(label): \(error)")
            }
        }
    }

    private func checkDiscoveryMapsRedirectForbiddenAndTypedErrors() async throws {
        let cases: [(RACPClientError, ModelListError)] = [
            (.server(code: .redirectForbidden, message: nil), .redirectForbidden),
            (.server(code: .endpointRejected, message: nil), .invalidEndpoint),
            (.server(code: .upstreamTimeout, message: nil), .network(.timeout)),
            (.server(code: .upstreamResponseInvalid, message: nil), .invalidResponse),
            (.server(code: .upstreamUnavailable, message: nil), .network(.unknown)),
        ]
        for (clientError, expected) in cases {
            let client = FailingV2Client(error: clientError)
            do {
                _ = try await RemoteProviderOperations.discoverModels(
                    client: client,
                    requestURL: "https://api.example/v1",
                    apiKey: "sk-test"
                )
                XCTFail("期望抛出 \(expected)")
            } catch let actual as ModelListError {
                XCTAssertEqual(actual, expected)
            }
        }
    }

    private func checkCreateResolvesImplicitVendorBaseURLAndRejectsEmptyBaseURL() async throws {
        let model = ProviderModelSpec(id: "gpt-4o", contextWindow: 128_000, maxTokens: 4_096, thinkingLevels: [])
        let openAI = ProviderCreateInput(
            name: "OpenAI", vendorKey: "openai", type: "native",
            protocol: "openai-responses", authKind: "api_key", baseUrl: nil,
            models: [model], secretValue: "sk-test"
        )
        let client = RecordingProviderV2Client()
        let receipt = try await RemoteProviderOperations.importProviders(
            client: client,
            payload: ProviderImportPayload.make(inputs: [openAI])
        )
        guard case .success = receipt else {
            return XCTFail("隐式官方厂商应补齐规范 HTTPS baseUrl：\(receipt)")
        }
        let recorded = await client.request(named: "provider/create")
        XCTAssertEqual(
            recorded?.params.value(at: ["provider", "baseUrl"])?.stringValue,
            "https://api.openai.com/v1"
        )

        let emptyCustom = ProviderCreateInput(
            name: "Broken", vendorKey: "custom", type: "openai_compatible",
            protocol: "openai-completions", authKind: "api_key", baseUrl: nil,
            models: [model], secretValue: "sk-test"
        )
        let emptyClient = RecordingProviderV2Client()
        let rejected = try await RemoteProviderOperations.importProviders(
            client: emptyClient,
            payload: ProviderImportPayload.make(inputs: [emptyCustom])
        )
        guard case .failure(let failure) = rejected else {
            return XCTFail("非官方厂商缺少 baseUrl 必须在客户端被拒绝，不能发送空 baseUrl")
        }
        XCTAssertEqual(failure.code, .invalidRequest)
        let sentMethods = await emptyClient.methods()
        XCTAssertTrue(sentMethods.isEmpty, "不得在 baseUrl 为空时发出 provider/create")
    }

    private func checkCreateUsesPayloadScopedIdempotencyAndNeverTreatsConflictAsSuccess() async {
        await assertAsyncNoThrow(checkImportUsesProviderCreateWithWriteContext)
        await assertAsyncNoThrow(checkImportIdempotencyKeyFollowsPayloadFingerprint)
        // 同键不同载荷和服务商重名都必须给出可读的冲突提示。
        let conflicts = [
            ("CONFLICT", "provider vendorKey already exists", "new-secret"),
            ("IDEMPOTENCY_CONFLICT", "idempotency key reused with different request", "sk-test"),
        ]
        for (code, message, secret) in conflicts {
            await assertAsyncNoThrow {
                try await self.checkImportConflict(code: code, message: message, secret: secret)
            }
        }
    }

    private func importPayload(
        contextWindow: Int = 128_000, secret: String = "sk-test", selectDefault: Bool = true
    ) -> ProviderImportPayload {
        let model = ProviderModelSpec(
            id: "deepseek-chat", contextWindow: contextWindow, maxTokens: 8_192, thinkingLevels: ["off", "high"]
        )
        let input = ProviderCreateInput(
            name: "DeepSeek", vendorKey: "deepseek", type: "openai_compatible",
            protocol: "openai_compatible", authKind: "api_key_and_base_url", baseUrl: "https://api.deepseek.com",
            models: [model], secretValue: secret, defaultModelId: selectDefault ? model.id : nil
        )
        let selection = selectDefault ? ProviderImportDefaultSelection(providerIndex: 0, modelId: model.id) : nil
        return ProviderImportPayload.make(inputs: [input], defaultSelection: selection)
    }

    private func checkImportConflict(code: String, message: String, secret: String) async throws {
        let client = RecordingProviderV2Client(createError: .server(code: RACPErrorCode(raw: code), message: message))
        let receipt = try await RemoteProviderOperations.importProviders(
            client: client, payload: importPayload(secret: secret, selectDefault: false)
        )
        guard case .failure(let failure) = receipt else {
            return XCTFail("\(code) 无法证明远端配置一致，必须失败：\(receipt)")
        }
        XCTAssertEqual(failure.code, .conflict, code)
        XCTAssertTrue(failure.displayMessage.contains("编辑"), code)
        XCTAssertTrue(failure.displayMessage.contains("覆盖"), code)
        let methods = await client.methods()
        XCTAssertEqual(methods, ["provider/create"], code)
    }

    private func checkImportUsesProviderCreateWithWriteContext() async throws {
        let client = RecordingProviderV2Client()
        let receipt = try await RemoteProviderOperations.importProviders(client: client, payload: importPayload())
        guard case .success(let success) = receipt else {
            return XCTFail("应导入成功：\(receipt)")
        }
        XCTAssertEqual(success.imported.first?.providerId, "prv_v2")
        XCTAssertTrue(success.defaultSet)

        let recordedCreate = await client.request(named: "provider/create")
        let request = try XCTUnwrap(recordedCreate)
        XCTAssertEqual(request.method, "provider/create")
        XCTAssertEqual(
            request.params.value(at: ["provider", "authKind"])?.stringValue,
            "api_key"
        )
        XCTAssertEqual(
            request.params.value(at: ["provider", "apiKey"])?.stringValue,
            "sk-test"
        )
        XCTAssertNotNil(
            request.params.value(at: ["context", "requestId"])?.stringValue
        )
        XCTAssertNotNil(
            request.params.value(at: ["context", "idempotencyKey"])?.stringValue
        )
    }

    private func checkDeleteUsesProviderDeleteAndNeverExecutesCLI() async throws {
        let client = RecordingProviderV2Client()
        let receipt = try await RemoteProviderOperations.removeProvider(
            client: client,
            providerId: "prv_v2"
        )
        guard case .success(let summary) = receipt else {
            return XCTFail("应删除成功：\(receipt)")
        }
        XCTAssertEqual(summary.effect, .deleted)

        let methods = await client.methods()
        XCTAssertEqual(methods, ["provider/delete", "provider/list"])
        let recordedDelete = await client.request(named: "provider/delete")
        let request = try XCTUnwrap(recordedDelete)
        XCTAssertEqual(
            request.params.value(at: ["confirmProviderId"])?.stringValue,
            "prv_v2"
        )
        XCTAssertNotNil(
            request.params.value(at: ["context", "requestId"])?.stringValue
        )
        XCTAssertNotNil(
            request.params.value(at: ["context", "idempotencyKey"])?.stringValue
        )
    }

    /// 真实 RACP 客户端抛 `RACPClientError`。删除一个服务端
    /// 已经不存在的 provider 必须按 `.absent` 成功返回，否则界面会停在
    /// 「删除未完成：对象不存在」并把本机残留记录留下。
    private func checkDeleteMapsRealClientNotFoundToAbsent() async throws {
        let client = FailingV2Client(error: .server(code: .notFound, message: nil))
        let receipt = try await RemoteProviderOperations.removeProvider(
            client: client,
            providerId: "prv_missing"
        )
        guard case .success(let summary) = receipt else {
            return XCTFail("NOT_FOUND 应视为幂等删除成功：\(receipt)")
        }
        XCTAssertEqual(summary.effect, .absent)
        XCTAssertEqual(summary.providerId, "prv_missing")
    }

    /// 其它服务端错误码仍然要转成可读的失败码，而不是被吞成成功。
    private func checkDeleteMapsRealClientServerErrorToFailure() async throws {
        let client = FailingV2Client(error: .server(code: .unknown("TIMEOUT"), message: nil))
        let receipt = try await RemoteProviderOperations.removeProvider(
            client: client,
            providerId: "prv_1"
        )
        guard case .failure(let failure) = receipt else {
            return XCTFail("超时不能当作删除成功：\(receipt)")
        }
        XCTAssertEqual(failure, .timeout)
    }

    private func checkBindingUsesV2SessionAndProviderList() async throws {
        let client = RecordingProviderV2Client()
        let receipt = try await RemoteProviderOperations.bindingStatus(
            client: client,
            sessionId: "session_1"
        )
        guard case .success(let status) = receipt else {
            return XCTFail("应取得绑定状态：\(receipt)")
        }
        XCTAssertEqual(status.pinnedProviderId, "prv_v2")
        XCTAssertEqual(status.pinnedModelId, "model_1")
        XCTAssertEqual(status.available, true)
        let methods = await client.methods()
        XCTAssertEqual(methods, ["session/get", "provider/list"])
    }

    private func checkBindingSecondRPCUsesRemainingAggregateBudget() async throws {
        let client = RecordingProviderV2Client(
            delays: ["session/get": 0.12]
        )
        let receipt = try await RemoteProviderOperations.bindingStatus(
            client: client,
            sessionId: "session_1",
            timeout: 0.30
        )
        guard case .success = receipt else {
            return XCTFail("绑定查询应成功：\(receipt)")
        }
        let requests = await client.requests()
        XCTAssertEqual(requests.map(\.method), ["session/get", "provider/list"])
        let firstTimeout = try XCTUnwrap(requests.first?.timeout)
        let secondTimeout = try XCTUnwrap(requests.last?.timeout)
        XCTAssertLessThan(secondTimeout, firstTimeout)
        XCTAssertLessThan(secondTimeout, 0.25)
        XCTAssertGreaterThan(secondTimeout, 0)
    }

    /// 导入幂等键必须跟着完整载荷走。
    ///
    /// 服务端按「去掉 context 后整份 params 求摘要」判断同键同载荷，只用 `sourceId`
    /// 做键时，改一下 displayName / 上下文长度就会被判成 `IDEMPOTENCY_CONFLICT`，
    /// 用户只看到「导入失败」。同载荷必须继续得到同一个键，才能让服务端按回执复用 ID。
    private func checkImportIdempotencyKeyFollowsPayloadFingerprint() async throws {
        func importKey(
            contextWindow: Int = 128_000,
            secretValue: String = "sk-test"
        ) async throws -> String {
            let client = RecordingProviderV2Client()
            let receipt = try await RemoteProviderOperations.importProviders(
                client: client,
                payload: importPayload(contextWindow: contextWindow, secret: secretValue)
            )
            if case .failure(let failure) = receipt {
                XCTFail("导入应成功：\(failure)")
            }
            let recorded = await client.request(named: "provider/create")
            let request = try XCTUnwrap(recorded)
            return try XCTUnwrap(
                request.params.value(at: ["context", "idempotencyKey"])?.stringValue
            )
        }

        let first = try await importKey()
        let again = try await importKey()
        XCTAssertEqual(first, again, "同一份载荷必须复用同一个幂等键")

        let changed = try await importKey(contextWindow: 256_000)
        XCTAssertNotEqual(first, changed, "载荷变了必须换幂等键，否则服务端判同键不同载荷")

        let parts = first.split(separator: "_").map(String.init)
        let changedParts = changed.split(separator: "_").map(String.init)
        guard parts.count == 4, changedParts.count == 4 else {
            return XCTFail("导入键必须包含前缀、操作、来源和指纹")
        }
        XCTAssertEqual(parts[0], "provider")
        XCTAssertEqual(parts[1], "import")
        XCTAssertEqual(parts[2], changedParts[2], "sourceId 不受载荷其它字段影响")
        XCTAssertNotEqual(parts[3], changedParts[3], "指纹部分必须随载荷变化")

        let rotated = try await importKey(secretValue: "sk-rotated")
        XCTAssertEqual(
            first,
            rotated,
            "密钥不进幂等键：服务端只存密钥掩码，派生值不应进服务端持久化的幂等库"
        )
    }

    /// 两次删除必须用不同的幂等键：同键会被服务端重放首次的 `deleted:true`，
    /// 客户端就永远拿不到 NOT_FOUND，重复删除无法收敛成「服务端已不存在」。
    private func checkDeleteUsesFreshIdempotencyKeyPerAttempt() async throws {
        let client = RecordingProviderV2Client()
        _ = try await RemoteProviderOperations.removeProvider(
            client: client,
            providerId: "prv_v2"
        )
        _ = try await RemoteProviderOperations.removeProvider(
            client: client,
            providerId: "prv_v2"
        )
        let requests = await client.requests()
        let deletes = requests.filter { $0.method == "provider/delete" }
        XCTAssertEqual(deletes.count, 2)
        let keys = try deletes.map { request in
            try XCTUnwrap(
                request.params.value(at: ["context", "idempotencyKey"])?.stringValue
            )
        }
        XCTAssertEqual(Set(keys).count, 2, "每次删除尝试都要换幂等键")
    }
}

/// 与真实 `RACPClient` 行为一致的失败替身：`v2Request` 抛 `RACPClientError`。
private struct FailingV2Client: RACPV2Requesting {
    let error: RACPClientError

    func request<R: Decodable & Sendable>(
        _ method: RACPMethod,
        params: JSONValue,
        timeout: TimeInterval
    ) async throws -> R {
        throw error
    }
}

private struct RecordedV2Request: Equatable, Sendable {
    let method: String
    let params: JSONValue
    let timeout: TimeInterval
}

private actor RecordingProviderV2Client: RACPV2Requesting {
    private var records: [RecordedV2Request] = []
    private let delays: [String: TimeInterval]
    private let createError: RACPClientError?
    private let rejectProtocolParam: Bool

    init(
        delays: [String: TimeInterval] = [:],
        createError: RACPClientError? = nil,
        rejectProtocolParam: Bool = false
    ) {
        self.delays = delays
        self.createError = createError
        self.rejectProtocolParam = rejectProtocolParam
    }

    func request<R: Decodable & Sendable>(
        _ method: RACPMethod,
        params: JSONValue,
        timeout: TimeInterval
    ) async throws -> R {
        let method = method.rawValue
        records.append(
            RecordedV2Request(
                method: method,
                params: params,
                timeout: timeout
            )
        )
        if let delay = delays[method] {
            try await Task.sleep(
                nanoseconds: UInt64(max(0, delay) * 1_000_000_000)
            )
        }
        if method == "provider/create", let createError {
            throw createError
        }
        if method == "provider/discover", rejectProtocolParam,
           params.value(at: ["protocol"]) != nil {
            throw RACPClientError.server(code: .invalidArgument, message: "unexpected protocol")
        }
        let requestedModelId = params.value(
            at: ["provider", "models"]
        )?.arrayValue?.first?.value(at: ["id"])?.stringValue
        let provider = makeProvider(modelID: requestedModelId ?? "model_1")
        let value: JSONValue
        switch method {
        case "provider/discover":
            value = .object([
                "models": .array([
                    .object([
                        "id": .string("model_1"),
                        "displayName": .string("Model 1"),
                        "contextWindow": .number(128_000),
                        "maxTokens": .number(8_192),
                        "thinkingLevels": .array([.string("off"), .string("high")]),
                        "defaultThinkingLevel": .string("high"),
                        "supportsImages": .bool(false),
                    ]),
                    .object([
                        "id": .string("model_2"),
                        "displayName": .string("Model 2"),
                        "contextWindow": .number(256_000),
                        "maxTokens": .number(16_384),
                        "thinkingLevels": .array([]),
                        "defaultThinkingLevel": .null,
                        "supportsImages": .bool(true),
                    ]),
                ]),
            ])
        case "provider/create", "provider/update":
            value = .object(["provider": provider])
        case "provider/list":
            value = .object(["providers": .array([provider])])
        case "provider/delete":
            value = .object(["deleted": .bool(true)])
        case "session/get":
            value = .object([
                "session": .object([
                    "providerId": .string("prv_v2"),
                    "modelId": .string("model_1"),
                    "thinkingLevel": .string("off"),
                ]),
            ])
        default:
            throw RACPClientError.malformedFrame("unexpected method \(method)")
        }
        return try R.decoded(from: value)
    }

    private func makeProvider(modelID: String) -> JSONValue {
        .object([
            "id": .string("prv_v2"),
            "name": .string("DeepSeek"),
            "vendorKey": .string("pi-ios-source"),
            "type": .string("openai_compatible"),
            "protocol": .string("openai_compatible"),
            "baseUrl": .string("https://api.deepseek.com"),
            "authKind": .string("api_key"),
            "hasApiKey": .bool(true),
            "apiKeyMask": .string("sk-…test"),
            "isDefault": .bool(true),
            "models": .array([
                .object([
                    "id": .string(modelID),
                    "displayName": .string("Model 1"),
                    "contextWindow": .number(128_000),
                    "maxTokens": .number(8_192),
                    "thinkingLevels": .array([.string("off"), .string("high")]),
                    "defaultThinkingLevel": .string("off"),
                    "supportsImages": .bool(false),
                ]),
            ]),
            "createdAt": .string("2026-11-01T00:00:00Z"),
            "updatedAt": .string("2026-11-01T00:00:00Z"),
        ])
    }

    func methods() -> [String] {
        records.map(\.method)
    }

    func requests() -> [RecordedV2Request] {
        records
    }

    func request(named method: String) -> RecordedV2Request? {
        records.first { $0.method == method }
    }
}
