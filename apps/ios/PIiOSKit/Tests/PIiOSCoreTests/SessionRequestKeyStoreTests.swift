import Foundation
import XCTest
@testable import PIiOSCore

final class SessionRequestKeyStoreTests: XCTestCase {
    private var directory: URL!
    private var fileURL: URL { directory.appendingPathComponent("requests.json") }
    private var store: SessionRequestKeyStore { SessionRequestKeyStore(fileURL: fileURL) }

    func testAsyncRetryRequiresRetirementAndRejectsLateConfirmation() async throws {
        let request = identity()
        let first = try await store.prepareAsync(request, admission: .queue)
        let retry = try await store.prepareAsync(request)
        XCTAssertFalse(first.isRetry)
        XCTAssertTrue(retry.isRetry)
        XCTAssertEqual(first.attempt, retry.attempt)
        try await store.acknowledgeAsync(retry.attempt)
        let next = try await store.prepareAsync(request)
        XCTAssertNotEqual(next.attempt, first.attempt)
        try await store.acknowledgeAsync(first.attempt)
        let latest = try await store.prepareAsync(request)
        XCTAssertEqual(latest.attempt, next.attempt)
    }

    override func setUpWithError() throws { try createFixture() }
    override func tearDownWithError() throws { try removeFixture() }

    private func resetFixture() throws {
        try removeFixture()
        try createFixture()
    }

    private func createFixture() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func removeFixture() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func identity(
        host: String = "host-fixture", session: String = "session-fixture", item: String? = nil,
        action: SessionRequestAction = .turn(text: "fixture message")
    ) -> SessionRequestIdentity {
        SessionRequestIdentity(hostID: host, sessionID: session, itemID: item, action: action)
    }

    func testDurableScopedKeysSurviveRacesRestartAndSnapshotRebuild() throws {
        XCTAssertNoThrow(try checkRetriesKeepOriginalKeyAndAdmissionUntilAckAcrossRestart())
        try resetFixture()
        XCTAssertNoThrow(try checkRequestKeysDistinguishScopePayloadAndExactWireBytes())
        try resetFixture()
        XCTAssertNoThrow(try checkInvalidStorageNeverIssuesAKeyOrReplacesExistingBytes())
        try resetFixture()
        XCTAssertNoThrow(try checkPreparationAndAcknowledgementRespectDurableCommitBoundary())
        try resetFixture()
        XCTAssertNoThrow(try checkConcurrentStoresAllocateOnlyOneKeyForSamePendingAction())
        try resetFixture()
        XCTAssertNoThrow(try checkPersistedIdentitySurvivesSnapshotRebuildWithoutStoringPayload())
    }

    private func checkRetriesKeepOriginalKeyAndAdmissionUntilAckAcrossRestart() throws {
        XCTAssertNoThrow(try checkTimeoutAndRestartReusePendingKeyForEveryAction())
        try resetFixture()
        XCTAssertNoThrow(try checkSessionCreationRetryReusesKeyUntilAcknowledged())
        try resetFixture()
        XCTAssertNoThrow(try checkAcknowledgementRetiresKeysForEveryActionAcrossRestart())
        try resetFixture()
        XCTAssertNoThrow(try checkRetryPreservesOriginalAdmissionEvenAfterRestartAndRunningStateChanges())
        try resetFixture()
        XCTAssertNoThrow(try checkAcknowledgementDoesNotClearOtherHostsOrActions())
    }

    private func checkTimeoutAndRestartReusePendingKeyForEveryAction() throws {
        let actions: [SessionRequestAction] = [
            .turn(text: "fixture message"), .approval(decision: .allowOnce, permissionMode: nil),
            .contract(decision: .approve, permissionMode: .ask),
        ]
        for action in actions {
            let request = identity(item: "item-fixture", action: action)
            let first = try store.prepare(request)
            // Losing the response leaves the attempt pending; a fresh store represents relaunch.
            XCTAssertEqual(try store.prepare(request), first)
            XCTAssertEqual(try SessionRequestKeyStore(fileURL: fileURL).prepare(request), first)
        }
    }

    private func checkSessionCreationRetryReusesKeyUntilAcknowledged() throws {
        let params = RACPSessionCreateParams(projectId: "project-1", providerId: "provider-1", modelId: "model-1")
        let request = identity(session: "project-1", action: .sessionCreate(params))
        let attempt = try store.prepare(request)
        XCTAssertEqual(try store.prepare(request).idempotencyKey, attempt.idempotencyKey)
        try store.acknowledge(attempt)
        XCTAssertNotEqual(try store.prepare(request).idempotencyKey, attempt.idempotencyKey)
    }

