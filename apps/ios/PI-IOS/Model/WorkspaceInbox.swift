import Foundation
import Observation
import PIiOSCore

struct WorkspaceSummary: Codable, Sendable {
    let binding: TaskBinding
    let date: Date
    let snapshot: WorkspaceInboxSnapshot

    func visible(to binding: TaskBinding?, on hostID: UUID?, projects: Set<String>?, locallyHidden: (String) -> Bool) -> Self? {
        guard self.binding == binding, self.binding.hostID == hostID else { return nil }
        let filtered = snapshot.filteringProjects { id in
            (projects?.contains(id) ?? true) && !locallyHidden(id)
        }
        return Self(binding: self.binding, date: date, snapshot: filtered)
    }

    /// No alert on first connection, progress updates, budget changes or replay.
    func notice(comparedTo previous: Self?) -> WorkspaceInboxSnapshot.Item? {
        notices(comparedTo: previous).first
    }

    func notices(comparedTo previous: Self?, remoteEnabled: Bool = false) -> [WorkspaceInboxSnapshot.Item] {
        guard let previous, binding == previous.binding else { return [] }
        var includedTeamUpdate = false
        return snapshot.items.filter { item in
            let before = previous.snapshot.items.first { $0.id == item.id && $0.projectId == item.projectId }
            if item.notifyOnResult != nil || item.resultTopicId != nil {
                guard item.notifyOnResult == true, item.resultTopicId != nil, !remoteEnabled,
                      item.status == "completed" || item.status == "failed" else { return false }
                if let before { return before.status != item.status || before.resultTopicId == nil }
                let cutoff = previous.snapshot.observedAt.map(Double.init) ?? previous.date.timeIntervalSince1970 * 1_000
                return Double(item.resultAt ?? item.createdAt) >= cutoff
            }
            guard !includedTeamUpdate else { return false }
            let changed: Bool
            if item.status == "draft" {
                changed = item.routine && before == nil && Double(item.createdAt) > previous.date.timeIntervalSince1970 * 1_000
            } else {
                guard ["planned", "approval", "budget", "conflict", "paused", "uncertain", "failed", "completed", "accepted"].contains(item.status) else { return false }
                if let before {
                    changed = before.status != item.status || before.taskRevision != item.taskRevision || before.attempt != item.attempt
                } else {
                    changed = Double(item.createdAt) > previous.date.timeIntervalSince1970 * 1_000
                }
            }
            if changed { includedTeamUpdate = true }
            return changed
        }
    }
}

struct WorkspaceOfflineGoalCacheEntry: Codable, Equatable, Sendable {
    let binding: TaskBinding
    var goalsByProject: [String: [String: String]]
}

/// All writes and removal are ordered. Only encrypted, strictly typed metadata reaches the cache.
enum WorkspaceSummaryCache {
    static let queue = DispatchQueue(label: "dev.piios.workspace-summary", qos: .utility)
    static func key(_ id: UUID) -> String { "workspace.summary.v1." + id.uuidString }
    static func goalsKey(_ id: UUID) -> String { "workspace.goals.v1." + id.uuidString }

    static func load(_ binding: TaskBinding) async -> WorkspaceSummary? {
        await withCheckedContinuation { reply in
            queue.async {
                guard let data = UserDefaults.standard.string(forKey: key(binding.hostID)), data.hasPrefix("enc:v1:"),
                      let json = OfflineCacheCipher.openOrNil(data),
                      let summary = try? JSONDecoder().decode(WorkspaceSummary.self, from: Data(json.utf8)),
                      summary.binding == binding else { reply.resume(returning: nil); return }
                reply.resume(returning: summary)
            }
        }
    }
    static func write(_ summary: WorkspaceSummary) {
        queue.async {
            guard let data = try? JSONEncoder().encode(summary),
                  let sealed = try? OfflineCacheCipher.seal(String(decoding: data, as: UTF8.self)) else { return }
            UserDefaults.standard.set(sealed, forKey: key(summary.binding.hostID))
        }
    }
    static func remove(_ hostID: UUID) {
        queue.async {
            UserDefaults.standard.removeObject(forKey: key(hostID))
            UserDefaults.standard.removeObject(forKey: goalsKey(hostID))
        }
    }

    static func loadGoals(_ binding: TaskBinding) async -> [String: [String: String]] {
        await withCheckedContinuation { reply in
            queue.async {
                guard let data = UserDefaults.standard.string(forKey: goalsKey(binding.hostID)), data.hasPrefix("enc:v1:"),
                      let json = OfflineCacheCipher.openOrNil(data),
                      let entry = try? JSONDecoder().decode(WorkspaceOfflineGoalCacheEntry.self, from: Data(json.utf8)),
                      entry.binding == binding else { reply.resume(returning: [:]); return }
                reply.resume(returning: entry.goalsByProject)
            }
        }
    }

    static func writeGoals(_ entry: WorkspaceOfflineGoalCacheEntry) {
        queue.async {
            guard let data = try? JSONEncoder().encode(entry),
                  let sealed = try? OfflineCacheCipher.seal(String(decoding: data, as: UTF8.self)) else { return }
            UserDefaults.standard.set(sealed, forKey: goalsKey(entry.binding.hostID))
        }
    }

