import Foundation
import PIiOSCore

extension RACPClient {
    private func deliveryRequest<Result: Decodable & Sendable>(
        _ method: RACPMethod, capability: String?, params: [String: JSONValue]
    ) async throws -> Result {
        guard state.isOnline, let source = socket else { throw RACPClientError.notConnected }
        if let capability, serverInfo?.capabilities?.value(at: [capability])?.boolValue != true {
            throw RACPClientError.server(code: .capabilityUnavailable, message: nil)
        }
        let result: Result = try await request(method, params: .object(params), timeout: 12)
        guard socket === source else { throw RACPClientError.notConnected }
        return result
    }

    public func tokenUsage(after cursor: TokenUsageCursor?) async throws -> TokenUsagePage {
        var params: [String: JSONValue] = [:]
        if let cursor {
            params["epoch"] = .string(cursor.epoch.uuidString.lowercased())
            params["after"] = .integer(Int64(cursor.after))
        }
        let page: TokenUsagePage = try await deliveryRequest(.usageTokens, capability: "tokenUsage", params: params)
        guard page.after == 0 || (page.epoch == cursor?.epoch && page.after == cursor?.after),
              page.after >= 0, page.after <= 9_007_199_254_740_991 - page.entries.count,
              page.entries.count <= 250, !page.hasMore || !page.entries.isEmpty,
              Set(page.entries.map(\.digest)).count == page.entries.count,
              page.entries.allSatisfy({ entry in
                  entry.digest.utf8.count == 64 && entry.digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
                      && entry.date != nil && entry.tokens?.valid != false
              }) else { throw RACPClientError.protocolMismatch("Token 用量分页无效") }
        return page
    }

    public func taskHistory() async throws -> (turns: [RACPTurnRef], retention: Int) {
        let source = socket
        var seen = Set<Data>(), cursors = Set<String>()
        var turns: [RACPTurnRef] = []
        var params: [String: JSONValue] = ["limit": .number(100)]
        var expected: Int?, retention: Int?
        while true {
            try Task.checkCancellation()
            let page: TurnHistoryPage = try await deliveryRequest(.turnList, capability: "taskHistory", params: params)
            guard socket === source, (0...10_000).contains(page.total), page.retention > 0,
                  expected == nil || expected == page.total, retention == nil || retention == page.retention, page.turns.count <= 100,
                  page.turns.allSatisfy({ !$0.id.isEmpty && $0.sessionId?.isEmpty == false && $0.hasKnownStatus && seen.insert(Data($0.id.utf8)).inserted })
            else { throw RACPClientError.protocolMismatch("任务目录分页不一致") }
            expected = page.total
            retention = page.retention
            turns += page.turns
            guard let cursor = page.nextCursor else {
                guard turns.count == page.total else { throw RACPClientError.protocolMismatch("任务目录不完整") }
                return (turns, page.retention)
            }
            guard !page.turns.isEmpty, turns.count < page.total, !cursor.isEmpty, cursors.insert(cursor).inserted else {
                throw RACPClientError.protocolMismatch("任务游标无效")
            }
            params["cursor"] = .string(cursor)
        }
    }

    public func taskStatus(sessionID: String, turnID: String) async throws -> RACPTurnRef {
        let result: RACPTurnResult = try await deliveryRequest(.turnGet, capability: nil, params: ["turnId": .string(turnID)])
        guard result.turn.matches(sessionID: sessionID, turnID: turnID) else { throw RACPClientError.protocolMismatch("任务身份不匹配") }
        return result.turn
    }

    public func lookupSubmission(sessionID: String, key: String) async throws -> RACPTurnRef? {
        struct Receipt: Decodable, Sendable { let turn: RACPTurnRef? }
        let result: Receipt = try await deliveryRequest(.turnLookup, capability: "taskHistory", params: [
            "sessionId": .string(sessionID), "idempotencyKey": .string(key)
        ])
        if let turn = result.turn, !turn.hasKnownStatus || !turn.matches(sessionID: sessionID, turnID: turn.id) {
            throw RACPClientError.protocolMismatch("提交回执不属于当前会话")
        }
        return result.turn
    }

    public func taskReport(sessionID: String, turnID: String) async throws -> TurnReport {
        let report: TurnReport = try await deliveryRequest(.turnReport, capability: "taskReports", params: [
            "sessionId": .string(sessionID), "turnId": .string(turnID)
        ])
        guard report.valid(sessionID: sessionID, turnID: turnID) else { throw RACPClientError.protocolMismatch("任务报告不匹配") }
        return report
    }

    public func taskReminders(enabled: Bool? = nil) async throws -> TaskNotificationPreference {
        try await deliveryRequest(.taskNotifications, capability: "taskNotifications", params: enabled.map { ["enabled": .bool($0)] } ?? [:])
    }

    public func resolveTaskNotice(_ route: TaskNotificationRoute) async throws -> ResolvedTaskNotice {
        let result: ResolvedTaskNotice = try await deliveryRequest(.taskResolve, capability: "taskNotifications", params: [
            "locator": .string(route.id.uuidString.lowercased())
        ])
        guard result.turn.matches(sessionID: result.notice.sessionId, turnID: result.notice.turnId), result.turn.hasKnownStatus,
              result.notice.kind == .approval || result.notice.kind.rawValue == result.turn.status,
              !result.actionable || (result.notice.kind == .approval && result.turn.status == "waiting_approval" &&
                                     result.notice.approvalId?.isEmpty == false && result.notice.revision != nil)
        else { throw RACPClientError.protocolMismatch("通知目标无效") }
        return result
    }
}
