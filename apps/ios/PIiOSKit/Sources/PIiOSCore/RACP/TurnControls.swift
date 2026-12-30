import Foundation
import CryptoKit

public struct TokenUsageCursor: Codable, Equatable, Sendable {
    public let epoch: UUID
    public let after: Int
}

public struct TokenUsagePage: Decodable, Sendable {
    public let epoch: UUID
    public let after: Int
    public let entries: [TokenSample]
    public let hasMore: Bool

    public var cursor: TokenUsageCursor { TokenUsageCursor(epoch: epoch, after: after + entries.count) }
}

public extension RACPTurnRef {
    static func timestamp(_ value: String?) -> Date? {
        guard let value else { return nil }
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
            ?? (try? Date.ISO8601FormatStyle().parse(value))
    }
}

public enum TokenUsageSource: String, Codable, Sendable {
    case session, bots
}

/// 旧账本与会话回执省略来源。Bots 摘要对应单次模型调用，不能从任务预算推导。
public struct TokenSample: Codable, Equatable, Sendable {
    public let source: TokenUsageSource?
    public let digest: String
    public let settledAt: String
    public let tokens: RACPTurnProgress.Tokens?
    public let partial: Bool

    public var date: Date? { RACPTurnRef.timestamp(settledAt) }

    /// 迟到的较小快照、重复回执和缺失值都不能冲掉已经记录的用量。
    public func improves(_ previous: Self?) -> Bool {
        guard let previous else { return true }
        let old = previous.tokens?.total ?? 0
        let new = tokens?.total ?? 0
        return new > old || (new == old && previous.partial && !partial)
    }

    public init?(_ turn: RACPTurnRef) {
        guard turn.isFinished, turn.status != "canceled", !turn.id.isEmpty,
              let timestamp = [turn.settledAt, turn.startedAt, turn.createdAt].compactMap({ $0 })
                .first(where: { RACPTurnRef.timestamp($0) != nil }) else { return nil }
        source = nil
        digest = SHA256.hash(data: Data(turn.id.utf8)).map { String(format: "%02x", $0) }.joined()
        settledAt = timestamp
        partial = turn.progress?.missingUsage == true
        tokens = turn.progress?.tokens.valid == true ? turn.progress?.tokens : nil
    }
}

public struct RACPTurnBudget: Codable, Equatable, Hashable, Sendable {
    public var maxRequests: Int?
    public var maxTokens: Int?
    public var maxSeconds: Int?

    public init(maxRequests: Int? = nil, maxTokens: Int? = nil, maxSeconds: Int? = nil) {
        self.maxRequests = maxRequests
        self.maxTokens = maxTokens
        self.maxSeconds = maxSeconds
    }

    // Persistent turns distinguish absent (Host default) from zero (explicitly unlimited).
    public var hasUnlimitedLimit: Bool { maxSeconds == 0 || maxTokens == 0 || maxRequests == 0 }
    public var isValid: Bool { isValid(persistent: false) }

    public func isValid(persistent: Bool) -> Bool {
        let minimum = persistent ? 0 : 1
        return (maxRequests != nil || maxTokens != nil || maxSeconds != nil)
            && (maxRequests.map { (minimum...1000).contains($0) } ?? true)
            && (maxTokens.map { (minimum...100_000_000).contains($0) } ?? true)
            && (maxSeconds.map { (minimum...86_400).contains($0) } ?? true)
    }

    public var ordinaryLimits: RACPTurnBudget? {
        let budget = RACPTurnBudget(maxRequests: maxRequests == 0 ? nil : maxRequests,
                                    maxTokens: maxTokens == 0 ? nil : maxTokens,
                                    maxSeconds: maxSeconds == 0 ? nil : maxSeconds)
        return budget.isValid ? budget : nil
    }
}

public struct RACPTurnProgress: Codable, Equatable, Sendable {
    public struct Tokens: Codable, Equatable, Sendable {
        public let input: Int
        public let output: Int
        public let cacheRead: Int
        public let cacheWrite: Int
        public let total: Int

        public var valid: Bool {
            guard total > 0 else { return false }
            var remaining = total
            for count in [input, output, cacheRead, cacheWrite] {
                guard count >= 0, count <= remaining else { return false }
                remaining -= count
            }
            return true
        }
    }

    public struct Context: Codable, Equatable, Sendable {
        public let tokens: Int?
        public let contextWindow: Int

        public var fraction: Double? {
            guard let tokens, tokens >= 0, contextWindow > 0 else { return nil }
            return Double(tokens) / Double(contextWindow)
        }
    }

    public struct Retry: Codable, Equatable, Sendable {
        public let attempt: Int
        public let maxAttempts: Int
        public let delayMs: Int
    }

    public let phase: String
    public let retry: Retry?
    public let requests: Int
    public var missingUsage: Bool? = nil
    public let tokens: Tokens
    public let sessionTokens: Int?
    public let context: Context?
}

public struct RACPProjectFiles: Decodable, Sendable {
    public let paths: [String]
    public let truncated: Bool
}

public struct RACPProjectPreview: Decodable, Sendable {
    public let path: String
    public let text: String
    public let truncated: Bool
}

public struct ProjectFileMention: Equatable, Sendable {
    public let query: String
    private let prefix: String

    public init?(draft: String) {
        guard let marker = draft.lastIndex(of: "@"),
              marker == draft.startIndex || draft[draft.index(before: marker)].isWhitespace else { return nil }
        let suffix = draft[draft.index(after: marker)...]
        guard suffix.utf8.count <= 256, !suffix.contains(where: \.isWhitespace) else { return nil }
        query = String(suffix)
        prefix = String(draft[..<marker])
    }

    public func inserting(_ path: String) -> String {
        let escaped = path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return prefix + "\"./" + escaped + "\" "
    }
}
