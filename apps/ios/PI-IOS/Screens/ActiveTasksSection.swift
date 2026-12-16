import SwiftUI
import PIiOSCore

struct ActiveTaskRow: Identifiable {
    let session: RACPSessionSummary
    let status: SessionStatusDisplay
    let project: String
    var id: Data { Data(session.id.utf8) }
}

extension AppModel {
    func activeTasks(hostID: UUID) -> [ActiveTaskRow] {
        guard currentHost?.id == hostID, connection.currentCatalogHostID == hostID,
              connection.state.isOnline else { return [] }
        var pending: [ActiveTaskRow] = []
        var running: [ActiveTaskRow] = []
        var queued: [ActiveTaskRow] = []
        for session in connection.sessions {
            let status = connection.sessionListStatus(session)
            guard status != .idle, status != .offline,
                  let binding = sessionBinding(hostID: hostID, sessionID: session.id),
                  !binding.isArchived, !binding.isDeleted else { continue }
            let project = session.projectId.flatMap { projectBinding(hostID: hostID, projectID: $0) }
            guard project?.isDeleted != true, project?.isArchived != true else { continue }
            let row = ActiveTaskRow(session: session, status: status, project: project?.name ?? "未归类")
            switch status {
            case .pending: pending.append(row)
            case .running: running.append(row)
            case .queued: queued.append(row)
            case .idle, .offline: break
            }
        }
        return pending + running + queued
    }
}

struct ActiveTasksSection: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var connection: ConnectionModel
    @State private var expanded = false
    let hostID: UUID

    var body: some View {
        let tasks = model.activeTasks(hostID: hostID)
        if !tasks.isEmpty {
            let shown = tasks.prefix(expanded ? tasks.count : 3)
            PIGroup("任务中心 · \(tasks.count)") {
                ForEach(shown) { row in
                    PIListRow(
                        title: model.sessionDisplayTitle(for: row.session, hostID: hostID),
                        subtitle: row.project, value: row.status.text,
                        icon: row.status == .pending ? "hand.raised" : row.status == .running ? "play.circle" : "clock",
                        iconTint: row.status == .pending ? PIColor.warning : PIColor.text2,
                        isEnabled: !connection.sessionActionInFlight, showsChevron: true,
                        showsDivider: tasks.count > 3 || row.id != shown.last?.id,
                        action: {
                            guard model.currentHost?.id == hostID else { return }
                            model.openCatalogSession(row.session, source: "tasks")
                        }
                    )
                    .accessibilityIdentifier("tasks.open.\(row.session.id)")
                }
                if tasks.count > 3 {
                    PIListRow(title: expanded ? "收起" : "查看全部任务", showsDivider: false) { expanded.toggle() }
                }
            }
        }
    }
}
