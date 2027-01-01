import Foundation
import PIiOSCore

/// One owner per normalized backing file. Only `queue` mutates the database and
/// canonical state; `lock` guards admission fences, lightweight metadata mirrors,
/// and ONE bounded on-demand LRU cache of heavy per-session `entries`.
final class SessionCacheWorker: @unchecked Sendable {
    static let defaultMaxResidentSessions = 4

    enum Outcome: @unchecked Sendable {
        case committed
        case superseded
        case failed(Error)
    }

    struct Context: Equatable, Sendable {
        let clientID: UUID
        let generation: Int
        let hostID: UUID?
        let sessionID: String?
        let active: Bool

        func sameConnection(as other: Context) -> Bool {
            clientID == other.clientID && generation == other.generation
                && hostID == other.hostID && active == other.active
        }
    }

    private struct Grant {
        var context: Context
        var connection = UUID()
        var selection = UUID()
        var hostRevoked = false
        var revokedSessions: Set<Data> = []
    }

    fileprivate struct EntityKey: Hashable, Sendable {
        let hostID: UUID
        let sessionID: Data
        let draft: Bool
    }

    struct Permit: Sendable {
        fileprivate let source: UUID
        fileprivate let connection: UUID
        fileprivate let selection: UUID?
        fileprivate let order: UInt64
        fileprivate let key: EntityKey

        func authorizes(source: UUID, hostID: UUID, sessionID: String, draft: Bool) -> Bool {
            self.source == source && key == EntityKey(hostID: hostID, sessionID: Data(sessionID.utf8), draft: draft)
        }
    }

    enum MutationScope: Sendable {
        case general
        case singleSession(hostID: UUID, sessionID: Data)
        case singleDraft(hostID: UUID, sessionID: Data)
    }

    private enum InternalMutation {
        case singleDraft(hostID: UUID, sessionID: Data, mutation: @Sendable (inout OfflineSessionCacheSnapshot) -> Void)
        case singleSession(hostID: UUID, sessionID: Data, mutation: @Sendable (inout OfflineSessionCacheSnapshot) -> Void)
        case deleteSessions(hostID: UUID, sessionIDs: [String])
        case deleteHost(hostID: UUID)
        case general(mutation: @Sendable (inout OfflineSessionCacheSnapshot) -> Void)
    }

    private struct SessionPartitionKey: Hashable, Sendable {
        let hostID: UUID?
        let sessionID: Data
    }

    private struct SessionMetadataMirror: Equatable, Sendable {
        var cursor: OfflineSessionCursor?
        var approvals: [OfflineSessionApproval]
        var draft: OfflineSessionDraft?
        var hasEntries: Bool
    }

    private enum PendingEntryState {
        case updated(sessionID: String, entries: [OfflineSessionCacheEntry])
        case deleted(sessionID: String)
    }

    /// Single bounded LRU cache for heavy per-session `entries` shared under `lock`.
    /// Disk-backed workers evict clean sessions down to `capacity`; in-memory stores
    /// (`fileURL == nil`) disable eviction because no backing SQLite exists.
    private struct EntriesLRUCache {
        struct Record {
            let hostID: UUID?
            let sessionID: String
            var entries: [OfflineSessionCacheEntry]
            var dirty: Bool
            var matchesDisk: Bool
        }

        let capacity: Int
        let evictsCleanEntries: Bool
        private var storage: [SessionPartitionKey: Record] = [:]
        /// Oldest at index 0, most recently used at the end.
        private var order: [SessionPartitionKey] = []

        init(capacity: Int, evictsCleanEntries: Bool) {
            self.capacity = max(1, capacity)
            self.evictsCleanEntries = evictsCleanEntries
        }

        var count: Int { storage.count }

        func contains(_ key: SessionPartitionKey) -> Bool {
            storage[key] != nil
        }

        func peek(_ key: SessionPartitionKey) -> [OfflineSessionCacheEntry]? {
            storage[key]?.entries
        }

        func peekRecord(_ key: SessionPartitionKey) -> (entries: [OfflineSessionCacheEntry], matchesDisk: Bool)? {
            storage[key].map { ($0.entries, $0.matchesDisk) }
        }

        mutating func get(_ key: SessionPartitionKey) -> [OfflineSessionCacheEntry]? {
            guard let record = storage[key] else { return nil }
            touch(key)
            return record.entries
        }

        mutating func set(
            _ key: SessionPartitionKey,
            hostID: UUID?,
            sessionID: String,
            entries: [OfflineSessionCacheEntry],
            dirty: Bool,
            matchesDisk: Bool = true
        ) {
            if entries.isEmpty {
                remove(key)
                return
            }
            storage[key] = Record(
                hostID: hostID,
                sessionID: sessionID,
                entries: entries,
                dirty: dirty,
                matchesDisk: matchesDisk
            )
            touch(key)
            evictIfNeeded()
        }

        mutating func markAllClean() {
            for key in storage.keys {
                storage[key]?.dirty = false
            }
            evictIfNeeded()
        }

        mutating func remove(_ key: SessionPartitionKey) {
            storage.removeValue(forKey: key)
            order.removeAll { $0 == key }
        }

        mutating func removeHost(_ hostID: UUID) {
            let doomed = order.filter { $0.hostID == hostID }
            for key in doomed {
                storage.removeValue(forKey: key)
            }
            order.removeAll { $0.hostID == hostID }
        }

        mutating func removeAll() {
            storage.removeAll()
            order.removeAll()
        }

        /// Prunes all resident sessions to `limit` and returns updated per-session summaries.
        mutating func pruneAll(limit: Int) -> [SessionPartitionKey: (hostID: UUID?, sessionID: String, summary: OfflineSessionEntrySummary?)] {
            var summaries: [SessionPartitionKey: (hostID: UUID?, sessionID: String, summary: OfflineSessionEntrySummary?)] = [:]
            for key in Array(storage.keys) {
                guard var record = storage[key] else { continue }
                let pruned = OfflineSessionCachePolicy.prunedEntries(record.entries, offlineCacheLimit: limit)
                if pruned.isEmpty {
                    remove(key)
                    summaries[key] = (record.hostID, record.sessionID, nil)
                } else {
                    if pruned != record.entries {
                        record.matchesDisk = false
                    }
                    record.entries = pruned
                    storage[key] = record
                    summaries[key] = (
                        record.hostID,
                        record.sessionID,
                        OfflineSessionEntrySummary.summarize(
                            hostID: record.hostID,
                            sessionID: record.sessionID,
                            entries: pruned
                        )
                    )
                }
            }
            return summaries
        }

        private mutating func touch(_ key: SessionPartitionKey) {
            order.removeAll { $0 == key }
            order.append(key)
        }

        private mutating func evictIfNeeded() {
            guard evictsCleanEntries else { return }
            while storage.count > capacity {
                guard let victimIndex = order.firstIndex(where: { storage[$0]?.dirty == false }) else {
                    break
                }
                let victim = order.remove(at: victimIndex)
                storage.removeValue(forKey: victim)
            }
        }
    }

    struct Status: Sendable {
        var ready = false
        var error: String?
        var revision: UInt64 = 0
    }

    /// Barrier result plus the status revision that was current when the failure
    /// snapshot was taken. A caller uses the revision to reject an older failure
    /// that a newer publish already recovered from.
    struct FlushResult: Sendable {
        let outcome: Outcome
        let statusRevision: UInt64
    }

    private final class OwnerRegistry: @unchecked Sendable {
        private final class WeakOwner {
            weak var value: SessionCacheWorker?
            init(_ value: SessionCacheWorker) { self.value = value }
        }
        private let lock = NSLock()
        private var entries: [String: WeakOwner] = [:]

        func shared(forKey key: String, create: () -> SessionCacheWorker) -> SessionCacheWorker {
            lock.lock()
            defer { lock.unlock() }
            entries = entries.filter { $0.value.value != nil }
            if let owner = entries[key]?.value { return owner }
            let owner = create()
            entries[key] = WeakOwner(owner)
            return owner
        }
    }

    private static let ownerRegistry = OwnerRegistry()

    static func shared(fileURL: URL?, limit: Int, memory: OfflineSessionCacheSnapshot?) -> SessionCacheWorker {
        guard let fileURL else { return SessionCacheWorker(fileURL: nil, limit: limit, memory: memory ?? .init()) }
        let key = fileURL.standardizedFileURL.resolvingSymlinksInPath().path
        return ownerRegistry.shared(forKey: key) {
            SessionCacheWorker(fileURL: fileURL, limit: limit, memory: nil)
        }
    }