    private func checkRequestKeysDistinguishScopePayloadAndExactWireBytes() throws {
        XCTAssertNoThrow(try checkHostSessionAndItemIdentityRemainsDistinctWithSeparators())
        try resetFixture()
        XCTAssertNoThrow(try checkChangedTextGetsNewKeyAndOriginalPendingTextStillRetries())
        try resetFixture()
        XCTAssertNoThrow(try checkRequestEqualityTracksV1WireBytesAndOriginalSpellingRetries())
        try resetFixture()
        XCTAssertNoThrow(try checkChangedDecisionContractOrPermissionGetsNewKey())
    }

    private func checkHostSessionAndItemIdentityRemainsDistinctWithSeparators() throws {
        for request in [identity(host: ""), identity(session: "")] {
            XCTAssertThrowsError(try store.prepare(request), "\(request)")
        }
        let requests = [identity(), identity(host: "other-host"), identity(session: "other-session"),
                        identity(item: "item-one"), identity(item: "item-two")]
        let keys = try requests.map { try store.prepare($0).idempotencyKey }
        XCTAssertEqual(Set(keys).count, requests.count)
        let first = identity(session: "s#i", item: "j")
        let second = identity(session: "s", item: "i#j")
        XCTAssertNotEqual(try store.prepare(first).idempotencyKey, try store.prepare(second).idempotencyKey)

        let action = SessionRequestAction.steer(text: "literal guidance")
        let request = identity(item: "turn-a", action: action)
        let steering = try store.prepare(request)
        XCTAssertEqual(try SessionRequestKeyStore(fileURL: fileURL).prepare(request), steering)
        for other in [identity(item: "turn-b", action: action), identity(item: "turn-a", action: .turn(text: "literal guidance"))] {
            XCTAssertNotEqual(try store.prepare(other).idempotencyKey, steering.idempotencyKey, "\(other)")
        }
        XCTAssertFalse(try String(contentsOf: fileURL, encoding: .utf8).contains("literal guidance"))
    }

    private func checkChangedTextGetsNewKeyAndOriginalPendingTextStillRetries() throws {
        let original = try store.prepare(identity())
        let edited = try store.prepare(identity(action: .turn(text: "different fixture message")))
        XCTAssertNotEqual(original.idempotencyKey, edited.idempotencyKey)
        XCTAssertEqual(try store.prepare(identity()), original)
    }

    private func checkRequestEqualityTracksV1WireBytesAndOriginalSpellingRetries() throws {
        let decomposed = "e\u{0301}"
        let composed = "\u{00e9}"
        XCTAssertEqual(decomposed, composed, "The spellings must be canonically equivalent")
        let pairs: [(SessionRequestIdentity, SessionRequestIdentity)] = [
            (identity(action: .turn(text: decomposed)), identity(action: .turn(text: composed))),
            (identity(host: decomposed), identity(host: composed)),
            (identity(session: decomposed), identity(session: composed)),
            (identity(item: decomposed), identity(item: composed)),
            (identity(action: .turnAttachments(text: "text", attachmentIds: [decomposed, "b"])),
             identity(action: .turnAttachments(text: "text", attachmentIds: [composed, "b"]))),
            (identity(action: .turnAttachments(text: "text", attachmentIds: ["a", "b"])),
             identity(action: .turnAttachments(text: "text", attachmentIds: ["b", "a"]))),
            (identity(action: .sessionCreate(.init(modelId: decomposed))),
             identity(action: .sessionCreate(.init(modelId: composed)))),
        ]
        for (original, edited) in pairs {
            XCTAssertNotEqual(original, edited)
            let first = try store.prepareSubmission(original)
            let second = try store.prepareSubmission(edited)
            XCTAssertFalse(first.isRetry)
            XCTAssertFalse(second.isRetry)
            XCTAssertNotEqual(first.attempt, second.attempt)
            let reopened = SessionRequestKeyStore(fileURL: fileURL)
            let retry = try reopened.prepareSubmission(original)
            XCTAssertTrue(retry.isRetry)
            XCTAssertEqual(retry.attempt, first.attempt)
        }
    }

    private func checkChangedDecisionContractOrPermissionGetsNewKey() throws {
        let actions: [SessionRequestAction] = [
            .approval(decision: .allowOnce, permissionMode: nil),
            .approval(decision: .deny, permissionMode: nil),
            .approval(decision: .allowSession, permissionMode: .ask),
            .approval(decision: .allowSession, permissionMode: .auto),
            .contract(decision: .approve, permissionMode: .ask),
            .contract(decision: .approve, permissionMode: .auto),
            .contract(decision: .reject, permissionMode: .ask),
        ]
        let keys = try actions.map { try store.prepare(identity(item: "same-item", action: $0)).idempotencyKey }
        XCTAssertEqual(Set(keys).count, actions.count)
    }

