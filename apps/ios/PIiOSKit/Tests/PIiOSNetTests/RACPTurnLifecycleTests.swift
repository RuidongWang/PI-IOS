import Foundation
import PIiOSCore
import PIHistoryTestSupport
import XCTest

@testable import PIiOSNet

final class RACPTurnLifecycleTests: XCTestCase {
    func testReceiptsAndReopenResultsApplyOnlyToTheCurrentWritableTurn() async {
        await assertAsyncNoThrow(checkReadOnlySessionRejectsSendingUntilAValidatedReopen)
        await assertAsyncNoThrow(checkLateQueuedResponseDoesNotEnterReplacementSession)
        await assertAsyncNoThrow(checkSameSessionSnapshotSupersedesPendingTurnReceipts)
        await assertAsyncNoThrow(checkTurnAdmittedToQueueAfterSnapshotRemainsVisible)
        await assertAsyncNoThrow(checkRetriedQueuedReceiptUsesCurrentUncertainTurn)
        await assertAsyncNoThrow(checkUnverifiedLegacyRetryAcknowledgesWithoutOptimisticTurnState)
        await assertAsyncNoThrow(checkLateSessionReadCannotClearTurnStartedWhileItWasPending)
        await assertAsyncNoThrow(checkLateRunningStartResponseDoesNotReviveCompletedTurn)
        await assertAsyncNoThrow(checkCompletedResponseDoesNotEraseNextRunningTurn)
        await assertAsyncNoThrow(checkFailedTurnStaysVisibleWhenRunningReceiptArrivesLate)
        await assertAsyncNoThrow(checkSessionGetNilActiveTurnClearsStaleRunningTurnAndActiveItems)
    }

