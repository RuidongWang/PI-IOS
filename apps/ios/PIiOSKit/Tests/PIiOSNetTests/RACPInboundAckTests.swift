import Foundation
import PIiOSCore
import PIHistoryTestSupport
import XCTest

@testable import PIiOSNet

extension RACPSocket {
    func forwardInbound(to client: RACPClient) -> Task<Void, Never> {
        Task {
            for await data in inbound { await client.receiveForTesting(data) }
        }
    }
}

extension SessionChangeDeliveryTests {
    private func checkBufferedDirectAcksStayWithTheirSubscriptionAndStopWithTheSocket() async throws {
        let socket = AckingSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: "original", subscribedSessionId: "session")
        await client.setOnlineForTesting(route: .direct)
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }
        func event(_ sequence: Int) -> Data {
            Data(#"{"jsonrpc":"2.0","method":"events/event","params":{"event":{"scope":"session","sessionId":"session","kind":"item.delta","epoch":"epoch","sequence":\#(sequence),"payload":{"itemId":"item","delta":"hi"}}}}"#.utf8)
        }
        await client.receiveForTesting(event(1))
        await client.setSessionSubscriptionForTesting("new")
        await client.receiveForTesting(event(2))
        await fulfillment(of: [socket.firstAck], timeout: 2)
        XCTAssertEqual(socket.ackRecords(), [RecordedAck(subscriptionId: "new", sequence: 2)])
        await client.receiveForTesting(event(3))
        await client.stop()
        let pending = await client.liveAcks
        let timer = await client.liveAckTimer
        XCTAssertTrue(pending.isEmpty)
        XCTAssertNil(timer)
        XCTAssertEqual(socket.ackRecords().count, 1)
    }

    func checkDirectStreamingBatchesAcknowledgementsAndFlushesTheLastSequence() async throws {
        for (route, maxAcks) in [(ConnectionRoute.direct, 6), (ConnectionRoute.ssh, 12)] {
            let socket = AckingSocket()
            let client = RACPClient(testingSocket: socket, subscriptionId: "sub", subscribedSessionId: "session")
            await client.setOnlineForTesting(route: route)
            let pump = socket.forwardInbound(to: client)
            defer { pump.cancel() }
            // Pace the stream against a single clock. Relative sleeps accumulate
            // scheduler delays on hosted runners and change the simulated rate.
            let start = ContinuousClock.now
            for sequence in 1...80 {
                try await Task.sleep(until: start + .milliseconds((sequence - 1) * 10), clock: .continuous)
                let event = #"{"jsonrpc":"2.0","method":"events/event","params":{"event":{"scope":"session","kind":"item.delta","sessionId":"session","epoch":"epoch","sequence":\#(sequence),"payload":{"itemId":"item","itemType":"message","delta":"hi"}}}}"#
                await client.receiveForTesting(Data(event.utf8))
            }
            let deadline = ContinuousClock.now + .seconds(2)
            while socket.ackRecords().last?.sequence != 80, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            let records = socket.ackRecords()
            XCTAssertEqual(records.last, RecordedAck(subscriptionId: "sub", sequence: 80), "\(route)")
            XCTAssertLessThanOrEqual(records.count, maxAcks, "\(route)")
            XCTAssertEqual(records.map(\.sequence), Set(records.map(\.sequence)).sorted(), "\(route)")
            await client.stop()
        }
    }

    func checkReceiveLoopAcknowledgesSessionAndWrappedEvents() async {
        let frames = [
            ("legacy", #"{"jsonrpc":"2.0","method":"events/event","params":{"sequence":1,"epoch":"epoch_1","item":{"id":"item_1","kind":"message","text":"hello"}}}"#),
            ("v2", #"{"jsonrpc":"2.0","method":"events/event","params":{"event":{"scope":"session","kind":"item.delta","epoch":"epoch_1","sequence":1,"payload":{"itemId":"item_1","itemType":"message","delta":"hi"}}}}"#),
        ]
        for (version, frame) in frames {
            await assertAsyncNoThrow { try await self.checkAcknowledgement(frame, version: version) }
        }
    }

    private func checkAcknowledgement(_ frame: String, version: String) async throws {
        let socket = AckingSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: "sub_1", subscribedSessionId: "session_1")
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }
        socket.enqueue(Data(frame.utf8))
        await fulfillment(of: [socket.firstAck], timeout: 2)
        XCTAssertEqual(socket.ackRecords(), [RecordedAck(subscriptionId: "sub_1", sequence: 1)], version)

        let deadline = ContinuousClock.now + .seconds(1)
        var pending = await client.pendingRequestCountForTesting()
        while pending != 0, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            pending = await client.pendingRequestCountForTesting()
        }
        XCTAssertEqual(pending, 0, "ACK 响应必须能进入接收循环；不能在 ACK 等待中自锁")

        await socket.close()
    }

    func checkReplacedOrClosedSubscriptionsCannotReceiveNewAcknowledgements() async {
        await assertAsyncNoThrow(checkBufferedDirectAcksStayWithTheirSubscriptionAndStopWithTheSocket)
        await assertAsyncNoThrow(checkLateAckFromReplacedSubscriptionNeverUsesNewSubscriptionID)
        await assertAsyncNoThrow(checkTerminalClosedNoticeEmitsErrorAndClosesSubscription)
    }

    private func checkLateAckFromReplacedSubscriptionNeverUsesNewSubscriptionID() async throws {
        let socket = AckingSocket()
        let client = RACPClient(
            testingSocket: socket,
            subscriptionId: "sub_old",
            subscribedSessionId: "session_1"
        )
        await client.setSessionSubscriptionForTesting("sub_new")
        await client.enqueueSessionAckForTesting(subscriptionId: "sub_old", sequence: 9)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(socket.ackRecords().isEmpty)

        let pump = socket.forwardInbound(to: client)
        await client.enqueueSessionAckForTesting(subscriptionId: "sub_new", sequence: 10)
        let deadline = ContinuousClock.now + .seconds(1)
        while socket.ackRecords().isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(socket.ackRecords(), [RecordedAck(subscriptionId: "sub_new", sequence: 10)])

        await socket.close()
        pump.cancel()
    }

    private func checkTerminalClosedNoticeEmitsErrorAndClosesSubscription() async throws {
        let socket = TerminalClosingSocket()
        let client = RACPClient(
            testingSocket: socket,
            subscriptionId: "sub_1",
            subscribedSessionId: "session_1"
        )
        let updates = await client.stream()
        let errorTask = Task<RACPErrorCode?, Never> {
            for await update in updates {
                if case let .error(code, _) = update {
                    return code
                }
            }
            return nil
        }
        let notice = """
        {"jsonrpc":"2.0","method":"events/closed","params":{"subscriptionId":"sub_1","error":{"code":"FORBIDDEN","message":"permission denied"}}}
        """
        await client.receiveForTesting(Data(notice.utf8))

        let code = await errorTask.value
        XCTAssertEqual(code, .forbidden)
        await fulfillment(of: [socket.closed], timeout: 2)
        errorTask.cancel()
    }
}

