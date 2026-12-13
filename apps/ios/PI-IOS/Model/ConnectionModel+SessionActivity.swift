import Foundation
import PIiOSCore
import PIiOSNet

struct LegacySessionListActivity: Equatable {
    let sessionID: Data
    let status: SessionStatusDisplay
}

extension ConnectionModel {
    func applySessionActivity(_ change: RACPHostChange) {
        guard let id = change.sessionId,
              let payload = change.payload.value(at: ["payload"]),
              let activity = try? RACPSessionActivity.decoded(from: payload) else { return }
        if catalogLoadStage != nil {
            catalogActivityDuringLoad[Data(id.utf8)] = activity
        }
        guard let index = sessions.firstIndex(where: { $0.id.utf8.elementsEqual(id.utf8) }) else { return }
        var updated = sessions[index]
        activity.apply(to: &updated)
        if updated != sessions[index] { sessions[index] = updated }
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
