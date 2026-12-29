import SwiftUI
import Combine
import PIiOSCore
import PIiOSNet

/// 底部导航「Bots」一级根页：直接进入当前项目的 Bots 工作空间，
/// 支持顶部胶囊切换项目、离线只读摘要，以及未连接/不支持时的清晰引导。
struct WorkspaceRootScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var connection: ConnectionModel
    @State private var selectedProjectID: String?

    private var offlineSummary: WorkspaceSummary? {
        guard let last = connection.workspaceInbox.last,
              last.binding == connection.tasks.binding,
              last.binding.hostID == model.currentHost?.id else { return nil }
        return last
    }

    private func usableProjects(hostID: UUID) -> [RACPProjectSummary] {
        connection.projects.filter { project in
            project.archived != true &&
            !model.isProjectDeleted(hostID: hostID, projectID: project.id) &&
            !model.isProjectArchived(hostID: hostID, projectID: project.id)
        }
    }

    private func projectName(_ project: RACPProjectSummary, hostID: UUID) -> String {
        model.projectDisplayName(hostID: hostID, projectID: project.id, fallback: project.label ?? project.id)
    }

    private func resolvedProject(in projects: [RACPProjectSummary], hostID: UUID) -> RACPProjectSummary? {
        if let selectedProjectID, let match = projects.first(where: { $0.id == selectedProjectID }) {
            return match
        }
        if let remembered = model.lastProjectID(for: hostID),
           let match = projects.first(where: { $0.id == remembered }) {
            return match
        }
        return projects.first
    }

    var body: some View {
        Group {
            if let hostID = model.currentHost?.id,
               connection.currentHostID == hostID,
               connection.state.isOnline,
               connection.info?.supports(.workspace) == true {
                let projects = usableProjects(hostID: hostID)
                if let active = resolvedProject(in: projects, hostID: hostID) {
                    let projectOptions = projects.map { (id: $0.id, name: projectName($0, hostID: hostID)) }
                    WorkspaceHome(
                        connection: connection,
                        hostID: hostID,
                        projectID: active.id,
                        name: projectName(active, hostID: hostID),
                        destination: nil,
                        close: nil,
                        projectChoices: projectOptions,
                        onSelectProject: { nextID in
                            selectedProjectID = nextID
                            model.rememberProject(nextID)
                        },
                        isTabVisible: model.navigation.root == .workspace,
                        popToRootToken: model.navigation.workspacePopToRootToken
                    )
                    .id("\(hostID.uuidString):\(connection.currentConnectionGeneration):\(active.id)")
                } else {
                    NavigationStack {
                        WorkspacePage(spacing: PISpacing.s16) {
                            if !connection.hasLoadedCatalog {
                                PICard(contentPadding: PISpacing.s24) {
                                    HStack(spacing: PISpacing.s12) {
                                        ProgressView()
                                        Text("正在加载服务器项目…")
                                            .font(PIFont.body)
                                            .foregroundStyle(PIColor.text2)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .center)
                                }
                                .padding(.top, PISpacing.s24)
                            } else {
                                PIEmptyState(
                                    title: "还没有可用项目",
                                    actionTitle: "前往项目页",
                                    action: { model.switchRoot(.projects) },
                                    icon: "folder.badge.plus"
                                )
                                .padding(.top, PISpacing.s24)
                            }
                            if connection.info?.supports(.workspaceLibrary) == true {
                                WorkspaceEntry(destination: .library)
                            }
                        }
                        .piRootNavBar("Bots")
                    }
                }
            } else {
                fallbackRoot
            }
        }
        .onChange(of: model.currentHost?.id) { _, _ in
            selectedProjectID = nil
        }
    }

    private var fallbackRoot: some View {
        NavigationStack {
            WorkspacePage(spacing: PISpacing.s16) {
                if model.currentHost == nil {
                    PIEmptyState(
                        title: "还没有服务器",
                        actionTitle: "添加服务器",
                        action: { model.showSettings(.addServer) },
                        icon: "server.rack"
                    )
                    .padding(.top, PISpacing.s24)
                } else if !connection.state.isOnline {
                    TaskRecoveryRow()
                    if let summary = offlineSummary, !summary.snapshot.items.isEmpty {
                        WorkspaceOfflineContent(summary: summary)
                    } else {
                        PIEmptyState(
                            title: "连接服务器后使用 Bots",
                            icon: "person.3"
                        )
                        .padding(.top, PISpacing.s16)
                    }
                } else if connection.info == nil {
                    PICard(contentPadding: PISpacing.s24) {
                        HStack(spacing: PISpacing.s12) {
                            ProgressView()
                            Text("正在连接服务器…")
                                .font(PIFont.body)
                                .foregroundStyle(PIColor.text2)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .padding(.top, PISpacing.s24)
                } else {
                    PIEmptyState(
                        title: "当前服务器不支持 Bots",
                        actionTitle: "前往服务器管理",
                        action: { model.showSettings(.servers) },
                        icon: "person.3"
                    )
                    .padding(.top, PISpacing.s24)
                    WorkspaceFieldNote(text: "请将 PI-adaptor 升级至 0.4.0 或更高版本。")
                }
            }
            .piRootNavBar("Bots")
        }
    }
}

struct WorkspaceEntry: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var connection: ConnectionModel
    var projectID: String?
    var destination: WorkspaceRoute?
    @State private var showing = false

    private var summary: WorkspaceSummary? {
        guard let last = connection.workspaceInbox.last, last.binding == connection.tasks.binding,
              last.binding.hostID == model.currentHost?.id else { return nil }
        return last
    }

    private var counts: (pending: Int, active: Int) {
        let items = summary?.snapshot.items.filter { projectID == nil || $0.projectId == projectID } ?? []
        let pending = items.filter { !["running", "planning", "completed", "accepted", "failed", "canceled"].contains($0.status) }.count
        let active = items.filter { ["running", "planning"].contains($0.status) }.count
        return (pending, active)
    }

    private var budgetEntry: some View {
        let online = connection.state.isOnline && connection.currentHostID == model.currentHost?.id && connection.info != nil
        let supported = online && connection.info?.supports(.workspace) == true &&
            connection.info?.supports(.workspaceLibrary) == true && connection.info?.supports(.workspaceTaskBudget) == true
        let hint = online ? "请更新 PI-adaptor 以设置任务默认预算。" : "连接服务器后即可设置任务默认预算。"
        return PIGroup {
            PIListRow(
                title: "任务默认预算",
                subtitle: supported ? "请求次数、累计 Token、执行时长与返工上限" : hint,
                icon: "gauge.with.dots.needle.50percent",
                iconTint: PIColor.accent,
                isEnabled: supported,
                isReadOnly: !supported,
                showsChevron: supported,
                showsDivider: false
            ) {
                PIHaptics.light()
                showing = true
            }
            .accessibilityIdentifier("workspace.taskBudgetDefaults.open")
        }
        .sheet(isPresented: $showing) {
            if let hostID = model.currentHost?.id {
                WorkspacePicker(hostID: hostID, preferred: nil, destination: .taskBudgetDefaults)
            }
        }
    }

    private var subtitle: String {
        if destination == .library { return "这台主机的所有项目共用，未添加项目也可配置" }
        if destination != nil { return "独立规划、验证与交付，不更改单人设置" }
        let c = counts
        if c.pending > 0 && c.active > 0 { return "\(c.pending) 项待决定 · \(c.active) 项进行中" }
        if c.pending > 0 { return "\(c.pending) 项等待确认或验收" }
        if c.active > 0 { return "\(c.active) 项团队任务执行中" }
        return "私聊、群聊与团队交付"
    }

    var body: some View {
        if destination == .taskBudgetDefaults {
            budgetEntry
        } else if destination == .library, !connection.state.isOnline || connection.currentHostID != model.currentHost?.id || connection.info?.supports(.workspaceLibrary) != true {
            PIGroup {
                PIListRow(
                    title: "角色与团队",
                    subtitle: connection.state.isOnline && connection.currentHostID == model.currentHost?.id && connection.info != nil
                        ? "请更新 PI-adaptor 以使用共享库。旧版角色仍可在项目内管理。"
                        : "连接服务器后即可管理共享角色与团队。",
                    icon: "person.3",
                    isReadOnly: true,
                    showsDivider: false
                )
            }
        } else if let hostID = model.currentHost?.id, connection.currentHostID == hostID,
           connection.state.isOnline, connection.info?.supports(.workspace) == true {
            let c = counts
            PIGroup {
                PIListRow(
                    title: destination == .library ? "角色与团队" : destination == nil ? "Bots" : "改用团队任务",
                    subtitle: subtitle,
                    icon: "person.3",
                    iconTint: PIColor.accent,
                    showsChevron: true,
                    showsDivider: false,
                    action: {
                        PIHaptics.light()
                        showing = true
                    }
                ) {
                    if destination == nil {
                        if c.pending > 0 {
                            PIStatusPill(text: "\(c.pending) 待决定", tone: .warning, showsDot: true)
                        } else if c.active > 0 {
                            PIStatusPill(text: "\(c.active) 进行中", tone: .accent, showsDot: true)
                        }
                    }
                }
                .accessibilityIdentifier("workspace.open")
            }
            .sheet(isPresented: $showing) {
                WorkspacePicker(hostID: hostID, preferred: projectID, destination: destination)
            }
        } else if !connection.state.isOnline, projectID == nil, destination == nil, let summary, !summary.snapshot.items.isEmpty {
            PIGroup {
                PIListRow(
                    title: "团队任务 · 离线只读",
                    subtitle: "上次同步 " + summary.date.formatted(date: .abbreviated, time: .shortened),
                    icon: "person.3",
                    iconTint: PIColor.text2,
                    showsChevron: true,
                    showsDivider: false
                ) {
                    PIHaptics.light()
                    showing = true
                }
            }
            .sheet(isPresented: $showing) { WorkspaceOfflineList(summary: summary) }
        }
    }
}

