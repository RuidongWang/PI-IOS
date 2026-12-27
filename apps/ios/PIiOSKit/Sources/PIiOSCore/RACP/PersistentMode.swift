import Foundation
import CryptoKit

/// A missing value on turn/start preserves the ordinary single-turn behavior.
public struct RACPPersistentOptions: Codable, Equatable, Sendable {
    public private(set) var enabled = true
    public var plannerModelId: String?
    public var reviewModelId: String?
    public var review: Bool?
    public var textOnly: Bool?
    public var adaptiveThinking: Bool?
    public var nativeReasoning: Bool?
    public var acceptanceCriteria: [String]?
    public var requiredText: [String]?
    public private(set) var resumeTurnId: String?
    public private(set) var confirmResume: Bool?

    public init() {}

    public static func resume(confirmedTurnID: String) -> Self {
        var options = Self()
        options.resumeTurnId = confirmedTurnID
        options.confirmResume = true
        return options
    }

    /// The request-key file must never contain goals or acceptance text.
    public func digest() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return SHA256.hash(data: try encoder.encode(self)).map { String(format: "%02x", $0) }.joined()
    }
}

public struct RACPPersistentState: Codable, Equatable, Sendable {
    public let phase: String
    public let goal: String
    public let previousTurnId: String?
    public let options: RACPPersistentOptions
    public let constraints: [String]
    public let criteria: [String]
    public let completed: [String]
    public let remaining: [String]
    public let failedApproaches: [String]
    public let evidence: [String]
    public let nextAction: String
    public let verification: String
    public let checks: Int
    public let continuations: Int
    public let replans: Int
    public let stalled: Int
    public let lastProgressAt: String
    public let event: String?
    public let wakeAt: String?
    public let thinkingLevel: String?
    public let reasoningDeadline: String?

    public var canResume: Bool {
        ["paused", "needs_input", "blocked", "budget_exhausted", "uncertain"].contains(phase)
    }
}
