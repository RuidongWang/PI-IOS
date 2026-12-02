import Foundation
import PIHistoryTestSupport
import PIiOSCore
import XCTest
@testable import PIiOSNet

final class HistoricalTransportTests: XCTestCase {
    func testHostReplayAdvancesOnlyForNewDurableEventsInItsEpoch() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            var tracker = RACPHostSubscriptionTracker()
            let epoch = "epoch-\(trial.index)"
            let first = random.int(in: 1...128)
            var last = first - 1
            tracker.install(subscriptionID: "initial", starting: .init(epoch: epoch, sequence: first))
            for step in 0..<24 {
                let label = "\(trial.label) step=\(step) prior=\(last)"
                let id = "session-\(random.int(in: 0...4))"
                let kind = random.pick(["session.created", "session.archived", "session.deleted", "session.changed"])
                let advance = random.int(in: 2...500)
                let sequence = last + advance
                switch step < 5 ? step : random.int(in: 0...4) {
                case 0:
                    let entry = event(epoch: epoch, sequence: sequence, scope: "host", kind: kind, sessionID: id)
                    XCTAssertEqual(RACPEventRouter.route(entry, currentSessionID: nil), .host(entry), label)
                    let seen = try XCTUnwrap(tracker.observe(entry), label)
                    XCTAssertEqual(seen.change.reason, .catalogChanged, label)
                    XCTAssertTrue(seen.requiresCatalogRefresh, label)
                    XCTAssertEqual(seen.change.sessionId, id, label)
                    last = sequence
                case 1:
                    let old = random.pick([last, random.int(in: 0...last)])
                    XCTAssertNil(tracker.observe(event(epoch: epoch, sequence: old, scope: "host", kind: kind, sessionID: id)), label)
                case 2:
                    let entry = event(epoch: epoch, sequence: sequence, scope: "session", kind: "item.delta", sessionID: id)
                    XCTAssertNil(tracker.observe(entry), label)
                    XCTAssertEqual(RACPEventRouter.route(entry, currentSessionID: id), .session(entry), label)
                    XCTAssertEqual(RACPEventRouter.route(entry, currentSessionID: "other"), .ignored, label)
                case 3:
                    let frame: JSONValue = .object([
                        "scope": .string("host"), "kind": .string("resync.required"),
                        "afterSequence": .number(Double(sequence)), "epoch": .string(epoch),
                    ])
                    let entry = try JSONDecoder().decode(RACPEvent.self, from: JSONEncoder().encode(frame))
                    let seen = try XCTUnwrap(tracker.observe(entry), label)
                    XCTAssertEqual(seen.change.reason, .resyncRequired, label)
                    XCTAssertTrue(seen.requiresCatalogRefresh, label)
                    XCTAssertEqual(seen.change.cursor, .init(epoch: epoch, sequence: sequence), label)
                default:
                    tracker.prepareForReconnect()
                    XCTAssertNil(tracker.subscriptionID, label)
                    tracker.install(subscriptionID: "new-\(step)", starting: .init(epoch: epoch, sequence: first))
                }
                XCTAssertEqual(tracker.cursor, .init(epoch: epoch, sequence: last), label)
            }
            let nextEpoch = epoch + "-new"
            let restarted = try XCTUnwrap(tracker.observe(event(epoch: nextEpoch, sequence: 1, scope: "host",
                                                               kind: "session.deleted", sessionID: "shared")), trial.label)
            XCTAssertEqual(restarted.change.reason, .epochChanged, trial.label)
            XCTAssertEqual(tracker.cursor, .init(epoch: nextEpoch, sequence: 1), trial.label)
            tracker.resetAfterCursorExpired()
            XCTAssertNil(tracker.cursor, trial.label)
            XCTAssertNil(tracker.subscriptionID, trial.label)
        }
    }

    func testInvalidationBurstsCannotLoseWakeupsOrAcknowledgeAnotherScope() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            var delivery = SessionChangeDelivery()
            let client = UUID(uuidString: "00000000-0000-4000-8000-000000000001")!
            let generation = UUID(uuidString: "00000000-0000-4000-8000-000000000002")!
            let old = SessionChangeDelivery.Key(client: client, generation: generation, session: "shared", attachmentGeneration: 1)
            let current = SessionChangeDelivery.Key(client: client, generation: generation, session: "shared", attachmentGeneration: 2)
            XCTAssertTrue(delivery.invalidate(old), trial.label)
            delivery.rollbackPending(old)
            XCTAssertEqual(delivery.statistics.queued, 0, trial.label)
            XCTAssertTrue(delivery.invalidate(old), trial.label)
            let hasStarted = trial.index.isMultiple(of: 2)
            let oldReceipt = hasStarted ? try XCTUnwrap(delivery.begin(old), trial.label) : nil
            let firstBurst = random.int(in: 1...128)
            for step in 0..<firstBurst {
                XCTAssertFalse(delivery.invalidate(old), "\(trial.label) old burst=\(step)")
            }
            delivery.revoke()
            XCTAssertTrue(delivery.invalidate(current), trial.label)
            if !hasStarted { XCTAssertNil(delivery.begin(current), "\(trial.label) revoked notification") }
            let receipt = try XCTUnwrap(delivery.begin(current), trial.label)
            if let oldReceipt { XCTAssertFalse(delivery.finish(oldReceipt, key: current), "\(trial.label) stale receipt") }
            let dirty = random.bool()
            if dirty {
                for step in 0..<random.int(in: 1...128) {
                    XCTAssertFalse(delivery.invalidate(current), "\(trial.label) consuming burst=\(step)")
                }
            }
            XCTAssertEqual(delivery.finish(receipt, key: current), dirty, trial.label)
            if dirty {
                let final = try XCTUnwrap(delivery.begin(current), trial.label)
                XCTAssertFalse(delivery.finish(final, key: current), trial.label)
            }
            XCTAssertNil(delivery.begin(current), trial.label)
            XCTAssertEqual(delivery.statistics.queued, 0, trial.label)
            XCTAssertFalse(delivery.statistics.consuming, trial.label)
        }
    }

    func testFirstHandshakeAndCloseResultsSurviveLateDelegateCallbacks() async throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let gate = DirectWebSocketOpenGate()
            let closed = RACPSocketTerminationState()
            let earlyOpenWaiter = Task { await gate.wait() }
            let earlyCloseWaiter = Task { await closed.wait() }
            let firstAction = trial.index % 3
            let subprotocolName = random.pick([nil, "pi-racp.v2.jsonrpc"] as [String?])
            let category = random.pick([ConnectionFailureCategory.connectTimeout, .offline, .tcp, .protocol])
            let initial: DirectWebSocketOpenGate.Outcome = switch firstAction {
            case 0: .opened(negotiatedProtocol: subprotocolName)
            case 1: .failed(.init(category: category))
            default: .failed(.init(category: .canceled))
            }
            let closeCandidates: [RACPSocketTermination] = [.localCanceled, .transportAborted, .init(closeCode: 1001, reason: "gone")]
            let firstClose = random.pick(closeCandidates)
            closed.finish(firstClose)
            var sawOpen = false
            for step in 0..<random.int(in: 3...32) {
                switch step == 0 ? firstAction : random.int(in: 0...2) {
                case 0:
                    gate.settleOpen(negotiatedProtocol: subprotocolName)
                    sawOpen = true
                case 1: gate.settleFailure(.init(category: category))
                default: gate.settleCanceled()
                }
                closed.finish(random.pick(closeCandidates))
            }
            let earlyOpen = await earlyOpenWaiter.value
            let lateOpen = await gate.wait()
            let earlyClose = await earlyCloseWaiter.value
            let lateClose = await closed.wait()
            XCTAssertEqual(earlyOpen, initial, trial.label)
            XCTAssertEqual(lateOpen, initial, trial.label)
            XCTAssertEqual(gate.didOpen, sawOpen, trial.label)
            XCTAssertEqual(earlyClose, firstClose, trial.label)
            XCTAssertEqual(lateClose, firstClose, trial.label)
        }
    }

    func testTransportFragmentsPreserveEveryByteAndInterleavedControlFrame() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let boundaries = [0, 1, 125, 126, 127, 255, 256, 65_535, 65_536]
            let size = trial.index < boundaries.count ? boundaries[trial.index] : random.int(in: 0...2048)
            let body = Data((0..<size).map { _ in UInt8(random.int(in: 0...255)) })
            let split = trial.index < boundaries.count ? size : random.int(in: 0...size)
            let ping = Data([UInt8(random.int(in: 0...255))])
            var wire = serverFrame(.binary, final: false, data: body.prefix(split))
            wire += serverFrame(.ping, final: true, data: ping)
            wire += serverFrame(.continuation, final: true, data: body.suffix(size - split))
            var decoder = WebSocketFrameDecoder()
            var frames: [WebSocketFrame] = []
            var offset = 0
            while offset < wire.count {
                let end = min(wire.count, offset + random.int(in: 1...511))
                decoder.append(wire.subdata(in: offset..<end))
                frames += try decoder.drainFrames()
                offset = end
            }
            XCTAssertEqual(frames, [.init(opcode: .ping, payload: ping), .init(opcode: .binary, payload: body)],
                           "\(trial.label) bytes=\(size) split=\(split)")
        }
    }

    func testInstallVerificationRetriesOnlyTransientFailuresOnItsOriginalTransport() async throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let transport = HistoryBootstrapTransport()
            let port = random.int(in: 1...65_535)
            let device = BootstrapPairedDevice(deviceId: "device-\(trial.index)", deviceToken: "fixture", roles: ["owner"])
            let info = RACPServerInfo(protocolVersion: "2.0.0", serverName: "pi-adaptor", serverVersion: "0.0.9",
                                      hostId: "host-\(trial.index)", connectionId: "fixture", roles: ["owner"])
            let temporary: [SSHTransportError] = [.tunnelRefused(phase: "handoff", detail: "not listening"),
                                                  .closedByPeer(phase: "handoff"), .timedOut("handoff"), .channelClosed]
            let failures = (0..<random.int(in: 0...6)).map { _ in random.pick(temporary) }
            let permanent: SSHTransportError? = trial.index.isMultiple(of: 2) ? nil : .authenticationFailed
            let steps = failures + (permanent.map { [$0] } ?? [])
            let log = VerificationAttempts()
            let adapter = BootstrapInstallVerificationAdapter(retryTimeout: 60, retryInterval: 0.1,
                sleep: { _ in await log.recordRetry() }, verify: { received, receivedPort, receivedDevice in
                    XCTAssertTrue(received === transport, trial.label)
                    XCTAssertEqual(receivedPort, port, trial.label)
                    XCTAssertEqual(receivedDevice, device, trial.label)
                    let index = await log.start()
                    if steps.indices.contains(index) { throw steps[index] }
                    return info
                })
            do {
                let result = try await adapter.verify(using: transport, port: port, device: device)
                XCTAssertNil(permanent, trial.label)
                XCTAssertEqual(result.hostId, info.hostId, trial.label)
            } catch {
                XCTAssertNotNil(permanent, trial.label)
                XCTAssertEqual(error as? SSHTransportError, permanent, trial.label)
            }
            let attempts = await log.attempts
            let delays = await log.delays
            XCTAssertEqual(attempts, failures.count + 1, trial.label)
            XCTAssertEqual(delays, failures.count, trial.label)
        }
    }

    private func event(epoch: String, sequence: Int, scope: String, kind: String, sessionID: String) -> RACPEvent {
        RACPEvent(sequence: sequence, epoch: epoch, payload: .object([
            "scope": .string(scope), "kind": .string(kind), "sessionId": .string(sessionID),
        ]))
    }

    private func serverFrame(_ opcode: WebSocketOpcode, final: Bool, data: Data) -> Data {
        var result = Data([opcode.rawValue | (final ? 0x80 : 0)])
        if data.count < 126 {
            result.append(UInt8(data.count))
        } else if data.count <= 65_535 {
            result.append(126)
            withUnsafeBytes(of: UInt16(data.count).bigEndian) { result.append(contentsOf: $0) }
        } else {
            result.append(127)
            withUnsafeBytes(of: UInt64(data.count).bigEndian) { result.append(contentsOf: $0) }
        }
        result.append(data)
        return result
    }
}

private actor VerificationAttempts {
    private(set) var attempts = 0
    private(set) var delays = 0

    func start() -> Int {
        defer { attempts += 1 }
        return attempts
    }

    func recordRetry() { delays += 1 }
}

private final class HistoryBootstrapTransport: BootstrapCommandTransport, Sendable {
    func exec(_ command: String, stdin: Data?, timeout: TimeInterval) async throws -> SSHExecResult {
        throw SSHTransportError.channelClosed
    }

    func close() async {}
}
