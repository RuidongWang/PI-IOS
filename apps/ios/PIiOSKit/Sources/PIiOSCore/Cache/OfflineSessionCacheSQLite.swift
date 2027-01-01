import Foundation
import SQLite3

public enum OfflineSessionCacheSQLiteError: Error, LocalizedError {
    case decryptionFailed
    case migrationIncomplete
    case unsupportedVersion(Int32)

    public var errorDescription: String? {
        switch self {
        case .decryptionFailed:
            return "离线缓存敏感字段解密失败（Keychain 不可用或密钥失效），已阻止以空值覆盖原缓存"
        case .migrationIncomplete:
            return "旧版缓存迁移未完成"
        case .unsupportedVersion(let version):
            return "离线缓存版本 \(version) 不受支持，已保留原文件"
        }
    }
}

/// C-4 的 SQLite 落盘实现。
///
/// 表的主键使用 `(host_id, ...)` 复合键。契约表格只写了逻辑主键 `id`，
/// 但同一份本地库必须同时保存多个 PI-adaptor；若只按 `id` 建主键，A/B 两个
/// PI-adaptor 的同名 session/item/approval 会互相覆盖，违反 AC-18.3。
public final class OfflineSessionCacheSQLite: @unchecked Sendable {
    public struct DatabaseError: Error, CustomStringConvertible, Equatable {
        public let message: String
        public var description: String { message }
    }

    private struct TokenUsageCacheKey: Hashable {
        let hostID: UUID
        let scope: String
        let digest: String
    }

    private var database: OpaquePointer?
    private let lock = NSLock()
    private let seal: (String) throws -> String
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var statementCache: [String: OpaquePointer] = [:]
    private var cachedTokenUsage: [TokenUsageCacheKey: TokenSample] = [:]
    private var lastTokenUsageDataVersion: Int32?

    public convenience init(url: URL) throws {
        try self.init(url: url, seal: OfflineCacheCipher.seal)
    }

