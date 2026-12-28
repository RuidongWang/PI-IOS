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

/// The first submission and the current editable settings share this shape.
public struct RACPPersistentConfiguration: Codable, Equatable, Sendable {
    public var goal: String
    public var options: RACPPersistentOptions
    public var budget: RACPTurnBudget

    public init(goal: String, options: RACPPersistentOptions, budget: RACPTurnBudget = .init()) {
        self.goal = goal
        self.options = options
        self.budget = budget
    }

    // Omission keeps the live value, [] clears a list, null restores a default.
    // In particular, a budget edit must not pin the planner's generated criteria.
    public func changes(from base: Self) -> [String: JSONValue] {
        var changes: [String: JSONValue] = [:]
        if !goal.utf8.elementsEqual(base.goal.utf8) { changes["goal"] = .string(goal) }
        func list(_ key: String, _ value: [String]?, _ previous: [String]?) {
            let items = value ?? []
            if !items.elementsEqual(previous ?? [], by: { $0.utf8.elementsEqual($1.utf8) }) {
                changes[key] = .array(items.map(JSONValue.string))
            }
        }
        let old = base.options
        list("acceptanceCriteria", options.acceptanceCriteria, old.acceptanceCriteria)
        list("requiredText", options.requiredText, old.requiredText)
        for (key, value, prior) in [("plannerModelId", options.plannerModelId, old.plannerModelId),
                                    ("reviewModelId", options.reviewModelId, old.reviewModelId)] where value != prior {
            changes[key] = value.map(JSONValue.string) ?? .null
        }
        for (key, value, prior, fallback) in [("review", options.review, old.review, true),
                                              ("adaptiveThinking", options.adaptiveThinking, old.adaptiveThinking, true),
                                              ("textOnly", options.textOnly, old.textOnly, false),
                                              ("nativeReasoning", options.nativeReasoning, old.nativeReasoning, false)]
            where (value ?? fallback) != (prior ?? fallback) {
            changes[key] = .bool(value ?? fallback)
        }
        if budget != base.budget {
            let fields = ["maxTokens": budget.maxTokens, "maxRequests": budget.maxRequests, "maxSeconds": budget.maxSeconds]
            changes["budget"] = budget == .init() ? .null : .object(fields.compactMapValues { $0.map { .number(Double($0)) } })
        }
        return changes
    }
}

public extension RACPTurnRef {
    /// A snapshot may have been read before a more recent edit was acknowledged.
    func hasNewerPersistentRevision(than other: Self) -> Bool {
        guard let revision = persistent?.revision, let sessionId,
              other.matches(sessionID: sessionId, turnID: id) else { return false }
        return revision > (other.persistent?.revision ?? 0)
    }
}

public struct RACPPersistentState: Codable, Equatable, Sendable {
    public let revision: Int?
    public let original: RACPPersistentConfiguration?
    public let budgetOverrides: RACPTurnBudget?
    public let resumeBudget: RACPTurnBudget?

    public func configuration(budget: RACPTurnBudget?) -> RACPPersistentConfiguration {
        var current = options
        current.acceptanceCriteria = criteria
        let limits = canResume ? resumeBudget : budgetOverrides ?? budget
        return .init(goal: goal, options: current, budget: limits ?? .init())
    }

    public func originalConfiguration(budget: RACPTurnBudget?) -> RACPPersistentConfiguration {
        original ?? .init(goal: goal, options: options, budget: budgetOverrides ?? budget ?? .init())
    }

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
