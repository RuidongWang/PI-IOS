import CryptoKit
import Foundation
import PIiOSCore

public protocol RACPV2Requesting: Sendable {
    func request<R: Decodable & Sendable>(
        _ method: RACPMethod,
        params: JSONValue,
        timeout: TimeInterval
    ) async throws -> R
}

extension RACPClient: RACPV2Requesting {}

public struct RACPProviderDiscoveryError: Error, Equatable, Sendable {
    public let code: String
    public let upstreamStatus: Int?
    public let reason: String?

    public init(code: String, upstreamStatus: Int? = nil, reason: String? = nil) {
        self.code = code
        self.upstreamStatus = upstreamStatus
        self.reason = reason
    }
}

/// PI-adaptor provider management and model discovery over the active RACP connection.
/// Provider writes and ad-hoc discovery never invoke a provider CLI or SSH exec.
public enum RemoteProviderOperations {
    public static let userVisibleTimeout: TimeInterval = 10

    private struct DiscoveryEnvelope: Decodable, Sendable {
        var models: [RACPV2ProviderModel]
    }

    /// Daily model discovery always uses the caller's active RACP connection.
    /// The ad-hoc key exists only in this request payload; no SSH exec, logs or idempotency key.
    public static func discoverModels(
        client: any RACPV2Requesting,
        requestURL: String,
        apiKey: String,
        protocol wireProtocol: String? = nil,
        timeout: TimeInterval = userVisibleTimeout
    ) async throws -> [DiscoveredModel] {
        guard !requestURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !apiKey.isEmpty
        else { throw ModelListError.invalidEndpoint }
        var params: [String: JSONValue] = [
            "baseUrl": .string(requestURL),
            "apiKey": .string(apiKey),
            "context": .object([
                "requestId": .string("req_\(UUID().uuidString)"),
            ]),
        ]
        if let wireProtocol, !wireProtocol.isEmpty {
            params["protocol"] = .string(wireProtocol)
        }
        let envelope: DiscoveryEnvelope
        do {
            envelope = try await client.request(
                .providerDiscover,
                params: .object(params),
                timeout: timeout
            )
        } catch {
            // 0.0.4 之前的 Host 不认识 `protocol` 参数，会以 INVALID_ARGUMENT 拒绝整条请求。
            // 这类 Host 的发现只支持 Bearer 鉴权；退回不带协议的请求，保持旧 Host 可用。
            if wireProtocol != nil, isRejectedProtocolArgument(error) {
                return try await discoverModels(
                    client: client,
                    requestURL: requestURL,
                    apiKey: apiKey,
                    protocol: nil,
                    timeout: timeout
                )
            }
            throw discoveryError(error)
        }
        guard !envelope.models.isEmpty else { throw ModelListError.emptyList }
        return envelope.models.map { model in
            DiscoveredModel(
                modelId: model.id,
                displayName: model.displayName,
                // Older hosts do not distinguish the wire defaults from measured values.
                contextWindow: model.contextWindow == 128_000 && model.contextWindowMeasured != true ? nil : model.contextWindow,
                maxTokens: model.maxTokens == 8_192 && model.maxTokensMeasured != true ? nil : model.maxTokens,
                thinkingLevels: model.thinkingLevels.isEmpty ? nil : model.thinkingLevels,
                defaultThinkingLevel: model.defaultThinkingLevel.flatMap {
                    model.thinkingLevels.contains($0) ? $0 : nil
                }
            )
        }.sorted { $0.modelId.localizedStandardCompare($1.modelId) == .orderedAscending }
    }

    /// 旧版 Host 会把不认识的 `protocol` 参数当作 INVALID_ARGUMENT 拒绝。
    private static func isRejectedProtocolArgument(_ error: Error) -> Bool {
        if let error = error as? RACPProviderDiscoveryError {
            return error.code == "INVALID_ARGUMENT"
        }
        if let error = error as? RACPClientError, case let .server(code, _) = error {
            return code == .invalidArgument
        }
        if let error = error as? RACPV2Error, case let .server(code, _) = error {
            return code == "INVALID_ARGUMENT"
        }
        return false
    }

    private static func discoveryError(_ error: Error) -> ModelListError {
        if let error = error as? RACPProviderDiscoveryError {
            if error.code == "UPSTREAM_UNAVAILABLE" {
                return .remote(status: error.upstreamStatus ?? 0, message: error.code)
            }
            return discoveryError(code: error.code)
        }
        if case .server(let code, _) = error as? RACPClientError {
            return discoveryError(code: code.rawValue)
        }
        if case .server(let code, _) = error as? RACPV2Error {
            return discoveryError(code: code)
        }
        if case .timedOut = error as? RACPClientError {
            return .network(.timeout)
        }
        return .network(.unknown)
    }

