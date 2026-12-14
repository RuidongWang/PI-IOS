import Foundation
import Observation
import PIiOSCore
import PIiOSNet

struct LegacySessionListActivity: Equatable {
    let sessionID: Data
    let status: SessionStatusDisplay
}

@MainActor
@Observable
final class HostCatalog {
    var projects: [RACPProjectSummary] = []
    private(set) var sessions: [RACPSessionSummary] = []
    private var index: [Data: (position: Int, title: String?)] = [:]
    var legacyActivity: LegacySessionListActivity?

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
        if info?.capabilities?.value(at: ["sessionActivity"])?.boolValue != true,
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