    private func checkAcknowledgementRetiresKeysForEveryActionAcrossRestart() throws {
        let actions: [SessionRequestAction] = [.turn(text: "fixture"),
                                               .contract(decision: .approve, permissionMode: .ask), .approval(decision: .deny, permissionMode: nil)]
        for action in actions {
            let request = identity(item: "item", action: action)
            let first = try store.prepare(request)
            try store.acknowledge(first)
            XCTAssertNotEqual(try store.prepare(request).idempotencyKey, first.idempotencyKey)
        }
    }

    private func checkAcknowledgementDoesNotClearOtherHostsOrActions() throws {
        let original = try store.prepare(identity())
        let otherHost = try store.prepare(identity(host: "other"))
        let otherAction = try store.prepare(identity(action: .turn(text: "other")))
        try store.acknowledge(original)
        let next = try store.prepare(identity())
        XCTAssertNotEqual(next.idempotencyKey, original.idempotencyKey)
        try store.acknowledge(original)
        XCTAssertEqual(try store.prepare(identity()), next)
        XCTAssertEqual(try store.prepare(identity(host: "other")), otherHost)
        XCTAssertEqual(try store.prepare(identity(action: .turn(text: "other"))), otherAction)
    }

    private func checkRetryPreservesOriginalAdmissionEvenAfterRestartAndRunningStateChanges() throws {
        let first = try store.prepare(identity(), admission: nil)
        XCTAssertEqual(try store.prepare(identity(), admission: .queue), first)
        try store.acknowledge(first)
        let queued = try store.prepare(identity(), admission: .queue)
        XCTAssertEqual(try store.prepare(identity(), admission: nil), queued)
        XCTAssertEqual(queued.admission, .queue)
    }

    private func checkInvalidStorageNeverIssuesAKeyOrReplacesExistingBytes() throws {
        checkMissingStorageFailsBeforeAnyKeyCanBeReturned()
        try resetFixture()
        XCTAssertNoThrow(try checkUnsupportedSchemaOrCorruptRecordsLeaveTheFileIntact())
        try resetFixture()
        XCTAssertNoThrow(try checkDuplicateJSONKeysIncludingEscapedAliasesFailClosed())
    }

    private func checkMissingStorageFailsBeforeAnyKeyCanBeReturned() {
        XCTAssertThrowsError(try SessionRequestKeyStore(fileURL: nil).prepare(identity()))
        let invalidURL = directory.appendingPathComponent("missing/requests.json")
        XCTAssertThrowsError(try SessionRequestKeyStore(fileURL: invalidURL).prepare(identity()))
    }