private struct RecordedAck: Equatable {
    let subscriptionId: String
    let sequence: Int
}

private final class AckingSocket: RACPSocket, @unchecked Sendable {
    let inbound: AsyncStream<Data>
    let firstAck = XCTestExpectation(description: "first events/ack sent")

    private let continuation: AsyncStream<Data>.Continuation
    private let lock = NSLock()
    private var records: [RecordedAck] = []

    init() {
        var sink: AsyncStream<Data>.Continuation!
        inbound = AsyncStream { sink = $0 }
        continuation = sink
    }

    func enqueue(_ data: Data) {
        continuation.yield(data)
    }

    func ackRecords() -> [RecordedAck] {
        lock.withLock { records }
    }

    func send(text: String) async throws {
        guard let data = text.data(using: .utf8),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["method"] as? String == "events/ack",
              let id = object["id"],
              let params = object["params"] as? [String: Any],
              let subscriptionId = params["subscriptionId"] as? String,
              let sequence = params["sequence"] as? Int
        else { return }
        let shouldFulfillFirst = lock.withLock {
            records.append(RecordedAck(subscriptionId: subscriptionId, sequence: sequence))
            return records.count == 1
        }
        if shouldFulfillFirst {
            firstAck.fulfill()
        }
        let response = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "id": id,
            "result": [:],
        ])
        continuation.yield(response)
    }

    func close() async {
        continuation.finish()
    }

    func waitUntilClosed() async {
        await Task.yield()
    }
}

private final class TerminalClosingSocket: RACPSocket, @unchecked Sendable {
    let inbound: AsyncStream<Data>
    let closed = XCTestExpectation(description: "socket closed")
    private let continuation: AsyncStream<Data>.Continuation

    init() {
        var sink: AsyncStream<Data>.Continuation!
        inbound = AsyncStream { sink = $0 }
        continuation = sink
    }

    func send(text: String) async throws {}

    func close() async {
        closed.fulfill()
        continuation.finish()
    }

    func waitUntilClosed() async {
        await Task.yield()
    }
}