    let maxResidentSessions: Int
    private let queue = DispatchQueue(label: "dev.piios.session-cache", qos: .utility)
    private let lock = NSLock()
    private let fileURL: URL?
    private var grants: [UUID: Grant] = [:]
    private struct Admission {
        let source: UUID
        var submitted = false
    }
    /// Both order maps are keyed by backing entity (host + session + kind),
    /// never by facade/source. Two facades observing the same session must still
    /// share one revision order or an older permit can overwrite a newer state.
    private var liveOrders: [EntityKey: [UInt64: Admission]] = [:]
    /// Highest order that reached the apply/commit path for an entity.
    private var appliedOrders: [EntityKey: UInt64] = [:]
    private var nextOrder: UInt64 = 0
    private var pendingOperations = 0
    private var pendingMutations = 0
    private var status = Status()
    private var mirrorPublishPending = false
    private var observers: [UUID: @Sendable (Status) -> Void] = [:]
    private var readyWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    // Lock-protected lightweight metadata mirror + ONE bounded LRU cache for heavy entries.
    private var mirroredMetadata = OfflineSessionCacheMetadataSnapshot()
    private var mirrorRevision: UInt64 = 0
    private var metadataByHost: [UUID: [Data: SessionMetadataMirror]] = [:]
    private var idsByHost: [UUID: [String]] = [:]
    private var entriesLRU: EntriesLRUCache
    private var readableDatabase: OfflineSessionCacheSQLite?
    private var limit: Int
    // The following fields belong exclusively to `queue`.
    private var metadataSnapshot = OfflineSessionCacheMetadataSnapshot()
    private var durableMetadata = OfflineSessionCacheMetadataSnapshot()
    private var snapshotRevision: UInt64 = 0
    private var knownSessionKeys: Set<SessionPartitionKey> = []
    private var lastPrunedLimit: Int?
    private var database: OfflineSessionCacheSQLite?
    private var memoryTasks: [UUID: TaskIndex] = [:]
    private var loadFailure: Error?
    private var hydrated = false
    /// Legacy sessions containing `turn_id IS NULL` rows awaiting projection on next write.
    private var unprojectedTurnSessions: [SessionPartitionKey: String] = [:]
    /// Desired entry changes that failed to persist to disk and must retry on the next commit.
    private var pendingDiskEntries: [SessionPartitionKey: PendingEntryState] = [:]
    private var pendingDeletedHosts: Set<UUID> = []
    /// Committed-to-disk entry changes whose mirror publication was superseded and awaits drain.
    private var pendingMirrorEntries: [SessionPartitionKey: PendingEntryState] = [:]
    private var pendingMirrorDeletedHosts: Set<UUID> = []
    /// Last load/save failure, guarded by `lock` so `flush` can inspect it
    /// without entering the worker queue.
    private var failureState: Error?

#if DEBUG
    /// Tests pause the real adapter immediately before its commit fence.
    private var commitHook: (@Sendable () -> Void)?
    var beforeCommitForTesting: (@Sendable () -> Void)? {
        get {
            lock.lock(); defer { lock.unlock() }
            return commitHook
        }
        set {
            lock.lock(); commitHook = newValue; lock.unlock()
        }
    }
    /// Tests inject a real write failure after a healthy hydrate, or block the
    /// real adapter while observing MainActor progress.
    private var writeHook: (@Sendable () throws -> Void)?
    var beforeWriteForTesting: (@Sendable () throws -> Void)? {
        get {
            lock.lock(); defer { lock.unlock() }
            return writeHook
        }
        set {
            lock.lock(); writeHook = newValue; lock.unlock()
        }
    }
    enum TestStage: Sendable, Equatable { case afterRead, beforeCommit, beforeWrite, beforePublish, finished }
    private var stageHook: (@Sendable (TestStage) -> Void)?
    var stageHookForTesting: (@Sendable (TestStage) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return stageHook }
        set { lock.lock(); stageHook = newValue; lock.unlock() }
    }
    private func visitTestStage(_ stage: TestStage) { stageHookForTesting?(stage) }

    /// Tests accept a deletion while hydrate is paused before publishing.
    private var hydrateHook: (@Sendable () -> Void)?

    /// Number of sessions whose heavy `entries` are currently resident in RAM.
    var residentEntrySessionCountForTesting: Int {
        lock.lock(); defer { lock.unlock() }
        return entriesLRU.count
    }

    func isSessionEntriesResidentForTesting(hostID: UUID?, sessionID: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return entriesLRU.contains(SessionPartitionKey(hostID: hostID, sessionID: Data(sessionID.utf8)))
    }
#endif

    private init(
        fileURL: URL?,
        limit: Int,
        memory: OfflineSessionCacheSnapshot?,
        maxResidentSessions: Int = SessionCacheWorker.defaultMaxResidentSessions,
        hydrateHook: (@Sendable () -> Void)? = nil
    ) {
        self.fileURL = fileURL
        self.limit = limit
        self.maxResidentSessions = max(1, maxResidentSessions)
        self.entriesLRU = EntriesLRUCache(
            capacity: max(1, maxResidentSessions),
            evictsCleanEntries: fileURL != nil
        )
#if DEBUG
        self.hydrateHook = hydrateHook
#endif
        if let memory {
            let pruned = OfflineSessionCachePolicy.prunedSnapshot(memory, offlineCacheLimit: limit)
            let grouped = Self.groupEntriesBySession(pruned.entries)
            var summaries: [OfflineSessionEntrySummary] = []
            var initialEntryUpdates: [SessionPartitionKey: PendingEntryState] = [:]
            for (key, pair) in grouped {
                let deduped = OfflineSessionCachePolicy.deduplicatedEntries(pair.entries)
                if let summary = OfflineSessionEntrySummary.summarize(
                    hostID: key.hostID,
                    sessionID: pair.sessionID,
                    entries: deduped
                ) {
                    summaries.append(summary)
                    initialEntryUpdates[key] = .updated(sessionID: pair.sessionID, entries: deduped)
                }
            }
            summaries.sort {
                OfflineSessionCachePolicy.sessionKey(hostID: $0.hostID, sessionID: $0.sessionId)
                    < OfflineSessionCachePolicy.sessionKey(hostID: $1.hostID, sessionID: $1.sessionId)
            }
            metadataSnapshot = OfflineSessionCacheMetadataSnapshot(
                sessions: pruned.sessions,
                cursors: pruned.cursors,
                approvals: pruned.approvals,
                drafts: pruned.drafts,
                entrySummaries: summaries
            )
            durableMetadata = metadataSnapshot
            snapshotRevision &+= 1
            refreshKnownSessions(from: metadataSnapshot)
            lastPrunedLimit = limit
            hydrated = true
            publish(
                metadataSnapshot,
                entryUpdates: initialEntryUpdates,
                entriesDirty: false,
                entriesChanged: !initialEntryUpdates.isEmpty,
                ready: true,
                error: nil,
                nextRevision: snapshotRevision
            )
        } else {
            enqueueOperation { self.hydrate() }
        }
    }

#if DEBUG
    static func isolatedForTesting(
        fileURL: URL,
        limit: Int,
        maxResidentSessions: Int = SessionCacheWorker.defaultMaxResidentSessions,
        beforeHydratePublish: @escaping @Sendable () -> Void
    ) -> SessionCacheWorker {
        SessionCacheWorker(
            fileURL: fileURL,
            limit: limit,
            memory: nil,
            maxResidentSessions: maxResidentSessions,
            hydrateHook: beforeHydratePublish
        )
    }
