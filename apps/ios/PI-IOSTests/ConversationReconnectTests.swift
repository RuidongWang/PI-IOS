import Foundation
import PIHistoryTestSupport
import XCTest
import PIiOSCore
import PIiOSNet

@testable import PI_IOS

@MainActor
final class ConversationReconnectTests: XCTestCase {
    func testRecoveryPreservesNewEditsAndDistinguishesHostAndCacheChanges() async {
        await assertAsyncNoThrow(checkRecoverPendingAttachmentsBudgetAndLeaveNewEditsUntouched)
        XCTAssertNoThrow(try checkModelCheckContextChangesWhenTheSameConnectionRecovers())
        await assertAsyncNoThrow(checkPreserveViewAcrossSameHostBindKeepsLiveViewAndMarksAttachmentStale)
        await checkReconnectSourcesDoNotTriggerOpeningPreviewForSameOrUnboundSession()
        await assertAsyncNoThrow(checkSetCurrentHostPreservesViewOnSameHostAndClearsOnDifferentHost)
        checkOfflineThreadViewEquatableSkipsUnchangedCacheSnapshots()
    }

    private func checkRecoverPendingAttachmentsBudgetAndLeaveNewEditsUntouched() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SessionRequestKeyStore(fileURL: directory.appendingPathComponent("attempts"))
        let identity = SessionRequestIdentity(hostID: "server", sessionID: "one", action: .turnAttachments(text: "draft", attachmentIds: ["image"]))
        let budget = RACPTurnBudget(maxSeconds: 45)
        let attempt = try store.prepareSubmission(identity, admission: .queue, budget: budget).attempt
        let attachment = UITestFixture.makeAttachment(id: "image", sessionId: "one", kind: "input", fileName: "photo.png",
            mimeType: "image/png", byteLength: 100, sha256: String(repeating: "0", count: 64), state: "ready", createdAt: "2026-12-21T10:00:00Z")
        let entry = TaskIndex.Submission(sessionID: "one", attempt: attempt, created: Date(), draft: "draft", attachments: [attachment])
        let session = SessionController(requestKeys: store)
        var view = RACPSessionView.empty
        view.sessionId = "one"
        session.installViewForTesting(view, sessionId: "one")
        XCTAssertTrue(session.restoreSubmission(entry))
        XCTAssertEqual(session.nextTurnBudget, budget)
        XCTAssertEqual(session.pendingAttachments, [attachment])
        XCTAssertEqual(try store.prepare(identity), attempt)
        session.draftText = "new text"
        session.discardConfirmedDraft(keys: [entry.id], submission: entry)
        XCTAssertFalse(session.restoreSubmission(entry))
        XCTAssertEqual(session.draftText, "new text")
    }

    func testDraftRestoresOnlyForMatchingHostAndNeverReplacesNewEdits() async {
        let host = UUID()
        let other = UUID()
        let drafts = [host, other].map { id in
            OfflineSessionDraft(hostID: id, sessionId: "one", text: id.uuidString, idempotencyKey: "draft", updatedAt: Date())
        }
        let store = SessionCacheStore(offlineCacheLimit: 200, inMemory: .init(drafts: drafts))
        let connection = ConnectionModel(cacheStoreOverride: store)
        await connection.waitForOfflineCacheReady()
        let session = connection.session
        connection.setCacheHostID(host)
        session.installViewForTesting(.empty, sessionId: "one")
        XCTAssertEqual(session.draftText, host.uuidString)
        session.installViewForTesting(.empty, sessionId: "two")
        XCTAssertTrue(session.draftText.isEmpty)
        session.installViewForTesting(.empty, sessionId: "one")
        XCTAssertEqual(session.draftText, host.uuidString)
        session.bind(client: nil, online: false)
        connection.setCacheHostID(other)
        session.installViewForTesting(.empty, sessionId: "one")
        XCTAssertEqual(session.draftText, other.uuidString)
        session.detach()
        let loader = session.cachedDraft
        session.cachedDraft = nil
        session.installViewForTesting(.empty, sessionId: "one")
        session.draftText = "new edit"
        session.cachedDraft = loader
        session.restoreDraftIfNeeded()
        XCTAssertEqual(session.draftText, "new edit")
        session.draftText = ""
        session.restoreDraftIfNeeded()
        XCTAssertTrue(session.draftText.isEmpty)
    }

    func testLatePhotoReadCannotUploadToAnotherSessionOrHost() async throws {
        let session = SessionController()
        let first = makeDisconnectedClient()
        let second = makeDisconnectedClient()
        session.bind(client: first, online: true)
        session.installViewForTesting(.empty, sessionId: "one")
        let target = try XCTUnwrap(session.imageDestination)
        session.prepareToOpen(sessionId: "two")
        session.installViewForTesting(.empty, sessionId: "two")
        let switched = await session.addImage(data: Data([1]), mimeType: "image/png", fileName: "test.png", to: target)
        XCTAssertFalse(switched)
        session.bind(client: second, online: true)
        session.installViewForTesting(.empty, sessionId: "one")
        let rebound = await session.addImage(data: Data([1]), mimeType: "image/png", fileName: "test.png", to: target)
        XCTAssertFalse(rebound)
        XCTAssertNil(session.lastError)
        XCTAssertTrue(session.pendingAttachments.isEmpty)
        await first.stop()
        await second.stop()
    }

    private func checkModelCheckContextChangesWhenTheSameConnectionRecovers() throws {
        let connection = ConnectionModel(cacheStoreOverride: SessionCacheStore(offlineCacheLimit: 200, fileURL: nil))
        let session = connection.session
        session.installViewForTesting(.empty, sessionId: "s")
        connection.state = .online
        let firstCheck = try XCTUnwrap(connection.modelAvailabilityContextKey)
        let clientGeneration = connection.currentConnectionGeneration

        connection.state = .offline(reason: nil)
        XCTAssertNil(connection.modelAvailabilityContextKey)
        connection.state = .online
        let secondCheck = try XCTUnwrap(connection.modelAvailabilityContextKey)
        XCTAssertEqual(connection.currentConnectionGeneration, clientGeneration)
        XCTAssertNotEqual(firstCheck, secondCheck)

        connection.state = .online
        XCTAssertEqual(connection.modelAvailabilityContextKey, secondCheck)
    }

    private func checkPreserveViewAcrossSameHostBindKeepsLiveViewAndMarksAttachmentStale() async throws {
        let controller = SessionController(requestKeys: SessionRequestKeyStore(fileURL: nil))
        let firstClient = makeDisconnectedClient()
        let summary = try makeSummary(id: "sess-1", projectId: "proj-1", title: "Active Session")
        let view = RACPSessionView(
            sessionId: "sess-1",
            summary: summary,
            items: [
                RACPItem(id: "item-1", payload: .object([
                    "id": .string("item-1"),
                    "role": .string("assistant"),
                    "text": .string("Live content")
                ]))
            ],
            activeItems: [],
            queuedTurns: [],
            pendingApprovals: [],
            expiredApprovalIds: [],
            cursor: RACPCursor(epoch: "e1", sequence: 1),
            revision: 1,
            replayComplete: true,
            hasMoreHistory: false,
            runningTurnId: nil
        )

        controller.bind(client: firstClient, online: true)
        controller.installViewForTesting(view, sessionId: "sess-1", summary: summary)
        controller.draftText = "unsent message"
        XCTAssertTrue(controller.isAttachedCurrent(to: "sess-1"))

        let secondClient = makeDisconnectedClient()
        controller.bind(client: nil, online: false, preserveView: true)
        XCTAssertEqual(controller.attachedSessionId, "sess-1")
        XCTAssertEqual(controller.view.sessionId, "sess-1")
        XCTAssertEqual(controller.view.items.count, 1)
        XCTAssertEqual(controller.draftText, "unsent message")
        XCTAssertNil(controller.openingSessionID)
        XCTAssertFalse(controller.isAttachedCurrent(to: "sess-1"))

        controller.bind(client: secondClient, online: false, preserveView: true)
        XCTAssertEqual(controller.attachedSessionId, "sess-1")
        XCTAssertEqual(controller.view.sessionId, "sess-1")
        XCTAssertNil(controller.openingSessionID)
        XCTAssertFalse(controller.isAttachedCurrent(to: "sess-1"))

        await firstClient.stop()
        await secondClient.stop()
    }

    private func checkReconnectSourcesDoNotTriggerOpeningPreviewForSameOrUnboundSession() async {
        let controller = SessionController(requestKeys: SessionRequestKeyStore(fileURL: nil))
        let client = makeDisconnectedClient()
        controller.bind(client: nil, online: false)

        await controller.attach(sessionId: "sess-cached", source: "connectionRestore")
        XCTAssertNil(controller.openingSessionID)

        controller.prepareToOpen(sessionId: "sess-cached", showPreview: false)
        XCTAssertNil(controller.openingSessionID)

        controller.prepareToOpen(sessionId: "sess-cached", showPreview: true)
        XCTAssertEqual(controller.openingSessionID, "sess-cached")

        controller.bind(client: client, online: false)
        await client.stop()
    }

    private func checkSetCurrentHostPreservesViewOnSameHostAndClearsOnDifferentHost() async throws {
        let hostA = HostRecord(
            id: UUID(),
            name: "Host A",
            host: "127.0.0.1",
            port: 22,
            username: "user",
            authKind: .password,
            createdAt: Date(),
            isCurrent: true,
            pairedAt: nil
        )
        let hostB = HostRecord(
            id: UUID(),
            name: "Host B",
            host: "127.0.0.2",
            port: 22,
            username: "user",
            authKind: .password,
            createdAt: Date(),
            isCurrent: false,
            pairedAt: nil
        )
        let model = AppModel(seed: PersistedState(hosts: [hostA, hostB]))
        let client = makeDisconnectedClient()
        model.connection.installConnectionPiecesForTesting(oldClient: client, hostID: hostA.id)
        let summary = try makeSummary(id: "sess-a", projectId: "proj-a", title: "Session A")
        let view = RACPSessionView(
            sessionId: "sess-a",
            summary: summary,
            items: [RACPItem(id: "i1", payload: .object(["id": .string("i1"), "role": .string("user"), "text": .string("hi")]))],
            activeItems: [],
            queuedTurns: [],
            pendingApprovals: [],
            expiredApprovalIds: [],
            cursor: nil,
            revision: 1,
            replayComplete: true,
            hasMoreHistory: false,
            runningTurnId: nil
        )
        model.connection.session.installViewForTesting(view, sessionId: "sess-a", summary: summary)

        await model.setCurrentHost(id: hostA.id, waitForOnline: false)
        XCTAssertEqual(model.connection.session.attachedSessionId, "sess-a")
        XCTAssertEqual(model.connection.session.view.sessionId, "sess-a")
        XCTAssertNil(model.connection.session.openingSessionID)

        await model.setCurrentHost(id: hostB.id, waitForOnline: false)
        XCTAssertNil(model.connection.session.attachedSessionId)
        XCTAssertNil(model.connection.session.view.sessionId)

        await client.stop()
    }

    private func checkOfflineThreadViewEquatableSkipsUnchangedCacheSnapshots() {
        let hostID = UUID()
        let entry = OfflineSessionCacheEntry(
            id: "entry-1",
            sessionId: "sess-1",
            hostID: hostID,
            text: "cached text",
            createdAt: Date(timeIntervalSince1970: 1_704_164_640)
        )
        let snapshot = OfflineCachedSession(entries: [entry], cursor: nil, approvals: [], draft: nil)

        let first = ConversationOfflineThreadView(
            sessionId: "sess-1",
            cached: snapshot,
            offlineCacheReady: true,
            offlineCacheLoadError: nil
        )
        let second = ConversationOfflineThreadView(
            sessionId: "sess-1",
            cached: snapshot,
            offlineCacheReady: true,
            offlineCacheLoadError: nil
        )
        let updated = ConversationOfflineThreadView(
            sessionId: "sess-1",
            cached: OfflineCachedSession(entries: [entry], cursor: nil, approvals: [], draft: OfflineSessionDraft(hostID: hostID, sessionId: "sess-1", text: "draft", idempotencyKey: "k1", updatedAt: Date(timeIntervalSince1970: 1_704_164_640))),
            offlineCacheReady: true,
            offlineCacheLoadError: nil
        )

        XCTAssertEqual(first, second)
        XCTAssertNotEqual(first, updated)
    }
}

private func makeSummary(id: String, projectId: String, title: String) throws -> RACPSessionSummary {
    let data = Data("{\"id\":\"\(id)\",\"projectId\":\"\(projectId)\",\"title\":\"\(title)\",\"status\":\"idle\"}".utf8)
    return try JSONDecoder().decode(RACPSessionSummary.self, from: data)
}