    private static func discoveryError(code: String) -> ModelListError {
        switch code {
        case "UNAUTHORIZED": return .remote(status: 401, message: code)
        case "INVALID_ARGUMENT", "ENDPOINT_REJECTED": return .invalidEndpoint
        case "UPSTREAM_TIMEOUT": return .network(.timeout)
        case "UPSTREAM_RESPONSE_INVALID", "PAYLOAD_TOO_LARGE": return .invalidResponse
        case "UPSTREAM_UNAVAILABLE": return .network(.unknown)
        default: return .remote(status: 0, message: code)
        }
    }

    public static func importProviders(
        client: any RACPV2Requesting,
        payload: ProviderImportPayload,
        timeout: TimeInterval = userVisibleTimeout
    ) async throws -> ProviderImportReceipt {
        guard payload.version == ProviderImportPayload.supportedVersion else {
            return .failure(.init(code: .invalidRequest))
        }
        let budget = ProviderOperationBudget(timeout: timeout)
        var imported: [ProviderImportImported] = []
        var defaultSet = false
        for entry in payload.providers {
            do {
                let providerValue = providerCreateValue(for: entry)
                let result: ProviderEnvelope = try await client.request(
                    .providerCreate,
                    params: .object([
                        "provider": providerValue,
                        "context": writeContext(
                            prefix: "provider_import",
                            suffix: "\(entry.sourceId)_\(importFingerprint(providerValue))"
                        ),
                    ]),
                    timeout: try budget.remaining()
                )
                imported.append(
                    ProviderImportImported(
                        sourceId: entry.sourceId,
                        providerId: result.provider.id
                    )
                )
                if let defaultModel = payload.defaultModel, defaultModel.sourceId == entry.sourceId {
                    defaultSet = result.provider.isDefault
                        && result.provider.models.contains {
                            $0.id.utf8.elementsEqual(defaultModel.modelId.utf8)
                        }
                }
            } catch is ProviderOperationDeadlineExceeded {
                return .failure(ProviderImportFailure(code: .timeout))
            } catch let error as RACPV2Error {
                return .failure(ProviderImportFailure(code: importFailure(for: error)))
            } catch let error as RACPClientError {
                // 真实 RACP 客户端抛的是 `RACPClientError`；只匹配 `RACPV2Error`
                // 会让服务端错误码退化成「导入失败」，用户看不到可行动的原因。
                return .failure(
                    ProviderImportFailure(code: importFailure(forServerCode: serverCode(of: error)))
                )
            }
        }
        return .success(
            ProviderImportSuccess(
                imported: imported,
                skipped: [],
                defaultSet: defaultSet
            )
        )
    }

    public static func removeProvider(
        client: any RACPV2Requesting,
        providerId: String,
        timeout: TimeInterval = userVisibleTimeout
    ) async throws -> ProviderRemoveReceipt {
        guard !providerId.isEmpty else {
            return .failure(.invalidRequest)
        }
        let budget = ProviderOperationBudget(timeout: timeout)
        do {
            let result: DeleteEnvelope = try await client.request(
                .providerDelete,
                params: .object([
                    "providerId": .string(providerId),
                    "confirmProviderId": .string(providerId),
                    "context": writeContext(
                        prefix: "provider_delete",
                        suffix: "\(providerId)_\(UUID().uuidString)"
                    ),
                ]),
                timeout: try budget.remaining()
            )
            let remaining: Int
            if let remainingTimeout = try? budget.remaining() {
                remaining = (try? await providerList(
                    client: client,
                    timeout: remainingTimeout
                ).count) ?? -1
            } else {
                remaining = -1
            }
            return .success(
                ProviderRemoveSummary(
                    providerId: providerId,
                    effect: result.deleted ? .deleted : .absent,
                    secretCleared: true,
                    defaultMoved: nil,
                    remaining: remaining,
                    remainingEligible: remaining
                )
            )
        } catch is ProviderOperationDeadlineExceeded {
            return .failure(.timeout)
        } catch let error as RACPV2Error {
            if case .server(let code, _) = error, code == "NOT_FOUND" {
                return absentReceipt(providerId: providerId)
            }
            return .failure(removeFailure(for: error))
        } catch let error as RACPClientError {
            // 真实 RACP 客户端抛 `RACPClientError`。NOT_FOUND 是幂等删除的正常结局：
            // 服务端已经没有这条记录，本机残留应由调用方清理，而不是报「删除未完成」。
            switch error {
            case .server(let code, _) where code == .notFound:
                return absentReceipt(providerId: providerId)
            case .server(let code, _):
                return .failure(removeFailure(forServerCode: code.rawValue))
            case .notConnected:
                return .failure(.adminUnavailable)
            case .timedOut:
                return .failure(.timeout)
            case .protocolMismatch, .malformedFrame:
                return .failure(.responseInvalid)
            }
        }
    }

