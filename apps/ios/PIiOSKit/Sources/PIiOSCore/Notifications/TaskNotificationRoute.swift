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
