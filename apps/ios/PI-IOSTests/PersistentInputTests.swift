import XCTest
import PIiOSCore
import PIiOSNet
@testable import PI_IOS

@MainActor
final class PersistentInputTests: XCTestCase {
    func testOnlyCurrentCompleteChoicesCanSeedAResume() throws {
        func waiting(_ question: String, revision: Int = 1) throws -> RACPTurnRef {
            let encoded = String(decoding: try JSONEncoder().encode(question), as: UTF8.self)
            let json = """
            {"id":"T","sessionId":"S","status":"failed","settledReason":"persistent_needs_input",
             "persistent":{"options":{"enabled":true},"goal":"核对数据","phase":"needs_input","revision":\(revision),
             "criteria":["原验收条件"],"completed":[],"remaining":[],"constraints":[],"failedApproaches":[],
             "evidence":[],"nextAction":\(encoded),"verification":"unconfirmed","checks":1,"continuations":0,
             "replans":0,"stalled":0,"lastProgressAt":"2026-01-01T00:00:00Z"}}
            """
            return try JSONDecoder().decode(RACPTurnRef.self, from: Data(json.utf8))
        }
        let prefix = String(repeating: "已检查。", count: 120)
        let text = prefix + "请决定下一步：A. 提供原件；B. 单独验证，不接入实盘。建议选择 B，以便继续验证。"
        let wire = #"{"persistent":{"action":"needs_input","reason":"\#(text)"}}"#
        let source = RACPItem(id: "message", payload: .object([
            "role": .string("assistant"), "turnId": .string("T"), "text": .string(wire)
        ]))
        let turn = try waiting(prefix)
        XCTAssertEqual(PersistentQuestion.reason(in: "```json\n\(wire)\n```"), text)
        XCTAssertNil(PersistentQuestion.reason(in: "示例：" + wire))
        XCTAssertNil(PersistentQuestion.reason(in: wire.replacingOccurrences(of: "needs_input", with: "completed")))
        XCTAssertTrue(try XCTUnwrap(PersistentQuestion(turn: turn, items: [])).choices.isEmpty)
        for plain in ["请补充数据来源", "A. 预案；C. 缺少选项", "A. 等待；2. 模糊", "1.0.0 和 2.0.0"] {
            XCTAssertTrue(try XCTUnwrap(PersistentQuestion(turn: waiting(plain), items: [])).choices.isEmpty)
        }
        let numbered = try XCTUnwrap(PersistentQuestion(turn: waiting("1）暂停\n2）补充数据"), items: []))
        XCTAssertEqual(numbered.choices.map(\.text), ["暂停", "补充数据"])
        let session = SessionController()
        session.isOnline = true
        session.attachedSessionId = "S"
        session.view.sessionId = "S"
        session.view.lastTurn = turn
        session.view.items = [source]
        session.draftText = "保留这份草稿"
        let inbox = TaskInbox()
        let request = try XCTUnwrap(PersistentInputRequest(session: session, turn: turn, fromSend: false))
        XCTAssertEqual(request.question.text, text)
        XCTAssertEqual(request.question.choices.map(\.text), ["提供原件", "单独验证，不接入实盘"])
        let choice = try XCTUnwrap(request.question.choices.last)
        let reply = request.reply(selecting: choice, supplement: request.original)
        XCTAssertEqual(reply, "选择 B：单独验证，不接入实盘\n\n保留这份草稿")
        XCTAssertEqual(request.reply(selecting: choice, supplement: reply), reply)
        session.view.lastTurn = try waiting(prefix, revision: 2)
        XCTAssertFalse(request.prepare(reply: reply, session: session, tasks: inbox))
        session.view.lastTurn = turn
        session.draftText = "新的内容"
        XCTAssertFalse(request.prepare(reply: reply, session: session, tasks: inbox))
        XCTAssertNil(session.nextPersistent)
        XCTAssertEqual(session.draftText, "新的内容")
        session.draftText = request.original
        XCTAssertTrue(request.prepare(reply: reply, session: session, tasks: inbox))
        XCTAssertEqual(session.makeSendIntent()?.persistent, .resume(confirmedTurnID: "T"))
        XCTAssertFalse(request.prepare(reply: reply, session: session, tasks: inbox))
    }
}