    private func checkUnsupportedSchemaOrCorruptRecordsLeaveTheFileIntact() throws {
        try assertBadFileIsPreserved(Data("not-json-fixture".utf8), label: "malformed JSON")
        try assertBadFileIsPreserved(Data(#"{"version":99,"pending":{}}"#.utf8))
        let digest = String(repeating: "a", count: 64)
        let other = String(repeating: "b", count: 64)
        let invalid: [[String: [String: String]]] = [
            [digest: ["fingerprint": other, "idempotencyKey": "request_one"]],
            [digest: ["fingerprint": digest, "idempotencyKey": ""]],
            [digest: ["fingerprint": digest, "idempotencyKey": " \n\t"]],
            ["invalid": ["fingerprint": "invalid", "idempotencyKey": "request_one"]],
            [digest: ["fingerprint": digest, "idempotencyKey": "request_same"],
             other: ["fingerprint": other, "idempotencyKey": "request_same"]],
        ]
        for (index, pending) in invalid.enumerated() {
            try assertBadFileIsPreserved(
                JSONSerialization.data(withJSONObject: ["version": 1, "pending": pending]),
                label: "corrupt record case \(index)"
            )
        }
    }

    private func checkDuplicateJSONKeysIncludingEscapedAliasesFailClosed() throws {
        let digest = String(repeating: "a", count: 64)
        let escaped = "\\u0061" + String(digest.dropFirst())
        let record = #"{"fingerprint":"\#(digest)","idempotencyKey":"request_one"}"#
        for raw in [
            #"{"version":1,"version":1,"pending":{}}"#,
            #"{"version":1,"pending":{"\#(digest)":\#(record),"\#(escaped)":\#(record)}}"#,
            #"{"version":1,"pending":{"\#(digest)":{"fingerprint":"\#(digest)","idempotencyKey":"one","idempotencyKey":"two"}}}"#,
        ] { try assertBadFileIsPreserved(Data(raw.utf8)) }
    }

    private func assertBadFileIsPreserved(_ data: Data, label: String = "") throws {
        try data.write(to: fileURL)
        XCTAssertThrowsError(try store.prepare(identity()), label)
        XCTAssertThrowsError(try store.acknowledge(SessionRequestAttempt(fingerprint: "unused", idempotencyKey: "unused", admission: nil)), label)
        XCTAssertEqual(try Data(contentsOf: fileURL), data, label)
    }

    private func checkPreparationAndAcknowledgementRespectDurableCommitBoundary() throws {
        XCTAssertNoThrow(try checkPreparationAttributeFailureBlocksBothNewAndPersistedKey())
        try resetFixture()
        XCTAssertNoThrow(try checkCommittedAcknowledgementIgnoresAttributeFailure())
        try resetFixture()
        XCTAssertNoThrow(try checkAcknowledgementFailureIsNotReportedAsSuccessfulRetirement())
    }

    private func checkPreparationAttributeFailureBlocksBothNewAndPersistedKey() throws {
        let failing = SessionRequestKeyStore(fileURL: fileURL, setResourceValues: { _ in throw AttributeFailure.fixture })
        XCTAssertThrowsError(try failing.prepare(identity()))
        let persisted = try Data(contentsOf: fileURL)
        XCTAssertThrowsError(try failing.prepare(identity(), admission: .queue))
        XCTAssertEqual(try Data(contentsOf: fileURL), persisted)
        let recovered = try store.prepare(identity())
        XCTAssertNil(recovered.admission)
        XCTAssertEqual(try store.prepare(identity()), recovered)
    }

    private func checkCommittedAcknowledgementIgnoresAttributeFailure() throws {
        let attempt = try store.prepare(identity())
        let failing = SessionRequestKeyStore(fileURL: fileURL, setResourceValues: { _ in throw AttributeFailure.fixture })
        XCTAssertNoThrow(try failing.acknowledge(attempt))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        XCTAssertEqual((object["pending"] as? [String: Any])?.count, 0)
        let next = try store.prepare(identity())
        XCTAssertNotEqual(next.idempotencyKey, attempt.idempotencyKey)
        try failing.acknowledge(attempt)
        XCTAssertEqual(try store.prepare(identity()), next)
    }

    private func checkAcknowledgementFailureIsNotReportedAsSuccessfulRetirement() throws {
        let attempt = try store.prepare(identity())
        let original = try Data(contentsOf: fileURL)
        try FileManager.default.removeItem(at: fileURL)
        try FileManager.default.createDirectory(at: fileURL, withIntermediateDirectories: false)
        XCTAssertThrowsError(try store.acknowledge(attempt))
        try FileManager.default.removeItem(at: fileURL)
        try original.write(to: fileURL)
        XCTAssertEqual(try store.prepare(identity()), attempt)
    }

    private func checkConcurrentStoresAllocateOnlyOneKeyForSamePendingAction() throws {
        let requests = ConcurrentAttempts()
        let url = fileURL
        let request = identity()
        DispatchQueue.concurrentPerform(iterations: 16) { _ in
            requests.add(Result { try SessionRequestKeyStore(fileURL: url).prepare(request).idempotencyKey })
        }
        XCTAssertEqual(requests.results.count, 16)
        let keys = try requests.results.map { try $0.get() }
        XCTAssertEqual(Set(keys).count, 1)
    }

    private func checkPersistedIdentitySurvivesSnapshotRebuildWithoutStoringPayload() throws {
        let request = identity(item: "item-fixture", action: .approval(decision: .allowOnce, permissionMode: nil))
        let attempt = try store.prepare(request)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["version", "pending"])
        let pending = try XCTUnwrap(object["pending"] as? [String: [String: Any]])
        XCTAssertEqual(pending.count, 1)
        let digest = try XCTUnwrap(pending.keys.first)
        XCTAssertEqual(digest.count, 64)
        XCTAssertTrue(digest.allSatisfy { $0.isHexDigit })
        let fields = try XCTUnwrap(pending[digest])
        XCTAssertEqual(Set(fields.keys), ["fingerprint", "idempotencyKey"])
        XCTAssertEqual(fields["fingerprint"] as? String, digest)
        XCTAssertTrue((fields["idempotencyKey"] as? String)?.hasPrefix("request_") == true)
        let text = try String(contentsOf: fileURL, encoding: .utf8)
        for fixture in ["host-fixture", "session-fixture", "item-fixture", "fixture answer"] {
            XCTAssertFalse(text.contains(fixture))
        }

        let model = SessionViewModel()
        model.beginDraft(idempotencyKey: "draft-fixture", text: "fixture")
        model.applySnapshot(RACPSnapshot(cursor: RACPCursor(epoch: "new", sequence: 1), revision: 20), replayComplete: false)
        XCTAssertNil(model.draft)
        XCTAssertEqual(try store.prepare(request), attempt)
    }
}

private enum AttributeFailure: Error { case fixture }

private final class ConcurrentAttempts: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var results: [Result<String, Error>] = []

    func add(_ result: Result<String, Error>) {
        lock.lock()
        defer { lock.unlock() }
        results.append(result)
    }
}