    init(url: URL, seal: @escaping (String) throws -> String) throws {
        self.seal = seal
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(url.path, &handle, flags, nil)
        guard result == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) }
                ?? "sqlite3_open_v2 failed (\(result))"
            if let handle { sqlite3_close(handle) }
            throw DatabaseError(message: message)
        }
        database = handle
        sqlite3_busy_timeout(handle, 5_000)
        do {
            if let version = try query("PRAGMA user_version", cache: false, { sqlite3_column_int($0, 0) }).first, !(0...2).contains(version) {
                throw OfflineSessionCacheSQLiteError.unsupportedVersion(version)
            }
            try execute("PRAGMA journal_mode=WAL", cache: false)
            try execute("PRAGMA synchronous=NORMAL", cache: false)
            try execute("PRAGMA secure_delete=ON", cache: false)
            try migrate()
            Self.applyFileProtection(to: url)
        } catch {
            finalizeCachedStatements()
            sqlite3_close(handle)
            database = nil
            throw error
        }
    }

    deinit {
        finalizeCachedStatements()
        if let database { sqlite3_close(database) }
    }

    /// One-way, fail-closed migration from the pre-C-4 JSON cache.
    ///
    /// The legacy file is removed only after the SQLite transaction commits, is verified,
    /// and moved atomically into place. If migration is interrupted, recovery falls back to
    /// the preserved legacy JSON instead of obscuring it with an empty/corrupted database.
    public static func migrateLegacyJSON(
        from legacyURL: URL,
        to databaseURL: URL
    ) throws -> OfflineSessionCacheSnapshot {
        let legacyExists = FileManager.default.fileExists(atPath: legacyURL.path)
        let dbExists = FileManager.default.fileExists(atPath: databaseURL.path)

        if dbExists && !legacyExists {
            return try OfflineSessionCacheSQLite(url: databaseURL).loadSnapshot()
        }

        // If legacy JSON still exists alongside databaseURL, check if databaseURL was left
        // incomplete from a previous interrupted migration attempt.
        if dbExists && legacyExists {
            let database = try OfflineSessionCacheSQLite(url: databaseURL)
            let existing = try database.loadSnapshot()
            if !existing.sessions.isEmpty || !existing.entries.isEmpty || !existing.drafts.isEmpty || !existing.approvals.isEmpty || !existing.cursors.isEmpty {
                try FileManager.default.removeItem(at: legacyURL)
                return existing
            }
            try? FileManager.default.removeItem(at: databaseURL)
        }

        guard let document = try OfflineSessionCacheFile.load(from: legacyURL) else {
            return OfflineSessionCacheSnapshot()
        }

        let tempURL = databaseURL.deletingLastPathComponent()
            .appendingPathComponent(".\(UUID().uuidString).migration.tmp")
        try? FileManager.default.removeItem(at: tempURL)

        do {
            let database = try OfflineSessionCacheSQLite(url: tempURL)
            try database.save(document.snapshot)
            let verified = try database.loadSnapshot()
            guard verified.sessions.count == document.snapshot.sessions.count,
                  verified.entries.count == document.snapshot.entries.count
            else {
                throw OfflineSessionCacheSQLiteError.migrationIncomplete
            }
            try database.flattenWALAndClose()
            if FileManager.default.fileExists(atPath: databaseURL.path) {
                _ = try FileManager.default.replaceItemAt(databaseURL, withItemAt: tempURL)
            } else {
                try FileManager.default.moveItem(at: tempURL, to: databaseURL)
            }
        } catch {
            Self.removeSQLiteFiles(at: tempURL)
            throw error
        }
        Self.removeSQLiteFiles(at: tempURL)
        try FileManager.default.removeItem(at: legacyURL)
        return document.snapshot
    }

    public func loadSnapshot() throws -> OfflineSessionCacheSnapshot {
        lock.lock()
        defer { lock.unlock() }
        try requireDatabase()
        return OfflineSessionCacheSnapshot(
            sessions: try loadSessions(),
            entries: try loadItems(),
            cursors: try loadCursors(),
            approvals: try loadApprovals(),
            drafts: try loadDrafts()
        )
    }

    /// Loads lightweight metadata tables (`sessions`, `cursors`, `approvals`, `drafts`)
    /// plus per-session `items` counts/timestamps WITHOUT decrypting all sessions' message bodies.
    /// Probes at most one `items` row so Keychain unavailability or ciphertext corruption still fails closed.
    public func loadMetadataSnapshot() throws -> OfflineSessionCacheMetadataSnapshot {
        lock.lock()
        defer { lock.unlock() }
        try requireDatabase()
        let sessions = try loadSessions()
        let cursors = try loadCursors()
        let approvals = try loadApprovals()
        let drafts = try loadDrafts()
        let summaries = try loadItemSummaries()
        if let sample = try query("SELECT text FROM items LIMIT 1", { text($0, 0) ?? "" }).first {
            _ = try decrypted(sample)
        }
        return OfflineSessionCacheMetadataSnapshot(
            sessions: sessions,
            cursors: cursors,
            approvals: approvals,
            drafts: drafts,
            entrySummaries: summaries
        )
    }

    /// Decrypts and decodes ONLY the requested `(hostID, sessionID)` rows from `items`.
    public func loadEntries(hostID: UUID?, sessionID: String) throws -> [OfflineSessionCacheEntry] {
        lock.lock()
        defer { lock.unlock() }
        try requireDatabase()
        return try loadItems(hostID: hostID, sessionID: sessionID)
    }

    /// Incrementally upserts/deletes `items` rows for a single `(hostID, sessionID)` using cached
    /// prepared statements; unchanged items retain their original encrypted bytes.
    @discardableResult
    public func saveSessionEntries(
        hostID: UUID?,
        sessionID: String,
        entries: [OfflineSessionCacheEntry]
    ) throws -> WriteStatistics {
        let clock = ContinuousClock()
        let started = clock.now
        var statistics = WriteStatistics()
        lock.lock()
        defer { lock.unlock() }
        try requireDatabase()
        let existing = try loadItems(hostID: hostID, sessionID: sessionID)
        let scoped = entries.filter { $0.hostID == hostID && equalUTF8($0.sessionId, sessionID) }
        let itemsDelta = try delta(existing, scoped) { [Self.hostID($0.hostID), $0.sessionId, $0.id] }
        if !itemsDelta.isEmpty {
            try transaction {
                try apply(
                    itemsDelta,
                    table: "items",
                    columns: ["host_id", "session_id", "id"],
                    insert: insertItem,
                    statistics: &statistics
                )
            }
        }
        let elapsed = started.duration(to: clock.now).components
        statistics.elapsedMilliseconds = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
        return statistics
    }

    /// Deletes all `items` rows for a single `(hostID, sessionID)` without decrypting them.
    @discardableResult
    public func deleteSessionEntries(
        hostID: UUID?,
        sessionID: String
    ) throws -> WriteStatistics {
        let clock = ContinuousClock()
        let started = clock.now
        var statistics = WriteStatistics()
        lock.lock()
        defer { lock.unlock() }
        try requireDatabase()
        if try hasItems(hostID: hostID, sessionID: sessionID) {
            try transaction {
                try execute(
                    "DELETE FROM items WHERE host_id = ? AND session_id = ?",
                    bindings: [.text(Self.hostID(hostID)), .text(sessionID)]
                )
                let deleted = Int(sqlite3_changes(database))
                if deleted > 0 {
                    statistics.deletedRows += deleted
                    statistics.changedTables.append("items")
                }
            }
        }
        let elapsed = started.duration(to: clock.now).components
        statistics.elapsedMilliseconds = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
        return statistics
    }

    public struct EntryMutation: Sendable {
        public var hostID: UUID?
        public var sessionID: String
        /// `nil` deletes all items for this session; non-nil reconciles this session's rows.
        public var entries: [OfflineSessionCacheEntry]?
        /// Optional baseline for avoiding a disk read when the caller already holds the durable rows.
        public var previousEntries: [OfflineSessionCacheEntry]?

        public init(
            hostID: UUID?,
            sessionID: String,
            entries: [OfflineSessionCacheEntry]?,
            previousEntries: [OfflineSessionCacheEntry]? = nil
        ) {
            self.hostID = hostID
            self.sessionID = sessionID
            self.entries = entries
            self.previousEntries = previousEntries
        }
    }

    /// Atomically commits metadata-table deltas together with targeted per-session `items`
    /// deltas/deletions in a single SQLite transaction without loading unrelated sessions.
    public func saveIncrementalChanges(
        from durableMetadata: OfflineSessionCacheMetadataSnapshot,
        to desiredMetadata: OfflineSessionCacheMetadataSnapshot,
        entryMutations: [EntryMutation] = [],
        deletedHosts: Set<UUID> = []
    ) throws -> WriteStatistics {
        let clock = ContinuousClock()
        let started = clock.now
        let sessions = try delta(durableMetadata.sessions, desiredMetadata.sessions) { [Self.hostID($0.hostID), $0.id] }
        let cursors = try delta(durableMetadata.cursors, desiredMetadata.cursors) { [Self.hostID($0.hostID), $0.sessionId] }
        let approvals = try delta(durableMetadata.approvals, desiredMetadata.approvals) { [Self.hostID($0.hostID), $0.sessionId, $0.id] }
        let drafts = try delta(durableMetadata.drafts, desiredMetadata.drafts) { [Self.hostID($0.hostID), $0.sessionId] }

        var statistics = WriteStatistics()
        lock.lock()
        defer { lock.unlock() }
        try requireDatabase()

        var effectiveDeletedHosts: [UUID] = []
        for hostID in deletedHosts.sorted(by: { $0.uuidString < $1.uuidString }) {
            if try hasItems(hostID: hostID) {
                effectiveDeletedHosts.append(hostID)
            }
        }

        var effectiveDeletedSessions: [(hostID: UUID?, sessionID: String)] = []
        var itemDeltas: [Delta<OfflineSessionCacheEntry>] = []
        for mutation in entryMutations {
            if let hostID = mutation.hostID, deletedHosts.contains(hostID) {
                continue
            }
            if let desiredEntries = mutation.entries {
                let oldEntries: [OfflineSessionCacheEntry]
                if let previous = mutation.previousEntries {
                    oldEntries = previous
                } else {
                    oldEntries = try loadItems(hostID: mutation.hostID, sessionID: mutation.sessionID)
                }
                let itemDelta = try delta(oldEntries, desiredEntries) {
                    [Self.hostID($0.hostID), $0.sessionId, $0.id]
                }
                if !itemDelta.isEmpty {
                    itemDeltas.append(itemDelta)
                }
            } else if try hasItems(hostID: mutation.hostID, sessionID: mutation.sessionID) {
                effectiveDeletedSessions.append((mutation.hostID, mutation.sessionID))
            }
        }

        let hasItemWork = !effectiveDeletedHosts.isEmpty || !effectiveDeletedSessions.isEmpty || !itemDeltas.isEmpty
        if !sessions.isEmpty || !cursors.isEmpty || !approvals.isEmpty || !drafts.isEmpty || hasItemWork {
            try transaction {
                try apply(sessions, table: "sessions", columns: ["host_id", "id"], insert: insertSession, statistics: &statistics)
                var itemsChanged = false
                for hostID in effectiveDeletedHosts {
                    try execute("DELETE FROM items WHERE host_id = ?", bindings: [.text(Self.hostID(hostID))])
                    let deleted = Int(sqlite3_changes(database))
                    if deleted > 0 {
                        statistics.deletedRows += deleted
                        itemsChanged = true
                    }
                }
                for target in effectiveDeletedSessions {
                    try execute(
                        "DELETE FROM items WHERE host_id = ? AND session_id = ?",
                        bindings: [.text(Self.hostID(target.hostID)), .text(target.sessionID)]
                    )
                    let deleted = Int(sqlite3_changes(database))
                    if deleted > 0 {
                        statistics.deletedRows += deleted
                        itemsChanged = true
                    }
                }
                for itemDelta in itemDeltas {
                    let predicate = "host_id = ? AND session_id = ? AND id = ?"
                    for key in itemDelta.removed {
                        try execute("DELETE FROM items WHERE \(predicate)", bindings: key.map { .text($0) })
                        statistics.deletedRows += Int(sqlite3_changes(database))
                    }
                    for row in itemDelta.inserted {
                        try insertItem(row)
                        statistics.insertedRows += Int(sqlite3_changes(database))
                    }
                    itemsChanged = true
                }
                if itemsChanged {
                    statistics.changedTables.append("items")
                }
                try apply(cursors, table: "cursors", columns: ["host_id", "session_id"], insert: insertCursor, statistics: &statistics)
                try apply(approvals, table: "approvals", columns: ["host_id", "session_id", "id"], insert: insertApproval, statistics: &statistics)
                try apply(drafts, table: "drafts", columns: ["host_id", "session_id"], insert: insertDraft, statistics: &statistics)
            }
        }

        let elapsed = started.duration(to: clock.now).components
        statistics.elapsedMilliseconds = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
        return statistics
    }

    public func save(_ snapshot: OfflineSessionCacheSnapshot) throws {
        lock.lock()
        defer { lock.unlock() }
        try requireDatabase()
        try transaction {
            for table in ["sessions", "items", "cursors", "approvals", "drafts"] {
                try execute("DELETE FROM \(table)")
            }
            try snapshot.sessions.forEach(insertSession)
            try snapshot.entries.forEach(insertItem)
            try snapshot.cursors.forEach(insertCursor)
            try snapshot.approvals.forEach(insertApproval)
            try snapshot.drafts.forEach(insertDraft)
        }
    }

    public struct WriteStatistics: Equatable, Sendable {
        public var insertedRows = 0
        public var deletedRows = 0
        public var changedTables: [String] = []
        public var elapsedMilliseconds: Double = 0
        public var transactionCount: Int { changedTables.isEmpty ? 0 : 1 }
    }

    /// `durable` must be the last successfully persisted snapshot owned by the
    /// serialized caller. Unchanged rows retain their original encrypted bytes.
    /// All table deltas commit together; a no-op never opens a transaction.
    public func saveChanges(
        from durable: OfflineSessionCacheSnapshot,
        to desired: OfflineSessionCacheSnapshot
    ) throws -> WriteStatistics {
        let clock = ContinuousClock()
        let started = clock.now
        let sessions = try delta(durable.sessions, desired.sessions) { [Self.hostID($0.hostID), $0.id] }
        let items = try delta(durable.entries, desired.entries) { [Self.hostID($0.hostID), $0.sessionId, $0.id] }
        let cursors = try delta(durable.cursors, desired.cursors) { [Self.hostID($0.hostID), $0.sessionId] }
        let approvals = try delta(durable.approvals, desired.approvals) { [Self.hostID($0.hostID), $0.sessionId, $0.id] }
        let drafts = try delta(durable.drafts, desired.drafts) { [Self.hostID($0.hostID), $0.sessionId] }
        var statistics = WriteStatistics()
        lock.lock()
        defer { lock.unlock() }
        try requireDatabase()
        if !sessions.isEmpty || !items.isEmpty || !cursors.isEmpty || !approvals.isEmpty || !drafts.isEmpty {
            try transaction {
                try apply(sessions, table: "sessions", columns: ["host_id", "id"], insert: insertSession, statistics: &statistics)
                try apply(items, table: "items", columns: ["host_id", "session_id", "id"], insert: insertItem, statistics: &statistics)
                try apply(cursors, table: "cursors", columns: ["host_id", "session_id"], insert: insertCursor, statistics: &statistics)
                try apply(approvals, table: "approvals", columns: ["host_id", "session_id", "id"], insert: insertApproval, statistics: &statistics)
                try apply(drafts, table: "drafts", columns: ["host_id", "session_id"], insert: insertDraft, statistics: &statistics)
            }
        }
        let elapsed = started.duration(to: clock.now).components
        statistics.elapsedMilliseconds = Double(elapsed.seconds) * 1_000 + Double(elapsed.attoseconds) / 1e15
        return statistics
    }

    private struct Delta<Row> {
        var removed: [[String]]
        var inserted: [Row]
        var isEmpty: Bool { removed.isEmpty && inserted.isEmpty }
    }

    private func delta<Row: Equatable>(
        _ old: [Row], _ new: [Row], key: (Row) -> [String]
    ) throws -> Delta<Row> {
        if old == new { return Delta(removed: [], inserted: []) }
        // SQLite BINARY compares each PRIMARY KEY component by bytes.
        let oldKeys = old.map(key)
        let oldBytes = oldKeys.map { $0.map { Data($0.utf8) } }
        let newBytes = new.map { key($0).map { Data($0.utf8) } }
        func index(_ rows: [Row], keys: [[Data]]) throws -> [[Data]: Row] {
            var result: [[Data]: Row] = [:]
            result.reserveCapacity(rows.count)
            for (row, bytes) in zip(rows, keys) {
                guard result.updateValue(row, forKey: bytes) == nil else {
                    throw DatabaseError(message: "duplicate cache composite key")
                }
            }
            return result
        }
        let oldIndex = try index(old, keys: oldBytes)
        let newIndex = try index(new, keys: newBytes)
        return Delta(
            removed: old.indices.compactMap { newIndex[oldBytes[$0]] == old[$0] ? nil : oldKeys[$0] },
            inserted: new.indices.compactMap { oldIndex[newBytes[$0]] == new[$0] ? nil : new[$0] }
        )
    }

    private func apply<Row>(
        _ delta: Delta<Row>, table: String, columns: [String],
        insert: (Row) throws -> Void, statistics: inout WriteStatistics
    ) throws {
        guard !delta.isEmpty else { return }
        statistics.changedTables.append(table)
        let predicate = columns.map { "\($0) = ?" }.joined(separator: " AND ")
        for key in delta.removed {
            try execute("DELETE FROM \(table) WHERE \(predicate)", bindings: key.map { .text($0) })
            statistics.deletedRows += Int(sqlite3_changes(database))
        }
        // Each insert helper executes one INSERT per row, without REPLACE side effects.
        for row in delta.inserted {
            try insert(row)
            statistics.insertedRows += Int(sqlite3_changes(database))
        }
    }

    public func removeHost(_ hostID: UUID) throws {
        lock.lock()
        defer { lock.unlock() }
        try requireDatabase()
        let host = hostID.uuidString
        try transaction {
            for table in ["sessions", "items", "cursors", "approvals", "drafts", "task_index", "token_usage"] {
                try execute("DELETE FROM \(table) WHERE host_id = ?", bindings: [.text(host)])
            }
        }
        cachedTokenUsage = cachedTokenUsage.filter { $0.key.hostID != hostID }
    }

    public func loadTaskIndex(hostID: UUID) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return try query("SELECT payload FROM task_index WHERE host_id = ?", bindings: [.text(hostID.uuidString)]) { statement in
            guard let raw = text(statement, 0), raw.hasPrefix("enc:v1:"), let decoded = OfflineCacheCipher.openOrNil(raw) else {
                throw OfflineSessionCacheSQLiteError.decryptionFailed
            }
            return Data(decoded.utf8)
        }.first
    }

    public func loadTokenUsage(hostID: UUID, scope: String) throws -> [TokenSample] {
        lock.lock()
        defer { lock.unlock() }
        do {
            let version = try currentDataVersion()
            if lastTokenUsageDataVersion != version {
                cachedTokenUsage.removeAll()
                lastTokenUsageDataVersion = version
            }
            let samples = try query("SELECT digest, payload FROM token_usage WHERE host_id = ? AND scope = ?",
                                    bindings: [.text(hostID.uuidString), .text(scope)], decodeSample)
            for sample in samples {
                let cacheKey = TokenUsageCacheKey(hostID: hostID, scope: scope, digest: sample.digest)
                if sample.improves(cachedTokenUsage[cacheKey]) {
                    cachedTokenUsage[cacheKey] = sample
                }
            }
            return samples
        } catch {
            cachedTokenUsage.removeAll()
            lastTokenUsageDataVersion = nil
            throw error
        }
    }

    private func decodeSample(_ statement: OpaquePointer) throws -> TokenSample {
        guard let raw = text(statement, 1), raw.hasPrefix("enc:v1:"), let json = OfflineCacheCipher.openOrNil(raw),
              let sample = try? decoder.decode(TokenSample.self, from: Data(json.utf8)),
              sample.digest == text(statement, 0) else { throw OfflineSessionCacheSQLiteError.decryptionFailed }
        return sample
    }

    /// 用量增量和任务索引里的同步游标在同一事务内提交，删除会话只清理任务索引里的明细。
    public func saveTaskIndex(_ data: Data?, hostID: UUID, scope: String = "", usage: [TokenSample] = []) throws {
        lock.lock()
        defer { lock.unlock() }
        try requireDatabase()
        let key = Binding.text(hostID.uuidString)
        var stagedSamples: [TokenUsageCacheKey: TokenSample] = [:]
        var clearedHost = false
        var observedVersion: Int32?
        var cacheWasValid = false
        try transaction {
            if let data {
                let version = try currentDataVersion()
                observedVersion = version
                cacheWasValid = (lastTokenUsageDataVersion == version)
                guard let payload = String(data: data, encoding: .utf8) else { throw CocoaError(.fileWriteInapplicableStringEncoding) }
                try execute("INSERT OR REPLACE INTO task_index(host_id, payload) VALUES(?, ?)", bindings: [key, .text(try seal(payload))])
                for sample in usage {
                    let cacheKey = TokenUsageCacheKey(hostID: hostID, scope: scope, digest: sample.digest)
                    let known = stagedSamples[cacheKey] ?? (cacheWasValid ? cachedTokenUsage[cacheKey] : nil)
                    if let known, !sample.improves(known) {
                        continue
                    }
                    let identity: [Binding] = [key, .text(scope), .text(sample.digest)]
                    let prior = try query("SELECT digest, payload FROM token_usage WHERE host_id = ? AND scope = ? AND digest = ?",
                                          bindings: identity, decodeSample).first
                    if let prior, !sample.improves(prior) {
                        stagedSamples[cacheKey] = prior
                        continue
                    }
                    let raw = String(decoding: try encoder.encode(sample), as: UTF8.self)
                    try execute("INSERT OR REPLACE INTO token_usage(host_id, scope, digest, payload) VALUES(?, ?, ?, ?)",
                                bindings: identity + [.text(try seal(raw))])
                    stagedSamples[cacheKey] = sample
                }
            } else {
                try execute("DELETE FROM task_index WHERE host_id = ?", bindings: [key])
                try execute("DELETE FROM token_usage WHERE host_id = ?", bindings: [key])
                clearedHost = true
            }
        }
        if clearedHost {
            cachedTokenUsage = cachedTokenUsage.filter { $0.key.hostID != hostID }
        } else {
            if !cacheWasValid {
                cachedTokenUsage.removeAll()
            }
            if let observedVersion {
                lastTokenUsageDataVersion = observedVersion
            }
            for (cacheKey, sample) in stagedSamples {
                cachedTokenUsage[cacheKey] = sample
            }
        }
    }

    private func currentDataVersion() throws -> Int32 {
        try query("PRAGMA data_version", cache: false) { sqlite3_column_int($0, 0) }.first ?? 0
    }

    // MARK: - Schema

    private func migrate() throws {
        try execute("CREATE TABLE IF NOT EXISTS task_index (host_id TEXT PRIMARY KEY, payload TEXT NOT NULL)", cache: false)
        try execute("""
            CREATE TABLE IF NOT EXISTS token_usage (
                host_id TEXT NOT NULL, scope TEXT NOT NULL, digest TEXT NOT NULL, payload TEXT NOT NULL,
                PRIMARY KEY(host_id, scope, digest)
            ) WITHOUT ROWID
            """, cache: false)
        try execute("""
            CREATE TABLE IF NOT EXISTS sessions (
                host_id TEXT NOT NULL,
                id TEXT NOT NULL,
                title TEXT,
                project_id TEXT,
                mode TEXT,
                permission_mode TEXT,
                model_id TEXT,
                provider_id TEXT,
                epoch TEXT,
                sequence INTEGER,
                updated_at REAL NOT NULL,
                PRIMARY KEY (host_id, id)
            )
            """, cache: false)
        try execute("""
            CREATE TABLE IF NOT EXISTS items (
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
                turn_id TEXT,
                payload_json TEXT,
                PRIMARY KEY (host_id, session_id, id)
            )
            """, cache: false)
        try execute("""
            CREATE TABLE IF NOT EXISTS cursors (
                host_id TEXT NOT NULL,
                session_id TEXT NOT NULL,
                epoch TEXT NOT NULL,
                sequence INTEGER NOT NULL,
                updated_at REAL NOT NULL,
                PRIMARY KEY (host_id, session_id)
            )
            """, cache: false)
        try execute("""
            CREATE TABLE IF NOT EXISTS approvals (
                host_id TEXT NOT NULL,
                id TEXT NOT NULL,
                session_id TEXT NOT NULL,
                payload TEXT NOT NULL,
                status TEXT NOT NULL,
                revision INTEGER,
                decision TEXT,
                created_at REAL NOT NULL,
                PRIMARY KEY (host_id, session_id, id)
            )
            """, cache: false)
        try execute("""
            CREATE TABLE IF NOT EXISTS drafts (
                host_id TEXT NOT NULL,
                session_id TEXT NOT NULL,
                text TEXT NOT NULL,
                idempotency_key TEXT NOT NULL,
                updated_at REAL NOT NULL,
                PRIMARY KEY (host_id, session_id)
            )
            """, cache: false)
        let itemColumns = try query("PRAGMA table_info(items)", cache: false) { statement in
            text(statement, 1) ?? ""
        }
        if !itemColumns.contains("turn_id") {
            try execute("ALTER TABLE items ADD COLUMN turn_id TEXT", cache: false)
        }
        // Optional, additive column: a legacy v2 reader can still read the text projection.
        if !itemColumns.contains("payload_json") {
            try execute("ALTER TABLE items ADD COLUMN payload_json TEXT", cache: false)
        }
        // Publish the new schema version only after every CREATE/ALTER succeeds.
        try execute("PRAGMA user_version=2", cache: false)
    }

    // MARK: - Reads

    private func decrypted(_ value: String) throws -> String {
        guard let result = OfflineCacheCipher.openOrNil(value) else {
            throw OfflineSessionCacheSQLiteError.decryptionFailed
        }
        return result
    }

    private func loadSessions() throws -> [OfflineSessionCacheSession] {
        try query("""
            SELECT host_id, id, title, project_id, mode, permission_mode,
                   model_id, provider_id, epoch, sequence, updated_at
            FROM sessions
            """) { statement in
            let title = try text(statement, 2).map(decrypted)
            return OfflineSessionCacheSession(
                hostID: Self.hostID(text(statement, 0)),
                id: text(statement, 1) ?? "",
                title: title,
                projectID: text(statement, 3),
                mode: text(statement, 4),
                permissionMode: text(statement, 5),
                modelID: text(statement, 6),
                providerID: text(statement, 7),
                epoch: text(statement, 8),
                sequence: integer(statement, 9),
                updatedAt: date(statement, 10)
            )
        }
    }

    private func loadItems() throws -> [OfflineSessionCacheEntry] {
        try query("""
            SELECT host_id, id, session_id, kind, role, text, tool_name,
                   status, epoch, sequence, created_at, turn_id, payload_json
            FROM items
            """, decodeItem)
    }

    private func loadItems(hostID: UUID?, sessionID: String) throws -> [OfflineSessionCacheEntry] {
        try query("""
            SELECT host_id, id, session_id, kind, role, text, tool_name,
                   status, epoch, sequence, created_at, turn_id, payload_json
            FROM items
            WHERE host_id = ? AND session_id = ?
            """, bindings: [.text(Self.hostID(hostID)), .text(sessionID)], decodeItem)
    }

    private func decodeItem(_ statement: OpaquePointer) throws -> OfflineSessionCacheEntry {
        let itemText = try decrypted(text(statement, 5) ?? "")
        let payload = try text(statement, 12).map { ciphertext in
            try decoder.decode(JSONValue.self, from: Data(decrypted(ciphertext).utf8))
        }
        return OfflineSessionCacheEntry(
            id: text(statement, 1) ?? "",
            sessionId: text(statement, 2) ?? "",
            hostID: Self.hostID(text(statement, 0)),
            text: itemText,
            createdAt: date(statement, 10),
            kind: text(statement, 3),
            role: text(statement, 4),
            toolName: text(statement, 6),
            status: text(statement, 7),
            epoch: text(statement, 8),
            sequence: integer(statement, 9),
            turnId: text(statement, 11), payload: payload
        )
    }

    private func loadItemSummaries() throws -> [OfflineSessionEntrySummary] {
        let rows = try query("""
            SELECT host_id, session_id, COUNT(*), MAX(created_at),
                   SUM(CASE WHEN turn_id IS NULL THEN 1 ELSE 0 END),
                   COUNT(DISTINCT turn_id)
            FROM items
            GROUP BY host_id, session_id
            """) { statement in
            OfflineSessionEntrySummary(
                hostID: Self.hostID(text(statement, 0)),
                sessionId: text(statement, 1) ?? "",
                count: integer(statement, 2) ?? 0,
                latestCreatedAt: date(statement, 3),
                hasUnprojectedTurns: (integer(statement, 4) ?? 0) > 0,
                distinctTurnCount: integer(statement, 5) ?? 0
            )
        }
        return rows.sorted {
            OfflineSessionCachePolicy.sessionKey(hostID: $0.hostID, sessionID: $0.sessionId)
                < OfflineSessionCachePolicy.sessionKey(hostID: $1.hostID, sessionID: $1.sessionId)
        }
    }

    private func hasItems(hostID: UUID?, sessionID: String) throws -> Bool {
        try !query(
            "SELECT 1 FROM items WHERE host_id = ? AND session_id = ? LIMIT 1",
            bindings: [.text(Self.hostID(hostID)), .text(sessionID)]
        ) { _ in 1 }.isEmpty
    }

    private func hasItems(hostID: UUID) throws -> Bool {
        try !query(
            "SELECT 1 FROM items WHERE host_id = ? LIMIT 1",
            bindings: [.text(Self.hostID(hostID))]
        ) { _ in 1 }.isEmpty
    }

    private func loadCursors() throws -> [OfflineSessionCursor] {
        try query("""
            SELECT host_id, session_id, epoch, sequence, updated_at FROM cursors
            """) { statement in
            OfflineSessionCursor(
                hostID: Self.hostID(text(statement, 0)),
                sessionId: text(statement, 1) ?? "",
                epoch: text(statement, 2) ?? "",
                sequence: Int(integer(statement, 3) ?? 0),
                updatedAt: date(statement, 4)
            )
        }
    }

    private func loadApprovals() throws -> [OfflineSessionApproval] {
        try query("""
            SELECT host_id, id, session_id, payload, status, revision,
                   decision, created_at
            FROM approvals
            """) { statement in
            let payloadText = try decrypted(text(statement, 3) ?? "null")
            let payload = (try? decoder.decode(JSONValue.self, from: Data(payloadText.utf8))) ?? .null
            return OfflineSessionApproval(
                id: text(statement, 1) ?? "",
                sessionId: text(statement, 2) ?? "",
                hostID: Self.hostID(text(statement, 0)),
                payload: payload,
                revision: integer(statement, 5),
                status: text(statement, 4) ?? "",
                decision: text(statement, 6),
                createdAt: date(statement, 7)
            )
        }
    }

    private func loadDrafts() throws -> [OfflineSessionDraft] {
        try query("""
            SELECT host_id, session_id, text, idempotency_key, updated_at FROM drafts
            """) { statement in
            let draftText = try decrypted(text(statement, 2) ?? "")
            return OfflineSessionDraft(
                hostID: Self.hostID(text(statement, 0)),
                sessionId: text(statement, 1) ?? "",
                text: draftText,
                idempotencyKey: text(statement, 3) ?? "",
                updatedAt: date(statement, 4)
            )
        }
    }

    // MARK: - Writes

    private func insertSession(_ session: OfflineSessionCacheSession) throws {
        try execute("""
            INSERT INTO sessions
                (host_id, id, title, project_id, mode, permission_mode,
                 model_id, provider_id, epoch, sequence, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, bindings: [
                .text(Self.hostID(session.hostID)),
                .text(session.id),
                .text(try session.title.map(seal)),
                .text(session.projectID),
                .text(session.mode),
                .text(session.permissionMode),
                .text(session.modelID),
                .text(session.providerID),
                .text(session.epoch),
                .integer(session.sequence),
                .real(session.updatedAt.timeIntervalSince1970),
            ])
    }

    private func insertItem(_ entry: OfflineSessionCacheEntry) throws {
        try execute("""
            INSERT INTO items
                (host_id, id, session_id, kind, role, text, tool_name,
                 status, epoch, sequence, created_at, turn_id, payload_json)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, bindings: [
                .text(Self.hostID(entry.hostID)),
                .text(entry.id),
                .text(entry.sessionId),
                .text(entry.kind),
                .text(entry.role),
                .text(try seal(entry.text)),
                .text(entry.toolName),
                .text(entry.status),
                .text(entry.epoch),
                .integer(entry.sequence),
                .real(entry.createdAt.timeIntervalSince1970),
                .text(entry.turnId),
                .text(try entry.payload.map { value in
                    // `OfflineSessionCacheEntry` enforces redaction at initialization/decoding/assignment.
                    let json = try encoder.encode(value)
                    return try seal(String(decoding: json, as: UTF8.self))
                }),
            ])
    }

    private func insertCursor(_ cursor: OfflineSessionCursor) throws {
        try execute("""
            INSERT INTO cursors
                (host_id, session_id, epoch, sequence, updated_at)
            VALUES (?, ?, ?, ?, ?)
            """, bindings: [
                .text(Self.hostID(cursor.hostID)),
                .text(cursor.sessionId),
                .text(cursor.epoch),
                .integer(cursor.sequence),
                .real(cursor.updatedAt.timeIntervalSince1970),
            ])
    }

    private func insertApproval(_ approval: OfflineSessionApproval) throws {
        let payloadData = try encoder.encode(approval.payload)
        let payload = String(decoding: payloadData, as: UTF8.self)
        try execute("""
            INSERT INTO approvals
                (host_id, id, session_id, payload, status, revision,
                 decision, created_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """, bindings: [
                .text(Self.hostID(approval.hostID)),
                .text(approval.id),
                .text(approval.sessionId),
                .text(try seal(payload)),
                .text(approval.status),
                .integer(approval.revision),
                .text(approval.decision),
                .real(approval.createdAt.timeIntervalSince1970),
            ])
    }

    private func insertDraft(_ draft: OfflineSessionDraft) throws {
        try execute("""
            INSERT INTO drafts
                (host_id, session_id, text, idempotency_key, updated_at)
            VALUES (?, ?, ?, ?, ?)
            """, bindings: [
                .text(Self.hostID(draft.hostID)),
                .text(draft.sessionId),
                .text(try seal(draft.text)),
                .text(draft.idempotencyKey),
                .real(draft.updatedAt.timeIntervalSince1970),
            ])
    }

    // MARK: - SQLite helpers

    private func transaction(_ work: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try work()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private enum Binding {
        case text(String?)
        case integer(Int?)
        case real(TimeInterval)
    }

    private func requireDatabase() throws {
        guard database != nil else {
            throw DatabaseError(message: "database is closed")
        }
    }

    private func finalizeCachedStatements() {
        for statement in statementCache.values {
            sqlite3_finalize(statement)
        }
        statementCache.removeAll()
    }

    private func withStatement<Value>(
        _ sql: String, bindings: [Binding], cache: Bool = true, perform: (OpaquePointer) throws -> Value
    ) throws -> Value {
        guard let database else { throw DatabaseError(message: "database is closed") }
        let statement: OpaquePointer
        if cache, let cached = statementCache[sql] {
            statement = cached
        } else {
            var prepared: OpaquePointer?
            guard sqlite3_prepare_v2(database, sql, -1, &prepared, nil) == SQLITE_OK, let prepared else {
                throw DatabaseError(message: String(cString: sqlite3_errmsg(database)))
            }
            statement = prepared
            if cache {
                statementCache[sql] = statement
            }
        }
        defer {
            if cache {
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
            } else {
                sqlite3_finalize(statement)
            }
        }
        try bind(bindings, to: statement, database: database)
        return try perform(statement)
    }

    private func execute(_ sql: String, bindings: [Binding] = [], cache: Bool = true) throws {
        try withStatement(sql, bindings: bindings, cache: cache) { statement in
            let result = sqlite3_step(statement)
            guard result == SQLITE_DONE || result == SQLITE_ROW else {
                throw DatabaseError(message: String(cString: sqlite3_errmsg(database)))
            }
        }
    }

    private func query<Row>(
        _ sql: String, bindings: [Binding] = [], cache: Bool = true, _ row: (OpaquePointer) throws -> Row
    ) throws -> [Row] {
        try withStatement(sql, bindings: bindings, cache: cache) { statement in
            var rows: [Row] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW: rows.append(try row(statement))
                case SQLITE_DONE: return rows
                default: throw DatabaseError(message: String(cString: sqlite3_errmsg(database)))
                }
            }
        }
    }

    private func bind(
        _ bindings: [Binding],
        to statement: OpaquePointer,
        database: OpaquePointer
    ) throws {
        for (offset, binding) in bindings.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch binding {
            case .text(.some(let value)):
                result = Self.bindText(value, at: index, to: statement)
            case .integer(.some(let value)):
                result = sqlite3_bind_int64(statement, index, sqlite3_int64(value))
            case .text(nil), .integer(nil):
                result = sqlite3_bind_null(statement, index)
            case .real(let value):
                result = sqlite3_bind_double(statement, index, value)
            }
            guard result == SQLITE_OK else {
                throw DatabaseError(message: String(cString: sqlite3_errmsg(database)))
            }
        }
    }

    private static func bindText(_ value: String, at index: Int32, to statement: OpaquePointer) -> Int32 {
        sqlite3_bind_text64(statement, index, value, UInt64(value.utf8.count), sqliteTransient, UInt8(SQLITE_UTF8))
    }

    private static let sqliteTransient = unsafeBitCast(
        -1,
        to: sqlite3_destructor_type.self
    )

    private static func hostID(_ value: String?) -> UUID? {
        guard let value, value != "none" else { return nil }
        return UUID(uuidString: value)
    }

    private static func hostID(_ hostID: UUID?) -> String {
        hostID?.uuidString ?? "none"
    }

    private func flattenWALAndClose() throws {
        lock.lock()
        defer { lock.unlock() }
        try requireDatabase()
        try execute("PRAGMA wal_checkpoint(TRUNCATE)", cache: false)
        try execute("PRAGMA journal_mode=DELETE", cache: false)
        finalizeCachedStatements()
        if let database {
            sqlite3_close(database)
            self.database = nil
        }
    }

    private static func removeSQLiteFiles(at url: URL) {
        for candidate in [
            url,
            URL(fileURLWithPath: url.path + "-wal"),
            URL(fileURLWithPath: url.path + "-shm"),
        ] {
            try? FileManager.default.removeItem(at: candidate)
        }
    }

    private static func applyFileProtection(to url: URL) {
        let sidecars = [
            url,
            URL(fileURLWithPath: url.path + "-wal"),
            URL(fileURLWithPath: url.path + "-shm"),
        ]
#if os(iOS)
        for protectedURL in [url.deletingLastPathComponent()] + sidecars {
            guard FileManager.default.fileExists(atPath: protectedURL.path) else { continue }
            try? FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUnlessOpen],
                ofItemAtPath: protectedURL.path
            )
        }
#endif
        for target in sidecars where FileManager.default.fileExists(atPath: target.path) {
            var resourceURL = target
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? resourceURL.setResourceValues(values)
        }
    }
}

private func text(_ statement: OpaquePointer, _ index: Int32) -> String? {
    guard sqlite3_column_type(statement, index) != SQLITE_NULL,
          let pointer = sqlite3_column_text(statement, index)
    else { return nil }
    let count = Int(sqlite3_column_bytes(statement, index))
    return String(decoding: UnsafeBufferPointer(start: pointer, count: count), as: UTF8.self)
}

private func integer(_ statement: OpaquePointer, _ index: Int32) -> Int? {
    guard sqlite3_column_type(statement, index) != SQLITE_NULL else { return nil }
    return Int(sqlite3_column_int64(statement, index))
}

private func date(_ statement: OpaquePointer, _ index: Int32) -> Date {
    Date(timeIntervalSince1970: sqlite3_column_double(statement, index))
}
