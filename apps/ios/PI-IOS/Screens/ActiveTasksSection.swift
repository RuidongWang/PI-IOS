import SwiftUI
import PIiOSCore

struct ActiveTaskRow: Identifiable {
    let session: RACPSessionSummary
    let status: SessionStatusDisplay
    let project: String
    var id: Data { Data(session.id.utf8) }
}

extension AppModel {
    func taskIsVisible(_ session: RACPSessionSummary, hostID: UUID) -> Bool {
        guard let binding = sessionBinding(hostID: hostID, sessionID: session.id),
              !binding.isArchived, !binding.isDeleted else { return false }
        let project = session.projectId.flatMap { projectBinding(hostID: hostID, projectID: $0) }
        return project?.isDeleted != true && project?.isArchived != true
    }

    func activeTasks(hostID: UUID) -> [ActiveTaskRow] {
        guard currentHost?.id == hostID, connection.currentCatalogHostID == hostID,
              connection.state.isOnline else { return [] }
        var pending: [ActiveTaskRow] = []
        var running: [ActiveTaskRow] = []
        var queued: [ActiveTaskRow] = []
        for session in connection.sessions {
            let status = connection.sessionListStatus(session)
            guard status != .idle, status != .offline, taskIsVisible(session, hostID: hostID) else { continue }
            let project = session.projectId.flatMap { projectBinding(hostID: hostID, projectID: $0) }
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
    @State private var showingTasks = false
    let hostID: UUID?

    private var emptyText: String {
        guard hostID != nil else { return "添加服务器后可查看任务" }
        guard connection.state.isOnline else { return "连接服务器后可查看任务" }
        if connection.isRefreshingCatalog { return "正在同步任务…" }
        if connection.catalogError != nil { return "任务状态未同步" }
        guard connection.currentCatalogHostID == hostID, connection.hasLoadedCatalog else { return "正在同步任务…" }
        return "暂无运行中的任务"
    }

    var body: some View {
        let tasks = hostID.map { model.activeTasks(hostID: $0) } ?? []
        PIGroup {
            PIListRow(
                title: "任务中心", subtitle: tasks.isEmpty ? emptyText : nil,
                value: tasks.isEmpty ? nil : "\(tasks.count) 项活跃",
                icon: "checklist", showsChevron: true, showsDivider: !tasks.isEmpty
            ) { showingTasks = true }
            .accessibilityIdentifier("tasks.center")
            activeRows(tasks.prefix(3), preview: true, dividerAfterLast: tasks.count > 3)
            if tasks.count > 3 {
                PIListRow(title: "查看全部任务", showsChevron: true, showsDivider: false) { showingTasks = true }
            }
        }
        .sheet(isPresented: $showingTasks) {
            NavigationStack {
                SettingsPage(title: "任务中心") {
                    PIGroup("当前任务") {
                        if tasks.isEmpty {
                            PIListRow(title: emptyText, isReadOnly: true, showsDivider: false)
                        } else {
                            activeRows(tasks[...], preview: false, dividerAfterLast: false)
                        }
                    }
                    if let hostID { recentTasks(hostID: hostID) }
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { showingTasks = false }
                    }
                }
            }
        }
    }

    private func activeRows(_ rows: ArraySlice<ActiveTaskRow>, preview: Bool, dividerAfterLast: Bool) -> some View {
        ForEach(rows) { row in
            PIListRow(
                title: model.sessionDisplayTitle(for: row.session, hostID: hostID),
                subtitle: row.project, value: row.status.text,
                icon: row.status == .pending ? "hand.raised" : row.status == .running ? "play.circle" : "clock",
                iconTint: row.status == .pending ? PIColor.warning : PIColor.text2,
                isEnabled: !connection.sessionActionInFlight, showsChevron: true,
                showsDivider: dividerAfterLast || row.id != rows.last?.id
            ) { open(row.session) }
            .accessibilityIdentifier(preview ? "tasks.open.\(row.session.id)" : "tasks.center.open.\(row.session.id)")
        }
    }

    private func recentTasks(hostID: UUID) -> some View {
        let records = connection.catalog.recentTasks.filter { record in
            guard record.hostID == hostID, connection.currentCatalogHostID == hostID,
                  let session = connection.catalog.session(for: record.sessionID) else { return false }
            return model.taskIsVisible(session, hostID: hostID)
        }
        return PIGroup("本次打开 App 后收到的任务结果") {
            if records.isEmpty {
                PIListRow(title: "暂无已完成或失败的任务", isReadOnly: true, showsDivider: false)
            }
            ForEach(records) { record in
                if let session = connection.catalog.session(for: record.sessionID) {
                    PIListRow(
                        title: model.sessionDisplayTitle(for: session, hostID: hostID),
                        subtitle: record.settledAt?.formatted(date: .abbreviated, time: .shortened),
                        value: record.outcome.rawValue,
                        icon: record.outcome == .completed ? "checkmark.circle" : "exclamationmark.circle",
                        iconTint: record.outcome == .completed ? PIColor.success : PIColor.danger,
                        isEnabled: connection.state.isOnline && !connection.sessionActionInFlight,
                        showsChevron: connection.state.isOnline, showsDivider: record.id != records.last?.id
                    ) { open(session) }
                }
            }
        }
    }

    private func open(_ session: RACPSessionSummary) {
        guard let hostID, model.currentHost?.id == hostID, connection.currentCatalogHostID == hostID,
              connection.state.isOnline, !connection.sessionActionInFlight,
              let current = connection.catalog.session(for: session.id),
              model.taskIsVisible(current, hostID: hostID) else { return }
        showingTasks = false
        model.openCatalogSession(current, source: "tasks")
    }
}
