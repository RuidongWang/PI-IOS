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
                let projects = model.workspaceProjects(hostID: hostID)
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
                        WorkspacePage {
                            if !connection.hasLoadedCatalog {
                                PIStatusBanner(kind: .info, text: "正在加载服务器项目…", showsSpinner: true)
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
            WorkspacePage {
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
                    if let summary = connection.workspaceInbox.visible, !summary.snapshot.items.isEmpty {
                        WorkspaceOfflineContent(summary: summary)
                    } else {
                        PIEmptyState(
                            title: "连接服务器后使用 Bots",
                            icon: "person.3"
                        )
                        .padding(.top, PISpacing.s16)
                    }
                } else if connection.info == nil {
                    PIStatusBanner(kind: .info, text: "正在连接服务器…", showsSpinner: true)
                } else {
                    PIEmptyState(
                        title: "当前服务器不支持 Bots",
                        detail: "请将 PI-adaptor 升级至 0.4.0 或更高版本。",
                        actionTitle: "前往服务器管理",
                        action: { model.showSettings(.servers) },
                        icon: "person.3"
                    )
                    .padding(.top, PISpacing.s24)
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

    private func subtitle(for counts: (pending: Int, active: Int)) -> String? {
        if destination == .library { return "此主机的所有项目共用，未添加项目也可配置" }
        if destination != nil { return "独立规划、验证与交付，不更改单人设置" }
        if counts.pending > 0 && counts.active > 0 { return "\(counts.active) 项进行中" }
        if counts.pending > 0 || counts.active > 0 { return nil }
        return "私聊、群聊与团队交付"
    }

    var body: some View {
        if let hostID = model.currentHost?.id, connection.currentHostID == hostID,
           connection.state.isOnline, connection.info?.supports(.workspace) == true {
            let counts = destination == nil ? connection.workspaceInbox.visible?.snapshot.counts(in: projectID) : nil
            PIGroup {
                PIListRow(
                    title: destination == .library ? "角色与团队" : destination == nil ? "Bots" : "改用团队任务",
                    subtitle: subtitle(for: counts ?? (0, 0)),
                    icon: "person.3",
                    iconTint: PIColor.accent,
                    showsChevron: true,
                    showsDivider: false,
                    action: {
                        PIHaptics.light()
                        showing = true
                    }
                ) {
                    if let counts {
                        if counts.pending > 0 {
                            PIStatusPill(text: "\(counts.pending) 待决定", tone: .warning, showsDot: true)
                        } else if counts.active > 0 {
                            PIStatusPill(text: "\(counts.active) 进行中", tone: .accent, showsDot: true)
                        }
                    }
                }
                .accessibilityIdentifier("workspace.open")
            }
            .sheet(isPresented: $showing) {
                WorkspaceSheet(hostID: hostID, preferred: projectID, destination: destination)
            }
        }
    }
}

private struct WorkspaceOfflineContent: View {
    @EnvironmentObject private var model: AppModel
    let summary: WorkspaceSummary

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
                            Text(model.projectDisplayName(hostID: summary.binding.hostID, projectID: item.projectId, fallback: item.projectId)).piRowTitle()
                                .lineLimit(1)
                            Spacer(minLength: PISpacing.s8)
                            PIStatusPill(text: item.stateTitle, tone: .taskStatus(item.status))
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
                    .piRowInsets()
                    if index < summary.snapshot.items.count - 1 {
                        PIRowDivider()
                    }
                }
            }
        }
    }
}

