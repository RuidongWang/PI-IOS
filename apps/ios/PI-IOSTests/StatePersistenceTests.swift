import Foundation
import PIHistoryTestSupport
import XCTest
import UIKit
import PIiOSCore
import PIiOSNet

@testable import PI_IOS

final class StatePersistenceTests: XCTestCase {
    private var root: URL!
    private var stateURL: URL!

    override func setUpWithError() throws { try createFixture() }
    override func tearDownWithError() throws { try removeFixture() }

    private func resetFixture() throws {
        try removeFixture()
        try createFixture()
    }

    private func createFixture() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("state-persistence-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        stateURL = root.appendingPathComponent(StateFile.fileName)
    }

    private func removeFixture() throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        try? FileManager.default.removeItem(at: root)
    }

    @MainActor
    func testRebindingRetiresOldCredentialsAndResumesInterruptedCleanup() async throws {
        let old = HostRecord(id: UUID(), name: "Original", host: "a.local", port: 22,
                             username: String(UUID().uuidString.prefix(25)), authKind: .password, createdAt: Date(), isCurrent: true)
        let oldAccount = KeychainStore.account(username: old.username, host: old.host, port: old.port)
        defer {
            KeychainStore.deleteCredential(account: oldAccount)
            KeychainStore.deleteAllProviderKeys(hostID: old.id)
        }
        XCTAssertTrue(KeychainStore.saveCredential(.password("fixture"), kind: .password, account: oldAccount))
        let app = AppModel(seed: PersistedState(hosts: [old]), stateFileURL: stateURL)
        var draft = HostDraft(record: old)
        draft.host = "b.local"
        XCTAssertTrue(app.updateHost(id: old.id, with: draft))
        XCTAssertNil(KeychainStore.loadCredential(account: oldAccount))
        XCTAssertTrue(KeychainStore.saveProviderKey("fixture", hostID: old.id, providerId: "same", baseURL: "https://example.com"))
        app.pendingHostCredentialCleanup = [old.id: oldAccount]
        let blockedTurnKey = await app.providerCredentialForTurn(providerId: "same", hostID: old.id)
        XCTAssertNil(blockedTurnKey)
        let blockedWorkspaceKey = await app.connection.providerCredentials.verifiedAPIKey(
            hostID: old.id,
            providerId: "same",
            expectedBaseURL: "https://example.com"
        )
        XCTAssertNil(blockedWorkspaceKey)
        XCTAssertNil(app.prepareHostConnection(id: old.id))
        XCTAssertTrue(app.persist())
        let reopened = AppModel(stateFileURL: stateURL)
        XCTAssertTrue(reopened.pendingHostCredentialCleanup.isEmpty)
        XCTAssertNil(KeychainStore.loadProviderKey(hostID: old.id, providerId: "same"))
        XCTAssertEqual(reopened.prepareHostConnection(id: old.id)?.host, "b.local")
    }

    @MainActor
    func testRestartAndHostDeletionRespectCredentialOwnershipAndAuditRetention() async throws {
        XCTAssertNoThrow(try checkRestartFinishesCredentialCleanupWithoutDeletingSharedSSHAccount())
        try resetFixture()
        await assertAsyncNoThrow(checkHostKeyAuditLogKeepsOnlyNewestEvents)
        try resetFixture()
        await assertAsyncNoThrow(checkDeletionAndHostChangesCommitBeforeOfflineOrPairingSideEffects)
    }

    @MainActor
    private func checkRestartFinishesCredentialCleanupWithoutDeletingSharedSSHAccount() throws {
        let deleted = UUID()
        let remaining = HostRecord(id: UUID(), name: "Shared", host: "localhost", port: 22,
                                   username: UUID().uuidString, authKind: .password, createdAt: Date(), isCurrent: true)
        let account = KeychainStore.account(username: remaining.username, host: remaining.host, port: remaining.port)
        defer {
            KeychainStore.deleteCredential(account: account)
            KeychainStore.deleteAllProviderKeys(hostID: deleted)
        }
        XCTAssertTrue(KeychainStore.saveCredential(.password("fixture"), kind: .password, account: account))
        XCTAssertTrue(KeychainStore.saveProviderKey("fixture", hostID: deleted, providerId: "old", baseURL: "https://example.com"))
        var state = PersistedState(hosts: [remaining])
        state.pendingHostCredentialCleanup = [deleted: account]
        try StateFile.save(state, to: stateURL)
        let app = AppModel(stateFileURL: stateURL)
        XCTAssertTrue(app.pendingHostCredentialCleanup.isEmpty)
        XCTAssertNil(StateFile.load(from: stateURL).state.pendingHostCredentialCleanup)
        XCTAssertEqual(KeychainStore.loadCredential(account: account), .password("fixture"))
        XCTAssertEqual(KeychainStore.providerKeyStatus(hostID: deleted, providerId: "old"), errSecItemNotFound)
    }

    @MainActor
    private func checkHostKeyAuditLogKeepsOnlyNewestEvents() async throws {
        let file = root.appendingPathComponent("hostkey-audit-v1.json")
        for index in 0..<205 {
            HostKeyAuditLog.append(
                HostKeyAuditEvent(kind: .pinned, hostAddress: "host-\(index)", fingerprint: "SHA256:\(index)"),
                to: file
            )
        }
        await HostKeyAuditLog.waitForPendingWrites()
        let events = try JSONDecoder().decode([HostKeyAuditEvent].self, from: Data(contentsOf: file))
        XCTAssertEqual(events.count, 200)
        XCTAssertEqual(events.first?.hostAddress, "host-5")
        XCTAssertEqual(events.last?.hostAddress, "host-204")
    }

    @MainActor
    func testSessionDeletionRenameAndReadingPositionsSurviveRestartAndRetry() async throws {
        XCTAssertNoThrow(try checkSingleSessionDeletionClearsDerivedFields())
        try resetFixture()
        await assertAsyncNoThrow(checkReadingPositionMigrationDeletionAndRetryAreScopedAcrossRestart)
        try resetFixture()
        XCTAssertNoThrow(try checkFailedRenamePreservesCommittedNamesAndCanRetry())
        try resetFixture()
        await assertAsyncNoThrow(checkHundredReadingPositionRevisionsAndNewerSettingShareOneDiskSequence)
        try resetFixture()
        await assertAsyncNoThrow(checkRealStateAndSQLiteRestartRecoverOfflineTablesAndRetention)
    }

    @MainActor
    private func checkSingleSessionDeletionClearsDerivedFields() throws {
        let host = HostRecord(
            id: UUID(), name: "Host", host: "localhost", port: 22,
            username: "fixture", authKind: .password, createdAt: Date(), isCurrent: true
        )
        let sessionID = "single-session"
        let now = Date()
        let state = PersistedState(
            hosts: [host],
            lastSessionId: sessionID,
            sessionBindings: [.init(
                hostID: host.id,
                sessionID: sessionID,
                projectID: "project",
                titleOverride: "Cached title",
                messageCount: 9,
                isPinned: true,
                pinOrder: 3,
                lastOpenedAt: now,
                lastActivityAt: now,
                lastKnownRevision: 5,
                isUnread: true
            )],
            lastSessionByHost: [host.id.uuidString: sessionID]
        )
        let model = AppModel(seed: state, stateFileURL: stateURL)
        model.rememberReadingPosition(
            hostID: host.id,
            sessionID: sessionID,
            lastVisibleItemID: "item-1",
            isNearBottom: false
        )
        model.deleteSessionLocally(hostID: host.id, sessionID: sessionID)
        let binding = try XCTUnwrap(model.sessionBindings.first)
        XCTAssertTrue(binding.isDeleted)
        XCTAssertTrue(binding.isArchived)
        XCTAssertNil(binding.titleOverride)
        XCTAssertNil(binding.messageCount)
        XCTAssertNil(binding.lastKnownRevision)
        XCTAssertEqual(binding.lastActivityAt, .distantPast)
        XCTAssertFalse(binding.isUnread)
        XCTAssertFalse(binding.isPinned)
        XCTAssertNil(binding.pinOrder)
        XCTAssertNil(model.lastSessionID(for: host.id))
        XCTAssertNil(model.readingPosition(hostID: host.id, sessionID: sessionID))
        let saved = StateFile.load(from: stateURL).state
        XCTAssertEqual(saved.sessionBindings.first?.isDeleted, true)
        XCTAssertNil(saved.sessionBindings.first?.titleOverride)
    }

    @MainActor
    private func checkReadingPositionMigrationDeletionAndRetryAreScopedAcrossRestart() async throws {
        await assertAsyncNoThrow(checkReadingPositionDeletionIsScopedAcrossRestart)
        try resetFixture()
        await assertAsyncNoThrow(checkReadingPositionWriteFailureReportsAndRetriesLatestPosition)
        try resetFixture()
        await assertAsyncNoThrow(checkFailedLegacyPositionMigrationSurvivesOrdinaryWritesAndRestart)
        try resetFixture()
        await assertAsyncNoThrow(checkDeletionRemovesOnlyItsLegacyAnchorsDuringFailedMigration)
    }

    @MainActor
    private func checkReadingPositionDeletionIsScopedAcrossRestart() async throws {
        let first = HostRecord(id: UUID(), name: "A", host: "localhost", port: 22, username: UUID().uuidString, authKind: .password, createdAt: Date(), isCurrent: true)
        var other = first
        other.id = UUID()
        other.isCurrent = false
        let state = PersistedState(hosts: [first, other], sessionBindings: [.init(hostID: first.id, sessionID: "gone", projectID: "project")])
        let model = AppModel(seed: state, stateFileURL: stateURL)
        for (host, session) in [(first, "gone"), (first, "keep"), (other, "gone")] {
            model.rememberReadingPosition(hostID: host.id, sessionID: session, lastVisibleItemID: "item", isNearBottom: false)
        }
        XCTAssertTrue(model.deleteProjectLocally(hostID: first.id, projectID: "project", name: "project"))
        let settled = await waitUntil {
            model.deferredReadingPositionTask == nil
                && ReadingPositionStore.load(from: model.readingPositionsFileURL)?[first.id.uuidString]?["gone"] == nil
                && ReadingPositionStore.load(from: model.readingPositionsFileURL)?[first.id.uuidString]?["keep"] != nil
        }
        XCTAssertTrue(settled)
        let reloaded = AppModel(stateFileURL: stateURL)
        XCTAssertNil(reloaded.readingPositionsByHost[first.id.uuidString]?["gone"])
        XCTAssertNotNil(reloaded.readingPositionsByHost[first.id.uuidString]?["keep"])
        XCTAssertNotNil(reloaded.readingPositionsByHost[other.id.uuidString]?["gone"])
        let removed = await reloaded.deleteHost(id: first.id)
        XCTAssertTrue(removed)
        let final = AppModel(stateFileURL: stateURL)
        XCTAssertNil(final.readingPositionsByHost[first.id.uuidString])
        XCTAssertNotNil(final.readingPositionsByHost[other.id.uuidString]?["gone"])
    }

    @MainActor
    private func checkReadingPositionWriteFailureReportsAndRetriesLatestPosition() async throws {
        let model = AppModel(seed: .empty, stateFileURL: stateURL)
        let positions = try XCTUnwrap(model.readingPositionsFileURL)
        try FileManager.default.createDirectory(at: positions, withIntermediateDirectories: false)
        let host = UUID()
        model.rememberReadingPosition(hostID: host, sessionID: "session", lastVisibleItemID: "first", isNearBottom: false)
        await model.deferredReadingPositionTask?.value
        XCTAssertTrue(model.readingPositionsDirty)
        model.rememberReadingPosition(hostID: host, sessionID: "session", lastVisibleItemID: "latest", isNearBottom: false)
        let failed = await model.flushPersistentState()
        XCTAssertFalse(failed)
        XCTAssertTrue(model.readingPositionsDirty)
        XCTAssertNotNil(model.saveError)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stateURL.path))
        try FileManager.default.removeItem(at: positions)
        let recovered = await model.flushPersistentState()
        XCTAssertTrue(recovered)
        XCTAssertFalse(model.readingPositionsDirty)
        XCTAssertNil(model.saveError)
        XCTAssertEqual(ReadingPositionStore.load(from: positions)?[host.uuidString]?["session"]?.lastVisibleItemID, "latest")
    }

    @MainActor
    private func checkFailedLegacyPositionMigrationSurvivesOrdinaryWritesAndRestart() async throws {
        let host = UUID()
        let sessionID = "legacy"
        let position = ConversationReadingPosition(lastVisibleItemID: "message-17", isNearBottom: false)
        let positionsURL = root.appendingPathComponent("reading-positions-v1.json")
        try StateFile.save(.init(readingPositionsByHost: [host.uuidString: [sessionID: position]]), to: stateURL)
        try FileManager.default.createDirectory(at: positionsURL, withIntermediateDirectories: false)

        let model = AppModel(stateFileURL: stateURL)
        XCTAssertEqual(model.readingPosition(hostID: host, sessionID: sessionID), position)
        model.setOfflineCacheLimit(500)
        let saved = await model.persistAsync()
        XCTAssertTrue(saved)
        let legacy = StateFile.load(from: stateURL).state
        XCTAssertEqual(legacy.offlineCacheLimit, 500)
        XCTAssertEqual(legacy.readingPositionsByHost[host.uuidString]?[sessionID], position)
        XCTAssertNil(ReadingPositionStore.load(from: positionsURL))
        let restarted = AppModel(stateFileURL: stateURL)
        XCTAssertEqual(restarted.readingPosition(hostID: host, sessionID: sessionID), position)

        try FileManager.default.removeItem(at: positionsURL)
        let recovered = await restarted.flushPersistentState()
        XCTAssertTrue(recovered)
        XCTAssertEqual(ReadingPositionStore.load(from: positionsURL)?[host.uuidString]?[sessionID], position)
        restarted.setOfflineCacheLimit(1000)
        XCTAssertTrue(StateFile.load(from: stateURL).state.readingPositionsByHost.isEmpty)
        XCTAssertEqual(AppModel(stateFileURL: stateURL).readingPosition(hostID: host, sessionID: sessionID), position)
    }

    @MainActor
    private func checkDeletionRemovesOnlyItsLegacyAnchorsDuringFailedMigration() async throws {
        let host = HostRecord(id: UUID(), name: "A", host: "localhost", port: 22, username: UUID().uuidString, authKind: .password, createdAt: Date(), isCurrent: true)
        var other = host
        other.id = UUID()
        other.isCurrent = false
        let position = ConversationReadingPosition(lastVisibleItemID: "message-17", isNearBottom: false)
        let positionsURL = root.appendingPathComponent("reading-positions-v1.json")
        try StateFile.save(.init(
            hosts: [host, other],
            sessionBindings: [.init(hostID: host.id, sessionID: "gone", projectID: "P"),
                              .init(hostID: other.id, sessionID: "gone", projectID: "P")],
            readingPositionsByHost: [host.id.uuidString: ["gone": position], other.id.uuidString: ["gone": position]]
        ), to: stateURL)
        try FileManager.default.createDirectory(at: positionsURL, withIntermediateDirectories: false)

        let model = AppModel(stateFileURL: stateURL)
        XCTAssertTrue(model.deleteProjectLocally(hostID: host.id, projectID: "P", name: "P"))
        let afterProject = StateFile.load(from: stateURL).state
        XCTAssertNil(afterProject.readingPositionsByHost[host.id.uuidString])
        XCTAssertEqual(afterProject.readingPositionsByHost[other.id.uuidString]?["gone"], position)
        model.deleteSessionLocally(hostID: other.id, sessionID: "gone")
        XCTAssertTrue(StateFile.load(from: stateURL).state.readingPositionsByHost.isEmpty)

        try FileManager.default.removeItem(at: positionsURL)
        let recovered = await model.flushPersistentState()
        XCTAssertTrue(recovered)
        XCTAssertEqual(ReadingPositionStore.load(from: positionsURL), [:])
        XCTAssertTrue(AppModel(stateFileURL: stateURL).readingPositionsByHost.isEmpty)
    }

    @MainActor
    private func checkFailedRenamePreservesCommittedNamesAndCanRetry() throws {
        let host = UUID()
        let projects = [StoredProjectBinding(hostID: host, projectID: "P", path: nil, name: "original-project")]
        let sessions = [StoredSessionBinding(hostID: host, sessionID: "S", projectID: "P", titleOverride: "original-session")]
        try StateFile.save(.init(projectBindings: projects, sessionBindings: sessions), to: stateURL)
        let model = AppModel(stateFileURL: stateURL)
        let backup = root.appendingPathComponent("state-backup.json")
        try FileManager.default.moveItem(at: stateURL, to: backup)
        try FileManager.default.createDirectory(at: stateURL, withIntermediateDirectories: false)

        XCTAssertFalse(model.renameProject(hostID: host, projectID: "P", name: "new-project"))
        XCTAssertNotNil(model.saveError)
        XCTAssertEqual(model.projectBindings.first?.name, "original-project")
        XCTAssertFalse(model.renameSession(hostID: host, sessionID: "S", title: "new-session"))
        XCTAssertNotNil(model.saveError)
        XCTAssertEqual(model.sessionBindings.first?.titleOverride, "original-session")

        try FileManager.default.removeItem(at: stateURL)
        try FileManager.default.moveItem(at: backup, to: stateURL)
        XCTAssertEqual(StateFile.load(from: stateURL).state.projectBindings.first?.name, "original-project")
        XCTAssertEqual(StateFile.load(from: stateURL).state.sessionBindings.first?.titleOverride, "original-session")
        XCTAssertTrue(model.renameProject(hostID: host, projectID: "P", name: " new-project "))
        XCTAssertTrue(model.renameSession(hostID: host, sessionID: "S", title: " new-session "))
        XCTAssertNil(model.saveError)
        let raw = try String(contentsOf: stateURL, encoding: .utf8)
        XCTAssertFalse(raw.contains("new-session"))
        XCTAssertTrue(raw.contains("enc:v1:"))
        let recovered = StateFile.load(from: stateURL).state
        XCTAssertEqual(recovered.projectBindings.first?.name, "new-project")
        XCTAssertEqual(recovered.sessionBindings.first?.titleOverride, "new-session")
    }

    @MainActor
    func testFlushBarriersPreserveTheLatestStateAndRecoverableWriteFailures() async throws {
        await assertAsyncNoThrow(checkFlushPersistsLatestStateAndReportsRecoverableWriteFailures)
        try resetFixture()
        await assertAsyncNoThrow(checkOverlappingBarriersPreserveNewerFailureState)
        try resetFixture()
        await assertAsyncNoThrow(checkBackgroundFlushAndLeaseCancellationPreserveKnownStateAndNewerFailures)
        try resetFixture()
        await assertAsyncNoThrow(checkExplicitAndQueuedSavesRespectCheckpointAndFailureSemantics)
    }

    @MainActor
    private func checkFlushPersistsLatestStateAndReportsRecoverableWriteFailures() async throws {
        await assertAsyncNoThrow(checkFlushPersistsReadingPositionAndNewerSetting)
        try resetFixture()
        await assertAsyncNoThrow(checkFlushReturnsFalseForRealWriteFailureThenRecovers)
    }

    @MainActor
    private func checkFlushPersistsReadingPositionAndNewerSetting() async throws {
        let model = AppModel(seed: .empty, stateFileURL: stateURL)
        let hostID = UUID()
        let positionsURL = root.appendingPathComponent("reading-positions-v1.json")

        model.rememberReadingPosition(
            hostID: hostID,
            sessionID: "session-1",
            lastVisibleItemID: "item-42",
            isNearBottom: false
        )
        let firstSaved = await model.flushPersistentState()
        XCTAssertTrue(firstSaved)
        XCTAssertEqual(
            ReadingPositionStore.load(from: positionsURL)?[hostID.uuidString]?["session-1"],
            ConversationReadingPosition(lastVisibleItemID: "item-42", isNearBottom: false)
        )

        model.setOfflineCacheLimit(400)

        let saved = await model.flushPersistentState()
        XCTAssertTrue(saved)
        XCTAssertNil(model.saveError)

        let outcome = StateFile.load(from: stateURL)
        XCTAssertNil(outcome.warning)
        XCTAssertTrue(outcome.canSave)
        XCTAssertEqual(outcome.state.offlineCacheLimit, 400)
        XCTAssertEqual(
            ReadingPositionStore.load(from: positionsURL)?[hostID.uuidString]?["session-1"],
            ConversationReadingPosition(lastVisibleItemID: "item-42", isNearBottom: false)
        )
    }

    @MainActor
    private func checkFlushReturnsFalseForRealWriteFailureThenRecovers() async throws {
        let model = AppModel(seed: .empty, stateFileURL: stateURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)

        let failed = await model.flushPersistentState()
        XCTAssertFalse(failed)
        XCTAssertNotNil(model.saveError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path))

        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        let recovered = await model.flushPersistentState()
        XCTAssertTrue(recovered)
        XCTAssertNil(model.saveError)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stateURL.path))
    }

    @MainActor
    private func checkExplicitAndQueuedSavesRespectCheckpointAndFailureSemantics() async throws {
        await assertAsyncNoThrow(checkAsyncSaveAndBarrierLeaveLastAcceptedStateOnDisk)
        try resetFixture()
        XCTAssertNoThrow(try checkExplicitSaveKeepsBoolAndCheckpointConsistency())
        try resetFixture()
        XCTAssertNoThrow(try checkExplicitSyncSaveThrowsOnDiskFailure())
    }

    private func checkAsyncSaveAndBarrierLeaveLastAcceptedStateOnDisk() async throws {
        let first = PersistedState(
            offlineCacheLimit: 100,
            readingPositionsByHost: ["host-a": ["session-a": ConversationReadingPosition(
                lastVisibleItemID: "first",
                isNearBottom: false
            )]]
        )
        let second = PersistedState(
            offlineCacheLimit: 500,
            readingPositionsByHost: ["host-b": ["session-b": ConversationReadingPosition(
                lastVisibleItemID: "second",
                isNearBottom: true
            )]]
        )

        try await StateFile.saveAsync(first, to: stateURL)
        try await StateFile.saveAsync(second, to: stateURL)
        await StateFile.waitForPendingWrites()

        let outcome = StateFile.load(from: stateURL)
        XCTAssertNil(outcome.warning)
        XCTAssertEqual(outcome.state.offlineCacheLimit, 500)
        XCTAssertNil(outcome.state.readingPositionsByHost["host-a"])
        XCTAssertEqual(
            outcome.state.readingPositionsByHost["host-b"]?["session-b"]?.lastVisibleItemID,
            "second"
        )
        XCTAssertEqual(
            outcome.state.readingPositionsByHost["host-b"]?["session-b"]?.isNearBottom,
            true
        )
    }

    private func checkExplicitSaveKeepsBoolAndCheckpointConsistency() throws {
        let state = PersistedState(
            offlineCacheLimit: 1_000,
            readingPositionsByHost: ["host": ["session": ConversationReadingPosition(
                lastVisibleItemID: "checkpoint",
                isNearBottom: true
            )]]
        )

        try StateFile.save(state, to: stateURL)

        let outcome = StateFile.load(from: stateURL)
        XCTAssertEqual(outcome.state, state)
        XCTAssertTrue(outcome.canSave)
        XCTAssertNil(outcome.warning)
    }

    private func checkExplicitSyncSaveThrowsOnDiskFailure() throws {
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)

        XCTAssertThrowsError(try StateFile.save(.empty, to: stateURL))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateURL.path))
    }

    @MainActor
    private func checkOverlappingBarriersPreserveNewerFailureState() async throws {
        await assertAsyncNoThrow(checkFlushReturnsFalseWhenANewerAcceptedWriteFailsDuringAwait)
        try resetFixture()
        await assertAsyncNoThrow(checkCommittedBarrierDoesNotClearNewerFailureAfterBarrier)
    }

    @MainActor
    private func checkFlushReturnsFalseWhenANewerAcceptedWriteFailsDuringAwait() async throws {
        let model = AppModel(seed: .empty, stateFileURL: stateURL)
        let gate = InterleavedWriteGate()
        StateFile.setBeforeWriteHookForTesting { url in
            try gate.beforeWrite(url)
        }
        defer {
            StateFile.setBeforeWriteHookForTesting(nil)
            gate.releaseFirst()
            gate.releaseSecondFailure()
        }

        let firstFlush = Task { await model.flushPersistentState() }
        let firstEntered = await Task.detached { gate.waitForFirstEntry() }.value
        guard firstEntered else {
            return XCTFail("first flush did not reach the real write")
        }

        let secondFlush = Task { await model.flushPersistentState() }
        let secondQueued = await waitUntil { model.persistenceGeneration >= 2 }
        XCTAssertTrue(secondQueued)
        gate.releaseFirst()
        let secondEntered = await Task.detached { gate.waitForSecondEntry() }.value
        guard secondEntered else {
            return XCTFail("newer accepted write did not reach the real write")
        }
        gate.releaseSecondFailure()

        let firstResult = await firstFlush.value
        let secondResult = await secondFlush.value
        XCTAssertFalse(firstResult)
        XCTAssertFalse(secondResult)
        XCTAssertNotNil(model.saveError)
    }

    @MainActor
    private func checkCommittedBarrierDoesNotClearNewerFailureAfterBarrier() async throws {
        let model = AppModel(seed: .empty, stateFileURL: stateURL)
        model.afterPersistBarrierHookForTesting = {
            // Real newer accepted write that fails after our barrier committed.
            StateFile.setBeforeWriteHookForTesting { _ in
                throw InjectedAfterBarrierFailure()
            }
            defer { StateFile.setBeforeWriteHookForTesting(nil) }
            model.setOfflineCacheLimit(400)
        }
        defer {
            model.afterPersistBarrierHookForTesting = nil
            StateFile.setBeforeWriteHookForTesting(nil)
        }

        let flushed = await model.flushPersistentState()
        XCTAssertTrue(flushed)
        XCTAssertNotNil(model.saveError)
    }
    @MainActor
    private func checkHundredReadingPositionRevisionsAndNewerSettingShareOneDiskSequence() async throws {
        let model = AppModel(seed: .empty, stateFileURL: stateURL)
        let hostID = UUID()
        let target = try XCTUnwrap(stateURL)
        let positionsURL = root.appendingPathComponent("reading-positions-v1.json")
        let evidence = StateWriteEvidence()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        StateFile.setWriteObserverForTesting { stage, url in
            guard url == target else { return }
            evidence.record(stage)
        }
        StateFile.setBeforeWriteHookForTesting { url in
            guard url == target, evidence.takeFirstGate() else { return }
            entered.signal()
            _ = release.wait(timeout: .now() + 8)
        }
        defer {
            StateFile.setBeforeWriteHookForTesting(nil)
            StateFile.setWriteObserverForTesting(nil)
            release.signal()
        }
        model.rememberReadingPosition(hostID: hostID, sessionID: "hundred",
                                      lastVisibleItemID: "position-0", isNearBottom: false)
        var flushes = [Task { await model.flushPersistentState() }]
        let reached = await Task.detached { Self.waitSemaphore(entered, seconds: 2) }.value
        guard reached else { return XCTFail("first state write did not reach its real adapter") }
        for revision in 1..<100 {
            for _ in 0..<1_000 where evidence.accepted < revision { await Task.yield() }
            XCTAssertEqual(evidence.accepted, revision)
            model.rememberReadingPosition(hostID: hostID, sessionID: "hundred",
                                          lastVisibleItemID: "position-\(revision)", isNearBottom: false)
            flushes.append(Task { await model.flushPersistentState() })
        }
        for _ in 0..<1_000 where evidence.accepted < 100 { await Task.yield() }
        XCTAssertEqual(evidence.accepted, 100)
        XCTAssertFalse(evidence.sawMainThreadIO)
        release.signal()
        model.setOfflineCacheLimit(500)
        for flush in flushes { let result = await flush.value; XCTAssertTrue(result) }
        let result = await model.flushPersistentState()
        XCTAssertTrue(result)
        let disk = StateFile.load(from: target)
        XCTAssertEqual(evidence.maximumConcurrent, 1)
        XCTAssertGreaterThanOrEqual(evidence.completed, 101)
        XCTAssertEqual(disk.state.offlineCacheLimit, 500)
        XCTAssertEqual(ReadingPositionStore.load(from: positionsURL)?[hostID.uuidString]?["hundred"]?.lastVisibleItemID, "position-99")
        XCTAssertEqual(model.readingPosition(hostID: hostID, sessionID: "hundred")?.lastVisibleItemID, "position-99")
        XCTAssertNil(model.saveError)
    }

    @MainActor
    private func checkDeletionAndHostChangesCommitBeforeOfflineOrPairingSideEffects() async throws {
        await assertAsyncNoThrow(checkFailedHostRecordWritePreservesPairingProjectionAndOfflineDraft)
        try resetFixture()
        await assertAsyncNoThrow(checkProjectDeletionCommitsStateBeforeRemovingOnlyItsHostDraft)
    }

    /// This is App-layer restart/offline evidence with real SQLite + state JSON.
    /// The disconnected transport is synthetic; it is not an iPhone/SSH test.
    @MainActor
    private func checkFailedHostRecordWritePreservesPairingProjectionAndOfflineDraft() async throws {
        let target = try XCTUnwrap(stateURL)
        let host = HostRecord(id: UUID(), name: "Saved Host", host: "localhost", port: 22,
                              username: "fixture", authKind: .password, createdAt: Date(),
                              isCurrent: true, pairedAt: Date(), hostPort: 19_445)
        let sessionID = "saved-session"
        let state = PersistedState(hosts: [host], lastSessionId: sessionID,
                                   lastSessionByHost: [host.id.uuidString: sessionID])
        try StateFile.save(state, to: target)
        let cache = OfflineSessionCacheSnapshot(drafts: [
            .init(hostID: host.id, sessionId: sessionID, text: "local draft", idempotencyKey: "key", updatedAt: .now)
        ])
        let fixture = UITestFixture(state: state, cache: cache, connectionState: .offline(reason: "fixture"))
        let store = SessionCacheStore(offlineCacheLimit: 100, inMemory: cache)
        let connection = ConnectionModel(fixture: fixture, cacheStoreOverride: store)
        let app = AppModel(seed: state, stateFileURL: target, connectionOverride: connection)
        var edited = HostDraft(record: host)
        edited.hostPort = "19446"
        StateFile.setBeforeWriteHookForTesting { url in
            if url == target { throw CocoaError(.fileWriteNoPermission) }
        }
        defer { StateFile.setBeforeWriteHookForTesting(nil) }

        XCTAssertFalse(app.updateHost(id: host.id, with: edited))
        let deleted = await app.deleteHost(id: host.id)
        XCTAssertFalse(deleted)
        XCTAssertEqual(app.hosts, [host])
        XCTAssertEqual(app.lastSessionID(for: host.id), sessionID)
        XCTAssertEqual(connection.cachedSession(sessionId: sessionID)?.draft?.text, "local draft")
        XCTAssertEqual(StateFile.load(from: target).state.hosts.first?.hostPort, 19_445)
        XCTAssertNotNil(app.saveError)
    }

    @MainActor
    private func checkProjectDeletionCommitsStateBeforeRemovingOnlyItsHostDraft() async throws {
        let target = try XCTUnwrap(stateURL)
        let host = HostRecord(id: UUID(), name: "Saved Host", host: "localhost", port: 22,
                              username: "fixture", authKind: .password, createdAt: Date(), isCurrent: true)
        var other = host
        other.id = UUID()
        other.isCurrent = false
        let sessionID = "shared-session-id"
        let projectID = "project"
        let state = PersistedState(
            hosts: [host, other], lastSessionId: sessionID, lastProjectId: projectID,
            projectBindings: [.init(hostID: host.id, projectID: projectID, path: nil, name: "Project")],
            sessionBindings: [.init(
                hostID: host.id,
                sessionID: sessionID,
                projectID: projectID,
                titleOverride: "Cached title",
                messageCount: 7,
                isPinned: true,
                pinOrder: 2,
                lastOpenedAt: Date(),
                lastKnownRevision: 4,
                isUnread: true
            )],
            lastSessionByHost: [host.id.uuidString: sessionID], lastProjectByHost: [host.id.uuidString: projectID]
        )
        try StateFile.save(state, to: target)
        let originalBytes = try Data(contentsOf: target)
        let cacheURL = root.appendingPathComponent("session-cache.sqlite")
        let database = try OfflineSessionCacheSQLite(url: cacheURL)
        try database.save(.init(drafts: [
            .init(hostID: host.id, sessionId: sessionID, text: "local draft", idempotencyKey: "key", updatedAt: .now),
            .init(hostID: other.id, sessionId: sessionID, text: "different host", idempotencyKey: "other", updatedAt: .now)
        ]))
        let store = SessionCacheStore(offlineCacheLimit: 100, fileURL: cacheURL)
        let fixture = UITestFixture(state: state, cache: .init(), connectionState: .offline(reason: "fixture"))
        let connection = ConnectionModel(fixture: fixture, cacheStoreOverride: store)
        let app = AppModel(seed: state, stateFileURL: target, connectionOverride: connection)
        await connection.waitForOfflineCacheReady()
        connection.setCacheHostID(other.id)

        StateFile.setBeforeWriteHookForTesting { url in
            if url == target { throw CocoaError(.fileWriteNoPermission) }
        }
        defer { StateFile.setBeforeWriteHookForTesting(nil) }
        XCTAssertFalse(app.deleteProjectLocally(hostID: host.id, projectID: projectID, name: "Project"))
        await connection.flushPendingCacheWrites()
        XCTAssertEqual(try Data(contentsOf: target), originalBytes)
        XCTAssertFalse(app.isProjectDeleted(hostID: host.id, projectID: projectID))
        XCTAssertEqual(app.lastSessionID(for: host.id), sessionID)
        XCTAssertEqual(Set(try database.loadSnapshot().drafts.map(\.hostID)), [host.id, other.id])

        StateFile.setBeforeWriteHookForTesting(nil)
        XCTAssertTrue(app.deleteProjectLocally(hostID: host.id, projectID: projectID, name: "Project"))
        await connection.flushPendingCacheWrites()
        let saved = StateFile.load(from: target).state
        XCTAssertEqual(saved.projectBindings.first?.isDeleted, true)
        XCTAssertEqual(saved.sessionBindings.first?.isDeleted, true)
        XCTAssertEqual(saved.sessionBindings.first?.isPinned, false)
        XCTAssertNil(saved.sessionBindings.first?.titleOverride)
        XCTAssertNil(saved.sessionBindings.first?.messageCount)
        XCTAssertNil(saved.sessionBindings.first?.lastKnownRevision)
        XCTAssertEqual(saved.sessionBindings.first?.lastActivityAt, .distantPast)
        XCTAssertEqual(saved.sessionBindings.first?.isUnread, false)
        XCTAssertNil(saved.lastSessionId)
        XCTAssertNil(saved.lastProjectId)
        XCTAssertEqual(try database.loadSnapshot().drafts.map(\.hostID), [other.id])
    }

    @MainActor
    private func checkRealStateAndSQLiteRestartRecoverOfflineTablesAndRetention() async throws {
        let cacheURL = root.appendingPathComponent("session-cache.sqlite")
        let target = try XCTUnwrap(stateURL)
        let host = HostRecord(id: UUID(), name: "Persistence restart", host: "localhost", port: 22,
                              username: "restart-\(UUID().uuidString)", authKind: .password,
                              createdAt: Date(), isCurrent: true)
        let sessionID = "restart-session"
        let state = PersistedState(hosts: [host], offlineCacheLimit: 100, lastSessionId: sessionID,
                                   lastSessionByHost: [host.id.uuidString: sessionID],
                                   readingPositionsByHost: [host.id.uuidString: [sessionID: .init(lastVisibleItemID: "item-160-assistant", isNearBottom: false)]])
        weak var releasedOwner: SessionCacheWorker?
        do {
            let store = SessionCacheStore(offlineCacheLimit: 100, fileURL: cacheURL)
            releasedOwner = store.worker
            let synthetic = UITestFixture(state: state, cache: .init(), connectionState: .offline(reason: "synthetic disconnected transport"))
            let connection = ConnectionModel(fixture: synthetic, cacheStoreOverride: store)
            let app = AppModel(seed: state, stateFileURL: target, connectionOverride: connection)
            await connection.waitForOfflineCacheReady()
            let lease = OfflineSessionCacheWriteLease(clientID: UUID(), connectionGeneration: 1,
                                                      hostID: host.id, sessionID: sessionID)
            store.updateContext(clientID: lease.clientID, generation: 1, hostID: host.id,
                                sessionID: sessionID, active: true)
            let permit = try XCTUnwrap(store.permit(for: lease, draft: false))
            let batch = restartSnapshot(hostID: host.id, sessionID: sessionID)
            let saved = await withCheckedContinuation { continuation in
                store.worker.submit(permit, mutation: { $0 = batch }, completion: { continuation.resume(returning: $0) })
            }
            guard case .committed = saved else { return XCTFail("initial SQLite commit failed") }
            await app.flushForBackground()
            XCTAssertNil(app.saveError)
            XCTAssertNil(connection.offlineCacheLoadError)
            XCTAssertEqual(connection.cachedEntries(sessionId: sessionID).count, 200)
        }
        // Drain short status callbacks, then require a genuinely new disk owner.
        // Reusing the first owner's warm mirror would not prove restart hydrate.
        for _ in 0..<100 where releasedOwner != nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(releasedOwner)
        let reopened = SessionCacheStore(offlineCacheLimit: 100, fileURL: cacheURL)
        let offline = UITestFixture(state: .empty, cache: .init(), connectionState: .offline(reason: "synthetic disconnected transport"))
        let connection = ConnectionModel(fixture: offline, cacheStoreOverride: reopened)
        let restarted = AppModel(stateFileURL: target, connectionOverride: connection)
        await connection.waitForOfflineCacheReady()
        XCTAssertFalse(connection.state.isOnline)
        XCTAssertTrue(connection.offlineCacheReady)
        XCTAssertNil(connection.offlineCacheLoadError)
        XCTAssertEqual(restarted.currentHost?.id, host.id)
        XCTAssertEqual(restarted.lastSessionId, sessionID)
        XCTAssertEqual(restarted.offlineCacheLimit, 100)
        XCTAssertEqual(connection.cacheTurnLimit, 100)
        XCTAssertEqual(connection.cacheItemLimit, connection.cacheTurnLimit)
        XCTAssertEqual(restarted.readingPosition(hostID: host.id, sessionID: sessionID)?.lastVisibleItemID, "item-160-assistant")
        let cached = try XCTUnwrap(connection.cachedSession(sessionId: sessionID))
        let expectedIDs = Set((105..<205).flatMap { ["item-\($0)-user", "item-\($0)-assistant"] })
        XCTAssertEqual(Set(cached.entries.map(\.id)), expectedIDs)
        XCTAssertEqual(Set(cached.entries.map(\.turnId)).count, 100)
        XCTAssertEqual(cached.cursor?.sequence, 205)
        XCTAssertEqual(cached.approvals.first?.id, "approval")
        XCTAssertEqual(cached.draft?.idempotencyKey, "pending-key")
        XCTAssertEqual(cached.draft?.text, "pending-draft")
        let disk = try OfflineSessionCacheSQLite(url: cacheURL).loadSnapshot()
        XCTAssertEqual(disk.sessions.first?.title, "Restart title")
        XCTAssertEqual(disk.entries.count, 200)
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: cacheURL.path))
    }

    @MainActor
    private func checkBackgroundFlushAndLeaseCancellationPreserveKnownStateAndNewerFailures() async throws {
        await assertAsyncNoThrow(checkBackgroundFlushRunsCacheAfterStateFailureAndPreservesKnownFiles)
        try resetFixture()
        await assertAsyncNoThrow(checkCancelledBackgroundWriteCannotClearExistingSaveError)
        try resetFixture()
        await assertAsyncNoThrow(checkRepeatedBackgroundLeasesEndOnceAndSuppressOldCompletion)
    }

    @MainActor
    private func checkBackgroundFlushRunsCacheAfterStateFailureAndPreservesKnownFiles() async throws {
        let target = try XCTUnwrap(stateURL)
        try StateFile.save(.empty, to: target)
        let originalStateBytes = try Data(contentsOf: target)
        let hostID = UUID()
        let cacheURL = root.appendingPathComponent("background-cache.sqlite")
        let store = SessionCacheStore(offlineCacheLimit: 100, fileURL: cacheURL)
        let connection = ConnectionModel(cacheStoreOverride: store)
        let app = AppModel(seed: .empty, stateFileURL: target, connectionOverride: connection)
        await connection.waitForOfflineCacheReady()
        let lease = OfflineSessionCacheWriteLease(clientID: UUID(), connectionGeneration: 1,
                                                  hostID: hostID, sessionID: "background")
        store.updateContext(clientID: lease.clientID, generation: 1, hostID: hostID,
                            sessionID: lease.sessionID, active: true)
        let permit = try XCTUnwrap(store.permit(for: lease, draft: true))
        store.saveDraft(sessionID: lease.sessionID, hostID: hostID, text: "known-good",
                        idempotencyKey: "key", permit: permit)
        _ = await store.flush()
        let originalCache = try OfflineSessionCacheSQLite(url: cacheURL).loadSnapshot()
        let oldSuccess = store.status
        let events = FlushEventLog()
        let taskID = UUID()
        StateFile.setBeforeWriteHookForTesting { url in
            guard url == target else { return }
            events.append("state.failed")
            throw InjectedAfterBarrierFailure()
        }
        store.worker.beforeWriteForTesting = {
            events.append("cache.failed")
            throw InjectedAfterBarrierFailure()
        }
        app.afterPersistBarrierHookForTesting = {
            XCTAssertEqual(BackgroundFlushTaskMarker.identity, taskID)
            events.append("state.barrier")
        }
        connection.beforeCacheFlushHookForTesting = {
            XCTAssertEqual(BackgroundFlushTaskMarker.identity, taskID)
            events.append("cache.begin")
            // A real deletion is accepted by the second flush, after the state
            // barrier. Its failed transaction must leave the known good disk.
            store.removeHost(hostID)
        }
        defer {
            StateFile.setBeforeWriteHookForTesting(nil)
            store.worker.beforeWriteForTesting = nil
            app.afterPersistBarrierHookForTesting = nil
            connection.beforeCacheFlushHookForTesting = nil
        }
        await BackgroundFlushTaskMarker.$identity.withValue(taskID) { await app.flushForBackground() }
        XCTAssertEqual(events.values, ["state.failed", "state.barrier", "cache.begin", "cache.failed"])
        XCTAssertNotNil(app.saveError)
        XCTAssertNotNil(connection.offlineCacheLoadError)
        connection.applyCacheStatusForTesting(oldSuccess)
        XCTAssertNotNil(connection.offlineCacheLoadError)
        XCTAssertEqual(try Data(contentsOf: target), originalStateBytes)
        XCTAssertEqual(try OfflineSessionCacheSQLite(url: cacheURL).loadSnapshot(), originalCache)
        XCTAssertNil(store.cachedSession(hostID: hostID, sessionID: lease.sessionID))
    }

    @MainActor
    private func checkCancelledBackgroundWriteCannotClearExistingSaveError() async throws {
        let target = try XCTUnwrap(stateURL)
        let model = AppModel(seed: .empty, stateFileURL: target)
        StateFile.setBeforeWriteHookForTesting { url in
            if url == target { throw InjectedAfterBarrierFailure() }
        }
        model.setOfflineCacheLimit(400)
        let existingError = try XCTUnwrap(model.saveError)
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        StateFile.setBeforeWriteHookForTesting { url in
            guard url == target else { return }
            entered.signal()
            _ = release.wait(timeout: .now() + 3)
        }
        defer { StateFile.setBeforeWriteHookForTesting(nil); release.signal() }
        let cancelled = Task { await model.flushPersistentState() }
        let reached = await Task.detached { Self.waitSemaphore(entered, seconds: 2) }.value
        guard reached else { return XCTFail("old background state write did not enter its adapter") }
        cancelled.cancel()
        release.signal()
        _ = await cancelled.value
        // Physical success is allowed to finish, but the cancelled background
        // lease no longer owns publication of saveError.
        XCTAssertEqual(model.saveError, existingError)
        XCTAssertEqual(StateFile.load(from: target).state.offlineCacheLimit, 400)
        StateFile.setBeforeWriteHookForTesting(nil)
        let recovered = await model.flushPersistentState()
        XCTAssertTrue(recovered)
        XCTAssertNil(model.saveError)
    }

    @MainActor
    private func checkRepeatedBackgroundLeasesEndOnceAndSuppressOldCompletion() async throws {
        let oldGate = BackgroundTestGate()
        let oldStarted = expectation(description: "old background task started")
        let oldExited = expectation(description: "old background work exited")
        let newCompleted = expectation(description: "new background task completed")
        var ended: [Int] = []
        var oldCompletion = 0
        var newCompletion = 0
        var duplicateWork = 0
        var expiration: (@Sendable () -> Void)?
        let old = BackgroundFlushLease(name: "old", begin: { callback in
            expiration = callback
            return UIBackgroundTaskIdentifier(rawValue: 101)
        }, end: { ended.append($0.rawValue) })
        old.start(work: {
            oldStarted.fulfill()
            await oldGate.wait()
            oldExited.fulfill()
        }, completion: { oldCompletion += 1 })
        old.start(work: { duplicateWork += 1 })
        await fulfillment(of: [oldStarted], timeout: 2)
        old.cancelAndFinish()
        old.cancelAndFinish()
        expiration?()
        expiration?()
        let newest = BackgroundFlushLease(name: "new", begin: { _ in
            UIBackgroundTaskIdentifier(rawValue: 102)
        }, end: { ended.append($0.rawValue) })
        XCTAssertGreaterThan(newest.version, old.version)
        newest.start(work: {}, completion: { newCompletion += 1; newCompleted.fulfill() })
        await oldGate.open()
        await fulfillment(of: [oldExited, newCompleted], timeout: 2)
        for _ in 0..<5 { await Task.yield() }
        newest.cancelAndFinish()
        XCTAssertEqual(oldCompletion, 0)
        XCTAssertEqual(newCompletion, 1)
        XCTAssertEqual(duplicateWork, 0)
        XCTAssertEqual(ended.filter { $0 == 101 }.count, 1)
        XCTAssertEqual(ended.filter { $0 == 102 }.count, 1)
    }

    private func restartSnapshot(hostID: UUID, sessionID: String) -> SessionCacheStore.Snapshot {
        SessionCacheStore.Snapshot(
            sessions: [.init(hostID: hostID, id: sessionID, title: "Restart title", projectID: nil,
                             mode: "agent", permissionMode: "ask", modelID: nil, providerID: nil,
                             epoch: "restart", sequence: 205, updatedAt: Date())],
            entries: (0..<205).flatMap { turn -> [SessionCacheStore.Entry] in
                let roles = ["user", "assistant"]
                return roles.enumerated().map { pair in
                    let role = pair.element
                    let offset = pair.offset
                    return .init(id: "item-\(turn)-\(role)", sessionId: sessionID, hostID: hostID,
                                 text: "text-\(turn)-\(role)",
                                 createdAt: Date(timeIntervalSince1970: Double(1_700_000_000 + turn * 2 + offset)),
                                 kind: "message", role: role, toolName: nil, status: "completed",
                                 epoch: "restart", sequence: turn * 2 + offset, turnId: "turn:\(turn)")
                }
            },
            cursors: [.init(hostID: hostID, sessionId: sessionID, epoch: "restart", sequence: 205, updatedAt: Date())],
            approvals: [.init(id: "approval", sessionId: sessionID, hostID: hostID,
                              payload: .object(["id": .string("approval")]), revision: 2,
                              status: "pending", decision: nil, createdAt: Date())],
            drafts: [.init(hostID: hostID, sessionId: sessionID, text: "pending-draft",
                           idempotencyKey: "pending-key", updatedAt: Date())]
        )
    }

    @MainActor
    func testOfflineDraftsAndBootstrapStateArePurgedOnDeletion() async throws {
        let hostA = HostRecord(
            id: UUID(),
            name: "Host A",
            host: "127.0.0.1",
            port: 22,
            username: "tester",
            authKind: .password,
            createdAt: Date(),
            isCurrent: true
        )
        var hostB = hostA
        hostB.id = UUID()
        hostB.name = "Host B"
        hostB.isCurrent = false

        let state = PersistedState(
            hosts: [hostA, hostB],
            projectBindings: [.init(hostID: hostA.id, projectID: "proj-1", path: nil, name: "P1")],
            sessionBindings: [
                .init(hostID: hostA.id, sessionID: "sess-1", projectID: "proj-1"),
                .init(hostID: hostA.id, sessionID: "sess-2", projectID: "proj-1"),
                .init(hostID: hostA.id, sessionID: "sess-keep", projectID: nil),
            ]
        )
        let app = AppModel(seed: state, stateFileURL: stateURL)
        defer {
            app.removeOfflineDrafts(forHostID: hostA.id)
            app.removeOfflineDrafts(forHostID: hostB.id)
        }
        app.setOfflineDraft("draft-1", hostID: hostA.id, sessionID: "sess-1")
        app.setOfflineDraft("draft-2", hostID: hostA.id, sessionID: "sess-2")
        app.setOfflineDraft("draft-keep", hostID: hostA.id, sessionID: "sess-keep")
        app.setOfflineDraft("draft-b", hostID: hostB.id, sessionID: "sess-1")
        await app.flushOfflineDrafts()

        // Deleting one session purges only its offline draft.
        app.deleteSessionLocally(hostID: hostA.id, sessionID: "sess-1")
        XCTAssertEqual(app.offlineDraft(hostID: hostA.id, sessionID: "sess-1"), "")
        XCTAssertEqual(app.offlineDraft(hostID: hostA.id, sessionID: "sess-2"), "draft-2")

        // Deleting a project purges offline drafts for sessions in that project.
        XCTAssertTrue(app.deleteProjectLocally(hostID: hostA.id, projectID: "proj-1", name: "P1"))
        XCTAssertEqual(app.offlineDraft(hostID: hostA.id, sessionID: "sess-2"), "")
        XCTAssertEqual(app.offlineDraft(hostID: hostA.id, sessionID: "sess-keep"), "draft-keep")

        // Retained bootstrap outcome & pending transport for hostA are purged on host deletion.
        let bootstrapState = BootstrapStateFile(
            attemptId: "attempt-cleanup",
            step: .done,
            status: .ok,
            host: BootstrapHostInfo(platform: "linux", arch: "arm64"),
            artifact: nil,
            service: nil,
            error: nil,
            updatedAt: "2026-01-01T00:00:00Z"
        )
        let outcome = AdaptorInstallRunOutcome(
            result: .failed(BootstrapRunFailure(state: bootstrapState, code: .unitFailed)),
            releaseVersion: "0.4.0",
            attemptId: "attempt-cleanup",
            releaseSource: nil,
            adaptorHostId: "host-a",
            directEndpoint: "wss://example.invalid/v1/racp/ws",
            directVerified: false,
            directError: "timeout",
            requiresSSHOnlyConfirmation: true
        )
        app.connection.installBootstrapRetryOutcomeForTesting(hostID: hostA.id, outcome: outcome, trust: nil)
        XCTAssertNotNil(app.connection.installOutcome(hostID: hostA.id, attemptId: "attempt-cleanup"))

        let deleted = await app.deleteHost(id: hostA.id)
        XCTAssertTrue(deleted)
        XCTAssertEqual(app.offlineDraft(hostID: hostA.id, sessionID: "sess-keep"), "")
        XCTAssertEqual(app.offlineDraft(hostID: hostB.id, sessionID: "sess-1"), "draft-b")
        XCTAssertNil(app.connection.installOutcome(hostID: hostA.id, attemptId: "attempt-cleanup"))
        XCTAssertNil(app.connection.pendingBootstrapTransports[hostA.id])
    }

    private nonisolated static func waitSemaphore(_ semaphore: DispatchSemaphore, seconds: TimeInterval) -> Bool {
        semaphore.wait(timeout: .now() + seconds) == .success
    }

    @MainActor
    private func waitUntil(
        timeout: Duration = .seconds(2),
        pollInterval: Duration = .milliseconds(10),
        _ condition: () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: pollInterval)
        }
        return condition()
    }
}