    /// 目标 provider 在服务端已不存在：按成功处理，调用方继续清理本机记录。
    private static func absentReceipt(providerId: String) -> ProviderRemoveReceipt {
        .success(
            ProviderRemoveSummary(
                providerId: providerId,
                effect: .absent,
                secretCleared: true,
                defaultMoved: nil,
                remaining: 0,
                remainingEligible: 0
            )
        )
    }

    /// 两种客户端错误类型里取服务端错误码（`nil` 表示不是服务端拒绝）。
    private static func serverCode(of error: Error) -> String? {
        if case .server(let code, _) = error as? RACPV2Error { return code }
        if case .server(let code, _) = error as? RACPClientError { return code.rawValue }
        return nil
    }

    public static func bindingStatus(
        client: any RACPV2Requesting,
        sessionId: String,
        timeout: TimeInterval = userVisibleTimeout
    ) async throws -> ProviderBindingReceipt {
        guard !sessionId.isEmpty else {
            return .failure(.invalidRequest)
        }
        let budget = ProviderOperationBudget(timeout: timeout)
        do {
            let session: SessionEnvelope = try await client.request(
                .sessionGet,
                params: .object(["sessionId": .string(sessionId)]),
                timeout: try budget.remaining()
            )
            let providers = try await providerList(
                client: client,
                timeout: try budget.remaining()
            )
            let providerId = session.session.providerId
            let modelId = session.session.modelId
            let observedAt = ISO8601DateFormatter().string(from: Date())
            func status(
                available: Bool?,
                reason: String?,
                effective: Bool
            ) -> ProviderBindingStatus {
                ProviderBindingStatus(
                    sessionId: sessionId,
                    pinnedProviderId: providerId,
                    pinnedModelId: modelId,
                    pinnedThinkingLevel: session.session.thinkingLevel,
                    effectiveProviderId: effective ? providerId : nil,
                    effectiveModelId: effective ? modelId : nil,
                    available: available,
                    unavailableReason: reason,
                    unknownInputs: [],
                    observedAt: observedAt
                )
            }
            guard let providerId, !providerId.isEmpty,
                  let modelId, !modelId.isEmpty
            else {
                return .success(status(available: false, reason: "no_candidate", effective: false))
            }
            guard let provider = providers.first(where: { $0.id == providerId }) else {
                return .success(status(available: false, reason: "provider_missing", effective: false))
            }
            guard !provider.models.isEmpty else {
                return .success(status(available: false, reason: "models_empty", effective: false))
            }
            guard provider.models.contains(where: { $0.id.utf8.elementsEqual(modelId.utf8) }) else {
                return .success(status(available: false, reason: "model_removed", effective: false))
            }
            if provider.authKind != "none", !provider.hasApiKey {
                return .success(status(available: false, reason: "secret_missing", effective: false))
            }
            return .success(status(available: true, reason: nil, effective: true))
        } catch is ProviderOperationDeadlineExceeded {
            return .failure(.timeout)
        } catch let error as RACPV2Error {
            return .failure(importFailure(for: error))
        }
    }

    private struct ProviderEnvelope: Decodable, Sendable {
        var provider: RACPV2Provider
    }

    private struct ProviderListEnvelope: Decodable, Sendable {
        var providers: [RACPV2Provider]
    }

    private struct DeleteEnvelope: Decodable, Sendable {
        var deleted: Bool
    }

    private struct SessionEnvelope: Decodable, Sendable {
        struct Session: Decodable, Sendable {
            var providerId: String?
            var modelId: String?
            var thinkingLevel: String?
        }
        var session: Session
    }

    private struct ProviderOperationDeadlineExceeded: Error {}

    private struct ProviderOperationBudget {
        private let deadline: ContinuousClock.Instant

        init(timeout: TimeInterval) {
            deadline = ContinuousClock.now.advanced(
                by: .seconds(max(0, timeout))
            )
        }

        func remaining() throws -> TimeInterval {
            let components = ContinuousClock.now
                .duration(to: deadline)
                .components
            let seconds = Double(components.seconds)
                + Double(components.attoseconds) / 1_000_000_000_000_000_000
            guard seconds > 0 else {
                throw ProviderOperationDeadlineExceeded()
            }
            return seconds
        }
    }