    private func checkReadOnlySessionRejectsSendingUntilAValidatedReopen() async throws {
        let socket = DeferredTurnSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: "session_2")
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }
        socket.setReadOnlyReason("append_unverified")
        _ = try await client.attach(sessionId: "session_2", subscribe: false)
        do {
            _ = try await client.startTurn(sessionId: "session_2", text: "draft", admission: nil, idempotencyKey: "draft", timeout: 1)
            XCTFail("A read-only session accepted the draft")
        } catch let error as RACPClientError {
            XCTAssertEqual(error, .server(code: .sessionReadOnly, message: "append_unverified"))
        }

        socket.setReadOnlyReason(nil)
        _ = try await client.attach(sessionId: "session_2", subscribe: false)
        let start = Task {
            try await client.startTurn(sessionId: "session_2", text: "draft", admission: nil, idempotencyKey: "draft")
        }
        await fulfillment(of: [socket.startReceived], timeout: 2)
        socket.finishTurn(status: "completed")
        let result = try await start.value
        XCTAssertEqual(result.turn.status, "completed")
        await socket.close()
    }

    private func checkLateQueuedResponseDoesNotEnterReplacementSession() async throws {
        let socket = DeferredTurnSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: "session_1")
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }
        let start = Task {
            try await client.startTurn(sessionId: "session_1", text: "old draft", admission: .queue, idempotencyKey: "old-attempt")
        }
        await fulfillment(of: [socket.startReceived], timeout: 2)
        _ = try await client.attach(sessionId: "session_2", subscribe: false)
        socket.finishTurn(status: "queued")

        let result = try await start.value
        XCTAssertEqual(result.turn.id, "turn_fast")
        let current = await client.sessionView()
        XCTAssertEqual(current.sessionId, "session_2")
        XCTAssertTrue(current.queuedTurns.isEmpty)
        XCTAssertNil(current.runningTurnId)
        await socket.close()
    }

    private func checkRetriedQueuedReceiptUsesCurrentUncertainTurn() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("requests.json")
        let request = SessionRequestIdentity(hostID: "host", sessionID: "session_1", action: .turn(text: "draft"))
        let first = try SessionRequestKeyStore(fileURL: file).prepareSubmission(request, admission: .queue)
        let retry = try SessionRequestKeyStore(fileURL: file).prepareSubmission(request)
        XCTAssertFalse(first.isRetry)
        XCTAssertTrue(retry.isRetry)
        XCTAssertEqual(first.attempt, retry.attempt)

        let socket = DeferredTurnSocket(statusForGet: "uncertain")
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: "session_1")
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }
        let send = Task {
            try await client.startTurn(
                sessionId: "session_1", text: "draft", admission: retry.attempt.admission,
                idempotencyKey: retry.attempt.idempotencyKey, isRetry: retry.isRetry, timeout: 3
            )
        }
        await fulfillment(of: [socket.startReceived], timeout: 2)
        socket.finishTurn(status: "queued")
        let reconciled = try await send.value

        XCTAssertEqual(reconciled.turn.status, "uncertain")
        let view = await client.sessionView()
        XCTAssertTrue(view.queuedTurns.isEmpty)
        XCTAssertNil(view.runningTurnId)
        await socket.close()
    }

    private func checkLateRunningStartResponseDoesNotReviveCompletedTurn() async throws {
        let socket = DeferredTurnSocket()
        let client = RACPClient(
            testingSocket: socket,
            subscriptionId: "sub_1",
            subscribedSessionId: "session_1"
        )
        let pump = socket.forwardInbound(to: client)
        let start = Task {
            try await client.startTurn(
                sessionId: "session_1",
                text: "a very short task",
                admission: nil,
                idempotencyKey: "turn_fast"
            )
        }
        await fulfillment(of: [socket.startReceived], timeout: 2)

        socket.enqueue(Self.event(
            sequence: 1,
            kind: "turn.started",
            turn: #"{"id":"turn_fast","status":"running"}"#
        ))
        socket.enqueue(Self.event(
            sequence: 2,
            kind: "turn.completed",
            turn: #"{"id":"turn_fast","status":"completed"}"#
        ))
        await fulfillment(of: [socket.completionReduced], timeout: 2)
        var view = await client.sessionView()
        XCTAssertNil(view.runningTurnId)

        socket.finishTurn(status: "running")
        _ = try await start.value
        view = await client.sessionView()
        XCTAssertNil(view.runningTurnId, "迟到的 start 响应不得复活已经完成的 turn")
        XCTAssertTrue(view.activeItems.isEmpty)

        await socket.close()
        pump.cancel()
    }

    private func checkCompletedResponseDoesNotEraseNextRunningTurn() async throws {
        let socket = DeferredTurnSocket()
        let client = RACPClient(
            testingSocket: socket,
            subscriptionId: "sub_1",
            subscribedSessionId: "session_1"
        )
        let pump = socket.forwardInbound(to: client)
        let start = Task {
            try await client.startTurn(
                sessionId: "session_1",
                text: "previous queued turn",
                admission: .queue,
                idempotencyKey: "turn_fast"
            )
        }
        await fulfillment(of: [socket.startReceived], timeout: 2)
        socket.enqueue(Self.event(
            sequence: 1,
            kind: "turn.started",
            turn: #"{"id":"turn_next","status":"running"}"#,
            turnID: "turn_next"
        ))
        socket.finishTurn(status: "completed")
        _ = try await start.value

        let view = await client.sessionView()
        XCTAssertEqual(view.runningTurnId, "turn_next", "上一轮完成响应不得清掉已提升的下一轮")
        XCTAssertTrue(view.queuedTurns.isEmpty)

        await socket.close()
        pump.cancel()
    }

    private func checkFailedTurnStaysVisibleWhenRunningReceiptArrivesLate() async throws {
        let socket = DeferredTurnSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: "sub_1", subscribedSessionId: "session_1")
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }
        let start = Task {
            try await client.startTurn(sessionId: "session_1", text: "draft", admission: nil, idempotencyKey: "draft")
        }
        await fulfillment(of: [socket.startReceived], timeout: 2)
        let failure = Self.event(sequence: 1, kind: "turn.failed", turn: #"{"id":"turn_fast","status":"failed"}"#)
        await client.receiveForTesting(failure)
        socket.finishTurn(status: "running")
        _ = try await start.value

        let view = await client.sessionView()
        XCTAssertEqual(view.lastTurnFailure, .execution(turnID: "turn_fast"))
        XCTAssertEqual(view.cursor?.sequence, 1)
        XCTAssertNil(view.runningTurnId)
        await socket.close()
    }

    private func checkSameSessionSnapshotSupersedesPendingTurnReceipts() async throws {
        for status in ["running", "queued"] {
            let socket = DeferredTurnSocket(statusForGet: "completed", snapshotActiveTurnID: "turn_new")
            let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: "session_1")
            let pump = socket.forwardInbound(to: client)
            defer { pump.cancel() }

            let start = Task {
                try await client.startTurn(
                    sessionId: "session_1", text: "old", admission: .queue, idempotencyKey: "old", timeout: 3
                )
            }
            await fulfillment(of: [socket.startReceived], timeout: 2)
            _ = try await client.attach(sessionId: "session_1", subscribe: false)
            socket.finishTurn(status: status)

            let result = try await start.value
            let current = await client.sessionView()
            XCTAssertTrue(result.accepted)
            XCTAssertEqual(result.turn.status, "completed")
            XCTAssertEqual(current.runningTurnId, "turn_new")
            XCTAssertTrue(current.queuedTurns.isEmpty)
            await socket.close()
        }
    }

    private func checkTurnAdmittedToQueueAfterSnapshotRemainsVisible() async throws {
        let socket = DeferredTurnSocket(statusForGet: "queued", snapshotActiveTurnID: "turn_current", deferAttach: true)
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: "session_1")
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }

        let start = Task {
            try await client.startTurn(
                sessionId: "session_1", text: "queued after snapshot", admission: .queue, idempotencyKey: "new", timeout: 3
            )
        }
        await fulfillment(of: [socket.startReceived], timeout: 2)
        let attach = Task { try await client.attach(sessionId: "session_1", subscribe: false) }
        await fulfillment(of: [socket.attachReceived], timeout: 2)
        socket.finishTurn(status: "queued")
        let installation = await client.snapshotInstallation
        let clock = ContinuousClock()
        let limit = clock.now.advanced(by: .seconds(2))
        while installation?.completion.waitingCount == 0, clock.now < limit {
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTAssertEqual(installation?.completion.waitingCount, 1, "receipt must wait for the pending snapshot")
        socket.finishAttachment()
        _ = try await attach.value

        let result = try await start.value
        let current = await client.sessionView()
        XCTAssertTrue(result.accepted)
        XCTAssertEqual(current.runningTurnId, "turn_current")
        XCTAssertEqual(current.queuedTurns.map(\.id), [result.turn.id])
        XCTAssertEqual(current.queuedTurns.first?.text, "queued after snapshot")
        await socket.close()
    }

    private func checkUnverifiedLegacyRetryAcknowledgesWithoutOptimisticTurnState() async throws {
        let socket = DeferredTurnSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: "session_1")
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }

        let start = Task {
            try await client.startTurn(
                sessionId: "session_1", text: "retry", admission: .queue, idempotencyKey: "retry", isRetry: true, timeout: 3
            )
        }
        await fulfillment(of: [socket.startReceived], timeout: 2)
        socket.finishTurn(status: "queued")

        let result = try await start.value
        let current = await client.sessionView()
        XCTAssertTrue(result.accepted)
        XCTAssertEqual(result.turn.status, "queued")
        XCTAssertTrue(current.queuedTurns.isEmpty)
        XCTAssertNil(current.runningTurnId)
        await socket.close()
    }

    private func checkLateSessionReadCannotClearTurnStartedWhileItWasPending() async throws {
        let socket = DeferredTurnSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: "sub_1", subscribedSessionId: "session_1")
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }

        let read = Task { try await client.getSession(id: "session_1") }
        await fulfillment(of: [socket.sessionReadReceived], timeout: 2)
        await client.receiveForTesting(Self.event(
            sequence: 1, kind: "turn.started",
            turn: #"{"id":"turn_new","status":"running"}"#, turnID: "turn_new"
        ))
        socket.finishSessionRead()

        let result = try await read.value
        let current = await client.sessionView()
        XCTAssertNil(result.activeTurnId)
        XCTAssertEqual(current.runningTurnId, "turn_new")
        await socket.close()
    }

    private func checkSessionGetNilActiveTurnClearsStaleRunningTurnAndActiveItems() async throws {
        let socket = DeferredTurnSocket(snapshotActiveTurnID: "turn_stale")
        let client = RACPClient(testingSocket: socket, subscriptionId: "sub_1", subscribedSessionId: "session_1")
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }

        _ = try await client.attach(sessionId: "session_1", subscribe: false)
        var view = await client.sessionView()
        XCTAssertEqual(view.runningTurnId, "turn_stale")

        let read = Task { try await client.getSession(id: "session_1") }
        await fulfillment(of: [socket.sessionReadReceived], timeout: 2)
        socket.finishSessionRead()
        let summary = try await read.value
        XCTAssertNil(summary.activeTurnId)

        view = await client.sessionView()
        XCTAssertNil(view.runningTurnId, "session/get 返回 activeTurnId=nil 应清理残留的运行态")
        XCTAssertTrue(view.activeItems.isEmpty)
        await socket.close()
    }

    private static func event(sequence: Int, kind: String, turn: String, turnID: String = "turn_fast") -> Data {
        Data("""
        {"jsonrpc":"2.0","method":"events/event","params":{"event":{"scope":"session","kind":"\(kind)","epoch":"epoch_1","sequence":\(sequence),"sessionId":"session_1","turnId":"\(turnID)","payload":{"turn":\(turn)}}}}
        """.utf8)
    }
}