private struct WorkspaceOfflineContent: View {
    @EnvironmentObject private var model: AppModel
    let summary: WorkspaceSummary

    private func tone(for status: String) -> PIPillTone {
        switch status {
        case "completed", "accepted": return .success
        case "failed": return .danger
        case "canceled": return .neutral
        case "running", "planning": return .accent
        default: return .warning
        }
    }

    var body: some View {
        PIStatusBanner(
            kind: .info,
            text: "离线只读 · 截至 " + summary.date.formatted(date: .abbreviated, time: .shortened),
            detail: (summary.snapshot.truncated ? "仅显示前 80 项。" : "") + "本机仅保存状态与用量，请联网后核对最新内容并处理验收。"
        )

        PIGroup("团队任务 · \(summary.snapshot.items.count)") {
            ForEach(Array(summary.snapshot.items.enumerated()), id: \.element.id) { index, item in
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: PISpacing.s8) {
                        HStack(alignment: .center, spacing: PISpacing.s8) {
                            Text(model.projectDisplayName(hostID: summary.binding.hostID, projectID: item.projectId, fallback: item.projectId))
                                .font(PIFont.listTitle)
                                .foregroundStyle(PIColor.text)
                                .lineLimit(1)
                            Spacer(minLength: PISpacing.s8)
                            PIStatusPill(text: item.stateTitle, tone: tone(for: item.status))
                        }
                        HStack(spacing: PISpacing.s8) {
                            Text("\(item.routine ? "例行任务" : "团队任务") · \(item.id.prefix(8))")
                                .font(PIFont.metaMono)
                                .foregroundStyle(PIColor.text3)
                            Spacer(minLength: PISpacing.s8)
                            Text("\(item.requests) 次调用 · \(PIFormat.compactTokens(item.tokens)) Token")
                                .font(PIFont.metaSmall)
                                .monospacedDigit()
                                .foregroundStyle(PIColor.text2)
                        }
                    }
                    .padding(.horizontal, PISpacing.s16)
                    .padding(.vertical, PISpacing.s12)
                    if index < summary.snapshot.items.count - 1 {
                        PIRowDivider()
                    }
                }
            }
        }
    }
}

