import Foundation
import XCTest
@testable import PIiOSCore

final class TurnControlTests: XCTestCase {
    func testTurnReportsPreserveProgressReferencesAndVerifiedOutcomes() {
        XCTAssertNoThrow(try checkProgressSurvivesReconnectAndLateEventsDoNotReviveTurn())
        XCTAssertNoThrow(try checkToolDurationAndBranchIdentityUseCanonicalHistoryData())
        XCTAssertNoThrow(try checkFileMentionsReplaceOnlyTheFinalTokenAndRespectSpaces())
        XCTAssertNoThrow(try checkExecutionSuccessDoesNotProveTestsPassedOrPermitAnotherTurn())
    }

    private func checkProgressSurvivesReconnectAndLateEventsDoNotReviveTurn() throws {
        let reducer = SessionViewModel()
        func event(_ sequence: Int, _ kind: String, _ id: String, _ phase: String, status: String = "running") throws -> RACPEvent {
            let data = Data("""
            {"sequence":\(sequence),"epoch":"ep","kind":"\(kind)","turnId":"\(id)","payload":{"turn":{
              "id":"\(id)","status":"\(status)","budget":{"maxTokens":100},"progress":{
                "requests":2,"phase":"\(phase)","retry":{"attempt":1,"maxAttempts":3,"delayMs":2000},
                "tokens":{"input":10,"output":5,"cacheRead":8,"cacheWrite":0,"total":23},
                "context":{"tokens":25,"contextWindow":100},"sessionTokens":99
              }
            }}}
            """.utf8)
            return try JSONDecoder().decode(RACPEvent.self, from: data)
        }
        reducer.applyEvents([try event(1, "turn.started", "one", "running"), try event(2, "agent.progress", "one", "retrying")])
        let snapshot = try XCTUnwrap(reducer.recoverySnapshot)
        let restored = SessionViewModel()
        restored.applySnapshot(try JSONDecoder().decode(RACPSnapshot.self, from: JSONEncoder().encode(snapshot)), replayComplete: true)
        XCTAssertEqual(restored.activeTurn?.progress?.retry?.attempt, 1)
        XCTAssertEqual(restored.activeTurn?.progress?.context?.fraction, 0.25)
        XCTAssertEqual(restored.activeTurn?.budget?.maxTokens, 100)
        restored.applyEvents([try event(3, "agent.progress", "one", "compacting"), try event(4, "agent.progress", "other", "retrying")])
        XCTAssertEqual(restored.activeTurn?.progress?.phase, "compacting")
        restored.recordActiveTurn(id: "one", details: snapshot.activeTurn)
        XCTAssertEqual(restored.activeTurn?.progress?.phase, "compacting")
        restored.applyEvents([try event(5, "turn.completed", "one", "running", status: "completed"), try event(6, "agent.progress", "one", "retrying")])
        XCTAssertNil(restored.activeTurn)
        XCTAssertNil(restored.activeTurnId)
        XCTAssertNil(restored.lastTurnFailure)
        XCTAssertEqual(restored.lastTurn?.progress?.tokens.total, 23)
        restored.recordSettledTurn(id: "one", details: snapshot.activeTurn)
        XCTAssertEqual(restored.lastTurn?.status, "completed")
        XCTAssertEqual(restored.recoverySnapshot?.lastTurn?.progress?.sessionTokens, 99)
        let failure = try JSONDecoder().decode(RACPEvent.self, from: Data(#"{"epoch":"ep","sequence":7,"kind":"turn.failed","payload":{"turn":{"id":"two","status":"failed","settledReason":"budget_time"}}}"#.utf8))
        restored.applyEvents([failure])
        XCTAssertEqual(restored.lastTurnFailure, .controlled(turnID: "two", reason: "budget_time"))
        restored.resetForSession()
        XCTAssertNil(restored.lastTurn)
        XCTAssertNil(restored.lastTurnFailure)
    }

    private func checkToolDurationAndBranchIdentityUseCanonicalHistoryData() throws {
        let model = SessionViewModel()
        let completion = try JSONDecoder().decode(RACPEvent.self, from: Data(#"{"sequence":1,"kind":"tool.completed","payload":{"itemId":"tool","durationMs":0,"status":"completed","result":{}}}"#.utf8))
        let item = try JSONDecoder().decode(RACPEvent.self, from: Data(#"{"sequence":2,"kind":"item.completed","payload":{"item":{"id":"tool","role":"toolResult","itemType":"tool","text":"ok"}}}"#.utf8))
        model.applyEvents([completion, item])
        XCTAssertEqual(model.items.first?.toolDurationMs, 0)
        XCTAssertNil(model.items.first?.branchEntryID)
        let live = try RACPItem(payload: .object(["id": .string("temp"), "historyItemId": .string("native"), "role": .string("user")]))
        XCTAssertEqual(live.branchEntryID, "native")
        let history = try RACPItem(payload: .object(["id": .string("saved"), "status": .string("completed"), "role": .string("assistant")]))
        XCTAssertEqual(history.branchEntryID, "saved")
        let echo = try RACPItem(payload: .object(["id": .string("local-user-1"), "role": .string("user")]))
        XCTAssertNil(echo.branchEntryID)
    }

    private func checkFileMentionsReplaceOnlyTheFinalTokenAndRespectSpaces() throws {
        XCTAssertNil(ProjectFileMention(draft: "dev@example.com"))
        XCTAssertNil(ProjectFileMention(draft: "@previous file"))
        XCTAssertNil(ProjectFileMention(draft: "@" + String(repeating: "文", count: 86)))
        let mention = try XCTUnwrap(ProjectFileMention(draft: "对照 @old\n@src/新"))
        XCTAssertEqual(mention.query, "src/新")
        XCTAssertEqual(mention.inserting("src/新 文件.swift"), "对照 @old\n\"./src/新 文件.swift\" ")
        XCTAssertNil(ProjectFileMention(draft: mention.inserting("src/新 文件.swift")))
    }

    func testPersistentResumeAndSteeringPreserveSubmissionAndBudgetIdentity() {
        XCTAssertNoThrow(try checkPersistentCheckpointRestoresAfterDisconnectAndOnlyOffersSafeResume())
        XCTAssertNoThrow(try checkPersistentNamedEventIsDistinctFromUserSteering())
        XCTAssertNoThrow(try checkPersistentOptionsAndConfirmedResumeRemainBoundToSubmission())
        XCTAssertNoThrow(try checkPersistentUnlimitedBudgetSurvivesRetryAndStaysOutOfNormalTurns())
        XCTAssertNoThrow(try checkBudgetRetriesPreserveLimitsAndMutationKeysDoNotCollide())
    }

    private func checkPersistentCheckpointRestoresAfterDisconnectAndOnlyOffersSafeResume() throws {
        func event(_ sequence: Int, _ kind: String, _ status: String, _ phase: String) throws -> RACPEvent {
            let json = """
            {"sequence":\(sequence),"epoch":"ep","kind":"\(kind)","turnId":"a","payload":{"turn":{
              "id":"a","sessionId":"s","status":"\(status)","persistent":{
                "phase":"\(phase)","goal":"修复并验证","options":{"enabled":true,"requiredText":["证据"]},
                "constraints":[],"criteria":[],"completed":["已定位"],"remaining":["待验证"],
                "failedApproaches":[],"evidence":[],"nextAction":"核对结果","verification":"unconfirmed",
                "checks":2,"continuations":1,"replans":0,"stalled":0,"lastProgressAt":"2026-01-01T00:00:00Z"
              }
            }}}
            """
            return try JSONDecoder().decode(RACPEvent.self, from: Data(json.utf8))
        }
        for (phase, status, resumable) in [("paused", "interrupted", true), ("uncertain", "uncertain", true),
                                           ("stopped", "interrupted", false), ("completed", "completed", false)] {
            let reducer = SessionViewModel()
            let waiting = try event(2, "agent.progress", "running", "waiting_event")
            reducer.applyEvents([try event(1, "turn.started", "running", "working"), waiting])
            XCTAssertEqual(reducer.activeTurn?.persistent?.phase, "waiting_event")
            let end = try event(3, status == "completed" ? "turn.completed" : "turn.interrupted", status, phase)
            reducer.applyEvents([end])
            let snapshot = try XCTUnwrap(reducer.recoverySnapshot)
            let restored = SessionViewModel()
            restored.applySnapshot(try JSONDecoder().decode(RACPSnapshot.self, from: JSONEncoder().encode(snapshot)), replayComplete: true)
            restored.applyEvents([try event(4, "agent.progress", "running", "working")])
            XCTAssertNil(restored.activeTurn)
            let state = try XCTUnwrap(restored.lastTurn?.persistent)
            XCTAssertEqual(state.phase, phase)
            XCTAssertEqual(state.canResume, resumable)
            XCTAssertEqual(state.completed, ["已定位"])
            XCTAssertEqual(state.options.requiredText, ["证据"])
        }
    }

    private func checkPersistentNamedEventIsDistinctFromUserSteering() throws {
        for name in [nil, "ci-finished"] {
            let params = RACPTurnSteerParams(sessionId: "s", turnId: "t", text: "result", context: .init(requestId: "r"), event: name)
            let json = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(params))
            XCTAssertEqual(json.value(at: ["event"]), name.map(JSONValue.string))
        }
    }

    private func checkPersistentOptionsAndConfirmedResumeRemainBoundToSubmission() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let keys = SessionRequestKeyStore(fileURL: file)
        var options = RACPPersistentOptions()
        options.plannerModelId = "planner"
        options.requiredText = ["private criterion"]
        let identity = SessionRequestIdentity(hostID: "h", sessionID: "s", action: .turn(text: "draft"))
        let first = try keys.prepareSubmission(identity, persistent: options)
        let resume = RACPPersistentOptions.resume(confirmedTurnID: "paused")
        let retry = try SessionRequestKeyStore(fileURL: file).prepareSubmission(identity, persistent: resume)
        XCTAssertTrue(retry.isRetry)
        XCTAssertEqual(retry.attempt, first.attempt)
        XCTAssertEqual(retry.attempt.persistentDigest, try options.digest())
        XCTAssertNotEqual(retry.attempt.persistentDigest, try resume.digest())
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("private criterion"))
        let params = RACPTurnStartParams(sessionId: "s", input: .init(text: "核对后继续"), context: .init(requestId: "r"), persistent: resume)
        let json = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(params))
        XCTAssertEqual(json.value(at: ["persistent", "confirmResume"])?.boolValue, true)
        XCTAssertEqual(json.value(at: ["persistent", "resumeTurnId"])?.stringValue, "paused")
        XCTAssertNil(json.value(at: ["persistent", "plannerModelId"]))
    }

    private func checkPersistentUnlimitedBudgetSurvivesRetryAndStaysOutOfNormalTurns() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let identity = SessionRequestIdentity(hostID: "host", sessionID: "s", action: .turn(text: "draft"))
        let keys = SessionRequestKeyStore(fileURL: file)
        let budget = RACPTurnBudget(maxRequests: 0, maxTokens: 7500, maxSeconds: 0)
        XCTAssertFalse(budget.isValid)
        XCTAssertTrue(budget.isValid(persistent: true))
        XCTAssertEqual(budget.ordinaryLimits, RACPTurnBudget(maxTokens: 7500))
        XCTAssertNil(RACPTurnBudget(maxTokens: 0, maxSeconds: 0).ordinaryLimits)
        XCTAssertFalse(RACPTurnBudget(maxTokens: -1).isValid(persistent: true))
        XCTAssertFalse(RACPTurnBudget(maxSeconds: 86_401).isValid(persistent: true))
        XCTAssertThrowsError(try keys.prepareSubmission(identity, budget: budget))
        let initial = try keys.prepareSubmission(identity, budget: budget, persistent: .init())
        let retry = try SessionRequestKeyStore(fileURL: file).prepareSubmission(identity)
        XCTAssertTrue(retry.isRetry)
        XCTAssertEqual(retry.attempt.budget, budget)
        XCTAssertEqual(retry.attempt, initial.attempt)
    }

    private func checkBudgetRetriesPreserveLimitsAndMutationKeysDoNotCollide() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let keys = SessionRequestKeyStore(fileURL: root.appendingPathComponent("keys.json"))
        func key(_ action: SessionRequestAction, item: String? = nil) throws -> String {
            try keys.prepare(.init(hostID: "host", sessionID: "session", itemID: item, action: action)).idempotencyKey
        }
        let budget = RACPTurnBudget(maxRequests: 2, maxTokens: 10_000, maxSeconds: 120)
        XCTAssertTrue(budget.isValid)
        XCTAssertFalse(RACPTurnBudget().isValid)
        XCTAssertFalse(RACPTurnBudget(maxSeconds: 86_401).isValid)
        let action = SessionRequestAction.turn(text: "draft")
        let identity = SessionRequestIdentity(hostID: "host", sessionID: "session", action: action)
        let first = try keys.prepareSubmission(identity, admission: .queue, budget: budget)
        let reopened = SessionRequestKeyStore(fileURL: root.appendingPathComponent("keys.json"))
        let retry = try reopened.prepareSubmission(identity)
        XCTAssertTrue(retry.isRetry)
        XCTAssertEqual(retry.attempt, first.attempt)
        XCTAssertEqual(retry.attempt.budget, budget)
        try reopened.acknowledge(retry.attempt)
        XCTAssertNil(try keys.prepare(identity).budget)
        XCTAssertNotEqual(try key(.branch, item: "entry1"), try key(.branch, item: "entry2"))
        XCTAssertNotEqual(try key(.compact(providerID: "p", modelID: "m")), try key(action))
        let params = RACPTurnStartParams(sessionId: "session", input: .init(text: "draft"), context: .init(requestId: "req"), budget: budget)
        let json = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(params))
        XCTAssertEqual(json.value(at: ["budget", "maxTokens"])?.intValue, 10_000)
        XCTAssertNil(json.value(at: ["input", "budget"]))
    }
}
