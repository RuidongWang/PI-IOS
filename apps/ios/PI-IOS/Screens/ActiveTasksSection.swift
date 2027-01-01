import SwiftUI
import PIiOSCore

struct TaskSheet: Identifiable {
    let id = UUID()
    let hostID: UUID?
    var binding: TaskBinding?
    var turnID: String?
}

struct ActiveTaskRow: Identifiable {
    let session: RACPSessionSummary
    let status: SessionStatusDisplay
    let project: String
    var id: Data { Data(session.id.utf8) }
}

extension SessionStatusDisplay {
    var sessionIcon: String {
        switch self {
        case .pending: "hand.raised.fill"
        case .running: "bolt.fill"
        case .queued: "clock"
        case .offline: "wifi.slash"
        case .idle: "bubble.left"
        }
    }

    var activityTint: Color? {
        switch self {
        case .pending, .queued: PIColor.warning
        case .running: PIColor.success
        case .offline, .idle: nil
        }
    }
}

/// 工作台与任务中心展示同一会话时，使用相同的状态、图标和项目名。
struct ActiveTaskList: View {
    @Environment(AppModel.self) private var model
    let rows: [ActiveTaskRow]
    let hostID: UUID?
    let identifier: String
    var isEnabled = true
    let open: (RACPSessionSummary) -> Void

    var body: some View {
        ForEach(rows) { row in
            PIListRow(
                title: model.sessionDisplayTitle(for: row.session, hostID: hostID),
                subtitle: row.project, value: row.status.text,
                icon: row.status.sessionIcon, iconTint: row.status.activityTint ?? PIColor.text2,
                isEnabled: isEnabled, showsChevron: true, showsDivider: row.id != rows.last?.id
            ) { open(row.session) }
            .accessibilityIdentifier("\(identifier).\(row.session.id)")
        }
    }
}

extension AppModel {
    var pendingTaskCount: Int {
        pendingTaskCount(excluding: nil)
    }

    func pendingTaskCount(excluding sessionID: String?) -> Int {
        guard let hostID = currentHost?.id, connection.currentCatalogHostID == hostID else { return 0 }
        if let index = connection.tasks.index, index.binding.hostID == hostID,
           !connection.state.isOnline || connection.supportsTaskHistory, index.lastSync != nil || !index.submissions.isEmpty {
            return index.submissions.count + index.turns.filter { $0.needsDecision && $0.sessionId != sessionID }.count
        }
        return activeTasks(hostID: hostID).filter { $0.status == .pending && $0.session.id != sessionID }.count
    }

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

struct TaskCenterButton: View {
    @Environment(AppModel.self) private var model
    @Environment(ConnectionModel.self) private var connection
    var onlyPending = false
    var excludingSessionID: String?

    var body: some View {
        let count = model.pendingTaskCount(excluding: excludingSessionID)
        if !onlyPending || (connection.state.isOnline && count > 0) {
            Button { model.navigation.taskSheet = TaskSheet(hostID: model.currentHost?.id) } label: {
                Image(systemName: "checklist")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(PIColor.text)
                    .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                    .overlay(alignment: .topTrailing) {
                        if count > 0 {
                            Text(count > 99 ? "99+" : "\(count)")
                                .font(PIFont.metaSmall.weight(.bold))
                                .monospacedDigit()
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundStyle(PIColor.onAccent)
                                .padding(.horizontal, 5)
                                .frame(minHeight: 18)
                                .background(PIColor.accent, in: Capsule())
                        }
                    }
            }
            .accessibilityLabel("任务中心")
            .accessibilityValue(count == 0 ? "" : "\(count) 项待处理")
            .accessibilityIdentifier("tasks.center")
        }
    }
}

struct ActiveTasksSection: View {
    @Environment(AppModel.self) private var model
    @Environment(ConnectionModel.self) private var connection
    let hostID: UUID?