private final class DeferredTurnSocket: RACPSocket, @unchecked Sendable {
    let inbound: AsyncStream<Data>
    let startReceived = XCTestExpectation(description: "turn/start received without a response")
    let attachReceived = XCTestExpectation(description: "session/attach received without a response")
    let sessionReadReceived = XCTestExpectation(description: "session/get received without a response")
    let completionReduced = XCTestExpectation(description: "completion event reduced")

    private let continuation: AsyncStream<Data>.Continuation
    private let lock = NSLock()
    private var requestID: Any?
    private var sessionReadID: Any?
    private var deferredAttachment: Data?
    private var sawCompletion = false
    private var readOnlyReason: String?
    private let statusForGet: String?
    private let snapshotActiveTurnID: String?
    private let deferAttach: Bool

    private func withLock<T>(_ work: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return work()
    }

    init(statusForGet: String? = nil, snapshotActiveTurnID: String? = nil, deferAttach: Bool = false) {
        self.statusForGet = statusForGet
        self.snapshotActiveTurnID = snapshotActiveTurnID
        self.deferAttach = deferAttach
        var sink: AsyncStream<Data>.Continuation!
        inbound = AsyncStream { sink = $0 }
        continuation = sink
    }

    func enqueue(_ data: Data) {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let params = object["params"] as? [String: Any],
           let event = params["event"] as? [String: Any],
           event["kind"] as? String == "turn.completed" {
            withLock { sawCompletion = true }
        }
        continuation.yield(data)
    }

