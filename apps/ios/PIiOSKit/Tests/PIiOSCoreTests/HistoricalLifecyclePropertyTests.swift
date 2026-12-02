import PIHistoryTestSupport
import XCTest
@testable import PIiOSCore

final class HistoricalLifecyclePropertyTests: XCTestCase {
    func testBootstrapFailureRetainsOriginalDiagnosticAcrossStateFileRoundTrips() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let phase = random.pick(["pair", "verify-device", "start-unit", "activate"])
            let rollback = random.pick(["restore-install", "stop-unit", "restore-state"])
            let code = random.pick(["pair-failed", "checksum-mismatch", "rollback-failed", "new-server-code-\(trial.index)"])
            let reason = "read-back failed \(random.int(in: 0...1_000_000))"
            let arch = random.pick(["x86_64", "aarch64"])
            let node = "v22.\(random.int(in: 0...99)).0"
            let error: JSONValue = .object(["code": .string(code), "details": .object([
                "reason": .string(reason), "phase": .string(phase), "rollbackStep": .string(rollback),
                "serverArch": .string(arch), "nodeVersion": .string(node), "extra": .array([.string("extension field")]),
            ])])
            let state = BootstrapStateFile(attemptId: "try-\(trial.index)", step: .init(raw: phase), status: .failed, error: error)
            let restored = try JSONDecoder().decode(BootstrapStateFile.self, from: JSONEncoder().encode(state))
            XCTAssertTrue(restored.outcome.isFailed, trial.label)
            XCTAssertEqual(restored.error, error, trial.label)
            XCTAssertEqual(restored.failureCode?.rawValue, code, trial.label)
            let display = try XCTUnwrap(restored.failureDetails?.displayText, trial.label)
            for field in [phase, reason, rollback, arch, node] { XCTAssertTrue(display.contains(field), trial.label) }
        }
    }

    func testModelDiscoveryTakesEndpointCapacityAndExplicitEmptyEffortOverCatalog() throws {
        let run = try HistoryStressRun()
        let catalog = try ModelsDevCatalog(data: Data(#"{"vendor":{"name":"Vendor","models":{"catalog-model":{"id":"catalog-model","name":"Catalog Model","reasoning":true,"reasoning_options":[{"type":"effort","values":["none","high"]}],"limit":{"context":16000,"output":4000},"modalities":{"input":["text","image","pdf"],"output":["text"]}}}}}"#.utf8))
        for trial in run.trials {
            var random = trial.random
            let output = random.int(in: 1...4_000)
            let capacity = random.int(in: 4_001...210_000)
            for mode in 0...2 {
                var item: [String: JSONValue] = ["id": .string("catalog-model"), "context_window": .number(Double(capacity)),
                    "max_output_tokens": .number(Double(output))]
                if mode > 0 {
                    item["effort"] = .object(["supported_levels": mode == 1 ? .array([]) : .array([.string("low"), .string("high")]),
                                              "default_level": .string("low")])
                }
                let payload = try JSONEncoder().encode(JSONValue.object(["data": .array([.object(item)])]))
                let models = try ModelListParser.parse(data: payload)
                let resolved = try XCTUnwrap(ModelConfigurationResolver.resolve(models, catalog: catalog).first, trial.label)
                XCTAssertEqual(resolved.spec.id, "catalog-model", trial.label)
                XCTAssertEqual(resolved.spec.contextWindow, capacity, trial.label)
                XCTAssertEqual(resolved.spec.maxTokens, output, trial.label)
                XCTAssertEqual(resolved.spec.supportsImages, true, trial.label)
                XCTAssertEqual(resolved.spec.supportsDocuments, true, trial.label)
                XCTAssertEqual(resolved.spec.thinkingLevels, [["off", "high"], [], ["off", "low", "high"]][mode], trial.label)
                if mode == 1 { XCTAssertNil(resolved.spec.defaultThinkingLevel, trial.label) }
                if mode == 2 { XCTAssertEqual(resolved.spec.defaultThinkingLevel, "low", trial.label) }
            }
        }
    }

    func testFrozenSendIntentRejectsChangedHostSessionBindingDraftAttachmentsOrGeneration() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let host = "host/\(random.int(in: 1...999))"
            let session = "session|\(trial.index)"
            let draft = "draft \(random.int(in: 0...999)) 中文"
            let generation = random.int(in: 0...999)
            let attachments = (0..<random.int(in: 0...10)).map { "photo-\($0)" }
            let intent = SendIntent(hostID: host, sessionID: session, bindingKey: "provider/model/high", draftText: draft,
                                    attachmentIDs: attachments, selectionGeneration: generation)
            for field in 0...6 {
                var selected = attachments
                selected.shuffle(using: &random)
                if field == 5 { selected.append(selected.first ?? "new") }
                let matches = intent.matches(hostID: field == 1 ? host + "2" : host,
                    sessionID: field == 2 ? session + "2" : session, bindingKey: field == 3 ? "provider/model/low" : intent.bindingKey,
                    draftText: field == 4 ? draft + "!" : draft, attachmentIDs: selected,
                    selectionGeneration: generation + (field == 6 ? 1 : 0))
                XCTAssertEqual(matches, field == 0, "\(trial.label) field=\(field)")
            }
        }
    }

    func testStructuredStatusWinsOverFreeformMessagesAndOfflineSuppressesRemoteDiagnosis() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let noise = random.pick(["timed out", "DNS failure", "certificate expired", "connection refused", "offline"])
            let status: [(Int, ConnectionFailureKind)] = [(401, .authentication), (403, .authentication), (402, .insufficientBalance),
                (408, .timeout), (429, .rateLimit), (500, .remoteUnavailable), (504, .timeout), (599, .remoteUnavailable)]
            for (code, expected) in status {
                XCTAssertEqual(ConnectionFailureClassifier.classify(code: "RATE_LIMITED", httpStatus: code, isOffline: false, message: noise), expected, trial.label)
                XCTAssertEqual(ConnectionFailureClassifier.classify(code: "RATE_LIMITED", httpStatus: code, isOffline: true, message: noise), .offline, trial.label)
            }
        }
    }

    func testForegroundDeltasAreHostScopedAndEachTransitionIsConsumedOnce() throws {
        let run = try HistoryStressRun()
        let first = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let second = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        for trial in run.trials {
            var random = trial.random
            let sessionIDs = (0..<random.int(in: 1...16)).map { "session-\($0)" }
            let revisions = Dictionary(uniqueKeysWithValues: sessionIDs.map { ($0, random.int(in: 0...1000)) })
            let changed = sessionIDs.filter { _ in random.bool() }
            var updated = revisions
            for id in changed { updated[id, default: 0] += random.int(in: 1...8) }
            let survivingApprovals: Set<String> = ["still-pending"]
            let original = survivingApprovals.union(["removed-approval"])
            let added = (0..<random.int(in: 0...5)).map { "new-\($0)" }
            let current = BackgroundNotificationSnapshot(hostID: first, sessionRevisions: updated, pendingApprovalIDs: survivingApprovals.union(added))
            let baseline = BackgroundNotificationBaseline(hostID: first, sessionRevisions: revisions, pendingApprovalIDs: original)
            let removalOnly = BackgroundNotificationSnapshot(hostID: first, sessionRevisions: revisions, pendingApprovalIDs: survivingApprovals)
            XCTAssertEqual(BackgroundNotificationPolicy.evaluate(baseline: baseline, current: removalOnly), .noChanges, trial.label)
            let expected: BackgroundNotificationDecision = changed.isEmpty && added.isEmpty ? .noChanges
                : .notify(updatedSessionCount: changed.count, newApprovalCount: added.count)
            var tracker = ForegroundNotificationTracker()
            tracker.begin(transitionID: second, baseline: baseline)
            tracker.begin(transitionID: first, baseline: baseline)
            XCTAssertEqual(tracker.resolve(transitionID: second, current: current), .alreadyHandled, trial.label)
            XCTAssertEqual(tracker.resolve(transitionID: first, current: current), expected, trial.label)
            XCTAssertEqual(tracker.resolve(transitionID: first, current: current), .alreadyHandled, trial.label)
            var other = current
            other.hostID = second
            tracker.begin(transitionID: second, baseline: baseline)
            XCTAssertEqual(tracker.resolve(transitionID: second, current: other), .ignore(.hostChanged), trial.label)
        }
    }

    func testDraggingPinnedSessionsChangesOnlyTheirProjectAndPreservesUnpinnedActivityOrder() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            var pinned = (0..<random.int(in: 2...12)).map { "p-\($0)" }
            pinned.shuffle(using: &random)
            let unpinned = (0..<random.int(in: 0...10)).map { "u-\($0)" }
            var ids = pinned + unpinned
            ids.shuffle(using: &random)
            var orders = Dictionary(uniqueKeysWithValues: pinned.enumerated().map { ($0.element, $0.offset) })
            orders["other-project-pin"] = 42
            let activity = Dictionary(uniqueKeysWithValues: unpinned.enumerated().map { ($0.element, Date(timeIntervalSince1970: Double($0.offset))) })
            let source = pinned.remove(at: random.int(in: 0...(pinned.count - 1)))
            let target = random.pick(pinned)
            pinned.insert(source, at: try XCTUnwrap(pinned.firstIndex(of: target), trial.label))
            let moved = SessionOrderingPolicy.movePinned(ids, pinnedOrders: orders, sourceID: source, before: target)
            XCTAssertEqual(moved["other-project-pin"], 42, trial.label)
            XCTAssertEqual(SessionOrderingPolicy.orderedIDs(ids, pinnedOrders: moved, lastActivity: activity), pinned + unpinned.reversed(), trial.label)
            XCTAssertEqual(SessionOrderingPolicy.movePinned(ids, pinnedOrders: moved, sourceID: "other-project-pin", before: target), moved, trial.label)
        }
    }
}
