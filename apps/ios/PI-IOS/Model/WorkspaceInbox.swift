import Foundation
import Observation
import PIiOSCore
import PIiOSNet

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
        guard let previous, binding == previous.binding else { return nil }
        return snapshot.items.first { item in
            let before = previous.snapshot.items.first { $0.id == item.id && $0.projectId == item.projectId }
            if item.status == "draft" {
                return item.routine && before == nil && Double(item.createdAt) > previous.date.timeIntervalSince1970 * 1_000
            }
            guard ["planned", "approval", "budget", "conflict", "paused", "uncertain", "failed", "completed", "accepted"].contains(item.status) else { return false }
            guard let before else { return Double(item.createdAt) > previous.date.timeIntervalSince1970 * 1_000 }
            return before.status != item.status || before.taskRevision != item.taskRevision || before.attempt != item.attempt
        }
    }
}

/// All writes and removal are ordered. Only encrypted, strictly typed metadata reaches the cache.
private enum WorkspaceSummaryCache {
    static let queue = DispatchQueue(label: "dev.piios.workspace-summary", qos: .utility)
    static func key(_ id: UUID) -> String { "workspace.summary.v1." + id.uuidString }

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
        queue.async { UserDefaults.standard.removeObject(forKey: key(hostID)) }
    }
}

@Observable @MainActor
final class WorkspaceInbox {
    private var last: WorkspaceSummary?
    @ObservationIgnored var filterForDisplay: (WorkspaceSummary) -> WorkspaceSummary? = { _ in nil }
    var visible: WorkspaceSummary? { last.flatMap(filterForDisplay) }
    @ObservationIgnored private var load: Task<Void, Never>?
    @ObservationIgnored private var sync: Task<Void, Never>?
    @ObservationIgnored private var binding: TaskBinding?
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var generation = UUID()

    func select(_ next: TaskBinding?) {
        guard binding != next else { return }
        generation = UUID()
        binding = next
        last = nil
        sync?.cancel()
        sync = nil
        load?.cancel()
        guard let next else { return }
        load = Task { [weak self] in
            let snapshot = await WorkspaceSummaryCache.load(next)
            guard !Task.isCancelled, self?.binding == next, self?.last == nil else { return }
            self?.last = snapshot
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
                    guard !Task.isCancelled, generation == stamp, current == connection.currentConnectionGeneration,
                          connection.onlineTaskBinding == binding, connection.activeClient === client else { continue }
                    let changed = last?.snapshot != items
                    guard changed || (last?.date.timeIntervalSinceNow ?? 0) < -60 else { continue }
                    let snapshot = WorkspaceSummary(binding: binding, date: Date(), snapshot: items)
                    let change = changed ? filterForDisplay(snapshot)?.notice(comparedTo: last) : nil
                    last = snapshot
                    WorkspaceSummaryCache.write(snapshot)
                    if let change {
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