private struct WorkspaceOfflineList: View {
    @Environment(\.dismiss) private var dismiss
    let summary: WorkspaceSummary

    var body: some View {
        NavigationStack {
            WorkspacePage(spacing: PISpacing.s16) {
                WorkspaceOfflineContent(summary: summary)
            }
            .navigationTitle("团队任务 · 离线只读")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

struct WorkspacePicker: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var connection: ConnectionModel
    @Environment(\.dismiss) private var dismiss
    let hostID: UUID
    let preferred: String?
    let destination: WorkspaceRoute?
    @State private var selected: String?

    private var projects: [RACPProjectSummary] {
        connection.projects.filter { project in
            (preferred == nil || project.id == preferred) && project.archived != true &&
            !model.isProjectDeleted(hostID: hostID, projectID: project.id) && !model.isProjectArchived(hostID: hostID, projectID: project.id)
        }
    }

    private func label(_ project: RACPProjectSummary) -> String {
        model.projectDisplayName(hostID: hostID, projectID: project.id, fallback: project.label ?? project.id)
    }

    var body: some View {
        Group {
            if destination == .library || destination == .taskBudgetDefaults {
                WorkspaceHome(
                    connection: connection,
                    hostID: hostID,
                    projectID: WorkspaceBoard.libraryProjectID,
                    name: destination == .library ? "角色与团队" : "任务默认预算",
                    destination: destination,
                    close: { dismiss() }
                )
                .id(hostID)
            } else if let project = projects.first(where: { $0.id == selected || (selected == nil && projects.count == 1) }) {
                WorkspaceHome(
                    connection: connection,
                    hostID: hostID,
                    projectID: project.id,
                    name: label(project),
                    destination: destination,
                    close: { if projects.count > 1 { selected = nil } else { dismiss() } }
                )
                .id(project.id)
            } else {
                NavigationStack {
                    WorkspacePage(spacing: PISpacing.s16) {
                        if projects.isEmpty {
                            PIEmptyState(
                                title: "没有可用项目",
                                icon: "folder"
                            )
                            .padding(.top, PISpacing.s24)
                            WorkspaceFieldNote(text: "请先在项目页添加或恢复项目后再打开 Bots。")
                        } else {
                            PIGroup("选择项目") {
                                ForEach(Array(projects.enumerated()), id: \.element.id) { index, project in
                                    PIListRow(
                                        title: label(project),
                                        icon: "folder.fill",
                                        iconTint: PIColor.accent,
                                        showsChevron: true,
                                        showsDivider: index < projects.count - 1
                                    ) {
                                        PIHaptics.selection()
                                        selected = project.id
                                    }
                                }
                            }
                        }
                    }
                    .navigationTitle("选择项目")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭") { dismiss() }
                        }
                    }
                }
            }
        }
        .onChange(of: model.currentHost?.id) { _, id in if id != hostID { dismiss() } }
        .onChange(of: connection.info?.connectionId) { _, _ in dismiss() }
    }
}

struct WorkspaceHome: View {
    @ObservedObject var connection: ConnectionModel
    @StateObject private var store: WorkspaceStore
    @Environment(\.scenePhase) private var scenePhase
    let name: String
    let destination: WorkspaceRoute?
    let close: (() -> Void)?
    let projectChoices: [(id: String, name: String)]
    let onSelectProject: ((String) -> Void)?
    let isTabVisible: Bool
    let popToRootToken: Int
    @State private var presented = false
    @State private var page = 1

