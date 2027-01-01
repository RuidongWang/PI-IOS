import Foundation

package struct RACPV2InitializeParams: Encodable, Sendable {
    private struct Client: Encodable, Sendable {
        let name: String
        let version: String
        let capabilities: RACPClientCapabilities
    }

    package let protocolVersion = RACPInitializeParams.protocolVersion
    private let client: Client

    package init(client: RACPClientInfo, capabilities: RACPClientCapabilities = .p0) {
        self.client = Client(name: client.name, version: client.version, capabilities: capabilities)
    }
}

/// `session/suggest-title` 的回执：服务器用当前模型根据首条指令生成标题。
public struct RACPV2SuggestTitleResult: Codable, Equatable, Sendable {
    public var title: String
}

/// `session/rename` 等会话变更方法的回执。
public struct RACPV2SessionResult: Codable, Equatable, Sendable {
    public var session: RACPSessionSummary
}

/// `session/delete` 的回执。删除成功不返回 session summary。
public struct RACPV2SessionDeleteResult: Codable, Equatable, Sendable {
    public var deleted: Bool
    public var sessionId: String
}

public struct RACPV2ProviderModel: Codable, Equatable, Sendable {
    public var id: String
    public var displayName: String
    public var contextWindow: Int
    public var maxTokens: Int
    public var contextWindowMeasured: Bool?
    public var maxTokensMeasured: Bool?
    public var thinkingLevels: [String]
    public var defaultThinkingLevel: String?
    public var supportsImages: Bool
}

public struct RACPV2Provider: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var vendorKey: String
    public var type: String
    public var protocolName: String
    public var baseUrl: String
    public var authKind: String
    public var hasApiKey: Bool
    public var apiKeyMask: String?
    /// 密钥归属。v0.0.3 起 `authKind == "api_key"` 的服务端记录返回 `"client"`：
    /// 密钥只在设备 Keychain 中，服务端不保存；缺省（nil）表示旧服务端语义。
    public var keyStorage: String?
    public var isDefault: Bool
    public var models: [RACPV2ProviderModel]
    public var createdAt: String
    public var updatedAt: String

    private enum CodingKeys: String, CodingKey {
        case id, name, vendorKey, type, protocolName = "protocol", baseUrl, authKind,
             hasApiKey, apiKeyMask, keyStorage, isDefault, models, createdAt, updatedAt
    }
}

public struct RACPV2Skill: Codable, Equatable, Sendable {
    public struct Source: Codable, Equatable, Sendable {
        public var type: String
        public var url: String?
        public var path: String?
        public var subdir: String?
        public var ref: String?
        public var refType: String?
    }
    public var id: String
    public var name: String
    public var description: String
    public var source: Source
    public var installedAt: String
    public var updatedAt: String
    public var status: String
    public var path: String
}

public struct RACPV2Attachment: Codable, Equatable, Sendable {
    public var id: String
    public var sessionId: String
    public var kind: String
    public var fileName: String
    public var mimeType: String
    public var byteLength: Int
    public var sha256: String
    public var state: String
    public var createdAt: String

    public init(
        id: String,
        sessionId: String,
        kind: String,
        fileName: String,
        mimeType: String,
        byteLength: Int,
        sha256: String,
        state: String,
        createdAt: String
    ) {
        self.id = id
        self.sessionId = sessionId
        self.kind = kind
        self.fileName = fileName
        self.mimeType = mimeType
        self.byteLength = byteLength
        self.sha256 = sha256
        self.state = state
        self.createdAt = createdAt
    }

    public init?(jsonValue: JSONValue) {
        guard case let .object(object) = jsonValue,
              let id = object["id"]?.stringValue,
              let sessionId = object["sessionId"]?.stringValue,
              let kind = object["kind"]?.stringValue,
              let fileName = object["fileName"]?.stringValue,
              let mimeType = object["mimeType"]?.stringValue,
              let sha256 = object["sha256"]?.stringValue,
              let state = object["state"]?.stringValue,
              let createdAt = object["createdAt"]?.stringValue
        else { return nil }
        let byteLength: Int
        switch object["byteLength"] {
        case let .integer(raw):
            guard let exact = Int(exactly: raw) else { return nil }
            byteLength = exact
        case let .number(raw):
            guard let exact = Int(exactly: raw) else { return nil }
            byteLength = exact
        default:
            return nil
        }
        self.init(
            id: id,
            sessionId: sessionId,
            kind: kind,
            fileName: fileName,
            mimeType: mimeType,
            byteLength: byteLength,
            sha256: sha256,
            state: state,
            createdAt: createdAt
        )
    }
}

public struct RACPV2AttachmentReadResult: Codable, Equatable, Sendable {
    public var attachment: RACPV2Attachment
    public var dataBase64: String
    public var eof: Bool
}

public struct RACPV2Context: Codable, Equatable, Sendable {
    public var requestId: String
    public var idempotencyKey: String?
    public var expectedRevision: Int?

    public init(requestId: String = "req_\(UUID().uuidString)", idempotencyKey: String? = nil, expectedRevision: Int? = nil) {
        self.requestId = requestId
        self.idempotencyKey = idempotencyKey
        self.expectedRevision = expectedRevision
    }
}

public struct RACPV2RevokeParams: Encodable, Equatable, Sendable {
    public var deviceId: String
    public var context: RACPV2Context

    public init(deviceId: String, context: RACPV2Context) {
        self.deviceId = deviceId
        self.context = context
    }
}