    private var history: TaskIndex? {
        guard let index = connection.tasks.index, index.binding.hostID == hostID,
              !connection.state.isOnline || connection.supportsTaskHistory,
              index.lastSync != nil || !index.turns.isEmpty || !index.submissions.isEmpty else { return nil }
        return index
    }

    private var emptyText: String {
        guard hostID != nil else { return "添加服务器后可查看任务" }
        guard connection.state.isOnline else { return "连接服务器后可查看任务" }
        if let message = connection.tasks.error { return message }
        if connection.tasks.syncing && history == nil { return "正在同步任务…" }
        if connection.isRefreshingCatalog { return "正在同步任务…" }
        if connection.catalogError != nil { return "任务状态未同步" }
        guard connection.currentCatalogHostID == hostID, connection.hasLoadedCatalog else { return "正在同步任务…" }
        return "暂无运行中的任务"
    }

    var body: some View {
        if let history {
            TurnHistoryView(index: history)
        } else {
            let tasks = hostID.map { model.activeTasks(hostID: $0) } ?? []
            SettingsPage(title: "任务中心") {
                if let hostID { TokenActivityLink(hostID: hostID) }
                if connection.state.isOnline || hostID == nil {
                    PIGroup("当前任务") {
                        if tasks.isEmpty {
                            PIListRow(title: emptyText, isReadOnly: true, showsDivider: false)
                        } else {
                            ActiveTaskList(rows: tasks, hostID: hostID, identifier: "tasks.center.open",
                                           isEnabled: !connection.sessionActionInFlight, open: open)
                        }
                    }
                    if let hostID, !connection.supportsTaskHistory { recentTasks(hostID: hostID) }
                } else {
                    TaskRecoveryRow()
                }
            }
            .refreshable { await connection.refreshTasks() }
        }
    }

