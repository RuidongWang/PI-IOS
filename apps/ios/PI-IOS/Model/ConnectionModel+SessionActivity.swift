import Foundation
import Observation
import PIiOSCore
import PIiOSNet

struct LegacySessionListActivity: Equatable {
    let sessionID: Data
    let status: SessionStatusDisplay
}

struct RecentTask: Identifiable {
    enum Outcome: String {
        case completed = "已完成"
        case failed = "失败"
    }

    let hostID: UUID
    let sessionID: String
    let id: Data
    let outcome: Outcome
    let settledAt: Date?
}

@MainActor
@Observable
final class HostCatalog {
    var projects: [RACPProjectSummary] = [] {
        didSet {
            let visible = Set(projects.lazy.filter { $0.archived != true }.map(\.id))
            if visible != activeProjectIDs { activeProjectIDs = visible }
        }
    }
    private(set) var activeProjectIDs: Set<String> = []
    private(set) var sessions: [RACPSessionSummary] = []
    private var index: [Data: (position: Int, title: String?)] = [:]
    var legacyActivity: LegacySessionListActivity?
    private(set) var recentTasks: [RecentTask] = []

    func recordTask(_ event: RACPEvent, hostID: UUID) {
        let outcome: RecentTask.Outcome
        switch event.kind {
        case "turn.completed": outcome = .completed
        case "turn.failed": outcome = .failed
        default: return
        }
        guard let turn = event.payload.value(at: ["payload", "turn"]),
              let turnID = turn.value(at: ["id"])?.stringValue, !turnID.isEmpty,
              let sessionID = turn.value(at: ["sessionId"])?.stringValue, !sessionID.isEmpty,
              event.sessionId?.utf8.elementsEqual(sessionID.utf8) != false,
              event.payload.value(at: ["turnId"])?.stringValue?.utf8.elementsEqual(turnID.utf8) != false,
              turn.value(at: ["status"])?.stringValue == (outcome == .completed ? "completed" : "failed") else { return }
        let id = Data(turnID.utf8)
        guard !recentTasks.contains(where: { $0.hostID == hostID && $0.id == id }) else { return }
        let settledAt = turn.value(at: ["settledAt"])?.stringValue.flatMap { timestamp in
            (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(timestamp))
                ?? (try? Date.ISO8601FormatStyle().parse(timestamp))
        }
        recentTasks.insert(RecentTask(hostID: hostID, sessionID: sessionID, id: id, outcome: outcome, settledAt: settledAt), at: 0)
        if recentTasks.count > 50 { recentTasks.removeLast() }
    }

    func removeTasks(hostID: UUID, sessionIDs: Set<Data>? = nil) {
        recentTasks.removeAll { task in
            task.hostID == hostID && (sessionIDs?.contains(Data(task.sessionID.utf8)) ?? true)
        }
    }

    func session(for sessionID: String) -> RACPSessionSummary? {
        guard let position = index[Data(sessionID.utf8)]?.position else { return nil }
        return sessions[position]
    }

    func replaceSessions(_ summaries: [RACPSessionSummary]) {
        var updated: [Data: (position: Int, title: String?)] = [:]
        updated.reserveCapacity(summaries.count)
        for (position, summary) in summaries.enumerated() {
            let key = Data(summary.id.utf8)
            if updated[key] == nil { updated[key] = (position, summary.title) }
        }
        index = updated
        sessions = summaries
    }

    func title(for sessionID: String) -> String? {
        index[Data(sessionID.utf8)]?.title
    }

    func apply(_ activity: RACPSessionActivity, to key: Data) {
        guard let position = index[key]?.position else { return }
        var updated = sessions[position]
        activity.apply(to: &updated)
        if updated != sessions[position] { sessions[position] = updated }
    }
}

extension ConnectionModel {
    func applySessionActivity(_ change: RACPHostChange) {
        guard let id = change.sessionId,
              let payload = change.payload.value(at: ["payload"]),
              let activity = try? RACPSessionActivity.decoded(from: payload) else { return }
        let key = Data(id.utf8)
        if catalogLoadStage != nil { catalogActivityDuringLoad[key] = activity }
        catalog.apply(activity, to: key)
    }

    func sessionsMergingActivity(_ summaries: [RACPSessionSummary]) -> [RACPSessionSummary] {
        guard !catalogActivityDuringLoad.isEmpty else { return summaries }
        return summaries.map { original in
            guard let activity = catalogActivityDuringLoad[Data(original.id.utf8)] else { return original }
            var updated = original
            activity.apply(to: &updated)
            return updated
        }
    }

    func updateLegacySessionActivity() {
        let next: LegacySessionListActivity?
        if info?.supports(.sessionActivity) != true,
           state.isOnline, let id = session.attachedSessionId,
           session.view.sessionId?.utf8.elementsEqual(id.utf8) == true {
            let status: SessionStatusDisplay = !session.pendingApprovals.isEmpty ? .pending
                : session.isTurnRunning ? .running : !session.queuedTurns.isEmpty ? .queued : .idle
            next = LegacySessionListActivity(sessionID: Data(id.utf8), status: status)
        } else {
            next = nil
        }
        if legacySessionListActivity != next { legacySessionListActivity = next }
    }

    func sessionListStatus(_ summary: RACPSessionSummary) -> SessionStatusDisplay {
        guard state.isOnline else { return .offline }
        if let local = legacySessionListActivity, local.sessionID == Data(summary.id.utf8),
           session.openingSessionID == nil,
           session.attachedSessionId?.utf8.elementsEqual(summary.id.utf8) == true {
            return local.status
        }
        return SessionStatusDisplay(summary: summary)
    }
}
