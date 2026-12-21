import Foundation

public struct RACPTurnBudget: Codable, Equatable, Sendable {
    public var maxRequests: Int?
    public var maxTokens: Int?
    public var maxSeconds: Int?

    public init(maxRequests: Int? = nil, maxTokens: Int? = nil, maxSeconds: Int? = nil) {
        self.maxRequests = maxRequests
        self.maxTokens = maxTokens
        self.maxSeconds = maxSeconds
    }

    public var isValid: Bool {
        (maxRequests != nil || maxTokens != nil || maxSeconds != nil)
            && (maxRequests.map { (1...1000).contains($0) } ?? true)
            && (maxTokens.map { (1...100_000_000).contains($0) } ?? true)
            && (maxSeconds.map { (1...86_400).contains($0) } ?? true)
    }
}

public struct RACPTurnProgress: Codable, Equatable, Sendable {
    public struct Tokens: Codable, Equatable, Sendable {
        public let input: Int
        public let output: Int
        public let cacheRead: Int
        public let cacheWrite: Int
        public let total: Int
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