#endif

    func updateContext(source: UUID, context: Context) {
        lock.lock()
        defer { lock.unlock() }
        if var grant = grants[source], grant.context.sameConnection(as: context) {
            if grant.context.sessionID.map({ Data($0.utf8) }) != context.sessionID.map({ Data($0.utf8) }) {
                grant.selection = UUID()
            }
            grant.context = context
            grants[source] = grant
        } else {
            grants[source] = Grant(context: context)
        }
    }

    func removeSource(_ source: UUID) {
        lock.lock()
        grants.removeValue(forKey: source)
        observers.removeValue(forKey: source)
        lock.unlock()
    }

    func observe(source: UUID, _ observer: @escaping @Sendable (Status) -> Void) {
        lock.lock()
        observers[source] = observer
        let current = status
        lock.unlock()
        observer(current)
    }

    func currentStatus() -> Status {
        lock.lock(); defer { lock.unlock() }
        return status
    }

    /// Hydration/flush barriers alone are reads. Admitted permits, queued writes,
    /// and failed writes still require the normal lifecycle flush barrier.
    var hasPendingMutations: Bool {
        lock.lock(); defer { lock.unlock() }
        return pendingMutations > 0 || !liveOrders.isEmpty || failureState != nil
    }

    func cachedDraft(hostID: UUID?, sessionID: String) -> OfflineSessionDraft? {
        lock.lock(); defer { lock.unlock() }
        guard let hostID else { return nil }
        return metadataByHost[hostID]?[Data(sessionID.utf8)]?.draft
    }

    func cachedApprovals(hostID: UUID?, sessionID: String) -> [OfflineSessionApproval] {
        lock.lock(); defer { lock.unlock() }
        guard let hostID else { return [] }
        return metadataByHost[hostID]?[Data(sessionID.utf8)]?.approvals ?? []
    }

    func cachedEntries(hostID: UUID?, sessionID: String) -> [OfflineSessionCacheEntry] {
        cachedSession(hostID: hostID, sessionID: sessionID)?.entries ?? []
    }

    func cachedSession(hostID: UUID?, sessionID: String) -> OfflineCachedSession? {
        guard let hostID else { return nil }
        let sessionData = Data(sessionID.utf8)
        let key = SessionPartitionKey(hostID: hostID, sessionID: sessionData)

        for _ in 0..<2 {
            lock.lock()
            guard let meta = metadataByHost[hostID]?[sessionData] else {
                lock.unlock()
                return nil
            }
            if !meta.hasEntries {
                lock.unlock()
                return OfflineCachedSession(
                    entries: [],
                    cursor: meta.cursor,
                    approvals: meta.approvals,
                    draft: meta.draft
                )
            }
            if let resident = entriesLRU.get(key) {
                lock.unlock()
                return OfflineCachedSession(
                    entries: resident,
                    cursor: meta.cursor,
                    approvals: meta.approvals,
                    draft: meta.draft
                )
            }
            let revision = mirrorRevision
            let currentLimit = limit
            let db = readableDatabase
            lock.unlock()

            guard let db else {
                return OfflineCachedSession(
                    entries: [],
                    cursor: meta.cursor,
                    approvals: meta.approvals,
                    draft: meta.draft
                )
            }

            let loadedEntries: [OfflineSessionCacheEntry]
            let matchesDisk: Bool
            do {
                let raw = try db.loadEntries(hostID: hostID, sessionID: sessionID)
                loadedEntries = OfflineSessionCachePolicy.prunedEntries(raw, offlineCacheLimit: currentLimit)
                matchesDisk = (loadedEntries == raw)
            } catch {
                PILog.warn("Cache", "on-demand cache entry load failed error=\(error.localizedDescription)")
                return OfflineCachedSession(
                    entries: [],
                    cursor: meta.cursor,
                    approvals: meta.approvals,
                    draft: meta.draft
                )
            }

            lock.lock()
            if mirrorRevision == revision {
                if !loadedEntries.isEmpty {
                    entriesLRU.set(
                        key,
                        hostID: hostID,
                        sessionID: sessionID,
                        entries: loadedEntries,
                        dirty: false,
                        matchesDisk: matchesDisk
                    )
                }
                lock.unlock()
                return OfflineCachedSession(
                    entries: loadedEntries,
                    cursor: meta.cursor,
                    approvals: meta.approvals,
                    draft: meta.draft
                )
            }
            lock.unlock()
        }

        lock.lock()
        defer { lock.unlock() }
        guard let meta = metadataByHost[hostID]?[sessionData] else { return nil }
        let entries = entriesLRU.get(key) ?? []
        return OfflineCachedSession(
            entries: entries,
            cursor: meta.cursor,
            approvals: meta.approvals,
            draft: meta.draft
        )
    }

    func sessionIDs(hostID: UUID?) -> [String] {
        lock.lock(); defer { lock.unlock() }
        guard let hostID else { return [] }
        return idsByHost[hostID] ?? []
    }

    func mirroredSnapshot() -> OfflineSessionCacheSnapshot {
        lock.lock()
        let meta = mirroredMetadata
        let currentLimit = limit
        let db = readableDatabase
        var residentByKey: [SessionPartitionKey: [OfflineSessionCacheEntry]] = [:]
        for summary in meta.entrySummaries where summary.count > 0 {
            let key = SessionPartitionKey(hostID: summary.hostID, sessionID: Data(summary.sessionId.utf8))
            if let entries = entriesLRU.peek(key) {
                residentByKey[key] = entries
            }
        }
        lock.unlock()

        var allEntries: [OfflineSessionCacheEntry] = []
        allEntries.reserveCapacity(meta.totalEntryCount)
        for summary in meta.entrySummaries where summary.count > 0 {
            let key = SessionPartitionKey(hostID: summary.hostID, sessionID: Data(summary.sessionId.utf8))
            if let resident = residentByKey[key] {
                allEntries.append(contentsOf: resident)
            } else if let db, let raw = try? db.loadEntries(hostID: summary.hostID, sessionID: summary.sessionId) {
                allEntries.append(contentsOf: OfflineSessionCachePolicy.prunedEntries(raw, offlineCacheLimit: currentLimit))
            }
        }
        return OfflineSessionCacheSnapshot(
            sessions: meta.sessions,
            entries: OfflineSessionCachePolicy.deduplicatedEntries(allEntries),
            cursors: meta.cursors,
            approvals: meta.approvals,
            drafts: meta.drafts
        )
    }

    func turnLimit() -> Int {
        lock.lock(); defer { lock.unlock() }
        return CacheRetention.turnsPerSessionLimit(offlineCacheLimit: limit)
    }

    func waitUntilReady() async {
        if currentStatus().ready || Task.isCancelled { return }
        let waiterID = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                lock.lock()
                if status.ready || Task.isCancelled {
                    lock.unlock()
                    continuation.resume()
                    return
                }
                readyWaiters[waiterID] = continuation
                lock.unlock()
            }
        } onCancel: {
            lock.lock()
            let waiter = readyWaiters.removeValue(forKey: waiterID)
            lock.unlock()
            waiter?.resume()
        }
    }

    func updateLimit(_ limit: Int) {
        lock.lock(); self.limit = limit; lock.unlock()
        // Policy changes prune the in-memory projection; like hydration they do
        // not submit a disk write. Network mutations still queue behind them.
        enqueueOperation {
            guard self.loadFailure == nil else {
                self.endOperation()
                return
            }
            self.lock.lock()
            let currentLimit = self.limit
            let prunedSummaries = self.entriesLRU.pruneAll(limit: currentLimit)
            self.lock.unlock()

            for (key, info) in prunedSummaries {
                self.metadataSnapshot.setEntrySummary(
                    hostID: info.hostID,
                    sessionID: info.sessionID,
                    summary: info.summary
                )
                if let pending = self.pendingDiskEntries[key], case .updated(let sid, let entries) = pending {
                    let pruned = OfflineSessionCachePolicy.prunedEntries(entries, offlineCacheLimit: currentLimit)
                    self.pendingDiskEntries[key] = pruned.isEmpty ? .deleted(sessionID: sid) : .updated(sessionID: sid, entries: pruned)
                }
            }
            let (prunedMeta, evicted) = self.metadataSnapshot.prunedSessions()
            self.metadataSnapshot = prunedMeta
            var evictionUpdates: [SessionPartitionKey: PendingEntryState] = [:]
            for item in evicted {
                let key = SessionPartitionKey(hostID: item.hostID, sessionID: Data(item.sessionID.utf8))
                evictionUpdates[key] = .deleted(sessionID: item.sessionID)
            }
            self.snapshotRevision &+= 1
            self.refreshKnownSessions(from: self.metadataSnapshot)
            self.lastPrunedLimit = currentLimit
            let published = self.publish(
                self.metadataSnapshot,
                entryUpdates: evictionUpdates,
                entriesDirty: false,
                entriesChanged: !prunedSummaries.isEmpty || !evictionUpdates.isEmpty,
                ready: true,
                error: self.currentLoadError(),
                onlyIfPendingEquals: 1,
                nextRevision: self.snapshotRevision
            )
            if !published {
                self.mergeMirrorUpdates(evictionUpdates, deletedHosts: [])
                self.lock.lock(); self.mirrorPublishPending = true; self.lock.unlock()
            }
            self.endOperation()
        }
    }

    func permit(source: UUID, lease: OfflineSessionCacheWriteLease, draft: Bool) -> Permit? {
        lock.lock(); defer { lock.unlock() }
        let sessionID = Data(lease.sessionID.utf8)
        guard let grant = grants[source], grant.context.active, !grant.hostRevoked,
              !grant.revokedSessions.contains(sessionID),
              lease.isCurrentHost(clientID: grant.context.clientID, connectionGeneration: grant.context.generation, hostID: grant.context.hostID),
              draft || grant.context.sessionID.map({ Data($0.utf8) }) == sessionID else { return nil }
        nextOrder &+= 1
        let key = EntityKey(hostID: lease.hostID, sessionID: sessionID, draft: draft)
        liveOrders[key, default: [:]][nextOrder] = Admission(source: source)
        return Permit(source: source, connection: grant.connection, selection: draft ? nil : grant.selection,
                      order: nextOrder, key: key)
    }

    /// A permit that was never submitted must not keep a later order alive and
    /// suppress an earlier accepted write. Only remove the exact live admission;
    /// the applied floor recorded by an earlier commit must stay in place.
    func abandon(_ permit: Permit, source: UUID) {
        lock.lock(); defer { lock.unlock() }
        guard permit.source == source,
              let admission = liveOrders[permit.key]?[permit.order],
              admission.source == source, !admission.submitted else { return }
        removeLiveOrderLocked(permit)
    }

    private func valid(_ permit: Permit) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return validLocked(permit)
    }

    /// Caller holds the admission/mirror lock, including at final publication.
    private func validLocked(_ permit: Permit) -> Bool {
        guard let grant = grants[permit.source], grant.context.active, !grant.hostRevoked,
              grant.connection == permit.connection,
              !grant.revokedSessions.contains(permit.key.sessionID),
              let orders = liveOrders[permit.key],
              let admission = orders[permit.order], admission.source == permit.source, admission.submitted,
              (appliedOrders[permit.key] ?? 0) <= permit.order,
              orders.keys.allSatisfy({ $0 <= permit.order }) else { return false }
        return permit.selection.map { $0 == grant.selection } ?? true
    }

    /// Admission happens synchronously; no unstructured Task may reorder inputs.
    func submit(
        _ permit: Permit,
        scope: MutationScope = .general,
        mutation: @escaping @Sendable (inout OfflineSessionCacheSnapshot) -> Void,
        completion: @escaping @Sendable (Outcome) -> Void = { _ in }
    ) {
        let queuedAt = ContinuousClock.now
        lock.lock()
        guard let admission = liveOrders[permit.key]?[permit.order],
              admission.source == permit.source, !admission.submitted else {
            lock.unlock()
            completion(.superseded)
            return
        }
        liveOrders[permit.key]?[permit.order]?.submitted = true
        let internalMutation: InternalMutation
        switch scope {
        case .singleDraft(let hostID, let sessionID):
            internalMutation = .singleDraft(hostID: hostID, sessionID: sessionID, mutation: mutation)
        case .singleSession(let hostID, let sessionID):
            internalMutation = .singleSession(hostID: hostID, sessionID: sessionID, mutation: mutation)
        case .general:
            internalMutation = .general(mutation: mutation)
        }
        enqueueOperationLocked(mutating: true) {
            let complete: (Outcome) -> Void = { outcome in
                self.finishAdmission(permit)
                self.endOperation()
                completion(outcome)
            }
            guard self.valid(permit) else { complete(.superseded); return }
            self.commit(
                permit: permit,
                queuedAt: queuedAt,
                operation: internalMutation,
                valid: { self.valid(permit) },
                completion: complete
            )
        }
        lock.unlock()
    }

    private func readTasks(_ hostID: UUID) throws -> TaskIndex? {
        retryEncryptedCacheLoad()
        if let loadFailure { throw loadFailure }
        guard fileURL != nil else { return memoryTasks[hostID] }
        guard let database else { throw CocoaError(.fileReadUnknown) }
        guard let data = try database.loadTaskIndex(hostID: hostID) else { return nil }
        var index = try JSONDecoder().decode(TaskIndex.self, from: data)
        index.backfillUsage()
        return index
    }

    private func writeTasks(_ tasks: TaskIndex?, hostID: UUID) throws {
        guard fileURL != nil else { memoryTasks[hostID] = tasks; return }
        guard let database else { throw CocoaError(.fileWriteUnknown) }
        guard let tasks else { return try database.saveTaskIndex(nil, hostID: hostID) }
        try database.saveTaskIndex(try JSONEncoder().encode(tasks), hostID: hostID,
                                   scope: tasks.binding.usageScope, usage: Array(tasks.usage.values))
    }

    /// 仅在打开统计页时读取长期账本。旧版任务索引在首次写入前也能展示已有用量。
    func tokenActivity(_ index: TaskIndex, now: Date, timeZone: TimeZone) async throws -> TokenActivity {
        try await withCheckedThrowingContinuation { continuation in
            enqueueOperation { [self] in
                defer { endOperation() }
                continuation.resume(with: Result {
                    var samples = index.usage
                    if fileURL != nil {
                        retryEncryptedCacheLoad()
                        guard let database else { throw CocoaError(.fileReadUnknown) }
                        let binding = index.binding
                        let saved = try database.loadTokenUsage(hostID: binding.hostID, scope: binding.usageScope)
                        for sample in saved where sample.improves(samples[sample.digest]) {
                            samples[sample.digest] = sample
                        }
                    }
                    return TokenActivity(samples: samples.values, now: now, timeZone: timeZone)
                })
            }
        }
    }

    @MainActor
    func taskIndex(_ binding: TaskBinding, change: (@Sendable (inout TaskIndex) throws -> Void)? = nil) async throws -> TaskIndex {
        try await withCheckedThrowingContinuation { continuation in
            enqueueOperation(mutating: change != nil) { [self] in
                defer { endOperation() }
                continuation.resume(with: Result {
                    let previous = try readTasks(binding.hostID)
                    var index = previous.flatMap { $0.binding == binding ? $0 : nil } ?? TaskIndex(binding: binding)
                    if let change {
                        try change(&index)
                        index.revision &+= 1
                        try writeTasks(index, hostID: binding.hostID)
                    }
                    return index
                })
            }
        }
    }

    func clearTasks(hostID: UUID, sessionIDs: Set<Data>? = nil) {
        enqueueOperation(mutating: true) { [self] in
            defer { endOperation() }
            do {
                if let sessionIDs {
                    guard var index = try readTasks(hostID) else { return }
                    index.remove(sessionIDs)
                    index.revision &+= 1
                    try writeTasks(index, hostID: hostID)
                } else {
                    try writeTasks(nil, hostID: hostID)
                }
            } catch {
                PILog.warn("Session", "task index removal failed")
            }
        }
    }

    func delete(hostID: UUID, sessionIDs: [String]?) {
        let queuedAt = ContinuousClock.now
        let sessionKeys = sessionIDs.map { Set($0.map { Data($0.utf8) }) }
        clearTasks(hostID: hostID, sessionIDs: sessionKeys)
        // Revoke before queueing the deletion. Old jobs paused at the commit hook
        // fail their second fence; a commit already in progress precedes this barrier.
        lock.lock()
        for source in Array(grants.keys) where grants[source]?.context.hostID == hostID {
            if let sessionKeys { grants[source]?.revokedSessions.formUnion(sessionKeys) }
            else { grants[source]?.hostRevoked = true }
        }
        removeLatestOrders(hostID: hostID, sessionIDs: sessionKeys)
        let op: InternalMutation = sessionIDs.map { .deleteSessions(hostID: hostID, sessionIDs: $0) }
            ?? .deleteHost(hostID: hostID)
        enqueueOperationLocked(mutating: true) {
            self.commit(
                queuedAt: queuedAt,
                operation: op,
                valid: { true },
                completion: { _ in self.endOperation() }
            )
        }
        lock.unlock()
    }

    func reconcile(hostID: UUID, authoritative: [String]) {
        let queuedAt = ContinuousClock.now
        let authoritativeKeys = Set(authoritative.map { Data($0.utf8) })
        enqueueOperation(mutating: true) {
            let removed = self.metadataSnapshot.sessionIDs(hostID: hostID).filter { !authoritativeKeys.contains(Data($0.utf8)) }
            guard !removed.isEmpty else {
                self.endOperation()
                return
            }
            let removedKeys = Set(removed.map { Data($0.utf8) })
            self.lock.lock()
            for source in Array(self.grants.keys) where self.grants[source]?.context.hostID == hostID {
                self.grants[source]?.revokedSessions.formUnion(removedKeys)
            }
            self.removeLatestOrders(hostID: hostID, sessionIDs: removedKeys)
            self.lock.unlock()
            self.commit(
                queuedAt: queuedAt,
                operation: .deleteSessions(hostID: hostID, sessionIDs: removed),
                valid: { true },
                completion: { _ in self.endOperation() }
            )
        }
    }

    func flush() async -> Outcome {
        let result = await flushResult()
        return result.outcome
    }

    func flushResult() async -> FlushResult {
        // 日志：每次 flush 的开始/结束（耗时、条数、结果）；成功只记 debug，失败用 warn。
        let logStartedAt = Date()
        PILog.debug("Cache", "cache flush start")
        let result: FlushResult = await withCheckedContinuation { continuation in
            lock.lock()
            enqueueOperationLocked {
                self.lock.lock()
                let failure = self.failureState
                let revision = self.status.revision
                self.lock.unlock()
                self.endOperation()
                let outcome: Outcome = failure.map { Outcome.failed($0) } ?? .committed
                if case .failed(let error) = outcome {
                    PILog.warn(
                        "Cache",
                        "cache flush failed sessions=\(self.metadataSnapshot.sessions.count) entries=\(self.metadataSnapshot.totalEntryCount) elapsedMs=\(Int(Date().timeIntervalSince(logStartedAt) * 1000)) error=\(error.localizedDescription)"
                    )
                } else {
                    PILog.debug(
                        "Cache",
                        "cache flush end sessions=\(self.metadataSnapshot.sessions.count) entries=\(self.metadataSnapshot.totalEntryCount) elapsedMs=\(Int(Date().timeIntervalSince(logStartedAt) * 1000))"
                    )
                }
                continuation.resume(returning: FlushResult(outcome: outcome, statusRevision: revision))
            }
            lock.unlock()
        }
        return result
    }

    private func enqueueOperation(mutating: Bool = false, _ work: @escaping @Sendable () -> Void) {
        lock.lock()
        enqueueOperationLocked(mutating: mutating, work)
        lock.unlock()
    }

    /// Caller must hold `lock`; enqueueing under the admission lock makes a
    /// concurrent `flush` observe either all of this operation or none of it.
    private func enqueueOperationLocked(mutating: Bool = false, _ work: @escaping @Sendable () -> Void) {
        pendingOperations += 1
        if mutating { pendingMutations += 1 }
        queue.async {
            defer {
                if mutating {
                    self.lock.lock(); self.pendingMutations -= 1; self.lock.unlock()
                }
            }
            work()
        }
    }

    private func endOperation() {
        lock.lock()
        pendingOperations = max(0, pendingOperations - 1)
        let needsFallbackPublish = pendingOperations == 0
            && hydrated
            && (!status.ready || mirrorPublishPending)
        lock.unlock()
        guard needsFallbackPublish else { return }
        let updates = pendingMirrorEntries
        let deletedHosts = pendingMirrorDeletedHosts
        let published = publish(
            metadataSnapshot,
            entryUpdates: updates,
            deletedHosts: deletedHosts,
            entriesDirty: !pendingDiskEntries.isEmpty || !pendingDeletedHosts.isEmpty,
            markAllClean: pendingDiskEntries.isEmpty && pendingDeletedHosts.isEmpty,
            entriesChanged: !updates.isEmpty || !deletedHosts.isEmpty,
            ready: true,
            error: currentFailure()?.localizedDescription,
            onlyIfPendingEquals: 0,
            nextRevision: snapshotRevision
        )
        if published {
            pendingMirrorEntries.removeAll()
            pendingMirrorDeletedHosts.removeAll()
        }
    }

    private func hydrate() {
        do {
            try loadFromDisk()
#if DEBUG
            hydrateHook?()
#endif
            setFailure(nil)
            lock.lock(); hydrated = true; lock.unlock()
            // A deletion/mutation accepted during hydrate is already queued after
            // this operation. Publishing the disk mirror here would briefly make
            // the deleted entity visible as "ready" again.
            _ = publish(
                metadataSnapshot,
                entryUpdates: [:],
                entriesDirty: false,
                entriesChanged: false,
                ready: true,
                error: nil,
                onlyIfPendingEquals: 1,
                nextRevision: snapshotRevision
            )
        } catch {
            loadFailure = error
            setFailure(error)
            lock.lock(); hydrated = true; lock.unlock()
            publish(
                metadataSnapshot,
                entryUpdates: [:],
                entriesDirty: false,
                entriesChanged: false,
                ready: true,
                error: error.localizedDescription,
                nextRevision: snapshotRevision
            )
        }
        endOperation()
    }

    private func loadFromDisk() throws {
        guard let fileURL else { return }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            _ = try OfflineSessionCacheSQLite.migrateLegacyJSON(from: SessionCacheStore.legacyJSONURL(for: fileURL), to: fileURL)
        }
        let loaded = try OfflineSessionCacheSQLite(url: fileURL)
        let loadedMetadata = try loaded.loadMetadataSnapshot()
        database = loaded
        lock.lock()
        let currentLimit = self.limit
        self.readableDatabase = loaded
        self.entriesLRU.removeAll()
        lock.unlock()

        durableMetadata = loadedMetadata
        let (prunedMeta, _) = loadedMetadata.prunedSessions()
        metadataSnapshot = prunedMeta
        snapshotRevision &+= 1
        refreshKnownSessions(from: metadataSnapshot)
        lastPrunedLimit = currentLimit
        pendingDiskEntries.removeAll()
        pendingDeletedHosts.removeAll()
        pendingMirrorEntries.removeAll()
        pendingMirrorDeletedHosts.removeAll()
        unprojectedTurnSessions = Dictionary(
            uniqueKeysWithValues: metadataSnapshot.entrySummaries
                .filter(\.hasUnprojectedTurns)
                .map { (SessionPartitionKey(hostID: $0.hostID, sessionID: Data($0.sessionId.utf8)), $0.sessionId) }
        )
    }

    private func retryEncryptedCacheLoad() {
        guard let loadFailure else { return }
        switch loadFailure {
        case OfflineCacheEncryptionError.unavailable, OfflineSessionCacheSQLiteError.decryptionFailed:
            // Re-read the durable state before accepting a write after Keychain recovery.
            guard (try? loadFromDisk()) != nil else { return }
            self.loadFailure = nil
            setFailure(nil)
            lock.lock(); mirrorPublishPending = true; lock.unlock()
        default:
            break
        }
    }

    /// Loads the current desired entries for a single session on `queue` without
    /// pulling unrelated sessions into RAM.
    private func loadEntriesForQueue(
        hostID: UUID?,
        sessionID: String,
        limit currentLimit: Int
    ) throws -> (entries: [OfflineSessionCacheEntry], matchesDisk: Bool) {
        let key = SessionPartitionKey(hostID: hostID, sessionID: Data(sessionID.utf8))
        if let hostID, pendingDeletedHosts.contains(hostID) {
            return ([], false)
        }
        if let pending = pendingDiskEntries[key] {
            switch pending {
            case .deleted:
                return ([], false)
            case .updated(_, let entries):
                return (entries, false)
            }
        }
        if let hostID, pendingMirrorDeletedHosts.contains(hostID) {
            return ([], true)
        }
        if let pendingMirror = pendingMirrorEntries[key] {
            switch pendingMirror {
            case .deleted:
                return ([], true)
            case .updated(_, let entries):
                return (entries, true)
            }
        }
        lock.lock()
        let resident = entriesLRU.peekRecord(key)
        lock.unlock()
        if let resident {
            return (resident.entries, resident.matchesDisk)
        }
        guard metadataSnapshot.entrySummary(hostID: hostID, sessionID: sessionID) != nil else {
            return ([], true)
        }
        guard let database else {
            return ([], true)
        }
        let raw = try database.loadEntries(hostID: hostID, sessionID: sessionID)
        let pruned = OfflineSessionCachePolicy.prunedEntries(raw, offlineCacheLimit: currentLimit)
        return (pruned, pruned == raw)
    }

    /// Materializes a complete snapshot ONLY for rare `.general` mutations (tests).
    private func materializeSnapshotForGeneralOnQueue(limit currentLimit: Int) throws -> (
        snapshot: OfflineSessionCacheSnapshot,
        bySession: [SessionPartitionKey: (sessionID: String, entries: [OfflineSessionCacheEntry], matchesDisk: Bool)]
    ) {
        var allEntries: [OfflineSessionCacheEntry] = []
        var bySession: [SessionPartitionKey: (sessionID: String, entries: [OfflineSessionCacheEntry], matchesDisk: Bool)] = [:]
        for summary in metadataSnapshot.entrySummaries where summary.count > 0 {
            let key = SessionPartitionKey(hostID: summary.hostID, sessionID: Data(summary.sessionId.utf8))
            let loaded = try loadEntriesForQueue(
                hostID: summary.hostID,
                sessionID: summary.sessionId,
                limit: currentLimit
            )
            bySession[key] = (summary.sessionId, loaded.entries, loaded.matchesDisk)
            allEntries.append(contentsOf: loaded.entries)
        }
        let full = OfflineSessionCacheSnapshot(
            sessions: metadataSnapshot.sessions,
            entries: allEntries,
            cursors: metadataSnapshot.cursors,
            approvals: metadataSnapshot.approvals,
            drafts: metadataSnapshot.drafts
        )
        return (full, bySession)
    }

    private func commit(
        permit: Permit? = nil,
        queuedAt: ContinuousClock.Instant,
        operation internalMutation: InternalMutation,
        valid: () -> Bool,
        completion: (Outcome) -> Void
    ) {
        let waiting = queuedAt.duration(to: .now).components
        let queueWaitMs = waiting.seconds * 1_000 + waiting.attoseconds / 1_000_000_000_000_000
        let operation = PILogOperation("Cache", "cache write", fields: "entries=\(metadataSnapshot.totalEntryCount) queueWaitMs=\(queueWaitMs)")
        var outcome = "superseded"
        var writeStatistics: OfflineSessionCacheSQLite.WriteStatistics?
        defer {
            operation.finish(outcome: outcome, fields: "entries=\(metadataSnapshot.totalEntryCount) inserted=\(writeStatistics?.insertedRows ?? 0) deleted=\(writeStatistics?.deletedRows ?? 0) transactions=\(writeStatistics?.transactionCount ?? 0)")
        }
        retryEncryptedCacheLoad()
        guard let failure = loadFailure else {
            let baseRevision = snapshotRevision
            let previousMetadata = metadataSnapshot
            var nextMetadata = metadataSnapshot
            var entryUpdates: [SessionPartitionKey: PendingEntryState] = [:]
            var baselineEntries: [SessionPartitionKey: [OfflineSessionCacheEntry]] = [:]
            var deletedHostsInOp: Set<UUID> = []
            var entriesChanged = false
            var incrementalScope: MutationScope? = nil
            var didGlobalPrune = false

#if DEBUG
            defer { visitTestStage(.finished) }
            visitTestStage(.afterRead)
#endif
            lock.lock(); let currentLimit = self.limit; lock.unlock()

            do {
                switch internalMutation {
                case .singleDraft(let targetHostID, let targetSessionID, let mutation):
                    var working = OfflineSessionCacheSnapshot(
                        sessions: nextMetadata.sessions,
                        entries: [],
                        cursors: nextMetadata.cursors,
                        approvals: nextMetadata.approvals,
                        drafts: nextMetadata.drafts
                    )
                    mutation(&working)
                    let partitionKey = SessionPartitionKey(hostID: targetHostID, sessionID: targetSessionID)
                    let withinSessionBudget = knownSessionKeys.contains(partitionKey)
                        || knownSessionKeys.count < CacheRetention.maxSessions
                    nextMetadata.drafts = OfflineSessionCachePolicy.deduplicatedDrafts(working.drafts)
                    if nextMetadata.drafts.count <= previousMetadata.drafts.count
                        || (lastPrunedLimit == currentLimit && withinSessionBudget) {
                        incrementalScope = .singleDraft(hostID: targetHostID, sessionID: targetSessionID)
                    } else {
                        let (prunedMeta, evicted) = nextMetadata.prunedSessions()
                        nextMetadata = prunedMeta
                        for item in evicted {
                            let evKey = SessionPartitionKey(hostID: item.hostID, sessionID: Data(item.sessionID.utf8))
                            entryUpdates[evKey] = .deleted(sessionID: item.sessionID)
                            entriesChanged = true
                        }
                        didGlobalPrune = true
                    }

                case .singleSession(let targetHostID, let targetSessionID, let mutation):
                    let targetSessionString = String(decoding: targetSessionID, as: UTF8.self)
                    let partitionKey = SessionPartitionKey(hostID: targetHostID, sessionID: targetSessionID)
                    let existingTarget = try loadEntriesForQueue(
                        hostID: targetHostID,
                        sessionID: targetSessionString,
                        limit: currentLimit
                    )
                    if existingTarget.matchesDisk {
                        baselineEntries[partitionKey] = existingTarget.entries
                    }
                    var working = OfflineSessionCacheSnapshot(
                        sessions: nextMetadata.sessions,
                        entries: existingTarget.entries,
                        cursors: nextMetadata.cursors,
                        approvals: nextMetadata.approvals,
                        drafts: nextMetadata.drafts
                    )
                    mutation(&working)

                    let rawTargetEntries = working.entries.filter {
                        $0.hostID == targetHostID && Data($0.sessionId.utf8) == targetSessionID
                    }
                    let turnLimit = CacheRetention.turnsPerSessionLimit(offlineCacheLimit: currentLimit)
                    var distinctTurns = Set<Data>()
                    var hasNilTurn = false
                    for entry in rawTargetEntries {
                        if let turnId = entry.turnId {
                            distinctTurns.insert(Data(turnId.utf8))
                        } else {
                            hasNilTurn = true
                            break
                        }
                    }
                    let finalTargetEntries: [OfflineSessionCacheEntry]
                    if hasNilTurn || distinctTurns.count > turnLimit {
                        finalTargetEntries = OfflineSessionCachePolicy.prunedEntries(
                            rawTargetEntries,
                            offlineCacheLimit: currentLimit
                        )
                    } else {
                        finalTargetEntries = OfflineSessionCachePolicy.deduplicatedEntries(rawTargetEntries)
                    }

                    nextMetadata.sessions = OfflineSessionCachePolicy.deduplicatedSessions(working.sessions)
                    nextMetadata.cursors = OfflineSessionCachePolicy.deduplicatedCursors(working.cursors)
                    nextMetadata.approvals = OfflineSessionCachePolicy.deduplicatedApprovals(working.approvals)
                    nextMetadata.drafts = OfflineSessionCachePolicy.deduplicatedDrafts(working.drafts)
                    nextMetadata.setEntrySummary(
                        hostID: targetHostID,
                        sessionID: targetSessionString,
                        summary: OfflineSessionEntrySummary.summarize(
                            hostID: targetHostID,
                            sessionID: targetSessionString,
                            entries: finalTargetEntries
                        )
                    )
                    if finalTargetEntries != existingTarget.entries {
                        entriesChanged = true
                        entryUpdates[partitionKey] = finalTargetEntries.isEmpty
                            ? .deleted(sessionID: targetSessionString)
                            : .updated(sessionID: targetSessionString, entries: finalTargetEntries)
                    }

                    let withinSessionBudget = knownSessionKeys.contains(partitionKey)
                        || knownSessionKeys.count < CacheRetention.maxSessions
                    if lastPrunedLimit == currentLimit && withinSessionBudget {
                        incrementalScope = .singleSession(hostID: targetHostID, sessionID: targetSessionID)
                    } else {
                        let (prunedMeta, evicted) = nextMetadata.prunedSessions()
                        nextMetadata = prunedMeta
                        for item in evicted {
                            let evKey = SessionPartitionKey(hostID: item.hostID, sessionID: Data(item.sessionID.utf8))
                            entryUpdates[evKey] = .deleted(sessionID: item.sessionID)
                            entriesChanged = true
                        }
                        didGlobalPrune = true
                    }

                case .deleteSessions(let hostID, let sessionIDs):
                    for id in sessionIDs {
                        let key = SessionPartitionKey(hostID: hostID, sessionID: Data(id.utf8))
                        if nextMetadata.entrySummary(hostID: hostID, sessionID: id) != nil
                            || pendingDiskEntries[key] != nil {
                            entriesChanged = true
                        }
                        nextMetadata.removeSessionAndDraft(hostID: hostID, sessionID: id)
                        entryUpdates[key] = .deleted(sessionID: id)
                    }
                    didGlobalPrune = true

                case .deleteHost(let hostID):
                    if nextMetadata.entrySummaries.contains(where: { $0.hostID == hostID }) {
                        entriesChanged = true
                    }
                    nextMetadata.removeHost(hostID)
                    deletedHostsInOp.insert(hostID)
                    didGlobalPrune = true

                case .general(let mutation):
                    let materialized = try materializeSnapshotForGeneralOnQueue(limit: currentLimit)
                    var working = materialized.snapshot
                    mutation(&working)
                    if permit?.key.draft == true,
                       working.drafts.count <= materialized.snapshot.drafts.count,
                       working.entries.count == materialized.snapshot.entries.count,
                       working.sessions.count == materialized.snapshot.sessions.count,
                       working.cursors.count == materialized.snapshot.cursors.count,
                       working.approvals.count == materialized.snapshot.approvals.count {
                        working.drafts = OfflineSessionCachePolicy.deduplicatedDrafts(working.drafts)
                    } else {
                        working = OfflineSessionCachePolicy.prunedSnapshot(working, offlineCacheLimit: currentLimit)
                        didGlobalPrune = true
                    }
                    let afterBySession = Self.groupEntriesBySession(working.entries)
                    var summaries: [OfflineSessionEntrySummary] = []
                    for (key, pair) in afterBySession {
                        let deduped = OfflineSessionCachePolicy.deduplicatedEntries(pair.entries)
                        if let summary = OfflineSessionEntrySummary.summarize(
                            hostID: key.hostID,
                            sessionID: pair.sessionID,
                            entries: deduped
                        ) {
                            summaries.append(summary)
                        }
                    }
                    summaries.sort {
                        OfflineSessionCachePolicy.sessionKey(hostID: $0.hostID, sessionID: $0.sessionId)
                            < OfflineSessionCachePolicy.sessionKey(hostID: $1.hostID, sessionID: $1.sessionId)
                    }
                    nextMetadata = OfflineSessionCacheMetadataSnapshot(
                        sessions: working.sessions,
                        cursors: working.cursors,
                        approvals: working.approvals,
                        drafts: working.drafts,
                        entrySummaries: summaries
                    )
                    let allKeys = Set(materialized.bySession.keys).union(afterBySession.keys)
                    for key in allKeys {
                        let before = materialized.bySession[key]
                        let afterPair = afterBySession[key]
                        let afterEntries = afterPair.map { OfflineSessionCachePolicy.deduplicatedEntries($0.entries) } ?? []
                        let beforeEntries = before?.entries ?? []
                        if afterEntries != beforeEntries {
                            entriesChanged = true
                            let sid = afterPair?.sessionID ?? before?.sessionID ?? String(decoding: key.sessionID, as: UTF8.self)
                            entryUpdates[key] = afterEntries.isEmpty
                                ? .deleted(sessionID: sid)
                                : .updated(sessionID: sid, entries: afterEntries)
                            if before?.matchesDisk == true {
                                baselineEntries[key] = beforeEntries
                            }
                        }
                    }
                }

                // Lazily persist projected turn IDs for any legacy migrated rows on the first commit.
                if !unprojectedTurnSessions.isEmpty, fileURL != nil {
                    for (key, sessionStr) in unprojectedTurnSessions {
                        if let hostID = key.hostID, deletedHostsInOp.contains(hostID) { continue }
                        if entryUpdates[key] != nil { continue }
                        guard nextMetadata.entrySummary(hostID: key.hostID, sessionID: sessionStr) != nil else { continue }
                        if let database {
                            let raw = try database.loadEntries(hostID: key.hostID, sessionID: sessionStr)
                            let projected = OfflineSessionCachePolicy.prunedEntries(raw, offlineCacheLimit: currentLimit)
                            if projected != raw {
                                entryUpdates[key] = projected.isEmpty
                                    ? .deleted(sessionID: sessionStr)
                                    : .updated(sessionID: sessionStr, entries: projected)
                                baselineEntries[key] = raw
                                nextMetadata.setEntrySummary(
                                    hostID: key.hostID,
                                    sessionID: sessionStr,
                                    summary: OfflineSessionEntrySummary.summarize(
                                        hostID: key.hostID,
                                        sessionID: sessionStr,
                                        entries: projected
                                    )
                                )
                                entriesChanged = true
                            }
                        }
                    }
                }
            } catch {
                guard valid() else {
                    completion(.superseded)
                    return
                }
                outcome = "failed"
                PILog.warn("Cache", "cache prepare failed op=\(operation.id) error=\(error.localizedDescription)")
                setFailure(error)
                completion(.failed(error))
                return
            }

#if DEBUG
            beforeCommitForTesting?()
            visitTestStage(.beforeCommit)
#endif
            guard valid() else {
                completion(.superseded)
                return
            }

            func recordAdvancedMetadata() {
                metadataSnapshot = nextMetadata
                snapshotRevision &+= 1
                if didGlobalPrune {
                    refreshKnownSessions(from: nextMetadata)
                    lastPrunedLimit = currentLimit
                } else if let incrementalScope {
                    switch incrementalScope {
                    case .singleSession(let hostID, let sessionID), .singleDraft(let hostID, let sessionID):
                        let key = SessionPartitionKey(hostID: hostID, sessionID: sessionID)
                        if sessionHasAnyRow(in: nextMetadata, hostID: hostID, sessionID: sessionID) {
                            knownSessionKeys.insert(key)
                        } else {
                            knownSessionKeys.remove(key)
                        }
                    case .general:
                        refreshKnownSessions(from: nextMetadata)
                    }
                } else {
                    refreshKnownSessions(from: nextMetadata)
                }
            }

            do {
#if DEBUG
                try beforeWriteForTesting?()
                visitTestStage(.beforeWrite)
#endif
                // Admission may change while the adapter is waiting for IO. Recheck
                // at the actual write boundary, after every potentially blocking hook.
                guard valid() else {
                    completion(.superseded)
                    return
                }

                let combinedDeletedHosts = pendingDeletedHosts.union(deletedHostsInOp)
                var mergedDiskEntries = pendingDiskEntries
                for hostID in combinedDeletedHosts {
                    mergedDiskEntries = mergedDiskEntries.filter { $0.key.hostID != hostID }
                }
                for (key, state) in entryUpdates {
                    if let hostID = key.hostID, combinedDeletedHosts.contains(hostID) { continue }
                    mergedDiskEntries[key] = state
                }

                var entryMutations: [OfflineSessionCacheSQLite.EntryMutation] = []
                entryMutations.reserveCapacity(mergedDiskEntries.count)
                for (key, state) in mergedDiskEntries {
                    let hadPendingDisk = pendingDiskEntries[key] != nil
                    switch state {
                    case .deleted(let sid):
                        entryMutations.append(.init(hostID: key.hostID, sessionID: sid, entries: nil))
                    case .updated(let sid, let entries):
                        entryMutations.append(.init(
                            hostID: key.hostID,
                            sessionID: sid,
                            entries: entries,
                            previousEntries: hadPendingDisk ? nil : baselineEntries[key]
                        ))
                    }
                }

                let needsWrite = nextMetadata != durableMetadata
                    || !entryMutations.isEmpty
                    || !combinedDeletedHosts.isEmpty
                if let fileURL, needsWrite {
                    guard let database else { throw CocoaError(.fileWriteUnknown) }
                    let statistics = try database.saveIncrementalChanges(
                        from: durableMetadata,
                        to: nextMetadata,
                        entryMutations: entryMutations,
                        deletedHosts: combinedDeletedHosts
                    )
                    writeStatistics = statistics
                    if statistics.transactionCount > 0 {
                        try? FileManager.default.removeItem(at: SessionCacheStore.legacyJSONURL(for: fileURL))
                    }
                }
                outcome = (writeStatistics.map { $0.transactionCount > 0 } ?? needsWrite) ? "committed" : "unchanged"
                // Advance immediately after SQL success, even if context changes
                // before UI publication. Future deltas must reflect actual disk.
                durableMetadata = nextMetadata
                pendingDiskEntries.removeAll()
                pendingDeletedHosts.removeAll()
                unprojectedTurnSessions.removeAll()
                recordAdvancedMetadata()
                if let permit { markApplied(permit) }

                let hadPendingMirror = !pendingMirrorEntries.isEmpty || !pendingMirrorDeletedHosts.isEmpty
                var mirrorUpdates = pendingMirrorEntries
                let mirrorDeletedHosts = pendingMirrorDeletedHosts.union(deletedHostsInOp)
                for hostID in mirrorDeletedHosts {
                    mirrorUpdates = mirrorUpdates.filter { $0.key.hostID != hostID }
                }
                for (key, state) in entryUpdates {
                    if let hostID = key.hostID, mirrorDeletedHosts.contains(hostID) { continue }
                    mirrorUpdates[key] = state
                }

                guard valid() else {
                    pendingMirrorEntries = mirrorUpdates
                    pendingMirrorDeletedHosts = mirrorDeletedHosts
                    lock.lock(); mirrorPublishPending = true; lock.unlock()
                    outcome = "superseded"
                    completion(.superseded)
                    return
                }
                setFailure(nil)
                let published = publish(
                    nextMetadata,
                    entryUpdates: mirrorUpdates,
                    deletedHosts: mirrorDeletedHosts,
                    entriesDirty: false,
                    markAllClean: true,
                    entriesChanged: entriesChanged || hadPendingMirror,
                    ready: true,
                    error: nil,
                    permit: permit,
                    baseRevision: baseRevision,
                    nextRevision: snapshotRevision,
                    updatedScope: incrementalScope
                )
                if published {
                    pendingMirrorEntries.removeAll()
                    pendingMirrorDeletedHosts.removeAll()
                } else {
                    pendingMirrorEntries = mirrorUpdates
                    pendingMirrorDeletedHosts = mirrorDeletedHosts
                    lock.lock(); mirrorPublishPending = true; lock.unlock()
                    outcome = "superseded"
                }
                completion(published ? .committed : .superseded)
            } catch {
                guard valid() else {
                    completion(.superseded)
                    return
                }
                // Keep the logical desired state. A failed deletion must stay
                // deleted in the mirror and in the next accepted mutation, so a
                // later successful write cannot resurrect what the caller removed.
                pendingDeletedHosts.formUnion(deletedHostsInOp)
                for hostID in pendingDeletedHosts {
                    pendingDiskEntries = pendingDiskEntries.filter { $0.key.hostID != hostID }
                }
                for (key, state) in entryUpdates {
                    if let hostID = key.hostID, pendingDeletedHosts.contains(hostID) { continue }
                    pendingDiskEntries[key] = state
                }
                recordAdvancedMetadata()
                if let permit { markApplied(permit) }
                outcome = "failed"
                PILog.warn("Cache", "cache write failed op=\(operation.id) error=\(error.localizedDescription)")
                setFailure(error)

                var mirrorUpdates = pendingMirrorEntries
                let mirrorDeletedHosts = pendingMirrorDeletedHosts.union(deletedHostsInOp)
                for hostID in mirrorDeletedHosts {
                    mirrorUpdates = mirrorUpdates.filter { $0.key.hostID != hostID }
                }
                for (key, state) in entryUpdates {
                    if let hostID = key.hostID, mirrorDeletedHosts.contains(hostID) { continue }
                    mirrorUpdates[key] = state
                }

                let published = publish(
                    nextMetadata,
                    entryUpdates: mirrorUpdates,
                    deletedHosts: mirrorDeletedHosts,
                    entriesDirty: true,
                    markAllClean: false,
                    entriesChanged: entriesChanged || !pendingMirrorEntries.isEmpty || !pendingMirrorDeletedHosts.isEmpty,
                    ready: true,
                    error: error.localizedDescription,
                    permit: permit,
                    baseRevision: baseRevision,
                    nextRevision: snapshotRevision,
                    updatedScope: incrementalScope
                )
                if published {
                    pendingMirrorEntries.removeAll()
                    pendingMirrorDeletedHosts.removeAll()
                } else {
                    pendingMirrorEntries = mirrorUpdates
                    pendingMirrorDeletedHosts = mirrorDeletedHosts
                    lock.lock(); mirrorPublishPending = true; lock.unlock()
                }
                completion(published ? .failed(error) : .superseded)
            }
            return
        }
        outcome = "failed"
        PILog.warn("Cache", "cache write failed op=\(operation.id) error=\(failure.localizedDescription)")
        completion(.failed(failure))
    }

    private func mergeMirrorUpdates(
        _ updates: [SessionPartitionKey: PendingEntryState],
        deletedHosts: Set<UUID>
    ) {
        pendingMirrorDeletedHosts.formUnion(deletedHosts)
        for hostID in pendingMirrorDeletedHosts {
            pendingMirrorEntries = pendingMirrorEntries.filter { $0.key.hostID != hostID }
        }
        for (key, state) in updates {
            if let hostID = key.hostID, pendingMirrorDeletedHosts.contains(hostID) { continue }
            pendingMirrorEntries[key] = state
        }
    }

    private static func groupEntriesBySession(
        _ entries: [OfflineSessionCacheEntry]
    ) -> [SessionPartitionKey: (sessionID: String, entries: [OfflineSessionCacheEntry])] {
        var result: [SessionPartitionKey: (sessionID: String, entries: [OfflineSessionCacheEntry])] = [:]
        for entry in entries {
            let key = SessionPartitionKey(hostID: entry.hostID, sessionID: Data(entry.sessionId.utf8))
            if var existing = result[key] {
                existing.entries.append(entry)
                result[key] = existing
            } else {
                result[key] = (entry.sessionId, [entry])
            }
        }
        return result
    }

    private func refreshKnownSessions(from value: OfflineSessionCacheMetadataSnapshot) {
        var keys = Set<SessionPartitionKey>()
        for session in value.sessions { keys.insert(.init(hostID: session.hostID, sessionID: Data(session.id.utf8))) }
        for summary in value.entrySummaries where summary.count > 0 {
            keys.insert(.init(hostID: summary.hostID, sessionID: Data(summary.sessionId.utf8)))
        }
        for cursor in value.cursors { keys.insert(.init(hostID: cursor.hostID, sessionID: Data(cursor.sessionId.utf8))) }
        for approval in value.approvals { keys.insert(.init(hostID: approval.hostID, sessionID: Data(approval.sessionId.utf8))) }
        for draft in value.drafts { keys.insert(.init(hostID: draft.hostID, sessionID: Data(draft.sessionId.utf8))) }
        knownSessionKeys = keys
    }

    private func sessionHasAnyRow(
        in value: OfflineSessionCacheMetadataSnapshot,
        hostID: UUID,
        sessionID: Data
    ) -> Bool {
        value.entrySummaries.contains { $0.hostID == hostID && Data($0.sessionId.utf8) == sessionID && $0.count > 0 }
            || value.sessions.contains { $0.hostID == hostID && Data($0.id.utf8) == sessionID }
            || value.cursors.contains { $0.hostID == hostID && Data($0.sessionId.utf8) == sessionID }
            || value.approvals.contains { $0.hostID == hostID && Data($0.sessionId.utf8) == sessionID }
            || value.drafts.contains { $0.hostID == hostID && Data($0.sessionId.utf8) == sessionID }
    }

    private func currentLoadError() -> String? {
        lock.lock(); defer { lock.unlock() }
        return status.error
    }

    private func currentFailure() -> Error? {
        lock.lock(); defer { lock.unlock() }
        return failureState
    }

    private func setFailure(_ error: Error?) {
        lock.lock(); failureState = error; lock.unlock()
    }

    private func finishAdmission(_ permit: Permit) {
        lock.lock(); defer { lock.unlock() }
        removeLiveOrderLocked(permit)
    }

    /// Records that this order reached the apply path (committed, or failed
    /// after the desired snapshot was updated). The floor outlives the live
    /// admission so a later abandon of a newer permit cannot reopen it.
    private func markApplied(_ permit: Permit) {
        lock.lock(); defer { lock.unlock() }
        if permit.order > (appliedOrders[permit.key] ?? 0) {
            appliedOrders[permit.key] = permit.order
        }
    }

    /// Caller must hold `lock`.
    private func removeLiveOrderLocked(_ permit: Permit) {
        liveOrders[permit.key]?.removeValue(forKey: permit.order)
        if liveOrders[permit.key]?.isEmpty == true {
            liveOrders.removeValue(forKey: permit.key)
        }
    }

    /// Caller must hold `lock`.
    private func removeLatestOrders(hostID: UUID, sessionIDs: Set<Data>?) {
        func preserves(_ key: EntityKey) -> Bool {
            key.hostID != hostID || sessionIDs?.contains(key.sessionID) == false
        }
        liveOrders = liveOrders.filter { preserves($0.key) }
        appliedOrders = appliedOrders.filter { preserves($0.key) }
    }

    @discardableResult
    private func publish(
        _ value: OfflineSessionCacheMetadataSnapshot,
        entryUpdates: [SessionPartitionKey: PendingEntryState],
        deletedHosts: Set<UUID> = [],
        entriesDirty: Bool,
        markAllClean: Bool = false,
        entriesChanged: Bool,
        ready: Bool,
        error: String?,
        onlyIfPendingEquals expectedPending: Int? = nil,
        permit: Permit? = nil,
        baseRevision: UInt64? = nil,
        nextRevision: UInt64? = nil,
        updatedScope: MutationScope? = nil
    ) -> Bool {
        // Compare outside the short admission lock. Identical values do not
        // rebuild metadata indexes or notify SwiftUI a second time.
        lock.lock()
        let previous = mirroredMetadata
        let previousStatus = status
        let previousIndex = metadataByHost
        let previousIDs = idsByHost
        let currentMirrorRevision = mirrorRevision
        lock.unlock()

        if previous == value && !entriesChanged && previousStatus.ready == ready && previousStatus.error == error {
            let readyCallbacks: [CheckedContinuation<Void, Never>]
            lock.lock()
            if let permit, !validLocked(permit) {
                lock.unlock()
                return false
            }
            if let expectedPending, pendingOperations != expectedPending {
                lock.unlock()
                return false
            }
            if markAllClean {
                entriesLRU.markAllClean()
            }
            mirrorRevision = nextRevision ?? snapshotRevision
            mirrorPublishPending = false
            readyCallbacks = ready ? drainReadyWaitersLocked() : []
            lock.unlock()
            for waiter in readyCallbacks { waiter.resume() }
            return true
        }

        // Build lightweight metadata lookup indexes on the worker, never on MainActor.
        let indexed: [UUID: [Data: SessionMetadataMirror]]
        let ids: [UUID: [String]]
        if previousStatus.ready, let baseRevision, baseRevision == currentMirrorRevision, let updatedScope {
            switch updatedScope {
            case .singleDraft(let targetHostID, let targetSessionID):
                var nextIndexed = previousIndex
                var nextIDs = previousIDs
                let matchingDraft = value.drafts
                    .filter { $0.hostID == targetHostID && Data($0.sessionId.utf8) == targetSessionID }
                    .max { $0.updatedAt < $1.updatedAt }
                var cached = nextIndexed[targetHostID]?[targetSessionID]
                if let matchingDraft {
                    if cached == nil {
                        cached = SessionMetadataMirror(cursor: nil, approvals: [], draft: matchingDraft, hasEntries: false)
                    } else {
                        cached?.draft = matchingDraft
                    }
                } else {
                    cached?.draft = nil
                    if let current = cached, !current.hasEntries, current.cursor == nil, current.approvals.isEmpty {
                        cached = nil
                    }
                }
                if let cached {
                    nextIndexed[targetHostID, default: [:]][targetSessionID] = cached
                } else {
                    nextIndexed[targetHostID]?.removeValue(forKey: targetSessionID)
                    if nextIndexed[targetHostID]?.isEmpty == true { nextIndexed.removeValue(forKey: targetHostID) }
                }
                let hostIDs = value.sessionIDs(hostID: targetHostID)
                if hostIDs.isEmpty { nextIDs.removeValue(forKey: targetHostID) }
                else { nextIDs[targetHostID] = hostIDs }
                indexed = nextIndexed
                ids = nextIDs

            case .singleSession(let targetHostID, let targetSessionID):
                var nextIndexed = previousIndex
                var nextIDs = previousIDs
                let hasEntries = value.entrySummaries.contains {
                    $0.hostID == targetHostID && Data($0.sessionId.utf8) == targetSessionID && $0.count > 0
                }
                let matchingCursor = value.cursors
                    .filter { $0.hostID == targetHostID && Data($0.sessionId.utf8) == targetSessionID }
                    .max { lhs, rhs in
                        if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt < rhs.updatedAt }
                        return lhs.sequence < rhs.sequence
                    }
                let matchingApprovals = OfflineSessionCachePolicy.deduplicatedApprovals(
                    value.approvals.filter { $0.hostID == targetHostID && Data($0.sessionId.utf8) == targetSessionID }
                ).sorted {
                    if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
                    if $0.id != $1.id { return $0.id < $1.id }
                    return $0.id.utf8.lexicographicallyPrecedes($1.id.utf8)
                }
                let matchingDraft = nextIndexed[targetHostID]?[targetSessionID]?.draft
                    ?? value.drafts
                        .filter { $0.hostID == targetHostID && Data($0.sessionId.utf8) == targetSessionID }
                        .max { $0.updatedAt < $1.updatedAt }
                if hasEntries || matchingCursor != nil || !matchingApprovals.isEmpty || matchingDraft != nil {
                    nextIndexed[targetHostID, default: [:]][targetSessionID] = SessionMetadataMirror(
                        cursor: matchingCursor,
                        approvals: matchingApprovals,
                        draft: matchingDraft,
                        hasEntries: hasEntries
                    )
                } else {
                    nextIndexed[targetHostID]?.removeValue(forKey: targetSessionID)
                    if nextIndexed[targetHostID]?.isEmpty == true { nextIndexed.removeValue(forKey: targetHostID) }
                }
                let hostIDs = value.sessionIDs(hostID: targetHostID)
                if hostIDs.isEmpty { nextIDs.removeValue(forKey: targetHostID) }
                else { nextIDs[targetHostID] = hostIDs }
                indexed = nextIndexed
                ids = nextIDs

            case .general:
                (indexed, ids) = Self.buildFullMetadataIndexes(value: value)
            }
        } else {
            (indexed, ids) = Self.buildFullMetadataIndexes(value: value)
        }