    private static func providerList(
        client: any RACPV2Requesting,
        timeout: TimeInterval
    ) async throws -> [RACPV2Provider] {
        let result: ProviderListEnvelope = try await client.request(
            .providerList,
            params: .object([:]),
            timeout: timeout
        )
        return result.providers
    }

    private static func providerCreateValue(
        for entry: ProviderImportEntry
    ) -> JSONValue {
        let input = entry.input
        var fields: [String: JSONValue] = [
            "name": .string(input.name),
            "vendorKey": .string("pi-ios-\(entry.sourceId)"),
            "type": .string(input.type),
            "protocol": .string(input.protocol),
            "baseUrl": .string(input.baseUrl ?? ""),
            "authKind": .string(
                input.authKind == "none" ? "none" : "api_key"
            ),
            "models": .array(input.models.map(ProviderUpdateComposer.modelJSON)),
        ]
        if input.authKind != "none",
           let secret = input.secretValue,
           !secret.isEmpty {
            fields["apiKey"] = .string(secret)
        }
        return .object(fields)
    }

    private static func writeContext(
        prefix: String,
        suffix: String
    ) -> JSONValue {
        .object([
            "requestId": .string("req_\(UUID().uuidString)"),
            "idempotencyKey": .string("\(prefix)_\(suffix)"),
        ])
    }

    /// 导入幂等键的载荷指纹：provider 载荷去掉密钥后的规范化 JSON，取 SHA256 前 8 字节。
    ///
    /// - 为什么不是只用 `sourceId`：`sourceId` 只覆盖 vendorKey/baseUrl/模型 id，
    ///   载荷里的 displayName、上下文长度、思考级别、模型描述等任一变化，服务端的
    ///   request digest 就会变，同一个幂等键会被判成「同键不同载荷」而返回
    ///   `IDEMPOTENCY_CONFLICT`，用户只看到「导入失败」。
    /// - 为什么不含密钥：服务端对幂等库按「去掉 context 后整份 params 求摘要」落盘，
    ///   密钥派生值不应进服务端持久化的幂等键；密钥只存在本机 Keychain，
    ///   同一载荷换密钥时服务端本就无法区分，行为与去掉密钥后一致。
    private static func importFingerprint(_ provider: JSONValue) -> String {
        var value = provider
        if var fields = value.objectValue {
            fields.removeValue(forKey: "apiKey")
            value = .object(fields)
        }
        let canonical = canonicalJSON(value)
        let digest = SHA256.hash(data: Data(canonical.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// 键按字典序排序的确定性 JSON 文本，用于比较两次请求的载荷是否真的相同。
    private static func canonicalJSON(_ value: JSONValue) -> String {
        switch value {
        case .null:
            return "null"
        case let .bool(flag):
            return flag ? "true" : "false"
        case let .number(number):
            return String(number)
        case let .integer(integer):
            return String(integer)
        case let .string(text):
            return "\"\(escapeJSONString(text))\""
        case let .array(items):
            return "[\(items.map(canonicalJSON).joined(separator: ","))]"
        case let .object(fields):
            let body = fields.keys.sorted().map { key in
                "\"\(key)\":\(canonicalJSON(fields[key] ?? .null))"
            }.joined(separator: ",")
            return "{\(body)}"
        }
    }

    /// JSON 字符串转义：名称里可能有引号或反斜杠，不转义会让两份不同的载荷算出同一个指纹。
    private static func escapeJSONString(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for character in text {
            switch character {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default: out.append(character)
            }
        }
        return out
    }

    private static func importFailure(for error: RACPV2Error) -> ProviderImportFailureCode {
        guard case .server(let code, _) = error else { return .importFailed }
        return importFailure(forServerCode: code)
    }

    private static func importFailure(forServerCode code: String?) -> ProviderImportFailureCode {
        switch code {
        case "INVALID_ARGUMENT", "INVALID_REQUEST": return .invalidRequest
        case "PAYLOAD_TOO_LARGE": return .payloadTooLarge
        case "TIMEOUT", "DEADLINE_EXCEEDED": return .timeout
        case "CONFLICT", "IDEMPOTENCY_CONFLICT": return .conflict
        default: return .importFailed
        }
    }

    private static func removeFailure(for error: RACPV2Error) -> ProviderRemoveFailureCode {
        guard case .server(let code, _) = error else { return .removeFailed }
        return removeFailure(forServerCode: code)
    }

    private static func removeFailure(forServerCode code: String?) -> ProviderRemoveFailureCode {
        switch code {
        case "INVALID_ARGUMENT", "INVALID_REQUEST": return .invalidRequest
        case "PAYLOAD_TOO_LARGE": return .payloadTooLarge
        case "TIMEOUT", "DEADLINE_EXCEEDED": return .timeout
        default: return .removeFailed
        }
    }

}
