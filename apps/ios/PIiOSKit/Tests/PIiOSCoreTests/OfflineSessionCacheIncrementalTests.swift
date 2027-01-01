import Foundation
import SQLite3
import XCTest
@testable import PIiOSCore

final class OfflineSessionCacheIncrementalTests: XCTestCase {
    private var directory: URL!
    private var url: URL { directory.appendingPathComponent("cache.sqlite") }
    private let host = UUID()
    private let date = Date(timeIntervalSince1970: 1_700_000_000)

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

    private func removeFixture() throws { try? FileManager.default.removeItem(at: directory) }

    func testDeltaWritesAreAtomicAndTouchOnlyExactChangedKeys() throws {
        XCTAssertNoThrow(try checkDraftUpdateLeaves3500EncryptedMessagesUntouchedAndNoOpSkipsTransaction())
        try resetFixture()
        XCTAssertNoThrow(try checkCompositeKeysPreserveHostSessionAndExactStringBytes())
        try resetFixture()
        XCTAssertNoThrow(try checkInvalidOrFailedBatchNeverPartiallyCommits())
        try resetFixture()
        XCTAssertNoThrow(try checkMetadataAndPerSessionEntryAPIsReadAndMutateTargetSessionOnly())
    }

    private func checkMetadataAndPerSessionEntryAPIsReadAndMutateTargetSessionOnly() throws {
        let database = try OfflineSessionCacheSQLite(url: url)
        let seeded = OfflineSessionCacheSnapshot(
            entries: [
                OfflineSessionCacheEntry(
                    id: "item-a", sessionId: "session-a", hostID: host, text: "alpha",
                    createdAt: date, turnId: "turn:1"
                ),
                OfflineSessionCacheEntry(
                    id: "item-b", sessionId: "session-b", hostID: host, text: "beta",
                    createdAt: date.addingTimeInterval(10), turnId: "turn:1"
                ),
            ],
            drafts: [draft("draft-a")]
        )
        try database.save(seeded)

        let metadata = try database.loadMetadataSnapshot()
        XCTAssertEqual(metadata.totalEntryCount, 2)
        XCTAssertEqual(metadata.entrySummaries.count, 2)
        XCTAssertEqual(metadata.entrySummary(hostID: host, sessionID: "session-a")?.count, 1)
        XCTAssertEqual(metadata.entrySummary(hostID: host, sessionID: "session-b")?.count, 1)
        XCTAssertEqual(metadata.drafts.map(\.text), ["draft-a"])

        let entriesA = try database.loadEntries(hostID: host, sessionID: "session-a")
        XCTAssertEqual(entriesA.map(\.text), ["alpha"])

        let updatedA = [
            OfflineSessionCacheEntry(
                id: "item-a", sessionId: "session-a", hostID: host, text: "alpha-updated",
                createdAt: date, turnId: "turn:1"
            ),
        ]
        let saveStats = try database.saveSessionEntries(hostID: host, sessionID: "session-a", entries: updatedA)
        XCTAssertEqual(saveStats.changedTables, ["items"])
        XCTAssertEqual(saveStats.deletedRows, 1)
        XCTAssertEqual(saveStats.insertedRows, 1)
        XCTAssertEqual(try database.loadEntries(hostID: host, sessionID: "session-a").map(\.text), ["alpha-updated"])
        XCTAssertEqual(try database.loadEntries(hostID: host, sessionID: "session-b").map(\.text), ["beta"])

        let deleteStats = try database.deleteSessionEntries(hostID: host, sessionID: "session-a")
        XCTAssertEqual(deleteStats.changedTables, ["items"])
        XCTAssertEqual(deleteStats.deletedRows, 1)
        XCTAssertTrue(try database.loadEntries(hostID: host, sessionID: "session-a").isEmpty)
        XCTAssertEqual(try database.loadEntries(hostID: host, sessionID: "session-b").map(\.text), ["beta"])
    }

    private func checkDraftUpdateLeaves3500EncryptedMessagesUntouchedAndNoOpSkipsTransaction() throws {
        let database = try OfflineSessionCacheSQLite(url: url)
        let old = OfflineSessionCacheSnapshot(entries: (0..<3500).map {
            entry("item-\($0)", session: "session", host: host)
        }, drafts: [draft("old")])
        try database.save(old)
        let encryptedBefore = try query("SELECT text FROM items ORDER BY id")
        var next = old
        next.drafts[0].text = "latest draft"
        next.drafts[0].updatedAt = date.addingTimeInterval(1)
        let stats = try database.saveChanges(from: old, to: next)
        XCTAssertEqual(stats.changedTables, ["drafts"])
        XCTAssertEqual(stats.deletedRows, 1)
        XCTAssertEqual(stats.insertedRows, 1)
        XCTAssertEqual(stats.transactionCount, 1)
        XCTAssertEqual(try query("SELECT text FROM items ORDER BY id"), encryptedBefore)
        XCTAssertEqual(try database.loadSnapshot().drafts, next.drafts)
        let noOp = try database.saveChanges(from: next, to: next)
        XCTAssertEqual(noOp.transactionCount, 0)
        XCTAssertEqual(noOp.insertedRows + noOp.deletedRows, 0)
        print("CACHE_EVIDENCE entries=3500 draftUpdate inserted=\(stats.insertedRows) deleted=\(stats.deletedRows) elapsedMs=\(stats.elapsedMilliseconds) noOpTransactions=\(noOp.transactionCount)")
    }