struct WorkspaceSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var connection: ConnectionModel
    @Environment(\.dismiss) private var dismiss
    let hostID: UUID
    let preferred: String?
    let destination: WorkspaceRoute?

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
            } else if let preferred, let project = model.workspaceProjects(hostID: hostID).first(where: { $0.id == preferred }) {
                WorkspaceHome(
                    connection: connection,
                    hostID: hostID,
                    projectID: project.id,
                    name: model.projectDisplayName(hostID: hostID, projectID: project.id, fallback: project.label ?? project.id),
                    destination: destination,
                    close: { dismiss() }
                )
                .id(project.id)
            } else {
                NavigationStack {
                    WorkspacePage {
                        PIEmptyState(title: "没有可用项目", detail: "请先在项目页添加或恢复项目。", icon: "folder")
                            .padding(.top, PISpacing.s24)
                    }
                    .piDetailNavBar("选择项目")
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
            WorkspacePage {
                if let board = store.board {
                    let waitingCount = board.runs.filter { !$0.terminal && !$0.active }.count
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
                    PIStatusBanner(kind: .info, text: "正在加载\(pageTitle)…", showsSpinner: true)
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
                    } else if isRootTab, !isBudgetSettings, !store.isLibrary {
                        ToolbarItem(placement: .topBarLeading) {
                            projectToolbarSwitcher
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
            guard !Task.isCancelled, store.current else { return }
            if !store.isLibrary, !isBudgetSettings, !presented, let destination, store.board != nil {
                presented = true
                store.open(destination)
            }
            while store.current, !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(store.busy ? 3 : 30)) } catch { return }
                await store.refresh()
            }
        }
        .onReceive(connection.workspaceChanges.filter { $0 == .board }.debounce(for: .milliseconds(180), scheduler: RunLoop.main)) { _ in
            if scenePhase == .active && isTabVisible { Task { await store.refresh() } }
        }
        .onReceive(connection.workspaceChanges.filter { $0 == .boardAndModels }) { _ in
            if scenePhase == .active && isTabVisible { Task { await store.refresh(models: true) } }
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
                actionTitle: "重试",
                action: { Task { await store.refresh(models: true) } },
                actionIdentifier: "workspace.refresh"
            )
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.bottom, PISpacing.s12)
        } else if store.saving {
            HStack(spacing: PISpacing.s8) {
                ProgressView().controlSize(.small)
                Text("正在提交…").piCaptionStrong(PIColor.text)
            }
            .piRowInsets(vertical: 10)
            .piGlassCapsule()
            .shadow(color: PIColor.floatingShadow, radius: 12, y: 4)
            .padding(.bottom, PISpacing.s12)
            .accessibilityLabel("正在提交")
        }
    }

    @ViewBuilder
    private var projectToolbarSwitcher: some View {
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
                PIHostBadge(name: name, icon: "folder.fill", iconTint: PIColor.accent, showsChevron: true)
            }
            .accessibilityLabel("切换项目")
            .accessibilityValue(name)
        } else {
            PIHostBadge(name: name, icon: "folder.fill", iconTint: PIColor.accent)
        }
    }

    @ViewBuilder
    private func destinationView(_ route: WorkspaceRoute, board b: WorkspaceBoard) -> some View {
        switch route {
        case .library: WorkspaceLibrary()
        case .tokenActivity: TokenActivityScreen(hostID: store.hostID)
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

        runGroup("待我决定", runs: waiting, allowsCreation: true)
        runGroup("进行中", runs: active, allowsCreation: waiting.isEmpty)

        if board.runs.isEmpty {
            PIEmptyState(
                title: "还没有任务",
                actionTitle: "新建任务",
                action: {
                    PIHaptics.light()
                    newTask()
                },
                actionIdentifier: "workspace.newTask",
                icon: "checklist"
            )
            PIGroup {
                ForEach(board.teams) { team in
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
        }

        runGroup("历史与交付", runs: past, allowsCreation: waiting.isEmpty && active.isEmpty)
    }

    @ViewBuilder
    private func runGroup(_ title: String, runs: [WorkspaceBoard.Run], allowsCreation: Bool) -> some View {
        if !runs.isEmpty {
            let heading = "\(title) · \(runs.count)"
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                if allowsCreation {
                    WorkspaceSectionAction(title: heading, actionTitle: "新建任务", identifier: "workspace.newTask") {
                        PIHaptics.light()
                        newTask()
                    }
                } else {
                    PISectionHeader(text: heading)
                }
                PIGroup {
                    ForEach(runs) { run in
                        if run.terminal {
                            compactRunRow(run, showsDivider: run.id != runs.last?.id)
                        } else {
                            activeRunRow(run)
                            if run.id != runs.last?.id { PIRowDivider() }
                        }
                    }
                }
            }
        }
    }

    private func activeRunRow(_ run: WorkspaceBoard.Run) -> some View {
        WorkspaceLink(route: .task(run.id)) {
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                HStack(spacing: PISpacing.s8) {
                    WorkspaceRunStatusPill(run: run)
                    if !run.routineId.isEmpty {
                        Label("例行", systemImage: "clock.arrow.circlepath")
                            .font(PIFont.metaSmall)
                            .foregroundStyle(PIColor.text2)
                    }
                    Spacer(minLength: 0)
                    Text("第 \(run.taskRevision + 1) 版").piMetadata().monospacedDigit()
                }
                Text(run.goal).piRowTitle().lineLimit(2)
                if let detail = run.statusDetail { Text(detail).piCaption().lineLimit(1) }
                WorkspaceBudgetBar(run: run)
            }
            .multilineTextAlignment(.leading)
        }
    }

    private func compactRunRow(_ run: WorkspaceBoard.Run, showsDivider: Bool) -> some View {
        VStack(spacing: 0) {
            WorkspaceLink(route: .task(run.id), minHeight: PIMetrics.listRowMinHeight) {
                PIRowIcon(systemName: run.statusIcon, tint: run.statusTone.foreground)
                VStack(alignment: .leading, spacing: 3) {
                    Text(run.goal).piRowTitle()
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
            }
            if showsDivider {
                PIRowDivider(leadingInset: 52)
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
            PICard {
                Button { privateChat(chief, board: board) } label: {
                    HStack(spacing: PISpacing.s12) {
                        WorkspaceBotIcon(name: chief.name, id: chief.id, size: 40)
                        HStack(spacing: 6) {
                            Text(chief.name).font(PIFont.navTitle).foregroundStyle(PIColor.text).lineLimit(1)
                            PIStatusPill(text: "首席", tone: .accent)
                        }
                        Spacer(minLength: 0)
                        PIRowChevron()
                    }
                    .frame(minHeight: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PIPressableButtonStyle())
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
            assistantList(board, excluding: chief.id)
        }
    }

    private func assistantList(_ board: WorkspaceBoard, excluding chiefID: String) -> some View {
        VStack(alignment: .leading, spacing: PISpacing.s4) {
            WorkspaceSectionAction(title: "我的助手", actionTitle: "导入模板", identifier: "workspace.templates") {
                store.open(.templates)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: PISpacing.s12) {
                    ForEach(board.bots.filter { $0.id != chiefID }) { bot in
                        Button { privateChat(bot, board: board) } label: {
                            VStack(spacing: 6) {
                                WorkspaceBotIcon(name: bot.name, prompt: bot.prompt, id: bot.id, size: 42)
                                Text(bot.name).piCaptionStrong(PIColor.text).lineLimit(1)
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
                            Text("创建助手").piCaptionStrong(PIColor.accent)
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

        if sortedTopics.isEmpty {
            PIEmptyState(
                title: "还没有讨论话题",
                actionTitle: "新建群聊",
                action: newGroupChat,
                actionIdentifier: "workspace.newGroupChat",
                icon: "bubble.left.and.bubble.right"
            )
        } else {
            VStack(alignment: .leading, spacing: PISpacing.s4) {
                WorkspaceSectionAction(title: "最近讨论 · \(sortedTopics.count)", actionTitle: "新建群聊",
                                       identifier: "workspace.newGroupChat", action: newGroupChat)
                PIGroup {
                    ForEach(Array(sortedTopics.enumerated()), id: \.element.id) { index, topic in
                        topicRow(topic, run: activity[topic.id], showsDivider: index < sortedTopics.count - 1)
                    }
                }
            }
        }
    }

    private func newGroupChat() {
        PIHaptics.light()
        store.open(.newTopic(nil, ""))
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
            WorkspaceLink(route: .topic(topic.id), minHeight: 58) {
                if topic.isPrivate, let primaryBot {
                    WorkspaceBotIcon(name: primaryBot.name, prompt: primaryBot.prompt, id: primaryBot.id, size: 36)
                } else {
                    WorkspaceAvatar(style: topic.isPrivate ? .privateChat : .groupChat, size: 36)
                }
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: PISpacing.s8) {
                        Text(topic.name).piRowTitle()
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
                            Text("正在回复…").piCaption(PIColor.accent)
                        } else if let error = topic.error {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(PIColor.warning)
                            Text(error).piCaption()
                                .lineLimit(1)
                        } else {
                            Text(summary ?? topic.messages.last?.text ?? "还没有消息").piCaption()
                                .lineLimit(1)
                        }
                    }
                }
            }
            if showsDivider {
                PIRowDivider(leadingInset: 64)
            }
        }
    }

    // MARK: - 管理页

    @ViewBuilder
    private func management(_ board: WorkspaceBoard) -> some View {
        PIGroup {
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
                showsChevron: true
            ) {
                store.open(.routines)
            }
            if board.chiefId != nil {
                let ready = board.runs.filter { $0.reflection?.status == "ready" }.count
                let status = board.reviewSettings?.hasEnabledTargets == false ? "已暂停" : "已授权"
                PIListRow(
                    title: "闲时复盘",
                    value: board.idleReview != nil ? status : (ready > 0 ? "\(ready) 份建议" : "未授权"),
                    icon: "moon.stars",
                    iconTint: PIColor.accent,
                    showsChevron: true
                ) {
                    store.open(.reflection)
                }
            }
            PIListRow(title: "Token 活动", icon: "chart.bar.xaxis", iconTint: PIColor.accent,
                      showsChevron: true, showsDivider: false) {
                store.open(.tokenActivity)
            }
            .accessibilityIdentifier("workspace.tokenActivity")
        }

        VStack(alignment: .leading, spacing: PISpacing.s8) {
            WorkspaceModelPickerGroup(title: "默认对话模型")
            WorkspaceFieldNote(text: "仅用于未指定专用模型的助手。")
        }
    }
}