    @ViewBuilder private func recentTasks(hostID: UUID) -> some View {
        let records = connection.catalog.recentTasks.filter { record in
            guard record.hostID == hostID, connection.currentCatalogHostID == hostID,
                  let session = connection.catalog.session(for: record.sessionID) else { return false }
            return model.taskIsVisible(session, hostID: hostID)
        }
        if !records.isEmpty {
            PIGroup("本次启动后的结果") {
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
    }

    private func open(_ session: RACPSessionSummary) {
        guard let hostID, model.currentHost?.id == hostID, connection.currentCatalogHostID == hostID,
              connection.state.isOnline, !connection.sessionActionInFlight,
              let current = connection.catalog.session(for: session.id),
              model.taskIsVisible(current, hostID: hostID) else { return }
        model.navigation.taskSheet = nil
        model.openCatalogSession(current, source: "tasks")
    }
}

extension ConnectionModel {
    func refreshTasks() async {
        guard state.isOnline else { return }
        if supportsTaskHistory {
            if onlineTaskBinding == nil { activateTasks() } else { scheduleTaskSync() }
            await tasks.syncJob?.value
        } else { await refreshRemote() }
    }
}

struct TaskRecoveryRow: View {
    @Environment(AppModel.self) private var model
    @Environment(ConnectionModel.self) private var connection

    private var canReconnect: Bool {
        switch connection.state {
        case .offline, .updateBacklog: true
        default: false
        }
    }

    var body: some View {
        if let host = model.currentHost, !connection.state.isOnline {
            let category = connection.connectionStatus.sshFailure?.category ?? connection.connectionStatus.directFailure?.category
            let untrusted = category == .hostIdentity || category == .hostKey || category == .tlsTrust
            let repair = host.pairedAt == nil || category == .deviceRevoked || category == .authentication
            let label = untrusted ? "核对身份" : repair ? "检查配对" : "重新连接"
            PIStatusBanner(
                kind: .warning,
                text: canReconnect ? "离线只读 · 缓存可能已过期" : connection.state.displayText,
                detail: model.hosts.count > 1 ? host.name : nil,
                actionTitle: canReconnect ? label : nil,
                action: {
                    if untrusted || repair {
                        model.navigation.taskSheet = nil
                        model.showSettings(.editServer(host.id))
                    } else { Task { await model.setCurrentHost(id: host.id) } }
                },
                actionIdentifier: "tasks.reconnect",
                textIdentifier: "conversation.offlineNotice",
                showsSpinner: !canReconnect
            )
        }
    }
}

private struct TurnHistoryView: View {
    @Environment(AppModel.self) private var model
    @Environment(ConnectionModel.self) private var connection
    let index: TaskIndex
    @State private var selection: String?
    @State private var pendingReviewRequest: PIDestructiveRequest?
    @State private var reviewError: String?
    @State private var recentLimit = 10

    private func title(_ sessionID: String) -> String {
        let fallback = connection.catalog.title(for: sessionID) ?? index.titles[Data(sessionID.utf8)] ?? sessionID
        return model.sessionDisplayTitle(hostID: index.binding.hostID, sessionID: sessionID, fallback: fallback)
    }

    var body: some View {
        let decisions = index.turns.filter(\.needsDecision)
        let recent = index.turns.filter(\.isFinished)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: PISpacing.s16) {
                TokenActivityLink(hostID: index.binding.hostID)
                if !connection.state.isOnline { TaskRecoveryRow() }
                else if let error = connection.tasks.error { PIInlineMessage(kind: .warning, text: error) }
                if !connection.state.isOnline || connection.tasks.error != nil, let date = index.lastSync {
                    Text("上次同步 \(date.formatted(date: .abbreviated, time: .shortened))").piCaption()
                        .padding(.horizontal, PISpacing.s8)
                }
                if !decisions.isEmpty || !index.submissions.isEmpty {
                    PIGroup("需要处理 · \(decisions.count + index.submissions.count)") {
                        taskRows(decisions, hasMoreBelow: !index.submissions.isEmpty)
                        ForEach(Array(index.submissions.enumerated()), id: \.element.id) { position, entry in
                            let summary = connection.catalog.session(for: entry.sessionID)
                            let hasMore = position < index.submissions.count - 1
                            VStack(alignment: .leading, spacing: 0) {
                                PIListRow(title: title(entry.sessionID), subtitle: entry.created.formatted(), value: "提交待确认",
                                          icon: "exclamationmark.circle", iconTint: PIColor.warning,
                                          isEnabled: summary != nil && connection.onlineTaskBinding == index.binding && !connection.sessionActionInFlight,
                                          showsDivider: connection.onlineTaskBinding != index.binding && hasMore) {
                                    guard let summary else { return }
                                    open(entry, summary: summary)
                                }
                                .accessibilityHint("核对原提交，不会重发")
                                if connection.onlineTaskBinding == index.binding {
                                    Button {
                                        pendingReviewRequest = PIDestructiveRequest(
                                            id: "tasks.submission.retire",
                                            title: "确定已核对原提交？",
                                            consequence: "会再次查询服务器，不会重发或取消任务。如果仍没有回执，移除后再次发送会成为新任务，可能重复执行。",
                                            confirmTitle: "移除标记",
                                            payload: entry
                                        )
                                    } label: {
                                        Text("已核对，移除标记")
                                            .font(PIFont.captionStrong)
                                            .foregroundStyle(PIColor.accent)
                                            .frame(minHeight: PIMetrics.minHitTarget, alignment: .leading)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .padding(.horizontal, PISpacing.s16)
                                    if hasMore { PIRowDivider() }
                                }
                            }
                        }
                    }
                }
                if index.turns.isEmpty && index.submissions.isEmpty {
                    PIEmptyState(title: "暂无任务记录", icon: "checklist")
                        .padding(.top, 24)
                }
                rows("进行中", turns: index.turns.filter { !$0.isFinished && !$0.needsDecision })
                rows("最近结果", turns: Array(recent.prefix(recentLimit)))
                if recent.count > recentLimit {
                    PISecondaryButton(title: "查看更多记录") { recentLimit += 20 }
                } else if let retention = index.retention, recent.count >= retention {
                    Text("仅保留最近 \(retention) 项结果").piCaption()
                        .padding(.horizontal, PISpacing.s8)
                }
            }
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.top, PISpacing.s12)
            .padding(.bottom, PISpacing.s32)
        }
        .piPageBackground()
        .refreshable { await connection.refreshTasks() }
        .piDetailNavBar("任务中心")
        .navigationDestination(item: $selection) { turnID in TaskReportScreen(binding: index.binding, turnID: turnID) }
        .piDestructiveConfirmation(request: $pendingReviewRequest) { request in
            guard let entry = request.payload as? TaskIndex.Submission else { return }
            Task {
                do { try await connection.retireReviewedSubmission(entry, binding: index.binding) }
                catch { reviewError = "未能核对回执，请稍后再试。" }
            }
        }
        .piMessageAlert(title: "核对未完成", message: $reviewError)
    }

