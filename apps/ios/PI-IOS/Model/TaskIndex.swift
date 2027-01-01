import Foundation
import CryptoKit
import PIiOSCore

struct TaskBinding: Codable, Hashable, Sendable {
    let hostID: UUID
    let serverID: String
    let deviceID: String

    var usageScope: String {
        let identity = "\(serverID.utf8.count):\(serverID)\(deviceID)"
        return Data(SHA256.hash(data: Data(identity.utf8))).base64EncodedString()
    }
}

struct TaskIndex: Codable, Sendable {
    struct Submission: Codable, Sendable, Identifiable {
        let sessionID: String
        let attempt: SessionRequestAttempt
        let created: Date
        var draft: String = ""
        var attachments: [RACPV2Attachment] = []
        var sourceTurnID: String?
        var persistent: RACPPersistentOptions?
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
    // 这里只暂存待写入的增量，长期数据按轮次独立加密。内存夹具也沿用相同去重规则。
    private(set) var usage: [String: TokenSample] = [:]
    private(set) var usageRevision: UInt64?
    private(set) var usageCursor: TokenUsageCursor?
    private(set) var botsUsageCursor: TokenUsageCursor?
    private var usageMigrated: Bool?

    init(binding: TaskBinding) {
        self.binding = binding
    }

    private enum CodingKeys: String, CodingKey {
        case binding, revision, lastSync, retention, turns, titles, submissions, confirmedKeys
        case accepted, reports, sources, usageCursor, botsUsageCursor, usageMigrated, usageRevision
    }

    mutating func backfillUsage() {
        guard usageMigrated != true else { return }
        usageMigrated = true
        for turn in turns { recordUsage(turn) }
    }

    mutating func recordUsage(_ turn: RACPTurnRef) {
        guard let sample = TokenSample(turn) else { return }
        record(sample)
    }

    mutating func applyUsage(_ page: TokenUsagePage, source: TokenUsageSource = .session) {
        for entry in page.entries { record(entry) }
        switch source {
        case .session: usageCursor = page.cursor
        case .bots: botsUsageCursor = page.cursor
        }
    }

    private mutating func record(_ sample: TokenSample) {
        guard sample.improves(usage[sample.digest]) else { return }
        usage[sample.digest] = sample
        usageRevision = revision &+ 1
    }

    func turn(_ id: String) -> RACPTurnRef? { turns.first { $0.id.utf8.elementsEqual(id.utf8) } }

    mutating func merge(_ turn: RACPTurnRef) {
        if let offset = turns.firstIndex(where: { $0.id.utf8.elementsEqual(turn.id.utf8) }) {
            let previous = turns[offset]
            guard previous.sessionId == turn.sessionId, !previous.isFinished || previous.status == turn.status,
                  !previous.hasNewerPersistentRevision(than: turn) else { return }
            turns[offset] = turn
        } else {
            turns.insert(turn, at: 0)
        }
        recordUsage(turn)
    }

    mutating func reconcile(_ page: [RACPTurnRef], retention: Int) {
        let previous = Dictionary(turns.map { (Data($0.id.utf8), $0) }, uniquingKeysWith: { first, _ in first })
        backfillUsage()
        turns = page.map { incoming in
            let prior = previous[Data(incoming.id.utf8)]
            if let prior, prior.sessionId == incoming.sessionId,
               (prior.isFinished && !incoming.isFinished) || prior.hasNewerPersistentRevision(than: incoming) { return prior }
            if prior != incoming { recordUsage(incoming) }
            return incoming
        }
        self.retention = retention
        lastSync = Date()
        prune()
    }

    mutating func remove(_ sessions: Set<Data>) {
        backfillUsage()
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
