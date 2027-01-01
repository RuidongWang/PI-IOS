import SwiftUI
import Combine
import PIiOSCore

/// 底部导航「Bots」一级根页：直接进入当前项目的 Bots 工作空间，
/// 支持顶部胶囊切换项目、离线只读摘要，以及未连接/不支持时的清晰引导。
struct WorkspaceRootScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(ConnectionModel.self) private var connection
    @State private var selectedProjectID: String?
    @State private var pendingRunTarget: (id: UUID, projectID: String, runID: String)?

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
            if let host = model.currentHost,
               connection.currentHostID == host.id,
               connection.state.isOnline,
               connection.info?.supports(.workspace) == true {
                let hostID = host.id
                let projects = model.workspaceProjects(hostID: hostID)
                if let active = resolvedProject(in: projects, hostID: hostID) {
                    let projectOptions = projects.map { (id: $0.id, name: projectName($0, hostID: hostID)) }
                    let hostOptions = model.hosts.map { (id: $0.id, name: $0.name, isCurrent: $0.isCurrent) }
                    let activeRunIntent: (id: UUID, runID: String)? = pendingRunTarget.flatMap { target in
                        target.projectID == active.id ? (id: target.id, runID: target.runID) : nil
                    }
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
                            pendingRunTarget = nil
                            model.rememberProject(nextID)
                        },
                        currentHostName: host.name,
                        hostChoices: hostOptions,
                        onSelectHost: { nextHostID in
                            Task { await model.setCurrentHost(id: nextHostID) }
                        },
                        onManageHosts: { model.showSettings(.servers) },
                        pendingRunIntent: activeRunIntent,
                        onConsumeRunIntent: { consumedID in
                            if pendingRunTarget?.id == consumedID {
                                pendingRunTarget = nil
                            }
                        },
                        isTabVisible: model.navigation.root == .workspace,
                        popToRootToken: model.navigation.workspacePopToRootToken,
                        onToast: { model.showToast($0) }
                    )
                    .id("\(hostID.uuidString):\(connection.hostConnectionGeneration):\(active.id)")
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
                        .toolbar {
                            if !model.hosts.isEmpty {
                                ToolbarItem(placement: .topBarLeading) {
                                    PIHostSwitcherMenu(identifier: "workspace.host")
                                }
                            }
                        }
                    }
                }
            } else {
                fallbackRoot
            }
        }
        .task(id: model.navigation.pendingWorkspaceIntent?.id) {
            applyPendingWorkspaceIntent()
        }
        .onChange(of: model.currentHost?.id) { _, _ in
            selectedProjectID = nil
            pendingRunTarget = nil
        }
    }

    private func applyPendingWorkspaceIntent() {
        guard let intent = model.navigation.pendingWorkspaceIntent,
              let consumed = model.consumePendingWorkspaceIntent(id: intent.id) else { return }
        if let projectID = consumed.projectID {
            selectedProjectID = projectID
            model.rememberProject(projectID)
            if let runID = consumed.runID, !runID.isEmpty {
                pendingRunTarget = (id: consumed.id, projectID: projectID, runID: runID)
            } else {
                pendingRunTarget = nil
            }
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
                        WorkspaceOfflineContent(
                            summary: summary,
                            goalLookup: { projectID, runID in
                                connection.workspaceInbox.goalTitle(projectID: projectID, runID: runID)
                            }
                        )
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
            .toolbar {
                if !model.hosts.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        PIHostSwitcherMenu(identifier: "workspace.host")
                    }
                }
            }
        }
    }
}

struct WorkspaceEntry: View {
    @Environment(AppModel.self) private var model
    @Environment(ConnectionModel.self) private var connection
    var projectID: String?
    var destination: WorkspaceRoute?
    var onOpen: (() -> Void)? = nil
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
                        if let onOpen {
                            onOpen()
                        } else {
                            showing = true
                        }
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
    @Environment(AppModel.self) private var model
    let summary: WorkspaceSummary
    let goalLookup: (String, String) -> String?

