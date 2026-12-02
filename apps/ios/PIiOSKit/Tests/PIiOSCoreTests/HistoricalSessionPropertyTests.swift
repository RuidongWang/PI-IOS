import PIHistoryTestSupport
import XCTest
@testable import PIiOSCore

final class HistoricalSessionPropertyTests: XCTestCase {
    func testDurableReplayAppliesEachDeltaOnceAcrossGapsAndRebuilds() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let session = SessionViewModel()
            let epoch = "epoch-\(trial.index)"
            let ids = (0..<random.int(in: 1...6)).map { "item-\($0)" }
            var sequence = random.int(in: 0...100)
            session.applySnapshot(.init(cursor: .init(epoch: "previous", sequence: 99), revision: 1), replayComplete: true)
            session.applySnapshot(.init(cursor: .init(epoch: epoch, sequence: sequence), revision: 2), replayComplete: true)
            session.beginDraft(idempotencyKey: "pending", text: "unsent")
            var order: [String] = []
            var textByID: [String: String] = [:]
            for step in 0..<random.int(in: 4...24) {
                let id = random.pick(ids)
                let delta = random.pick(["a", "界", "👩🏽‍💻", "\n", "e\u{301}"]) + "\(step)"
                let oldSequence = sequence
                sequence += random.int(in: 1...9)
                let isTool = id == ids[0]
                let initial = row(id, role: isTool ? "tool" : "assistant", text: "")
                let payload: JSONValue = random.bool() ? .object(["delta": .string(delta)])
                    : .object(["event": .object(["deltaText": .string(delta)])])
                let event = RACPEvent(sequence: sequence, epoch: epoch, item: initial, payload: .object([
                    "kind": .string(isTool ? "tool.updated" : "item.delta"), "payload": payload,
                ]))
                let outdated = RACPEvent(sequence: oldSequence, epoch: epoch, item: row(id, role: "assistant", text: "outdated"))
                let fromOldEpoch = RACPEvent(sequence: sequence + 50, epoch: "previous", item: row("old", role: "assistant", text: "old"))
                XCTAssertFalse(session.applyEvents([fromOldEpoch, event, outdated, event]).needsRebuild, trial.label)
                if textByID[id] == nil { order.append(id) }
                textByID[id, default: ""] += delta
                XCTAssertEqual(session.items.map(\.id), order, trial.label)
                XCTAssertEqual(session.items.map(\.text), order.map { textByID[$0] }, trial.label)
                XCTAssertEqual(session.cursor, RACPCursor(epoch: epoch, sequence: sequence), trial.label)
                XCTAssertEqual(session.draft?.text, "unsent", trial.label)
            }
            let before = session.recoverySnapshot
            let nextEpoch = "replacement-\(trial.index)"
            let next = RACPEvent(sequence: 1, epoch: nextEpoch)
            XCTAssertEqual(session.applyEvents([RACPEvent(sequence: sequence + 1, epoch: epoch), next]),
                           .requiresSnapshotRebuild(.epochChanged(from: epoch, to: nextEpoch)), trial.label)
            XCTAssertEqual(session.recoverySnapshot, before, trial.label)
            session.applySnapshot(.init(cursor: .init(epoch: nextEpoch, sequence: 1), revision: 3), replayComplete: random.bool())
            XCTAssertTrue(session.items.isEmpty, trial.label)
            XCTAssertNil(session.draft, trial.label)
        }
    }

    func testPrependingOverlappingPagesPreservesLiveContentCursorDraftAndOrder() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let session = SessionViewModel()
            let count = random.int(in: 2...80)
            let all = (0..<count).map { row("id-\($0)", role: "assistant", text: "body-\($0)") }
            var first = random.int(in: 1...(count - 1))
            let tail = Array(all[first...])
            let cursor = RACPCursor(epoch: "ep", sequence: random.int(in: 1...400))
            let revision = random.int(in: 1...20)
            session.applySnapshot(.init(cursor: cursor, revision: revision, items: tail,
                                        activeTurn: .init(id: "active"), hasMoreHistory: true), replayComplete: true)
            session.beginDraft(idempotencyKey: "frozen", text: "pending")
            while first > 0 {
                let width = random.int(in: 1...first)
                let start = first - width
                let earlier = Array(all[start..<first])
                var page = earlier
                page.append(row(all[first].id, role: "assistant", text: "obsolete overlapping snapshot"))
                page.append(earlier[0])
                XCTAssertEqual(session.prependHistory(page, hasMore: start > 0), width, trial.label)
                XCTAssertEqual(session.prependHistory(page, hasMore: start > 0), 0, trial.label)
                XCTAssertEqual(session.items, Array(all[start...]), trial.label)
                XCTAssertEqual(session.cursor, cursor, trial.label)
                XCTAssertEqual(session.revision, revision, trial.label)
                XCTAssertEqual(session.activeTurnId, "active", trial.label)
                XCTAssertEqual(session.draft, .init(text: "pending", idempotencyKey: "frozen"), trial.label)
                XCTAssertEqual(session.hasMoreHistory, start > 0, trial.label)
                first = start
            }
        }
    }

    func testLateCompletionsNeverInterruptTheNextQueuedTurnOrReviveSettledWork() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let session = SessionViewModel()
            let ids = (0..<random.int(in: 2...10)).map { "turn-\($0)" }
            var sequence = 1
            let epoch = "ep-\(trial.index)"
            session.applySnapshot(.init(cursor: .init(epoch: epoch, sequence: sequence), revision: 1), replayComplete: true)
            func deliver(_ kind: String, _ id: String) {
                sequence += random.int(in: 1...5)
                let body: [String: JSONValue] = random.bool()
                    ? ["kind": .string(kind), "turnId": .string(id)]
                    : ["kind": .string(kind), "payload": .object(["turn": .object(["id": .string(id)])])]
                session.applyEvents([.init(sequence: sequence, epoch: epoch, payload: .object(body))])
            }
            for id in ids { deliver("turn.queued", id) }
            XCTAssertNil(session.activeTurnId, trial.label)
            XCTAssertEqual(QueuedTurn.parse(session.queuedTurns).map(\.id), ids, trial.label)
            let terminals = ["turn.completed", "turn.failed", "turn.canceled", "turn.interrupted"]
            for (index, id) in ids.enumerated() {
                deliver("turn.started", id)
                if index > 0 { deliver(random.pick(terminals), ids[index - 1]) }
                XCTAssertEqual(session.activeTurnId, id, trial.label)
                XCTAssertEqual(QueuedTurn.parse(session.queuedTurns).map(\.id), Array(ids.dropFirst(index + 1)), trial.label)
                deliver(random.pick(terminals), id)
                session.recordActiveTurn(id: id)
                XCTAssertNil(session.activeTurnId, trial.label)
            }
            session.applySnapshot(.init(cursor: .init(epoch: "new-\(epoch)", sequence: 0), revision: 2,
                                        activeTurn: .init(id: ids.last!)), replayComplete: true)
            XCTAssertNil(session.activeTurnId, trial.label)
        }
    }

    func testApprovalSnapshotsRetireMissingCardsOnceAndUseEachCardsOwnRevision() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let session = SessionViewModel()
            let ids = (0..<random.int(in: 2...12)).map { "card-\($0)" }
            var previous: Set<String> = []
            for step in 0..<8 {
                let selected = ids.filter { _ in step == 0 || (step > 1 && random.bool()) }
                let revisions = selected.map { _ in random.int(in: 1...300) }
                let cards = zip(selected, revisions).map { id, revision in
                    RACPApprovalRequest(id: id, payload: .object(["id": .string(id), "revision": .number(Double(revision))]))
                }
                let snapshot = RACPSnapshot(cursor: .init(epoch: "approvals", sequence: step), revision: 1_000 + step,
                                            pendingApprovals: cards)
                let result = session.applySnapshot(snapshot, replayComplete: random.bool())
                XCTAssertEqual(Set(result.newlyExpiredApprovalIds), previous.subtracting(selected), trial.label)
                XCTAssertEqual(session.applySnapshot(snapshot, replayComplete: true).newlyExpiredApprovalIds, [], trial.label)
                for (id, revision) in zip(selected, revisions) {
                    XCTAssertEqual(session.expectedRevisionForApproval(id: id), revision, trial.label)
                    XCTAssertFalse(session.expiredApprovalIds.contains(id), trial.label)
                }
                for id in previous.subtracting(selected) {
                    XCTAssertNil(session.expectedRevisionForApproval(id: id), trial.label)
                    XCTAssertTrue(session.expiredApprovalIds.contains(id), trial.label)
                }
                previous = Set(selected)
            }
        }
    }

    private func row(_ id: String, role: String, text: String) -> RACPItem {
        .init(id: id, payload: .object(["id": .string(id), "role": .string(role), "text": .string(text)]))
    }
}
