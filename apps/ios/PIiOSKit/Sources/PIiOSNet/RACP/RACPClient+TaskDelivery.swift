import Foundation
import PIiOSCore

extension RACPClient {
    private func deliveryRequest<Result: Decodable & Sendable>(
        _ method: RACPMethod, capability: RACPServerCapability?, params: [String: JSONValue]
    ) async throws -> Result {
        guard state.isOnline, let source = socket else { throw RACPClientError.notConnected }
        if let capability, serverInfo?.supports(capability) != true {
            throw RACPClientError.server(code: .capabilityUnavailable, message: nil)
        }
        let result: Result = try await request(method, params: .object(params), timeout: 12)
        guard socket === source else { throw RACPClientError.notConnected }
        return result
    }

    public func tokenUsage(after cursor: TokenUsageCursor?) async throws -> TokenUsagePage {
        try await tokenUsage(after: cursor, source: .session)
    }

    public func tokenUsage(after cursor: TokenUsageCursor?, source: TokenUsageSource) async throws -> TokenUsagePage {
        var params: [String: JSONValue] = [:]
        if source == .bots { params["source"] = .string(source.rawValue) }
        if let cursor {
            params["epoch"] = .string(cursor.epoch.uuidString.lowercased())
            params["after"] = .integer(Int64(cursor.after))
        }
        let capability: RACPServerCapability = source == .bots ? .botsTokenUsage : .tokenUsage
        let page: TokenUsagePage = try await deliveryRequest(.usageTokens, capability: capability, params: params)
        guard page.after == 0 || (page.epoch == cursor?.epoch && page.after == cursor?.after),
              page.after >= 0, page.after <= 9_007_199_254_740_991 - page.entries.count,
              page.entries.count <= 250, !page.hasMore || !page.entries.isEmpty,
              Set(page.entries.map(\.digest)).count == page.entries.count,
              page.entries.allSatisfy({ entry in
                  (entry.source ?? .session) == source && entry.digest.utf8.count == 64 && entry.digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
                      && entry.date != nil && entry.tokens?.valid != false
              }) else { throw RACPClientError.protocolMismatch("Token 用量分页无效") }
        return page
    }

    public func taskHistory() async throws -> (turns: [RACPTurnRef], retention: Int) {
        var retention = 0
        let turns = try await readSnapshot("任务目录", limit: 100, id: \RACPTurnRef.id) { params in
            let page: TurnHistoryPage = try await deliveryRequest(.turnList, capability: .taskHistory, params: params)
            guard (0...10_000).contains(page.total), page.retention > 0,
                  params["cursor"] == nil || retention == page.retention,
                  page.turns.allSatisfy({ $0.sessionId?.isEmpty == false && $0.hasKnownStatus })
            else { throw RACPClientError.protocolMismatch("任务目录分页不一致") }
            retention = page.retention
            return (page.turns, page.total, page.nextCursor)
        }
        return (turns, retention)
    }

    public func taskStatus(sessionID: String, turnID: String) async throws -> RACPTurnRef {
        let result: RACPTurnResult = try await deliveryRequest(.turnGet, capability: nil, params: ["turnId": .string(turnID)])
        guard result.turn.matches(sessionID: sessionID, turnID: turnID) else { throw RACPClientError.protocolMismatch("任务身份不匹配") }
        return result.turn
    }

    public func lookupSubmission(sessionID: String, key: String) async throws -> RACPTurnRef? {
        struct Receipt: Decodable, Sendable { let turn: RACPTurnRef? }
        let result: Receipt = try await deliveryRequest(.turnLookup, capability: .taskHistory, params: [
            "sessionId": .string(sessionID), "idempotencyKey": .string(key)
        ])
        if let turn = result.turn, !turn.hasKnownStatus || !turn.matches(sessionID: sessionID, turnID: turn.id) {
            throw RACPClientError.protocolMismatch("提交回执不属于当前会话")
        }
        return result.turn
    }

    public func taskReport(sessionID: String, turnID: String) async throws -> TurnReport {
        let report: TurnReport = try await deliveryRequest(.turnReport, capability: .taskReports, params: [
            "sessionId": .string(sessionID), "turnId": .string(turnID)
        ])
        guard report.valid(sessionID: sessionID, turnID: turnID) else { throw RACPClientError.protocolMismatch("任务报告不匹配") }
        return report
    }

    public func taskReminders(enabled: Bool? = nil) async throws -> TaskNotificationPreference {
        try await deliveryRequest(.taskNotifications, capability: .taskNotifications, params: enabled.map { ["enabled": .bool($0)] } ?? [:])
    }

    public func resolveTaskNotice(_ route: TaskNotificationRoute) async throws -> ResolvedTaskNotice {
        guard case .session(let result) = try await resolveNotificationTarget(route) else {
            throw RACPClientError.protocolMismatch("通知目标无效")
        }
        return result
    }

    public func resolveNotificationTarget(_ route: TaskNotificationRoute) async throws -> ResolvedNotificationTarget {
        let target: ResolvedNotificationTarget = try await deliveryRequest(.taskResolve, capability: .taskNotifications, params: [
            "locator": .string(route.id.uuidString.lowercased())
        ])
        guard case .session(let result) = target else {
            guard serverInfo?.supports(.workspaceSoloRoutines) == true else { throw RACPClientError.protocolMismatch("通知目标无效") }
            return target
        }
        guard result.turn.matches(sessionID: result.notice.sessionId, turnID: result.notice.turnId), result.turn.hasKnownStatus,
              result.notice.kind == .approval || result.notice.kind.rawValue == result.turn.status,
              !result.actionable || (result.notice.kind == .approval && result.turn.status == "waiting_approval" &&
                                     result.notice.approvalId?.isEmpty == false && result.notice.revision != nil)
        else { throw RACPClientError.protocolMismatch("通知目标无效") }
        return target
    }
}