    private func checkCompositeKeysPreserveHostSessionAndExactStringBytes() throws {
        XCTAssertNoThrow(try checkCompositeKeysPreserveSameIDsAcrossHostsAndSessionsIncludingNilHost())
        try resetFixture()
        XCTAssertNoThrow(try checkSQLiteRoundTripAndDeletePreserveEmbeddedNulBytes())
        try resetFixture()
        XCTAssertNoThrow(try checkLegacyUnicodeStorageKeysSurviveByteDistinctReplacementPruningAndDeletion())
    }

    private func checkCompositeKeysPreserveSameIDsAcrossHostsAndSessionsIncludingNilHost() throws {
        let otherHost = UUID()
        let old = OfflineSessionCacheSnapshot(entries: [
            entry("same", session: "a", host: host),
            entry("same", session: "b", host: host),
            entry("same", session: "a", host: otherHost),
            entry("same", session: "a", host: nil)
        ], approvals: [approval(session: "a"), approval(session: "b")])
        let database = try OfflineSessionCacheSQLite(url: url)
        try database.save(old)
        var next = old
        next.entries.removeFirst()
        next.entries[0].text = "changed b"
        next.approvals.removeFirst()
        let stats = try database.saveChanges(from: old, to: next)
        XCTAssertEqual(stats.deletedRows, 3)
        XCTAssertEqual(stats.insertedRows, 1)
        let loaded = try database.loadSnapshot()
        XCTAssertEqual(Set(loaded.entries.map { "\($0.hostID?.uuidString ?? "nil")/\($0.sessionId)/\($0.text)" }),
                       Set(next.entries.map { "\($0.hostID?.uuidString ?? "nil")/\($0.sessionId)/\($0.text)" }))
        XCTAssertEqual(loaded.approvals, next.approvals)
    }

    private func checkSQLiteRoundTripAndDeletePreserveEmbeddedNulBytes() throws {
        let session = "a\u{0000}b"
        let original = OfflineSessionCacheSnapshot(
            entries: [.init(id: "item\u{0000}suffix", sessionId: session, hostID: host,
                            text: "body", createdAt: date, toolName: "name\u{0000}suffix")],
            cursors: [.init(hostID: host, sessionId: session, epoch: "epoch\u{0000}suffix", sequence: 1, updatedAt: date)]
        )
        let database = try OfflineSessionCacheSQLite(url: url)
        try database.save(original)
        let reopened = try OfflineSessionCacheSQLite(url: url)
        let loaded = try reopened.loadSnapshot()
        XCTAssertEqual(loaded, original)
        XCTAssertEqual(loaded.cursors.first.map { Array($0.sessionId.utf8) }, [97, 0, 98])
        XCTAssertEqual(try query("SELECT hex(session_id) FROM cursors"), ["610062"])
        var removed = loaded
        removed.removeSessionAndDraft(hostID: host, sessionID: session)
        XCTAssertEqual(try reopened.saveChanges(from: loaded, to: removed).deletedRows, 2)
        XCTAssertEqual(try database.loadSnapshot(), .init())
    }