#if DEBUG
        if permit != nil { visitTestStage(.beforePublish) }
#endif
        lock.lock()
        if let permit, !validLocked(permit) {
            lock.unlock()
            return false
        }
        if let expectedPending, pendingOperations != expectedPending {
            lock.unlock()
            return false
        }
        for hostID in deletedHosts {
            entriesLRU.removeHost(hostID)
        }
        for (key, update) in entryUpdates {
            switch update {
            case .deleted:
                entriesLRU.remove(key)
            case .updated(let sid, let entries):
                entriesLRU.set(
                    key,
                    hostID: key.hostID,
                    sessionID: sid,
                    entries: entries,
                    dirty: entriesDirty,
                    matchesDisk: !entriesDirty
                )
            }
        }
        if markAllClean {
            entriesLRU.markAllClean()
        }
        let next = Status(ready: ready, error: error, revision: status.revision &+ 1)
        mirroredMetadata = value
        mirrorRevision = nextRevision ?? snapshotRevision
        metadataByHost = indexed
        idsByHost = ids
        status = next
        mirrorPublishPending = false
        let callbacks = Array(observers.values)
        let readyCallbacks = ready ? drainReadyWaitersLocked() : []
        lock.unlock()
        for callback in callbacks { callback(next) }
        for waiter in readyCallbacks { waiter.resume() }
        return true
    }

    private static func buildFullMetadataIndexes(
        value: OfflineSessionCacheMetadataSnapshot
    ) -> ([UUID: [Data: SessionMetadataMirror]], [UUID: [String]]) {
        var hosts = Set(
            value.sessions.compactMap(\.hostID)
                + value.cursors.compactMap(\.hostID)
                + value.approvals.compactMap(\.hostID)
                + value.drafts.compactMap(\.hostID)
        )
        hosts.formUnion(value.entrySummaries.filter { $0.count > 0 }.compactMap(\.hostID))

        var entryKeys = Set<SessionPartitionKey>()
        for summary in value.entrySummaries where summary.count > 0 {
            entryKeys.insert(.init(hostID: summary.hostID, sessionID: Data(summary.sessionId.utf8)))
        }

        var indexed: [UUID: [Data: SessionMetadataMirror]] = [:]
        var ids: [UUID: [String]] = [:]
        for host in hosts {
            let hostSessionIDs = value.sessionIDs(hostID: host)
            ids[host] = hostSessionIDs
            for id in hostSessionIDs {
                let key = Data(id.utf8)
                let hasEntries = entryKeys.contains(.init(hostID: host, sessionID: key))
                let cursor = value.cachedCursor(hostID: host, sessionID: id)
                let approvals = value.cachedApprovals(hostID: host, sessionID: id)
                let draft = value.cachedDraft(hostID: host, sessionID: id)
                if hasEntries || cursor != nil || !approvals.isEmpty || draft != nil {
                    indexed[host, default: [:]][key] = SessionMetadataMirror(
                        cursor: cursor,
                        approvals: approvals,
                        draft: draft,
                        hasEntries: hasEntries
                    )
                }
            }
        }
        return (indexed, ids)
    }

    /// Caller must hold `lock`.
    private func drainReadyWaitersLocked() -> [CheckedContinuation<Void, Never>] {
        guard !readyWaiters.isEmpty else { return [] }
        let waiters = Array(readyWaiters.values)
        readyWaiters.removeAll()
        return waiters
    }
}