    private func open(_ entry: TaskIndex.Submission, summary: RACPSessionSummary) {
        let binding = index.binding
        model.navigation.taskSheet = nil
        model.openCatalogSession(summary, source: "pendingReceipt")
        let session = connection.session
        let selection = session.attachmentSelectionGeneration
        Task {
            guard connection.onlineTaskBinding == binding, session.attachmentSelectionGeneration == selection else { return }
            await session.attach(sessionId: summary.id, source: "pendingReceipt")
            guard connection.onlineTaskBinding == binding, session.attachmentSelectionGeneration == selection,
                  connection.tasks.index?.submissions.contains(where: { $0.id == entry.id }) == true else { return }
            if !session.restoreSubmission(entry) { model.showToast("未覆盖当前草稿。请先核对会话和现有编辑。") }
        }
    }

    @ViewBuilder private func rows(_ section: String, turns: [RACPTurnRef]) -> some View {
        if !turns.isEmpty {
            PIGroup("\(section) · \(turns.count)") {
                taskRows(turns)
            }
        }
    }

    private func taskRows(_ turns: [RACPTurnRef], hasMoreBelow: Bool = false) -> some View {
        ForEach(Array(turns.enumerated()), id: \.element.id) { position, turn in
            let accepted = index.accepted.contains(Data(turn.id.utf8))
            let evidence = index.reports.first { $0.turn.id == turn.id }?.evidence
            let sessionID = turn.sessionId ?? ""
            let project = model.sessionBinding(hostID: index.binding.hostID, sessionID: sessionID)?.projectID.flatMap {
                model.projectBinding(hostID: index.binding.hostID, projectID: $0)?.name
            }
            let subtitle = [project, turn.taskSubtitle, evidence?.summary].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            PIListRow(title: title(sessionID), subtitle: subtitle.isEmpty ? nil : subtitle, value: accepted ? "已确认" : turn.taskStatusText,
                      icon: accepted ? "checkmark.seal" : turn.taskIcon,
                      iconTint: turn.needsDecision ? PIColor.warning : (accepted || turn.status == "completed" ? PIColor.success : (turn.status == "failed" ? PIColor.danger : PIColor.text2)),
                      isEnabled: !connection.sessionActionInFlight, showsChevron: true,
                      showsDivider: hasMoreBelow || position < turns.count - 1) { open(turn) }
                .accessibilityIdentifier("tasks.turn.\(turn.id)")
        }
    }

    private func open(_ turn: RACPTurnRef) {
        guard !turn.isFinished, connection.onlineTaskBinding == index.binding,
              let sessionID = turn.sessionId, let summary = connection.catalog.session(for: sessionID),
              model.currentHost?.id == index.binding.hostID else {
            selection = turn.id
            return
        }
        connection.tasks.focusedQueueTurn = turn.status == "queued" ? turn : nil
        connection.tasks.focusApprovalID = nil
        model.navigation.taskSheet = nil
        model.openCatalogSession(summary, source: "activeTask")
    }
}