    var body: some View {
        PIStatusBanner(
            kind: .info,
            text: "离线只读 · 截至 " + summary.date.formatted(date: .abbreviated, time: .shortened),
            detail: (summary.snapshot.truncated ? "仅显示前 80 项。" : "") + "离线仅显示已缓存的任务标题、状态与用量，请联网后核对最新内容并处理验收。"
        )

        PIGroup("团队任务 · \(summary.snapshot.items.count)") {
            ForEach(Array(summary.snapshot.items.enumerated()), id: \.element.id) { index, item in
                let projectTitle = model.projectDisplayName(hostID: summary.binding.hostID, projectID: item.projectId, fallback: item.projectId)
                let cachedGoal = goalLookup(item.projectId, item.id)
                let kindLabel = item.routine ? "例行任务" : "团队任务"
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: PISpacing.s8) {
                        HStack(alignment: .top, spacing: PISpacing.s8) {
                            Text(cachedGoal ?? projectTitle).piRowTitle()
                                .lineLimit(cachedGoal == nil ? 1 : 2)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: PISpacing.s8)
                            PIStatusPill(text: item.stateTitle, tone: .taskStatus(item.status))
                        }
                        HStack(spacing: PISpacing.s8) {
                            if cachedGoal != nil {
                                Text("\(projectTitle) · \(kindLabel)")
                                    .font(PIFont.metaSmall)
                                    .foregroundStyle(PIColor.text3)
                                    .lineLimit(1)
                            } else {
                                Text("\(kindLabel) · \(item.id.prefix(8))")
                                    .font(PIFont.metaMono)
                                    .foregroundStyle(PIColor.text3)
                            }
                            Spacer(minLength: PISpacing.s8)
                            Text("\(item.requests) 次调用 · \(PIFormat.compactTokens(item.tokens)) Token")
                                .font(PIFont.metaSmall)
                                .monospacedDigit()
                                .foregroundStyle(PIColor.text2)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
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
    @Environment(AppModel.self) private var model
    @Environment(ConnectionModel.self) private var connection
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
        .onChange(of: connection.hostConnectionGeneration) { _, _ in dismiss() }
    }
}

struct WorkspaceHome: View {
    enum TopicDeleteGuard: Equatable {
        case allowed(discardsBotDesign: Bool)
        case blockedBySoloRoutine(routineID: String, routineName: String)
        case activeFreeDiscussion(roundID: String)
        case activeReply
    }

    private enum BlockedTopicDelete: Identifiable {
        case soloRoutine(topicName: String, routineID: String, routineName: String)
        case activeFreeDiscussion(topicID: String, topicName: String, roundID: String)
        case activeReply(topicName: String)

        var id: String {
            switch self {
            case .soloRoutine(_, let routineID, _): "routine:\(routineID)"
            case .activeFreeDiscussion(let topicID, _, let roundID): "discussion:\(topicID):\(roundID)"
            case .activeReply(let topicName): "reply:\(topicName)"
            }
        }
    }

    static func topicDeleteGuard(for topic: WorkspaceBoard.Topic, in board: WorkspaceBoard) -> TopicDeleteGuard {
        if let routine = board.routines.first(where: { $0.plan.isSolo && $0.plan.topicId == topic.id }) {
            return .blockedBySoloRoutine(routineID: routine.id, routineName: routine.name)
        }
        if topic.pending != nil {
            if let roundID = topic.pendingDiscussionID {
                return .activeFreeDiscussion(roundID: roundID)
            }
            return .activeReply
        }
        return .allowed(discardsBotDesign: board.botDesign?.topicId == topic.id)
    }

    let connection: ConnectionModel
    @State private var store: WorkspaceStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.displayScale) private var displayScale
    let name: String
    let destination: WorkspaceRoute?
    let close: (() -> Void)?
    let projectChoices: [(id: String, name: String)]
    let onSelectProject: ((String) -> Void)?
    let currentHostName: String?
    let hostChoices: [(id: UUID, name: String, isCurrent: Bool)]
    let onSelectHost: ((UUID) -> Void)?
    let onManageHosts: (() -> Void)?
    let pendingRunIntent: (id: UUID, runID: String)?
    let onConsumeRunIntent: ((UUID) -> Void)?
    let isTabVisible: Bool
    let popToRootToken: Int
    let onToast: ((String) -> Void)?
    @State private var presented = false
    @State private var showingBudgetDefaults = false
    @State private var page = 1
    @State private var pendingTopicDelete: PIDestructiveRequest?
    @State private var blockedTopicDelete: BlockedTopicDelete?

    init(
        connection: ConnectionModel,
        hostID: UUID,
        projectID: String,
        name: String,
        destination: WorkspaceRoute?,
        close: (() -> Void)?,
        projectChoices: [(id: String, name: String)] = [],
        onSelectProject: ((String) -> Void)? = nil,
        currentHostName: String? = nil,
        hostChoices: [(id: UUID, name: String, isCurrent: Bool)] = [],
        onSelectHost: ((UUID) -> Void)? = nil,
        onManageHosts: (() -> Void)? = nil,
        pendingRunIntent: (id: UUID, runID: String)? = nil,
        onConsumeRunIntent: ((UUID) -> Void)? = nil,
        isTabVisible: Bool = true,
        popToRootToken: Int = 0,
        onToast: ((String) -> Void)? = nil
    ) {
        self.connection = connection
        self.name = name
        self.destination = destination
        self.close = close
        self.projectChoices = projectChoices
        self.onSelectProject = onSelectProject
        self.currentHostName = currentHostName
        self.hostChoices = hostChoices
        self.onSelectHost = onSelectHost
        self.onManageHosts = onManageHosts
        self.pendingRunIntent = pendingRunIntent
        self.onConsumeRunIntent = onConsumeRunIntent
        self.isTabVisible = isTabVisible
        self.popToRootToken = popToRootToken
        self.onToast = onToast
        _store = State(initialValue: WorkspaceStore(connection: connection, hostID: hostID, projectID: projectID,
                                                    loadsModels: destination != .taskBudgetDefaults))
    }

#if DEBUG
    init(preview: WorkspaceStore, destination: WorkspaceRoute? = nil, isTabVisible: Bool = false) {
        self.init(connection: preview.previewConnection, hostID: preview.hostID, projectID: preview.projectID,
                  name: preview.projectID, destination: destination, close: nil, isTabVisible: isTabVisible)
        _store = State(initialValue: preview)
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
                    let effectiveRuns = board.runs.map { store.effectiveRun($0) }
                    let waitingCount = effectiveRuns.filter { !$0.terminal && !$0.active }.count + store.pendingApprovals.count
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
        @Bindable var store = store
        NavigationStack(path: $store.routes) {
            rootContent
                .safeAreaInset(edge: .top, spacing: 0) { topStatusBanner }
                .overlay(alignment: .top) { savingPill }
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
                            .safeAreaInset(edge: .top, spacing: 0) { topStatusBanner }
                            .overlay(alignment: .top) { savingPill }
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar(isRootTab ? .hidden : .automatic, for: .tabBar)
                    }
                }
        }
        .environment(store)
        .interactiveDismissDisabled(store.saving || (isBudgetSettings && store.board != nil))
        .alert(pageTitle, isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("知道了") { store.error = nil }
        } message: {
            Text(store.error ?? "")
        }
        .piDestructiveConfirmation(request: $pendingTopicDelete) { request in
            guard let topic = request.payload as? WorkspaceBoard.Topic,
                  !store.blocked,
                  store.board?.topics.contains(where: { $0.id == topic.id }) == true else { return }
            Task {
                if await store.remove(topic.id, from: "topic") {
                    PIHaptics.success()
                    onToast?("已删除「\(topic.name)」")
                }
            }
        }
        .alert(
            blockedTopicDeleteTitle,
            isPresented: Binding(get: { blockedTopicDelete != nil }, set: { if !$0 { blockedTopicDelete = nil } }),
            presenting: blockedTopicDelete
        ) { blocked in
            switch blocked {
            case .soloRoutine(_, let routineID, _):
                Button("查看例行任务") {
                    blockedTopicDelete = nil
                    store.open(.delegation(routineID))
                }
                Button("知道了", role: .cancel) { blockedTopicDelete = nil }
            case .activeFreeDiscussion(let topicID, _, let roundID):
                Button("停止讨论", role: .destructive) {
                    blockedTopicDelete = nil
                    stopDiscussion(topicID: topicID, roundID: roundID)
                }
                Button("取消", role: .cancel) { blockedTopicDelete = nil }
            case .activeReply:
                Button("知道了", role: .cancel) { blockedTopicDelete = nil }
            }
        } message: { blocked in
            switch blocked {
            case .soloRoutine(_, _, let routineName):
                Text("此私聊正在接收例行任务「\(routineName)」的结果。请先删除关联的例行任务，再删除此私聊。")
            case .activeFreeDiscussion:
                Text("请先停止本轮自由讨论，再删除此对话。")
            case .activeReply:
                Text("请等待当前回复结束后再删除此对话。")
            }
        }
        .onChange(of: popToRootToken) { _, _ in
            if pendingRunIntent == nil && !store.routes.isEmpty {
                store.routes.removeAll()
            }
        }
        .task(id: store.board == nil ? nil : pendingRunIntent?.id) {
            guard let intent = pendingRunIntent, store.board != nil else { return }
            await store.openNoticeTarget(intent.runID)
            if !Task.isCancelled { onConsumeRunIntent?(intent.id) }
        }
        .sheet(isPresented: $showingBudgetDefaults, onDismiss: {
            Task { await store.refresh() }
        }) {
            WorkspaceSheet(hostID: store.hostID, preferred: nil, destination: .taskBudgetDefaults)
        }
        .task(id: "\(scenePhase)-\(isTabVisible)") {
            guard scenePhase == .active, isTabVisible else { return }
            await store.refresh(models: true)
            guard !Task.isCancelled, store.current else { return }
            if !store.isLibrary, !isBudgetSettings, !presented, let destination, store.board != nil {
                presented = true
                store.open(destination)
            }
            guard !store.supportsStreaming else { return }
            while store.current, !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(store.busy ? 3 : 30)) } catch { return }
                await store.refresh()
            }
        }
        .onReceive(connection.workspaceStreamEvents) { event in
            store.applyStreamEvent(event)
        }
        .onReceive(
            connection.workspaceChanges
                .filter { $0.scope == .board && ($0.projectID == nil || $0.projectID == store.projectID || store.isLibrary) }
                .debounce(for: .milliseconds(180), scheduler: RunLoop.main)
        ) { _ in
            if scenePhase == .active && isTabVisible { Task { await store.refresh() } }
        }
        .onReceive(connection.workspaceChanges.filter { $0.scope == .boardAndModels }) { _ in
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
                    if store.supportsSoloRoutines {
                        Button("新建例行任务", systemImage: "calendar.badge.plus") {
                            store.open(.compose(.init(routine: true, dispatch: "direct")))
                        }
                    }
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
                    .font(.body.weight(.semibold))
                    .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("新建")
            .disabled(store.board == nil)
        }
    }

    @ViewBuilder
    private var topStatusBanner: some View {
        if store.awaitingReceipt {
            let noticeText = store.pendingSummary.map {
                "上次操作「\($0)」未收到回执，请先核对当前状态，再决定是否按原请求重试。"
            } ?? "未收到上次操作回执，核对状态后再决定是否重试。"
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                PIInlineMessage(kind: .warning, text: noticeText)
                HStack(spacing: PISpacing.s12) {
                    PISecondaryButton(title: "已核对，不重试", isEnabled: !store.saving) {
                        store.acknowledgeUnknown()
                    }
                    PIPrimaryButton(title: "按原请求重试", isEnabled: !store.saving && store.canRetryPending) {
                        Task { await store.retry() }
                    }
                }
            }
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.vertical, PISpacing.s8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(PIColor.separator.opacity(0.65))
                    .frame(height: 1 / max(displayScale, 1))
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
            .padding(.vertical, PISpacing.s8)
            .background(PIColor.page)
        }
    }

    @ViewBuilder
    private var savingPill: some View {
        if store.saving && !store.awaitingReceipt && store.readError == nil {
            HStack(spacing: PISpacing.s8) {
                ProgressView().controlSize(.small)
                Text("正在提交…").piCaptionStrong(PIColor.text)
            }
            .piRowInsets(vertical: 10)
            .piGlassCapsule()
            .shadow(color: PIColor.floatingShadow, radius: 12, y: 4)
            .padding(.top, PISpacing.s8)
            .allowsHitTesting(false)
            .accessibilityLabel("正在提交")
        }
    }

    @ViewBuilder
    private var projectToolbarSwitcher: some View {
        let inbox = connection.workspaceInbox.visible?.snapshot
        let otherPendingCount = projectChoices.reduce(0) { sum, choice in
            guard choice.id != store.projectID else { return sum }
            return sum + (inbox?.counts(in: choice.id).pending ?? 0)
        }
        let hasProjectMenu = projectChoices.count > 1 && onSelectProject != nil
        let hasHostMenu = !hostChoices.isEmpty && (hostChoices.count > 1 || onManageHosts != nil)
        if hasProjectMenu || hasHostMenu {
            Menu {
                if hasProjectMenu, let onSelectProject {
                    Section("项目") {
                        ForEach(projectChoices, id: \.id) { choice in
                            let counts = inbox?.counts(in: choice.id) ?? (pending: 0, active: 0)
                            let title: String = {
                                if counts.pending > 0 { return "\(choice.name) · \(counts.pending) 待处理" }
                                if counts.active > 0 { return "\(choice.name) · \(counts.active) 进行中" }
                                return choice.name
                            }()
                            Button {
                                PIHaptics.selection()
                                onSelectProject(choice.id)
                            } label: {
                                if choice.id == store.projectID {
                                    Label(title, systemImage: "checkmark")
                                } else {
                                    Text(title)
                                }
                            }
                        }
                    }
                }
                if hasHostMenu {
                    Section(currentHostName.map { "服务器 · \($0)" } ?? "服务器") {
                        if let onSelectHost {
                            ForEach(hostChoices, id: \.id) { host in
                                Button {
                                    PIHaptics.selection()
                                    onSelectHost(host.id)
                                } label: {
                                    if host.isCurrent {
                                        Label(host.name, systemImage: "checkmark")
                                    } else {
                                        Text(host.name)
                                    }
                                }
                            }
                        }
                        if let onManageHosts {
                            Button("服务器管理", systemImage: "server.rack", action: onManageHosts)
                        }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    PIHostBadge(name: name, icon: "folder.fill", iconTint: PIColor.accent, showsChevron: true)
                    if otherPendingCount > 0 {
                        Circle()
                            .fill(PIColor.warning)
                            .frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                    }
                }
            }
            .accessibilityLabel("切换项目或服务器")
            .accessibilityValue(otherPendingCount > 0 ? "\(name)，其他项目有 \(otherPendingCount) 项待处理" : name)
            .accessibilityIdentifier("workspace.projectSwitcher")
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
        case .editRoutine(let id):
            if let routine = b.routines.first(where: { $0.id == id }), store.supportsRoutineEdit {
                WorkspaceComposer(routine: routine, board: b).id(id)
            } else {
                WorkspacePage {
                    PIEmptyState(title: store.supportsRoutineEdit ? "例行任务已移除" : "请更新主机后再编辑例行任务", icon: "calendar")
                }
            }
        case .reflection: WorkspaceReflectionScreen()
        }
    }

    // MARK: - 任务页

    private func newTask() {
        store.open(.compose(.init(dispatch: store.board?.chiefId == nil ? nil : "chief")))
    }

    @ViewBuilder
    private func tasks(_ board: WorkspaceBoard) -> some View {
        let effectiveRuns = board.runs.map { store.effectiveRun($0) }
        let waiting = effectiveRuns.filter { !$0.terminal && !$0.active }
        let active = effectiveRuns.filter(\.active)
        let past = effectiveRuns.filter(\.terminal)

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
        let liveActors = store.liveActors(forRun: run.id)
        let runApprovals = store.approvals(forRun: run.id)
        let liveHint: String? = {
            if let pending = runApprovals.first { return "\(pending.botName) 正在等待审批" }
            guard !liveActors.isEmpty else { return nil }
            if liveActors.count == 1, let actor = liveActors.first {
                let verb = WorkspacePolicyLabel.stageRole(actor.kind, run: run).verb
                return "\(run.member(actor.botId)) 正在\(verb)…"
            }
            let names = liveActors.prefix(3).map { run.member($0.botId) }.joined(separator: "、")
            let verb = WorkspacePolicyLabel.stageRole("write", run: run).verb
            return "\(names) 正在并行\(verb)…"
        }()
        return WorkspaceLink(route: .task(run.id)) {
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                HStack(spacing: PISpacing.s8) {
                    WorkspaceRunStatusPill(run: run)
                    if !runApprovals.isEmpty {
                        PIStatusPill(text: "需审批", icon: "hand.raised.fill", tone: .warning)
                    }
                    Spacer(minLength: PISpacing.s4)
                    Text("第 \(run.taskRevision + 1) 版")
                        .piMetadata(PIColor.text3)
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Text(run.goal).piRowTitle().lineLimit(2)
                if let liveHint {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini).tint(PIColor.accent)
                        Text(liveHint).piCaption(PIColor.text2).lineLimit(1)
                    }
                } else if !run.routineId.isEmpty {
                    HStack(spacing: 6) {
                        Label(run.manualRoutine == true ? "手动执行" : "例行任务",
                              systemImage: run.manualRoutine == true ? "play.circle" : "clock.arrow.circlepath")
                            .font(PIFont.metaSmall)
                            .foregroundStyle(PIColor.text2)
                            .fixedSize(horizontal: true, vertical: false)
                        if let detail = run.statusDetail {
                            Text("·").foregroundStyle(PIColor.text3)
                            Text(detail).piCaption().lineLimit(1)
                        }
                    }
                } else if let detail = run.statusDetail {
                    Text(detail).piCaption().lineLimit(1)
                }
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
                    Text("\(run.stateTitle) · \(run.requests) 次调用 · \(PIFormat.compactTokens(run.tokens)) Token")
                        .font(PIFont.metaSmall)
                        .monospacedDigit()
                        .foregroundStyle(PIColor.text2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: PISpacing.s8)
            }
            if showsDivider {
                PIRowDivider(leadingInset: 52)
            }
        }
    }

    // MARK: - 讨论页

    static func matchingPrivateTopic(for bot: WorkspaceBoard.Bot, in topics: [WorkspaceBoard.Topic]) -> WorkspaceBoard.Topic? {
        let privateTopics = topics.filter { $0.botId == bot.id }
        let latestActivity: (WorkspaceBoard.Topic, WorkspaceBoard.Topic) -> Bool = {
            ($0.messages.last?.at ?? 0) < ($1.messages.last?.at ?? 0)
        }
        if let exact = privateTopics.filter({ $0.members.first?.version == bot.version }).max(by: latestActivity) {
            return exact
        }
        return privateTopics.max(by: latestActivity)
    }

    private func privateChat(_ bot: WorkspaceBoard.Bot, board: WorkspaceBoard) {
        if let recent = Self.matchingPrivateTopic(for: bot, in: board.topics) {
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
                            .frame(width: 76)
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
                            Text("创建助手").piCaptionStrong(PIColor.accent).lineLimit(1)
                        }
                        .frame(width: 76)
                    }
                    .buttonStyle(PIPressableButtonStyle())
                }
            }
        }
    }

    @ViewBuilder
    private func discussions(_ board: WorkspaceBoard) -> some View {
        let effectiveRuns = board.runs.map { store.effectiveRun($0) }
        let activity = Dictionary(grouping: effectiveRuns.filter { !$0.topicId.isEmpty }, by: \.topicId)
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
                        topicRow(topic, board: board, run: activity[topic.id], showsDivider: index < sortedTopics.count - 1)
                    }
                }
            }
        }
    }

    private var blockedTopicDeleteTitle: String {
        switch blockedTopicDelete {
        case .soloRoutine(let topicName, _, _): "无法删除「\(topicName)」"
        case .activeFreeDiscussion(_, let topicName, _): "「\(topicName)」正在自由讨论"
        case .activeReply(let topicName): "「\(topicName)」正在回复中"
        case nil: ""
        }
    }

    private func requestDeleteTopic(_ topic: WorkspaceBoard.Topic, in board: WorkspaceBoard) {
        let latestBoard = store.board ?? board
        guard let latestTopic = latestBoard.topics.first(where: { $0.id == topic.id }) else { return }
        switch Self.topicDeleteGuard(for: latestTopic, in: latestBoard) {
        case .blockedBySoloRoutine(let routineID, let routineName):
            blockedTopicDelete = .soloRoutine(topicName: latestTopic.name, routineID: routineID, routineName: routineName)
        case .activeFreeDiscussion(let roundID):
            blockedTopicDelete = .activeFreeDiscussion(topicID: latestTopic.id, topicName: latestTopic.name, roundID: roundID)
        case .activeReply:
            blockedTopicDelete = .activeReply(topicName: latestTopic.name)
        case .allowed(let discardsBotDesign):
            pendingTopicDelete = PIDestructiveRequest(
                id: "workspace.home.topic.delete",
                title: "删除「\(latestTopic.name)」？",
                consequence: discardsBotDesign
                    ? "将同时删除此讨论、对应记忆及未创建的助手方案，无法恢复。"
                    : "将同时删除此讨论与对应记忆，关联任务记录不受影响，无法恢复。",
                payload: latestTopic
            )
        }
    }

    private func stopDiscussion(topicID: String, roundID: String) {
        guard let snapshot = store.board else { return }
        PIHaptics.light()
        var command = WorkspaceCommand(.stopDiscussion, id: roundID)
        command.topicId = topicID
        Task { await store.apply(command, snapshot: snapshot) }
    }

    private func newGroupChat() {
        PIHaptics.light()
        store.open(.newTopic(nil, ""))
    }

    private func topicDate(_ topic: WorkspaceBoard.Topic, run: WorkspaceBoard.Run?) -> Int {
        max(topic.messages.last?.at ?? 0, run?.steps.last?.at ?? run?.createdAt ?? 0)
    }

    private func topicRow(_ topic: WorkspaceBoard.Topic, board: WorkspaceBoard, run: WorkspaceBoard.Run?, showsDivider: Bool) -> some View {
        let date = topicDate(topic, run: run)
        let lastTime = date > 0 ? Date(timeIntervalSince1970: Double(date) / 1000) : nil
        let summary = date > (topic.messages.last?.at ?? 0) ? run.map { $0.stateTitle + " · " + $0.goal } : nil
        let primaryBot = topic.members.first { $0.id == topic.botId } ?? topic.members.first
        let topicApprovals = store.approvals(forTopic: topic.id)
        let liveChat = store.liveChatActors(forTopic: topic.id)
        let liveRunActors = run.map { store.liveActors(forRun: $0.id) } ?? []
        return VStack(spacing: 0) {
            HStack(spacing: PISpacing.s4) {
                NavigationLink(value: WorkspaceRoute.topic(topic.id)) {
                    HStack(spacing: PISpacing.s12) {
                        if topic.isPrivate, let primaryBot {
                            WorkspaceBotIcon(name: primaryBot.name, prompt: primaryBot.prompt, id: primaryBot.id, size: 36)
                        } else {
                            WorkspaceAvatar(style: topic.isPrivate ? .privateChat : .groupChat, size: 36)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: PISpacing.s8) {
                                Text(topic.name).piRowTitle()
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                if !topicApprovals.isEmpty {
                                    PIStatusPill(text: "需审批", tone: .warning)
                                }
                                Spacer(minLength: PISpacing.s4)
                                if let lastTime {
                                    Text(lastTime.formatted(.relative(presentation: .named)))
                                        .font(PIFont.metaSmall)
                                        .foregroundStyle(PIColor.text3)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                            HStack(spacing: 6) {
                                if let pending = topicApprovals.first {
                                    Text("\(pending.botName) 正在等待审批").piCaption(PIColor.text2).lineLimit(1)
                                } else if let chatActor = liveChat.first {
                                    ProgressView().controlSize(.mini).tint(PIColor.accent)
                                    Text("\(store.botName(chatActor.botId)) 正在回复…").piCaption(PIColor.text2).lineLimit(1)
                                } else if let runActor = liveRunActors.first, let run {
                                    ProgressView().controlSize(.mini).tint(PIColor.accent)
                                    let verb = WorkspacePolicyLabel.stageRole(runActor.kind, run: run).verb
                                    Text("\(run.member(runActor.botId)) 正在\(verb)…").piCaption(PIColor.text2).lineLimit(1)
                                } else if topic.pending != nil {
                                    ProgressView().controlSize(.mini)
                                    Text(topic.pendingDiscussionID == nil ? "正在回复…" : topic.discussionActivity).piCaption(PIColor.text2).lineLimit(1)
                                } else if let error = topic.error {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.caption2)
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
                    .padding(.leading, PISpacing.s16)
                    .padding(.vertical, PISpacing.s12)
                    .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PIPressableButtonStyle())
                .accessibilityIdentifier("workspace.topic.\(topic.id)")

                Menu {
                    if let roundID = topic.pendingDiscussionID {
                        Button("停止讨论", systemImage: "stop.circle") {
                            stopDiscussion(topicID: topic.id, roundID: roundID)
                        }
                    }
                    Button("删除讨论", systemImage: "trash", role: .destructive) {
                        PIHaptics.light()
                        requestDeleteTopic(topic, in: board)
                    }
                    .accessibilityIdentifier("workspace.topic.\(topic.id).delete")
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(PIColor.text3)
                        .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                        .contentShape(Rectangle())
                }
                .disabled(store.blocked)
                .padding(.trailing, PISpacing.s4)
                .accessibilityLabel("「\(topic.name)」操作")
                .accessibilityIdentifier("workspace.topic.\(topic.id).more")
            }
            .contextMenu {
                if let roundID = topic.pendingDiscussionID {
                    Button("停止讨论", systemImage: "stop.circle") {
                        stopDiscussion(topicID: topic.id, roundID: roundID)
                    }
                }
                Button("删除讨论", systemImage: "trash", role: .destructive) {
                    requestDeleteTopic(topic, in: board)
                }
                .disabled(store.blocked)
            }
            if showsDivider {
                PIRowDivider(leadingInset: 64)
            }
        }
    }

    // MARK: - 管理页

    @ViewBuilder
    private func management(_ board: WorkspaceBoard) -> some View {
        let supportsBudgetDefaults = (connection.info?.supports(.workspaceLibrary) == true && connection.info?.supports(.workspaceTaskBudget) == true)
            || (board.sharedLibrary == true && board.supportsUnlimitedTaskBudget == true)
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
            if supportsBudgetDefaults {
                PIListRow(
                    title: "Bots 任务默认预算",
                    subtitle: store.usesLegacyWorkspace ? "新任务的执行预算" : board.taskBudgetDefaults.map { defaults in
                        WorkspacePolicyLabel.compactManagementSubtitle(defaults)
                    } ?? "默认预算、工具权限与交付策略",
                    icon: "gauge.with.dots.needle.50percent",
                    iconTint: PIColor.accent,
                    showsChevron: true,
                    showsDivider: true
                ) {
                    PIHaptics.light()
                    showingBudgetDefaults = true
                }
                .accessibilityIdentifier("workspace.management.taskBudgetDefaults")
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
            .accessibilityIdentifier("workspace.management.routines")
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

        WorkspaceModelPickerGroup(title: "默认对话模型")

        if isRootTab, !hostChoices.isEmpty {
            PIGroup("当前服务器") {
                if hostChoices.count > 1, let onSelectHost {
                    Menu {
                        ForEach(hostChoices, id: \.id) { host in
                            Button {
                                PIHaptics.selection()
                                onSelectHost(host.id)
                            } label: {
                                if host.isCurrent {
                                    Label(host.name, systemImage: "checkmark")
                                } else {
                                    Text(host.name)
                                }
                            }
                        }
                        if let onManageHosts {
                            Divider()
                            Button("服务器管理", systemImage: "server.rack", action: onManageHosts)
                        }
                    } label: {
                        HStack(spacing: PISpacing.s12) {
                            PIRowIcon(systemName: "server.rack", tint: PIColor.accent)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(currentHostName ?? "服务器").piRowTitle()
                                Text("共 \(hostChoices.count) 台，点按切换").piCaption()
                            }
                            Spacer(minLength: PISpacing.s8)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(PIColor.text3)
                                .accessibilityHidden(true)
                        }
                        .piRowInsets()
                        .frame(minHeight: PIMetrics.listRowMinHeight)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PIPressableButtonStyle())
                    .accessibilityLabel("切换服务器，当前 \(currentHostName ?? "服务器")")
                    .accessibilityIdentifier("workspace.management.hostSwitcher")
                } else if let onManageHosts {
                    PIListRow(
                        title: currentHostName ?? "服务器",
                        subtitle: "查看连接或切换其他服务器",
                        icon: "server.rack",
                        iconTint: PIColor.accent,
                        showsChevron: true,
                        showsDivider: false,
                        action: onManageHosts
                    )
                    .accessibilityIdentifier("workspace.management.hostSwitcher")
                }
            }
        }
    }
}