    static func flush() async {
        await withCheckedContinuation { (reply: CheckedContinuation<Void, Never>) in
            queue.async { reply.resume() }
        }
    }
}

@Observable @MainActor
final class WorkspaceInbox {
    private var last: WorkspaceSummary?
    private(set) var cachedGoals: [String: [String: String]] = [:]
    @ObservationIgnored var filterForDisplay: (WorkspaceSummary) -> WorkspaceSummary? = { _ in nil }
    var visible: WorkspaceSummary? { last.flatMap(filterForDisplay) }
    @ObservationIgnored private var load: Task<Void, Never>?
    @ObservationIgnored private var sync: Task<Void, Never>?
    @ObservationIgnored private var binding: TaskBinding?
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var generation = UUID()

    func goalTitle(projectID: String, runID: String) -> String? {
        cachedGoals[projectID]?[runID]
    }

    func recordGoals(from board: WorkspaceBoard, binding: TaskBinding?) {
        guard !board.projectId.isEmpty, let binding, self.binding == binding else { return }
        var projectGoals: [String: String] = [:]
        for run in board.runs.prefix(200) {
            let trimmed = run.goal.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                projectGoals[run.id] = String(trimmed.prefix(160))
            }
        }
        guard cachedGoals[board.projectId] != projectGoals else { return }
        if projectGoals.isEmpty {
            cachedGoals.removeValue(forKey: board.projectId)
        } else {
            cachedGoals[board.projectId] = projectGoals
        }
        WorkspaceSummaryCache.writeGoals(
            WorkspaceOfflineGoalCacheEntry(binding: binding, goalsByProject: cachedGoals)
        )
    }

    func select(_ next: TaskBinding?) {
        guard binding != next else { return }
        generation = UUID()
        binding = next
        last = nil
        cachedGoals = [:]
        sync?.cancel()
        sync = nil
        load?.cancel()
        guard let next else { return }
        load = Task { [weak self] in
            async let snapshot = WorkspaceSummaryCache.load(next)
            async let goals = WorkspaceSummaryCache.loadGoals(next)
            let (loadedSnapshot, loadedGoals) = await (snapshot, goals)
            guard !Task.isCancelled, let self, self.binding == next else { return }
            if self.last == nil { self.last = loadedSnapshot }
            if !loadedGoals.isEmpty {
                var merged = loadedGoals
                for (projectID, runs) in self.cachedGoals {
                    merged[projectID] = runs
                }
                self.cachedGoals = merged
            }
        }
    }
    func clear(_ id: UUID) {
        if binding?.hostID == id { select(nil) }
        WorkspaceSummaryCache.remove(id)
    }
    func refresh(_ connection: ConnectionModel) {
        guard let binding, connection.onlineTaskBinding == binding, connection.info?.supports(.workspace) == true else { return }
        dirty = true
        guard sync == nil else { return }
        let stamp = generation
        sync = Task { [weak connection, weak self] in
            guard let self else { return }
            defer { if generation == stamp { sync = nil } }
            await load?.value
            while !Task.isCancelled, generation == stamp, dirty {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let connection, connection.onlineTaskBinding == binding, let client = connection.activeClient,
                      connection.info?.supports(.workspace) == true else { return }
                dirty = false
                let current = connection.currentConnectionGeneration
                do {
                    let items = try await client.workspaceInbox()
                    // On reconnect the local inbox can arrive before the Bark preference.
                    if items.items.contains(where: { $0.resultTopicId != nil && $0.notifyOnResult == true }) {
                        await connection.tasks.initialReminderRefresh?.value
                    }
                    guard !Task.isCancelled, generation == stamp, current == connection.currentConnectionGeneration,
                          connection.onlineTaskBinding == binding, connection.activeClient === client else { continue }
                    let changed = last?.snapshot.items != items.items || last?.snapshot.truncated != items.truncated ||
                        (last?.snapshot.observedAt == nil && items.observedAt != nil)
                    guard changed || (last?.date.timeIntervalSinceNow ?? 0) < -60 else { continue }
                    let snapshot = WorkspaceSummary(binding: binding, date: Date(), snapshot: items)
                    let changes = changed ? filterForDisplay(snapshot)?.notices(comparedTo: last,
                        remoteEnabled: connection.tasks.reminders?.enabled == true) ?? [] : []
                    last = snapshot
                    WorkspaceSummaryCache.write(snapshot)
                    for change in changes {
                        guard generation == stamp, connection.onlineTaskBinding == binding else { return }
                        await LocalNotificationCoordinator.shared.notifyWorkspace(change, binding: binding)
                    }
                } catch {
                    if case RACPClientError.server(.unauthorized, _) = error, generation == stamp,
                       current == connection.currentConnectionGeneration, connection.onlineTaskBinding == binding {
                        connection.resetTaskBinding(binding.hostID)
                    }
                }
            }
        }
    }
}