    func finishTurn(status: String) {
        let requestID = withLock { () -> Any? in
            defer { self.requestID = nil }
            return self.requestID
        }
        guard let requestID else { return }
        let response = try! JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "id": requestID,
            "result": ["turn": ["id": "turn_fast", "sessionId": "session_1", "status": status]],
        ])
        continuation.yield(response)
    }

    func setReadOnlyReason(_ reason: String?) {
        withLock { readOnlyReason = reason }
    }

    func finishSessionRead() {
        guard let id = withLock({ sessionReadID }) else { return }
        let response = try! JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": id, "result": ["session": ["id": "session_1"]],
        ])
        continuation.yield(response)
    }

    func finishAttachment() {
        if let data = withLock({ deferredAttachment }) { continuation.yield(data) }
    }

    func send(text: String) async throws {
        guard let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let method = object["method"] as? String
        else { return }
        switch method {
        case "turn/start":
            withLock { requestID = object["id"] }
            startReceived.fulfill()
        case "session/get":
            withLock { sessionReadID = object["id"] }
            sessionReadReceived.fulfill()
        case "turn/get":
            if let id = object["id"], let params = object["params"] as? [String: Any],
               params["turnId"] as? String == "turn_fast" {
                let outcome: [String: Any]
                if let statusForGet {
                    outcome = ["result": ["turn": ["id": "turn_fast", "sessionId": "session_1", "status": statusForGet]]]
                } else {
                    outcome = ["error": ["code": -32601, "message": "Method not found"]]
                }
                let response = try JSONSerialization.data(withJSONObject: [
                    "jsonrpc": "2.0", "id": id,
                ].merging(outcome, uniquingKeysWith: { _, new in new }))
                continuation.yield(response)
            }
        case "session/attach":
            if let id = object["id"], let params = object["params"] as? [String: Any],
               let sessionID = params["sessionId"] as? String {
                var summary = ["id": sessionID]
                summary["readOnlyReason"] = withLock { readOnlyReason }
                var result: [String: Any] = ["session": summary, "replayComplete": true]
                if let snapshotActiveTurnID {
                    result["snapshot"] = [
                        "cursor": ["epoch": "epoch_1", "sequence": 10],
                        "revision": 10,
                        "activeTurn": ["id": snapshotActiveTurnID],
                    ]
                }
                let response = try JSONSerialization.data(withJSONObject: [
                    "jsonrpc": "2.0", "id": id, "result": result,
                ])
                if deferAttach {
                    withLock { deferredAttachment = response }
                    attachReceived.fulfill()
                } else {
                    continuation.yield(response)
                }
            }
        case "events/ack":
            let shouldFulfill = withLock { () -> Bool in
                defer { if sawCompletion { sawCompletion = false } }
                return sawCompletion
            }
            if shouldFulfill { completionReduced.fulfill() }
            if let id = object["id"] {
                let response = try JSONSerialization.data(withJSONObject: [
                    "jsonrpc": "2.0", "id": id, "result": [:],
                ])
                continuation.yield(response)
            }
        default:
            break
        }
    }

    func close() async { continuation.finish() }
    func waitUntilClosed() async { await Task.yield() }
}