    init(
        connection: ConnectionModel,
        hostID: UUID,
        projectID: String,
        name: String,
        destination: WorkspaceRoute?,
        close: (() -> Void)?,
        projectChoices: [(id: String, name: String)] = [],
        onSelectProject: ((String) -> Void)? = nil,
        isTabVisible: Bool = true,
        popToRootToken: Int = 0
    ) {
        self.connection = connection
        self.name = name
        self.destination = destination
        self.close = close
        self.projectChoices = projectChoices
        self.onSelectProject = onSelectProject
        self.isTabVisible = isTabVisible
        self.popToRootToken = popToRootToken
        _store = StateObject(wrappedValue: WorkspaceStore(connection: connection, hostID: hostID, projectID: projectID,
                                                        loadsModels: destination != .taskBudgetDefaults))
    }

#if DEBUG
    init(preview: WorkspaceStore, destination: WorkspaceRoute? = nil) {
        self.init(connection: preview.previewConnection, hostID: preview.hostID, projectID: preview.projectID,
                  name: preview.projectID, destination: destination, close: nil, isTabVisible: false)
        _store = StateObject(wrappedValue: preview)
    }
#endif

    private var isRootTab: Bool { close == nil }
    private var isBudgetSettings: Bool { destination == .taskBudgetDefaults }
    private var pageTitle: String { isBudgetSettings ? "任务默认预算" : store.isLibrary ? "角色与团队" : "Bots" }

