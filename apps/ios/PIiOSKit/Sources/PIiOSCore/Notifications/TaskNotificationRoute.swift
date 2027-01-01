import CryptoKit
import Foundation

public struct TaskNotificationRoute: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let binding: String

    public init?(url: URL) {
        guard url.scheme == "pi-ios", url.host == "task", url.user == nil, url.password == nil,
              url.port == nil, url.query == nil, url.fragment == nil else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count == 2, parts[0].utf8.count == 24,
              parts[0].utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let locator = UUID(uuidString: String(parts[1])),
              url.absoluteString == "pi-ios://task/\(parts[0])/\(locator.uuidString.lowercased())" else { return nil }
        id = locator
        binding = String(parts[0])
    }

    public func matches(deviceID: String) -> Bool {
        !deviceID.isEmpty && SHA256.hash(data: Data(deviceID.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() == binding
    }
}

public struct TaskNotificationPreference: Decodable, Sendable {
    public let available: Bool
    public let enabled: Bool
}

public enum ResolvedNotificationTarget: Decodable, Sendable {
    public struct WorkspaceResult: Decodable, Sendable {
        public let projectId, topicId, runId: String
    }
    case workspace(WorkspaceResult)
    case session(ResolvedTaskNotice)

    private enum Keys: CodingKey { case workspace, notice, turn, actionable }
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Keys.self)
        if fields.contains(.workspace) {
            let result = try fields.decode(WorkspaceResult.self, forKey: .workspace)
            guard !fields.contains(.turn), !fields.contains(.notice), !fields.contains(.actionable),
                  [result.projectId, result.topicId, result.runId].allSatisfy({ !$0.isEmpty && $0.utf16.count <= 180 }) else {
                throw DecodingError.dataCorruptedError(forKey: .workspace, in: fields, debugDescription: "Invalid notification target")
            }
            self = .workspace(result)
        } else {
            self = .session(try ResolvedTaskNotice(from: decoder))
        }
    }
}

public struct ResolvedTaskNotice: Decodable, Sendable {
    public struct Notice: Decodable, Sendable {
        public enum Kind: String, Decodable, Sendable { case approval, completed, failed }
        public let kind: Kind
        public let sessionId: String
        public let turnId: String
        public let approvalId: String?
        public let revision: Int?
    }
    public let turn: RACPTurnRef
    public let notice: Notice
    public let actionable: Bool
}
