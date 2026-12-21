import Foundation
import PIiOSCore

struct TaskBinding: Codable, Equatable, Sendable {
    let hostID: UUID
    let serverID: String
    let deviceID: String
}

struct TaskIndex: Codable, Sendable {
    struct Submission: Codable, Sendable, Identifiable {
        let sessionID: String
        let attempt: SessionRequestAttempt
        let created: Date
        var draft: String = ""
        var attachments: [RACPV2Attachment] = []
        var sourceTurnID: String?
        var id: String { attempt.idempotencyKey }
    }

    let binding: TaskBinding
    var revision: UInt64 = 0
    var lastSync: Date?
    var retention: Int?
    var turns: [RACPTurnRef] = []
    var titles: [Data: String] = [:]
    var submissions: [Submission] = []
    var confirmedKeys: [String] = []
    var accepted: Set<Data> = []
    var reports: [TurnReport] = []
    var sources: [Data: String] = [:]

    func turn(_ id: String) -> RACPTurnRef? { turns.first { $0.id.utf8.elementsEqual(id.utf8) } }

    mutating func merge(_ turn: RACPTurnRef) {
        if let offset = turns.firstIndex(where: { $0.id.utf8.elementsEqual(turn.id.utf8) }) {
            let previous = turns[offset]
            guard previous.sessionId == turn.sessionId, !previous.isFinished || previous.status == turn.status else { return }
            turns[offset] = turn
        } else {
            turns.insert(turn, at: 0)
        }
    }

    mutating func reconcile(_ page: [RACPTurnRef], retention: Int) {
        let previous = Dictionary(turns.map { (Data($0.id.utf8), $0) }, uniquingKeysWith: { first, _ in first })
        turns = page.map { incoming in
            guard let prior = previous[Data(incoming.id.utf8)], prior.sessionId == incoming.sessionId,
                  prior.isFinished, !incoming.isFinished else { return incoming }
            return prior
        }
        self.retention = retention
        lastSync = Date()
        prune()
    }

    mutating func remove(_ sessions: Set<Data>) {
        turns.removeAll { sessions.contains(Data(($0.sessionId ?? "").utf8)) }
        submissions.removeAll { sessions.contains(Data($0.sessionID.utf8)) }
        prune()
    }

    mutating func prune() {
        let sessions = Set(turns.compactMap { $0.sessionId.map { Data($0.utf8) } } + submissions.map { Data($0.sessionID.utf8) })
        titles = titles.filter { sessions.contains($0.key) }
        let ids = Set(turns.filter(\.canAccept).map { Data($0.id.utf8) })
        accepted.formIntersection(ids)
        let visible = Set(turns.map { Data($0.id.utf8) })
        sources = sources.filter { visible.contains($0.key) && visible.contains(Data($0.value.utf8)) }
        reports.removeAll { !visible.contains(Data($0.turn.id.utf8)) }
    }

    mutating func finishSubmission(_ key: String, turn: RACPTurnRef?) {
        guard let entry = submissions.first(where: { $0.id == key }) else { return }
        if let turn {
            guard turn.matches(sessionID: entry.sessionID, turnID: turn.id) else { return }
            merge(turn)
            if let source = entry.sourceTurnID, self.turn(source)?.sessionId == entry.sessionID {
                sources[Data(turn.id.utf8)] = source
            }
            if turn.status != "uncertain" {
                confirmedKeys = Array((confirmedKeys + [key]).suffix(256))
            }
        }
        submissions.removeAll { $0.id == key }
    }

    mutating func cache(_ report: TurnReport) {
        guard let previous = turn(report.turn.id), previous.sessionId == report.turn.sessionId,
              !previous.isFinished || previous.status == report.turn.status else { return }
        merge(report.turn)
        guard report.state == .ready else { return }
        reports.removeAll { $0.turn.id == report.turn.id }
        reports.insert(report, at: 0)
        reports = Array(reports.prefix(20))
    }
}
