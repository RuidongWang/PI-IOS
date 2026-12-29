import Foundation
import PIHistoryTestSupport
import SQLite3
import XCTest

@testable import PIiOSCore

final class OfflineSessionCacheSQLiteTests: XCTestCase {
    private var directory: URL!
    private var databaseURL: URL { directory.appendingPathComponent("cache.sqlite") }
    private let hostA = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
    private let hostB = UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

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
        try? FileManager.default.removeItem(at: directory)
    }

    func testMigrationAndReplacementPreserveScopedRowsAndRejectCorruptData() throws {
        XCTAssertNoThrow(try checkEncryptedTasksSurviveSessionReplacementAndRejectCorruptPayloads())
        try resetFixture()
        XCTAssertNoThrow(try checkTableRoundTripAndHostScopedDeletion())
        try resetFixture()
        XCTAssertNoThrow(try checkLegacyMigrationsAreIdempotentAndPreserveRows())
        try resetFixture()
        XCTAssertNoThrow(try checkUnrecognizedOrCorruptStorageIsNeverOverwritten())
    }

    private func checkEncryptedTasksSurviveSessionReplacementAndRejectCorruptPayloads() throws {
        let database = try OfflineSessionCacheSQLite(url: databaseURL)
        let payload = Data("private-task-receipt".utf8)
        let first = try XCTUnwrap(TokenSample(RACPTurnRef(id: "a", status: "completed", settledAt: "2025-12-18T12:01:00Z")))
        let second = try XCTUnwrap(TokenSample(RACPTurnRef(id: "b", status: "completed", settledAt: "2025-12-18T12:02:00Z")))
        try database.saveTaskIndex(payload, hostID: hostA, scope: "phone", usage: [first])
        try database.saveTaskIndex(payload, hostID: hostB, scope: "phone", usage: [first, first])
        try database.save(.init())
        try database.removeHost(hostA)
        XCTAssertNil(try database.loadTaskIndex(hostID: hostA))
        XCTAssertTrue(try database.loadTokenUsage(hostID: hostA, scope: "phone").isEmpty)
        XCTAssertEqual(try database.loadTokenUsage(hostID: hostB, scope: "phone"), [first])
        XCTAssertEqual(try database.loadTaskIndex(hostID: hostB), payload)
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(databaseURL.path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        let connection = try XCTUnwrap(handle)
        try execute("UPDATE token_usage SET payload='cleartext' WHERE payload LIKE 'enc:v1:%'", on: connection)
        XCTAssertEqual(sqlite3_changes(connection), 1)
        XCTAssertThrowsError(try database.loadTokenUsage(hostID: hostB, scope: "phone"))
        XCTAssertThrowsError(try database.saveTaskIndex(Data("new-cursor".utf8), hostID: hostB,
                                                        scope: "phone", usage: [second, first]))
        XCTAssertEqual(try database.loadTaskIndex(hostID: hostB), payload)
        try execute("DELETE FROM token_usage", on: connection)
        XCTAssertEqual(sqlite3_changes(connection), 1)
        try execute("UPDATE task_index SET payload='cleartext' WHERE payload LIKE 'enc:v1:%'", on: connection)
        XCTAssertEqual(sqlite3_changes(connection), 1)
        XCTAssertThrowsError(try database.loadTaskIndex(hostID: hostB))
    }

    private func checkTableRoundTripAndHostScopedDeletion() throws {
        XCTAssertNoThrow(try checkRoundTripsAllFiveTablesAndMetadata())
        try resetFixture()
        XCTAssertNoThrow(try checkHostCompositeKeysKeepSameIDsSeparateAndRemoveOnlyTargetHost())
    }

    private func checkRoundTripsAllFiveTablesAndMetadata() throws {
        let payload = JSONValue.object([
            "id": .string("apr_1"),
            "kind": .string("tool"),
            "summary": .string("safe summary"),
        ])
        let snapshot = OfflineSessionCacheSnapshot(
            sessions: [
                OfflineSessionCacheSession(
                    hostID: hostA,
                    id: "ses_1",
                    title: "Session",
                    projectID: "prj_1",
                    mode: "agent",
                    permissionMode: "ask",
                    modelID: "deepseek-flash",
                    providerID: "deepseek",
                    epoch: "ep_1",
                    sequence: 42,
                    updatedAt: base.addingTimeInterval(5)
                ),
            ],
            entries: [
                OfflineSessionCacheEntry(
                    id: "itm_1",
                    sessionId: "ses_1",
                    hostID: hostA,
                    text: "hello",
                    createdAt: base.addingTimeInterval(1),
                    kind: "message",
                    role: "assistant",
                    toolName: nil,
                    status: "completed",
                    epoch: "ep_1",
                    sequence: 40,
                    turnId: "turn:turn_1"
                ),
            ],
            cursors: [
                OfflineSessionCursor(
                    hostID: hostA,
                    sessionId: "ses_1",
                    epoch: "ep_1",
                    sequence: 42,
                    updatedAt: base.addingTimeInterval(2)
                ),
            ],
            approvals: [
                OfflineSessionApproval(
                    id: "apr_1",
                    sessionId: "ses_1",
                    hostID: hostA,
                    payload: payload,
                    revision: 7,
                    status: "pending",
                    decision: nil,
                    createdAt: base.addingTimeInterval(3)
                ),
            ],
            drafts: [
                OfflineSessionDraft(
                    hostID: hostA,
                    sessionId: "ses_1",
                    text: "unsent",
                    idempotencyKey: "turn_stable",
                    updatedAt: base.addingTimeInterval(4)
                ),
            ]
        )

        let database = try OfflineSessionCacheSQLite(url: databaseURL)
        try database.save(snapshot)

        XCTAssertEqual(try database.loadSnapshot(), snapshot)
        XCTAssertEqual(
            try database.loadSnapshot().cachedSessionMetadata(hostID: hostA, sessionID: "ses_1")?.modelID,
            "deepseek-flash"
        )
        XCTAssertEqual(try tableNames(), ["approvals", "cursors", "drafts", "items", "sessions", "task_index", "token_usage"])
        XCTAssertEqual(try userVersion(), 2)
        XCTAssertEqual(try itemColumns().filter { $0 == "turn_id" }.count, 1)
        XCTAssertEqual(
            try databaseURL.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup,
            true
        )
    }

    private func checkHostCompositeKeysKeepSameIDsSeparateAndRemoveOnlyTargetHost() throws {
        let snapshot = OfflineSessionCacheSnapshot(
            sessions: [
                session("ses_1", host: hostA, title: "A"),
                session("ses_1", host: hostB, title: "B"),
            ],
            entries: [
                entry("itm_1", session: "ses_1", host: hostA, text: "A"),
                entry("itm_1", session: "ses_1", host: hostB, text: "B"),
            ],
            cursors: [
                OfflineSessionCursor(hostID: hostA, sessionId: "ses_1", epoch: "a", sequence: 1, updatedAt: base),
                OfflineSessionCursor(hostID: hostB, sessionId: "ses_1", epoch: "b", sequence: 2, updatedAt: base),
            ],
            approvals: [
                approval("apr_1", host: hostA),
                approval("apr_1", host: hostB),
            ],
            drafts: [
                draft("ses_1", host: hostA, text: "A"),
                draft("ses_1", host: hostB, text: "B"),
            ]
        )

        let database = try OfflineSessionCacheSQLite(url: databaseURL)
        try database.save(snapshot)
        var loaded = try database.loadSnapshot()
        XCTAssertEqual(loaded.sessions.count, 2)
        XCTAssertEqual(loaded.entries.count, 2)
        XCTAssertEqual(loaded.cursors.count, 2)
        XCTAssertEqual(loaded.approvals.count, 2)
        XCTAssertEqual(loaded.drafts.count, 2)

        try database.removeHost(hostA)
        loaded = try database.loadSnapshot()
        XCTAssertEqual(loaded.sessions.map(\.hostID), [hostB])
        XCTAssertEqual(loaded.entries.map(\.hostID), [hostB])
        XCTAssertEqual(loaded.cursors.map(\.hostID), [hostB])
        XCTAssertEqual(loaded.approvals.map(\.hostID), [hostB])
        XCTAssertEqual(loaded.drafts.map(\.hostID), [hostB])
    }

    private func checkLegacyMigrationsAreIdempotentAndPreserveRows() throws {
        XCTAssertNoThrow(try checkV1ItemsTableMigratesToV2IdempotentlyAndPreservesRows())
        try resetFixture()
        XCTAssertNoThrow(try checkLegacyJSONMigrationIsOneWayIdempotentAndPreservesAllTables())
    }

    private func checkV1ItemsTableMigratesToV2IdempotentlyAndPreservesRows() throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(databaseURL.path, &handle), SQLITE_OK)
        guard let handle else { return XCTFail("missing sqlite handle") }
        defer { sqlite3_close(handle) }
        try execute("""
            CREATE TABLE items (
                host_id TEXT NOT NULL,
                id TEXT NOT NULL,
                session_id TEXT NOT NULL,
                kind TEXT,
                role TEXT,
                text TEXT NOT NULL,
                tool_name TEXT,
                status TEXT,
                epoch TEXT,
                sequence INTEGER,
                created_at REAL NOT NULL,
                PRIMARY KEY (host_id, session_id, id)
            )
            """, on: handle)
        try execute("""
            INSERT INTO items
                (host_id, id, session_id, kind, role, text, created_at)
            VALUES ('\(hostA.uuidString)', 'legacy', 'ses_1', 'message', 'user', 'preserved', 1700000000)
            """, on: handle)
        try execute("PRAGMA user_version=1", on: handle)

        do {
            let migrated = try OfflineSessionCacheSQLite(url: databaseURL)
            let snapshot = try migrated.loadSnapshot()
            XCTAssertEqual(snapshot.entries.first?.text, "preserved")
            XCTAssertNil(snapshot.entries.first?.turnId)
            XCTAssertEqual(try userVersion(), 2)
            XCTAssertEqual(try itemColumns().filter { $0 == "turn_id" }.count, 1)
        }

        // Reopening must not attempt a second ALTER or duplicate the column.
        _ = try OfflineSessionCacheSQLite(url: databaseURL)
        XCTAssertEqual(try userVersion(), 2)
        XCTAssertEqual(try itemColumns().filter { $0 == "turn_id" }.count, 1)
        XCTAssertEqual(try OfflineSessionCacheSQLite(url: databaseURL).loadSnapshot().entries.first?.text, "preserved")
    }

    private func checkUnrecognizedOrCorruptStorageIsNeverOverwritten() throws {
        XCTAssertNoThrow(try checkFutureDatabaseIsPreservedEvenAlongsideLegacyFile())
        try resetFixture()
        XCTAssertNoThrow(try checkCorruptDatabaseIsRejectedAndNotOverwritten())
        try resetFixture()
        XCTAssertNoThrow(try checkCorruptLegacyJSONLeavesNoHalfDatabase())
    }

    private func checkFutureDatabaseIsPreservedEvenAlongsideLegacyFile() throws {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(databaseURL.path, &handle), SQLITE_OK)
        try execute("PRAGMA user_version=3", on: XCTUnwrap(handle))
        sqlite3_close(handle)
        let original = try Data(contentsOf: databaseURL)
        let legacy = directory.appendingPathComponent("legacy.json")
        try Data("{}".utf8).write(to: legacy)
        XCTAssertThrowsError(try OfflineSessionCacheSQLite(url: databaseURL))
        XCTAssertThrowsError(try OfflineSessionCacheSQLite.migrateLegacyJSON(from: legacy, to: databaseURL))
        XCTAssertEqual(try Data(contentsOf: databaseURL), original)
        XCTAssertEqual(try userVersion(), 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.path))
    }

    func testHistoricalFutureSchemaAndLegacyFileSurviveEveryOpenAttempt() throws {
        for trial in try HistoryStressRun().trials {
            var random = trial.random
            let version = random.pick([3, 255, 65_535, Int(Int32.max), random.int(in: 3...1_000_000)])
            let location = directory.appendingPathComponent("future-\(trial.index)")
            try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
            let database = location.appendingPathComponent("cache.sqlite")
            let legacy = location.appendingPathComponent("cache.json")
            var handle: OpaquePointer?
            XCTAssertEqual(sqlite3_open(database.path, &handle), SQLITE_OK, trial.label)
            let opened = try XCTUnwrap(handle, trial.label)
            do {
                defer { sqlite3_close(opened) }
                try execute("CREATE TABLE future(value INTEGER)", on: opened)
                try execute("INSERT INTO future VALUES (\(trial.index))", on: opened)
                try execute("PRAGMA user_version=\(version)", on: opened)
            }
            let original = try Data(contentsOf: database)
            let legacyData = Data("{\"futureProperty\":\(trial.index)}".utf8)
            try legacyData.write(to: legacy)
            let evidence = "\(trial.label) future schema=\(version)"
            XCTAssertThrowsError(try OfflineSessionCacheSQLite(url: database), evidence)
            XCTAssertThrowsError(try OfflineSessionCacheSQLite.migrateLegacyJSON(from: legacy, to: database), evidence)
            XCTAssertEqual(try Data(contentsOf: database), original, evidence)
            XCTAssertEqual(try Data(contentsOf: legacy), legacyData, evidence)
        }
    }

    private func checkCorruptDatabaseIsRejectedAndNotOverwritten() throws {
        let original = Data("not a sqlite database".utf8)
        try original.write(to: databaseURL)

        XCTAssertThrowsError(try OfflineSessionCacheSQLite(url: databaseURL))
        XCTAssertEqual(try Data(contentsOf: databaseURL), original)
    }

    private func checkLegacyJSONMigrationIsOneWayIdempotentAndPreservesAllTables() throws {
        let legacyURL = directory.appendingPathComponent("session-cache-v1.json")
        let snapshot = OfflineSessionCacheSnapshot(
            sessions: [session("ses_1", host: hostA, title: "Migrated")],
            entries: [entry("itm_1", session: "ses_1", host: hostA, text: "old")],
            cursors: [
                OfflineSessionCursor(
                    hostID: hostA,
                    sessionId: "ses_1",
                    epoch: "ep_old",
                    sequence: 9,
                    updatedAt: base
                ),
            ],
            approvals: [approval("apr_1", host: hostA)],
            drafts: [draft("ses_1", host: hostA, text: "unsent")]
        )
        try OfflineSessionCacheFile.save(
            OfflineSessionCacheDocument(snapshot: snapshot),
            to: legacyURL
        )

        let migrated = try OfflineSessionCacheSQLite.migrateLegacyJSON(
            from: legacyURL,
            to: databaseURL
        )
        XCTAssertEqual(migrated, snapshot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: legacyURL.path))
        XCTAssertEqual(try OfflineSessionCacheSQLite(url: databaseURL).loadSnapshot(), snapshot)

        // Repeating migration after success reads the database and does not fail
        // just because the legacy file is gone.
        XCTAssertEqual(
            try OfflineSessionCacheSQLite.migrateLegacyJSON(
                from: legacyURL,
                to: databaseURL
            ),
            snapshot
        )
    }

    private func checkCorruptLegacyJSONLeavesNoHalfDatabase() throws {
        let legacyURL = directory.appendingPathComponent("session-cache-v1.json")
        let original = Data("not-json".utf8)
        try original.write(to: legacyURL)

        XCTAssertThrowsError(
            try OfflineSessionCacheSQLite.migrateLegacyJSON(
                from: legacyURL,
                to: databaseURL
            )
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: databaseURL.path))
        XCTAssertEqual(try Data(contentsOf: legacyURL), original)
    }

    private func session(
        _ id: String,
        host: UUID,
        title: String
    ) -> OfflineSessionCacheSession {
        OfflineSessionCacheSession(
            hostID: host,
            id: id,
            title: title,
            projectID: nil,
            mode: "agent",
            permissionMode: "ask",
            modelID: nil,
            providerID: nil,
            epoch: nil,
            sequence: nil,
            updatedAt: base
        )
    }

    private func entry(
        _ id: String,
        session: String,
        host: UUID,
        text: String
    ) -> OfflineSessionCacheEntry {
        OfflineSessionCacheEntry(
            id: id,
            sessionId: session,
            hostID: host,
            text: text,
            createdAt: base
        )
    }

    private func approval(_ id: String, host: UUID) -> OfflineSessionApproval {
        OfflineSessionApproval(
            id: id,
            sessionId: "ses_1",
            hostID: host,
            payload: .object(["id": .string(id)]),
            revision: 1,
            status: "pending",
            decision: nil,
            createdAt: base
        )
    }

    private func draft(_ session: String, host: UUID, text: String) -> OfflineSessionDraft {
        OfflineSessionDraft(
            hostID: host,
            sessionId: session,
            text: text,
            idempotencyKey: "key_\(text)",
            updatedAt: base
        )
    }

    private func execute(_ sql: String, on handle: OpaquePointer) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "OfflineSessionCacheSQLiteTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(handle))])
        }
    }

    private func userVersion() throws -> Int {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(databaseURL.path, &handle), SQLITE_OK)
        guard let handle else { throw NSError(domain: "OfflineSessionCacheSQLiteTests", code: 2) }
        defer { sqlite3_close(handle) }
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(handle, "PRAGMA user_version", -1, &statement, nil), SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW)
        return Int(sqlite3_column_int(statement, 0))
    }

    private func itemColumns() throws -> [String] {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(databaseURL.path, &handle), SQLITE_OK)
        guard let handle else { throw NSError(domain: "OfflineSessionCacheSQLiteTests", code: 3) }
        defer { sqlite3_close(handle) }
        var statement: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(handle, "PRAGMA table_info(items)", -1, &statement, nil), SQLITE_OK)
        defer { sqlite3_finalize(statement) }
        var columns: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let name = sqlite3_column_text(statement, 1) {
                columns.append(String(cString: name))
            }
        }
        return columns
    }

    private func tableNames() throws -> [String] {
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(databaseURL.path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        var statement: OpaquePointer?
        XCTAssertEqual(
            sqlite3_prepare_v2(
                handle,
                "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' ORDER BY name",
                -1,
                &statement,
                nil
            ),
            SQLITE_OK
        )
        defer { sqlite3_finalize(statement) }
        var names: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let text = sqlite3_column_text(statement, 0) {
                names.append(String(cString: text))
            }
        }
        return names
    }
}