    private func checkLegacyUnicodeStorageKeysSurviveByteDistinctReplacementPruningAndDeletion() throws {
        let decomposed = "e\u{0301}"
        let composed = "\u{00e9}"
        let database = try OfflineSessionCacheSQLite(url: url)
        // Seed the exact bytes a prior version wrote with sqlite3_bind_text.
        try execute("""
            INSERT INTO cursors (host_id, session_id, epoch, sequence, updated_at)
            VALUES ('\(host.uuidString)', CAST(X'65CC81' AS TEXT), 'epoch', 1, 1700000000)
            """)
        let old = try database.loadSnapshot()
        XCTAssertEqual(old.cachedSession(hostID: host, sessionID: decomposed)?.cursor?.sequence, 1)
        XCTAssertNil(old.cachedSession(hostID: host, sessionID: composed))

        let replacement = OfflineSessionCacheSnapshot(
            cursors: [.init(hostID: host, sessionId: composed, epoch: "epoch", sequence: 1, updatedAt: date)]
        )
        XCTAssertNotEqual(old, replacement)
        let changed = try database.saveChanges(from: old, to: replacement)
        XCTAssertEqual(changed.deletedRows, 1)
        XCTAssertEqual(changed.insertedRows, 1)
        XCTAssertEqual(try query("SELECT hex(session_id) FROM cursors"), ["C3A9"])

        let together = OfflineSessionCachePolicy.prunedSnapshot(.init(
            entries: [entry("id", session: decomposed, host: host), entry("id", session: composed, host: host),
                      entry(decomposed, session: "same", host: host), entry(composed, session: "same", host: host)],
            cursors: old.cursors + replacement.cursors
        ), offlineCacheLimit: nil)
        XCTAssertEqual(together.entries.count, 4)
        XCTAssertEqual(together.cursors.count, 2)
        XCTAssertEqual(together.sessionIDs(hostID: host).count, 3)
        _ = try database.saveChanges(from: replacement, to: together)
        var removed = try database.loadSnapshot()
        let durable = removed
        removed.removeSessionAndDraft(hostID: host, sessionID: decomposed)
        XCTAssertEqual(try database.saveChanges(from: durable, to: removed).deletedRows, 2)
        XCTAssertEqual(try query("SELECT hex(session_id) FROM cursors"), ["C3A9"])
        XCTAssertEqual(try database.saveChanges(from: removed, to: .init()).deletedRows, 4)
        XCTAssertEqual(try database.loadSnapshot(), .init())
    }

    private func checkInvalidOrFailedBatchNeverPartiallyCommits() throws {
        XCTAssertNoThrow(try checkAllTablesRollbackTogetherThenRetryFromDurableBaseline())
        try resetFixture()
        XCTAssertNoThrow(try checkDuplicateKeysFailBeforeAnyMutation())
    }

    private func checkAllTablesRollbackTogetherThenRetryFromDurableBaseline() throws {
        let database = try OfflineSessionCacheSQLite(url: url)
        let old = OfflineSessionCacheSnapshot(
            sessions: [.init(hostID: host, id: "session", title: "old", projectID: nil,
                             mode: nil, permissionMode: nil, modelID: nil, providerID: nil,
                             epoch: "epoch", sequence: 1, updatedAt: date)],
            entries: [entry("item", session: "session", host: host)],
            cursors: [.init(hostID: host, sessionId: "session", epoch: "epoch", sequence: 1, updatedAt: date)],
            approvals: [approval(session: "session")], drafts: [draft("old")])
        try database.save(old)
        var next = old
        next.sessions[0].title = "new"
        next.entries.removeAll()
        next.cursors[0].sequence = 2
        next.approvals[0].revision = 2
        next.drafts[0].text = "new"
        try execute("CREATE TRIGGER reject_draft BEFORE INSERT ON drafts BEGIN SELECT RAISE(ABORT, 'test failure'); END")
        XCTAssertThrowsError(try database.saveChanges(from: old, to: next))
        XCTAssertEqual(try database.loadSnapshot(), old)
        try execute("DROP TRIGGER reject_draft")
        let stats = try database.saveChanges(from: old, to: next)
        XCTAssertEqual(stats.changedTables.count, 5)
        XCTAssertEqual(try database.loadSnapshot(), next)
    }

    private func checkDuplicateKeysFailBeforeAnyMutation() throws {
        let database = try OfflineSessionCacheSQLite(url: url)
        let old = OfflineSessionCacheSnapshot(drafts: [draft("old")])
        try database.save(old)
        var next = old
        next.drafts.append(draft("duplicate"))
        XCTAssertThrowsError(try database.saveChanges(from: old, to: next))
        XCTAssertEqual(try database.loadSnapshot(), old)
    }

    private func entry(_ id: String, session: String, host: UUID?) -> OfflineSessionCacheEntry {
        .init(id: id, sessionId: session, hostID: host, text: "message-\(session)", createdAt: date)
    }
    private func draft(_ text: String) -> OfflineSessionDraft {
        .init(hostID: host, sessionId: "session", text: text, idempotencyKey: "stable-key", updatedAt: date)
    }
    private func approval(session: String) -> OfflineSessionApproval {
        .init(id: "same", sessionId: session, hostID: host, payload: .object([:]), revision: 1,
              status: "pending", decision: nil, createdAt: date)
    }
    private func execute(_ sql: String) throws {
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else { throw CocoaError(.fileReadUnknown) }
        defer { sqlite3_close(handle) }
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw OfflineSessionCacheSQLite.DatabaseError(message: String(cString: sqlite3_errmsg(handle)))
        }
    }
    private func query(_ sql: String) throws -> [String] {
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else { throw CocoaError(.fileReadUnknown) }
        defer { sqlite3_close(handle) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw CocoaError(.fileReadUnknown)
        }
        defer { sqlite3_finalize(statement) }
        var rows: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW { rows.append(String(cString: sqlite3_column_text(statement, 0))) }
        return rows
    }
}