    @ViewBuilder
    private var rootContent: some View {
        if isBudgetSettings, let board = store.board {
            WorkspaceTaskBudgetDefaults(board: board, close: close)
        } else if store.isLibrary, store.board != nil {
            WorkspaceLibrary()
        } else {
            WorkspacePage(spacing: PISpacing.s16) {
                if let board = store.board {
                    let waitingCount = board.runs.filter { !$0.terminal && !$0.active }.count
                    headerStrip(board)
                    PISegmentedControl(
                        items: [
                            PISegmentedItem(value: 1, title: "消息"),
                            PISegmentedItem(value: 0, title: "任务", badge: waitingCount),
                            PISegmentedItem(value: 2, title: "管理"),
                        ],
                        selection: $page
                    )
                    switch page {
                    case 1: discussions(board)
                    case 2: management(board)
                    default: tasks(board)
                    }
                } else if store.readError == nil {
                    PICard(contentPadding: PISpacing.s24) {
                        HStack(spacing: PISpacing.s12) {
                            ProgressView()
                            Text("正在加载\(pageTitle)…")
                                .font(PIFont.body)
                                .foregroundStyle(PIColor.text2)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                    .padding(.top, PISpacing.s24)
                }
            }
        }
    }

    var body: some View {
        NavigationStack(path: $store.routes) {
            rootContent
                .refreshable { await store.refresh(models: true) }
                .navigationTitle(pageTitle)
                .navigationBarTitleDisplayMode(isBudgetSettings ? .inline : .large)
                .toolbar {
                    if let close, !isBudgetSettings || store.board == nil {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("关闭", action: close)
                                .disabled(store.saving)
                        }
                    }
                    if !isBudgetSettings {
                        newItemMenu
                    }
                }
                .navigationDestination(for: WorkspaceRoute.self) { route in
                    if let b = store.board {
                        destinationView(route, board: b)
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar(isRootTab ? .hidden : .automatic, for: .tabBar)
                    }
                }
        }
        .environmentObject(store)
        .interactiveDismissDisabled(store.saving || (isBudgetSettings && store.board != nil))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomOverlay
        }
        .alert(pageTitle, isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("知道了") { store.error = nil }
        } message: {
            Text(store.error ?? "")
        }
        .onChange(of: popToRootToken) { _, _ in
            if !store.routes.isEmpty {
                store.routes.removeAll()
            }
        }
        .task(id: "\(scenePhase)-\(isTabVisible)") {
            guard scenePhase == .active, isTabVisible else { return }
            await store.refresh(models: true)
            if !store.isLibrary, !isBudgetSettings, !presented, let destination, store.board != nil {
                presented = true
                store.open(destination)
            }
            while store.current, !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(store.busy ? 3 : 30)) } catch { return }
                await store.refresh()
            }
        }
        .onReceive(connection.workspaceChanges.debounce(for: .milliseconds(180), scheduler: RunLoop.main)) {
            if scenePhase == .active && isTabVisible { Task { await store.refresh() } }
        }
    }

    private var newItemMenu: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                if !store.isLibrary {
                    Button("新建私聊", systemImage: "person") { store.open(.newTopic(nil, nil)) }
                    Button("新建群聊", systemImage: "person.3") { store.open(.newTopic(nil, "")) }
                    Button("新建任务", systemImage: "checklist") { newTask() }
                }
                Button("新建助手", systemImage: "person.badge.plus") { store.open(.bot(nil)) }
                if store.isLibrary {
                    Button("组建团队", systemImage: "person.3") { store.open(.team(nil)) }
                }
                Button("导入模板", systemImage: "square.and.arrow.down") { store.open(.templates) }
                if !store.isLibrary, store.board?.chiefId != nil {
                    Button("闲时复盘", systemImage: "moon.stars") { store.open(.reflection) }
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("新建")
            .disabled(store.board == nil)
        }
    }

    @ViewBuilder
    private var bottomOverlay: some View {
        if store.awaitingReceipt {
            PIBottomActionBar {
                PIInlineMessage(kind: .warning, text: "未收到上次操作回执，核对状态后再决定是否重试。")
                HStack(spacing: PISpacing.s12) {
                    PISecondaryButton(title: "已核对，不重试", isEnabled: !store.saving) {
                        store.acknowledgeUnknown()
                    }
                    PIPrimaryButton(title: "按原请求重试", isEnabled: !store.saving) {
                        Task { await store.retry() }
                    }
                }
            }
        } else if let warning = store.readError {
            PIStatusBanner(
                kind: .warning,
                text: pageTitle + "同步异常",
                detail: warning,
                actionTitle: "重试"
            ) {
                Task { await store.refresh(models: true) }
            }
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.bottom, PISpacing.s12)
        } else if store.saving {
            HStack(spacing: PISpacing.s8) {
                ProgressView().controlSize(.small)
                Text("正在提交…")
                    .font(PIFont.captionStrong)
                    .foregroundStyle(PIColor.text)
            }
            .padding(.horizontal, PISpacing.s16)
            .padding(.vertical, 10)
            .piGlassCapsule(fallback: AnyShapeStyle(PIColor.surface), hairline: PIColor.separator)
            .shadow(color: PIColor.floatingShadow, radius: 12, y: 4)
            .padding(.bottom, PISpacing.s12)
            .accessibilityLabel("正在提交")
        }
    }

    private func headerStrip(_ board: WorkspaceBoard) -> some View {
        HStack(spacing: PISpacing.s8) {
            if projectChoices.count > 1, let onSelectProject {
                Menu {
                    ForEach(projectChoices, id: \.id) { choice in
                        Button {
                            PIHaptics.selection()
                            onSelectProject(choice.id)
                        } label: {
                            if choice.id == store.projectID {
                                Label(choice.name, systemImage: "checkmark")
                            } else {
                                Text(choice.name)
                            }
                        }
                    }
                } label: {
                    projectPillLabel(showsChevron: true)
                }
                .accessibilityLabel("切换项目")
                .accessibilityValue(name)
            } else {
                projectPillLabel(showsChevron: false)
            }
            Spacer(minLength: PISpacing.s8)
            Text("\(board.teams.count) 团队 · \(board.bots.count) 助手")
                .font(PIFont.metaSmall)
                .monospacedDigit()
                .foregroundStyle(PIColor.text3)
        }
    }

    private func projectPillLabel(showsChevron: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "folder.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(PIColor.accent)
                .accessibilityHidden(true)
            Text(name)
                .font(PIFont.captionStrong)
                .foregroundStyle(PIColor.text2)
                .lineLimit(1)
            if showsChevron {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(PIColor.text3)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, PISpacing.s12)
        .padding(.vertical, 6)
        .background(PIColor.surface2, in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(PIColor.separator.opacity(0.6), lineWidth: PIMetrics.hairline)
        )
    }

    @ViewBuilder
    private func destinationView(_ route: WorkspaceRoute, board b: WorkspaceBoard) -> some View {
        switch route {
        case .library: WorkspaceLibrary()
        case .taskBudgetDefaults: WorkspaceTaskBudgetDefaults(board: b, close: { store.back() })
        case .bot(let id):
            if let id, !b.bots.contains(where: { $0.id == id }) {
                WorkspacePage { PIEmptyState(title: "助手已移除", icon: "person.crop.circle.badge.minus") }
            } else { WorkspaceBotEditor(bot: b.bots.first { $0.id == id }) }
        case .team(let id):
            if let id, !b.teams.contains(where: { $0.id == id }) {
                WorkspacePage { PIEmptyState(title: "团队已移除", icon: "person.3") }
            } else { WorkspaceTeamEditor(team: b.teams.first { $0.id == id }) }
        case .templates: WorkspaceTemplateImport()
        case .topic(let id): WorkspaceDiscussion(id: id)
        case .newTopic(let bot, let team): WorkspaceNewTopic(bot: bot, team: team)
        case .share(let text, let source): WorkspaceForward(text: text, source: source)
        case .task(let id): WorkspaceTaskDetail(id: id)
        case .compose(let seed): WorkspaceComposer(seed: seed, board: b, provider: store.provider, model: store.modelID)
        case .memories: WorkspaceMemories()
        case .memory(let id, let text, let source):
            WorkspaceMemoryEditor(memory: b.memories.first { $0.id == id }, text: text, source: source)
        case .routines: WorkspaceRoutines()
        case .delegation(let id): WorkspaceDelegation(id: id)
        case .reflection: WorkspaceReflectionScreen()
        }
    }

    // MARK: - 任务页

    private func newTask() {
        store.open(.compose(.init(dispatch: store.board?.chiefId == nil ? nil : "chief")))
    }

    @ViewBuilder
    private func tasks(_ board: WorkspaceBoard) -> some View {
        let waiting = board.runs.filter { !$0.terminal && !$0.active }
        let active = board.runs.filter(\.active)
        let past = board.runs.filter(\.terminal)

        if !waiting.isEmpty {
            VStack(alignment: .leading, spacing: PISpacing.s12) {
                PISectionHeader(text: "待我决定 · \(waiting.count)")
                ForEach(waiting) { run in
                    highlightedRunCard(run)
                }
            }
        }

        if !active.isEmpty {
            VStack(alignment: .leading, spacing: PISpacing.s12) {
                PISectionHeader(text: "进行中 · \(active.count)")
                ForEach(active) { run in
                    highlightedRunCard(run)
                }
            }
        }

        if board.runs.isEmpty {
            PIEmptyState(
                title: "还没有任务",
                actionTitle: "新建任务",
                action: {
                    PIHaptics.light()
                    newTask()
                },
                icon: "checklist"
            )
            PIGroup("从这里开始") {
                ForEach(Array(board.teams.enumerated()), id: \.element.id) { index, team in
                    PIListRow(
                        title: "与「\(team.name)」讨论",
                        subtitle: team.members.map(store.botName).joined(separator: " · "),
                        icon: "bubble.left.and.bubble.right",
                        iconTint: PIColor.accent,
                        showsChevron: true,
                        showsDivider: true
                    ) {
                        store.open(.newTopic(nil, team.id))
                    }
                }
                PIListRow(
                    title: "浏览角色与团队",
                    subtitle: "\(board.bots.count) 位助手",
                    icon: "person.3",
                    iconTint: PIColor.text2,
                    showsChevron: true,
                    showsDivider: false
                ) {
                    store.open(.library)
                }
            }
        } else {
            PIGroup {
                PIListRow(
                    title: "新建任务",
                    subtitle: board.chiefId == nil ? "分配规划、验证与审查成员" : "单独指派、首席分工或团队固定分工",
                    icon: "plus.circle.fill",
                    iconTint: PIColor.accent,
                    showsChevron: true,
                    showsDivider: false
                ) {
                    PIHaptics.light()
                    newTask()
                }
            }
        }

        if !past.isEmpty {
            PIGroup("历史与交付 · \(past.count)") {
                ForEach(Array(past.enumerated()), id: \.element.id) { index, run in
                    compactRunRow(run, showsDivider: index < past.count - 1)
                }
            }
        }
    }

    private func highlightedRunCard(_ run: WorkspaceBoard.Run) -> some View {
        NavigationLink(value: WorkspaceRoute.task(run.id)) {
            PICard(contentPadding: PISpacing.s16) {
                VStack(alignment: .leading, spacing: PISpacing.s12) {
                    HStack(spacing: PISpacing.s8) {
                        WorkspaceRunStatusPill(run: run)
                        if !run.routineId.isEmpty {
                            PIStatusPill(text: "例行", icon: "clock.arrow.circlepath", tone: .neutral)
                        }
                        Spacer(minLength: PISpacing.s4)
                        Text("第 \(run.taskRevision + 1) 版")
                            .font(PIFont.metaSmall)
                            .monospacedDigit()
                            .foregroundStyle(PIColor.text3)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(PIColor.text3.opacity(0.85))
                            .accessibilityHidden(true)
                    }

                    Text(run.goal)
                        .font(PIFont.listTitle)
                        .foregroundStyle(PIColor.text)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    if !run.note.isEmpty {
                        Text(run.note)
                            .font(PIFont.caption)
                            .foregroundStyle(PIColor.text2)
                            .lineLimit(1)
                            .multilineTextAlignment(.leading)
                    }

                    WorkspaceBudgetBar(run: run)
                }
            }
        }
        .buttonStyle(PIPressableButtonStyle())
    }

    private func compactRunRow(_ run: WorkspaceBoard.Run, showsDivider: Bool) -> some View {
        VStack(spacing: 0) {
            NavigationLink(value: WorkspaceRoute.task(run.id)) {
                HStack(alignment: .center, spacing: PISpacing.s12) {
                    WorkspaceAvatar(style: .icon(run.statusIcon, tone: run.statusTone), size: 32)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(run.goal)
                            .font(PIFont.listTitle)
                            .foregroundStyle(PIColor.text)
                            .lineLimit(1)
                            .multilineTextAlignment(.leading)
                        HStack(spacing: 6) {
                            Text(run.stateTitle)
                                .foregroundStyle(run.statusTone.foreground)
                            Text("·")
                                .foregroundStyle(PIColor.text3)
                            Text("\(run.requests) 次调用 · \(PIFormat.compactTokens(run.tokens)) Token")
                                .monospacedDigit()
                                .foregroundStyle(PIColor.text2)
                        }
                        .font(PIFont.metaSmall)
                        .lineLimit(1)
                    }
                    Spacer(minLength: PISpacing.s8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PIColor.text3.opacity(0.85))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, PISpacing.s16)
                .padding(.vertical, PISpacing.s12)
                .frame(minHeight: PIMetrics.listRowMinHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(PIPressableButtonStyle())
            if showsDivider {
                PIRowDivider(leadingInset: 60)
            }
        }
    }

    // MARK: - 讨论页

    private func privateChat(_ bot: WorkspaceBoard.Bot, board: WorkspaceBoard) {
        if let recent = board.topics.filter({ $0.botId == bot.id && $0.members.first?.version == bot.version })
            .max(by: { ($0.messages.last?.at ?? 0) < ($1.messages.last?.at ?? 0) }) {
            store.open(.topic(recent.id))
        } else {
            var command = WorkspaceCommand(.topic)
            command.name = bot.name
            command.botId = bot.id
            Task {
                guard let topic = await store.apply(command, snapshot: board)?.topics.first, store.routes.isEmpty else { return }
                store.open(.topic(topic.id))
            }
        }
    }

    private func assistants(_ board: WorkspaceBoard, chief: WorkspaceBoard.Bot) -> some View {
        VStack(alignment: .leading, spacing: PISpacing.s16) {
            PICard(contentPadding: PISpacing.s16) {
                Button { privateChat(chief, board: board) } label: {
                    HStack(spacing: PISpacing.s12) {
                        WorkspaceBotIcon(name: chief.name, id: chief.id, size: 42)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(chief.name).font(PIFont.navTitle).foregroundStyle(PIColor.text).lineLimit(1)
                                PIStatusPill(text: "首席", tone: .accent)
                            }
                            Text("讨论需求、自动分工与审核").font(PIFont.caption).foregroundStyle(PIColor.text2)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "bubble.left.and.bubble.right").foregroundStyle(PIColor.accent)
                    }
                    .multilineTextAlignment(.leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(store.blocked)
                .accessibilityIdentifier("workspace.chief.chat")
                .contextMenu {
                    Button("配置助手模型", systemImage: "cpu") { store.open(.bot(chief.id)) }
                }
                HStack(spacing: PISpacing.s12) {
                    PISecondaryButton(title: "单独指派") { store.open(.compose(.init(dispatch: "direct"))) }
                    PIPrimaryButton(title: "首席分工", identifier: "workspace.chief.assign") { newTask() }
                }
                .padding(.top, PISpacing.s4)
            }
            HStack {
                PISectionHeader(text: "我的助手")
                Spacer()
                Button("导入模板", systemImage: "square.and.arrow.down") { store.open(.templates) }
                    .font(PIFont.captionStrong).foregroundStyle(PIColor.accent)
                    .accessibilityIdentifier("workspace.templates")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: PISpacing.s12) {
                    ForEach(board.bots.filter { $0.id != chief.id }) { bot in
                        Button { privateChat(bot, board: board) } label: {
                            VStack(spacing: 6) {
                                WorkspaceBotIcon(name: bot.name, prompt: bot.prompt, id: bot.id, size: 42)
                                Text(bot.name).font(PIFont.captionStrong).foregroundStyle(PIColor.text).lineLimit(1)
                            }
                            .frame(width: 72)
                        }
                        .buttonStyle(PIPressableButtonStyle())
                        .disabled(store.blocked)
                        .contextMenu {
                            Button("单独指派", systemImage: "paperplane") { store.open(.compose(.init(botID: bot.id, dispatch: "direct"))) }
                            Button("编辑助手与模型", systemImage: "pencil") { store.open(.bot(bot.id)) }
                        }
                    }
                    Button { store.open(.bot(nil)) } label: {
                        VStack(spacing: 6) {
                            WorkspaceAvatar(style: .icon("plus", tone: .accent), size: 42)
                            Text("创建助手").font(PIFont.captionStrong).foregroundStyle(PIColor.accent)
                        }
                        .frame(width: 72)
                    }
                    .buttonStyle(PIPressableButtonStyle())
                }
            }
        }
    }

    @ViewBuilder
    private func discussions(_ board: WorkspaceBoard) -> some View {
        let activity = Dictionary(grouping: board.runs.filter { !$0.topicId.isEmpty }, by: \.topicId)
            .compactMapValues { $0.max { ($0.steps.last?.at ?? $0.createdAt) < ($1.steps.last?.at ?? $1.createdAt) } }
        let sortedTopics = board.topics.sorted { topicDate($0, run: activity[$0.id]) > topicDate($1, run: activity[$1.id]) }
        if let chief = board.bots.first(where: { $0.id == board.chiefId }) {
            assistants(board, chief: chief)
        }

        VStack(alignment: .leading, spacing: PISpacing.s8) {
            HStack {
                PISectionHeader(text: sortedTopics.isEmpty ? "讨论" : "最近讨论 · \(sortedTopics.count)")
                Spacer()
                Button("新建群聊", systemImage: "person.3.fill") {
                    PIHaptics.light()
                    store.open(.newTopic(nil, ""))
                }
                .font(PIFont.captionStrong)
                .foregroundStyle(PIColor.accent)
                .accessibilityIdentifier("workspace.newGroupChat")
            }

            if sortedTopics.isEmpty {
                PIEmptyState(
                    title: "还没有讨论话题",
                    actionTitle: "新建群聊",
                    action: {
                        PIHaptics.light()
                        store.open(.newTopic(nil, ""))
                    },
                    icon: "bubble.left.and.bubble.right"
                )
            } else {
                PIGroup {
                    ForEach(Array(sortedTopics.enumerated()), id: \.element.id) { index, topic in
                        topicRow(topic, run: activity[topic.id], showsDivider: index < sortedTopics.count - 1)
                    }
                }
            }
        }
    }

    private func topicDate(_ topic: WorkspaceBoard.Topic, run: WorkspaceBoard.Run?) -> Int {
        max(topic.messages.last?.at ?? 0, run?.steps.last?.at ?? run?.createdAt ?? 0)
    }

    private func topicRow(_ topic: WorkspaceBoard.Topic, run: WorkspaceBoard.Run?, showsDivider: Bool) -> some View {
        let date = topicDate(topic, run: run)
        let lastTime = date > 0 ? Date(timeIntervalSince1970: Double(date) / 1000) : nil
        let summary = date > (topic.messages.last?.at ?? 0) ? run.map { $0.stateTitle + " · " + $0.goal } : nil
        let primaryBot = topic.members.first { $0.id == topic.botId } ?? topic.members.first
        return VStack(spacing: 0) {
            NavigationLink(value: WorkspaceRoute.topic(topic.id)) {
                HStack(alignment: .center, spacing: PISpacing.s12) {
                    if topic.isPrivate, let primaryBot {
                        WorkspaceBotIcon(name: primaryBot.name, prompt: primaryBot.prompt, id: primaryBot.id, size: 36)
                    } else {
                        WorkspaceAvatar(style: topic.isPrivate ? .privateChat : .groupChat, size: 36)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: PISpacing.s8) {
                            Text(topic.name)
                                .font(PIFont.listTitle)
                                .foregroundStyle(PIColor.text)
                                .lineLimit(1)
                            Spacer(minLength: PISpacing.s4)
                            if let lastTime {
                                Text(lastTime.formatted(.relative(presentation: .named)))
                                    .font(PIFont.metaSmall)
                                    .foregroundStyle(PIColor.text3)
                            }
                        }
                        HStack(spacing: 6) {
                            if topic.pending != nil {
                                ProgressView().controlSize(.mini)
                                Text("正在回复…")
                                    .font(PIFont.caption)
                                    .foregroundStyle(PIColor.accent)
                            } else if let error = topic.error {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(PIColor.warning)
                                Text(error)
                                    .font(PIFont.caption)
                                    .foregroundStyle(PIColor.text2)
                                    .lineLimit(1)
                            } else {
                                Text(summary ?? topic.messages.last?.text ?? "还没有消息")
                                    .font(PIFont.caption)
                                    .foregroundStyle(PIColor.text2)
                                    .lineLimit(1)
                            }
                        }
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PIColor.text3.opacity(0.85))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, PISpacing.s16)
                .padding(.vertical, PISpacing.s12)
                .frame(minHeight: 58)
                .contentShape(Rectangle())
            }
            .buttonStyle(PIPressableButtonStyle())
            if showsDivider {
                PIRowDivider(leadingInset: 64)
            }
        }
    }

    // MARK: - 管理页

    private func reflectionEntry(_ board: WorkspaceBoard) -> some View {
        let ready = board.runs.filter { $0.reflection?.status == "ready" }.count
        return PIGroup {
            PIListRow(title: "闲时复盘", subtitle: "复盘历史任务与持续进化",
                      value: board.idleReview != nil ? (board.reviewSettings?.hasEnabledTargets == false ? "已暂停" : "已授权") : (ready > 0 ? "\(ready) 份建议" : "未授权"),
                      icon: "moon.stars.fill", iconTint: PIColor.accent, showsChevron: true, showsDivider: false) {
                store.open(.reflection)
            }
        }
    }

    @ViewBuilder
    private func management(_ board: WorkspaceBoard) -> some View {
        if board.chiefId != nil { reflectionEntry(board) }
        PIGroup("协作资产") {
            PIListRow(
                title: "角色与团队",
                subtitle: board.sharedLibrary == true ? "跨项目共享" : "仅当前项目",
                value: "\(board.teams.count) 组 · \(board.bots.count) 助手",
                icon: "person.3",
                iconTint: PIColor.accent,
                showsChevron: true,
                showsDivider: true
            ) {
                store.open(.library)
            }
            PIListRow(
                title: "长期记忆",
                value: "\(board.memories.count) 条",
                icon: "bookmark",
                iconTint: PIColor.accent,
                showsChevron: true,
                showsDivider: true
            ) {
                store.open(.memories)
            }
            PIListRow(
                title: "例行任务",
                value: "\(board.routines.count) 项",
                icon: "calendar",
                iconTint: PIColor.accent,
                showsChevron: true,
                showsDivider: false
            ) {
                store.open(.routines)
            }
        }

        VStack(alignment: .leading, spacing: PISpacing.s8) {
            WorkspaceModelPickerGroup(title: "默认对话模型")
            WorkspaceFieldNote(text: "仅用于跟随默认模型的助手，不影响单独配置模型的助手。")
        }
    }
}
