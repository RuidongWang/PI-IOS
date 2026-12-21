import Foundation

public extension RACPTurnRef {
    var isFinished: Bool {
        ["completed", "failed", "canceled", "interrupted", "uncertain"].contains(status ?? "")
    }

    var canAccept: Bool { status == "completed" }

    var hasKnownStatus: Bool {
        isFinished || ["running", "queued", "waiting_approval", "waiting_input"].contains(status ?? "")
    }

    func matches(sessionID: String, turnID: String) -> Bool {
        !turnID.isEmpty && !sessionID.isEmpty && id.utf8.elementsEqual(turnID.utf8)
            && sessionId?.utf8.elementsEqual(sessionID.utf8) == true
    }
}

public struct TurnHistoryPage: Decodable, Sendable {
    public let turns: [RACPTurnRef]
    public let total: Int
    public let retention: Int
    public let nextCursor: String?
}

public struct TurnReport: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case pending, ready, unavailable }
    public struct Evidence: Codable, Equatable, Sendable {
        public enum Coverage: String, Codable, Sendable { case workspace, partial, unavailable }
        public struct File: Codable, Equatable, Sendable {
            public enum Kind: String, Codable, Sendable { case added, modified, deleted }
            public let path: String
            public let kind: Kind
        }

        public struct Verification: Codable, Equatable, Sendable {
            public enum Status: String, Codable, Sendable { case passed, failed, partial, unconfirmed }
            public let status: Status
            public let passed: Int
            public let failed: Int
            public let skipped: Int
            public let suites: Int
        }

        public let coverage: Coverage
        public let files: [File]
        public let verification: Verification
    }

    public let turn: RACPTurnRef
    public let state: State
    public let evidence: Evidence?

    public func valid(sessionID: String, turnID: String) -> Bool {
        guard turn.hasKnownStatus, turn.matches(sessionID: sessionID, turnID: turnID), (state == .ready) == (evidence != nil) else { return false }
        guard let evidence else { return true }
        let tests = evidence.verification
        guard turn.isFinished, evidence.files.count <= 100,
              evidence.coverage != .unavailable || evidence.files.isEmpty,
              Set(evidence.files.map { Data($0.path.utf8) }).count == evidence.files.count,
              [tests.passed, tests.failed, tests.skipped, tests.suites].allSatisfy({ $0 >= 0 }),
              tests.status != .failed || (tests.suites > 0 && tests.failed > 0),
              tests.status != .passed || (tests.suites > 0 && tests.failed == 0 && tests.passed > 0 && tests.skipped == 0)
        else { return false }
        return evidence.files.allSatisfy { file in
            file.path.utf8.count <= 1024 && !file.path.contains("\\") && file.path.rangeOfCharacter(from: .controlCharacters) == nil
                && file.path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") }
        }
    }
}