private enum BackgroundFlushTaskMarker { @TaskLocal static var identity: UUID? }

private actor BackgroundTestGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        guard !opened else { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        opened = true
        let current = waiters
        waiters.removeAll()
        for waiter in current { waiter.resume() }
    }
}

private final class FlushEventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []
    func append(_ event: String) { lock.lock(); events.append(event); lock.unlock() }
    var values: [String] { lock.lock(); defer { lock.unlock() }; return events }
}

private final class StateWriteEvidence: @unchecked Sendable {
    private let lock = NSLock()
    private var admitted = 0
    private var active = 0
    private var maximum = 0
    private var finished = 0
    private var firstTaken = false
    private var mainIO = false
    func record(_ stage: StateFile.WriteStage) {
        lock.lock(); defer { lock.unlock() }
        switch stage {
        case .enqueued: admitted += 1
        case .began:
            active += 1
            maximum = max(maximum, active)
            mainIO = mainIO || Thread.isMainThread
        case .finished: active -= 1; finished += 1
        }
    }
    func takeFirstGate() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !firstTaken else { return false }
        firstTaken = true
        return true
    }
    var accepted: Int { lock.lock(); defer { lock.unlock() }; return admitted }
    var maximumConcurrent: Int { lock.lock(); defer { lock.unlock() }; return maximum }
    var completed: Int { lock.lock(); defer { lock.unlock() }; return finished }
    var sawMainThreadIO: Bool { lock.lock(); defer { lock.unlock() }; return mainIO }
}

private struct InjectedAfterBarrierFailure: LocalizedError {
    var errorDescription: String? { "injected post-barrier write failure" }
}

private final class InterleavedWriteGate: @unchecked Sendable {
    struct InjectedFailure: LocalizedError {
        var errorDescription: String? { "injected state write failure" }
    }

    private let firstEntered = DispatchSemaphore(value: 0)
    private let firstRelease = DispatchSemaphore(value: 0)
    private let secondEntered = DispatchSemaphore(value: 0)
    private let secondRelease = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var count = 0

    func beforeWrite(_ url: URL) throws {
        lock.lock()
        count += 1
        let ordinal = count
        lock.unlock()

        switch ordinal {
        case 1:
            firstEntered.signal()
            firstRelease.wait()
        case 2:
            secondEntered.signal()
            secondRelease.wait()
            throw InjectedFailure()
        default:
            break
        }
    }

    func waitForFirstEntry() -> Bool {
        firstEntered.wait(timeout: .now() + 2) == .success
    }

    func waitForSecondEntry() -> Bool {
        secondEntered.wait(timeout: .now() + 2) == .success
    }

    func releaseFirst() {
        firstRelease.signal()
    }

    func releaseSecondFailure() {
        secondRelease.signal()
    }
}
