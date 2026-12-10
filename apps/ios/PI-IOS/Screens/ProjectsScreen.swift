import SwiftUI
import PIiOSCore
import PIiOSNet

/// S-01 项目（根）。
///
/// 数据只来自服务器：`project/list` 与 `session/list`；注册走 `project/browse` + `project/register`，
/// 新建会话走 `session/create`。未连接、无数据、加载失败各自一个状态，没有示例数据。
struct ProjectsScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var connection: ConnectionModel

    @State private var showingBrowser = false
    @State private var actionError: String?
    @State private var currentProjectId: String?
    @State private var selectedProject: (project: RACPProjectSummary, hostID: UUID)?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PISpacing.s24) {
                    serverCard
                    content
                }
                .padding(.horizontal, PIMetrics.pageMargin)
                .padding(.top, PISpacing.s8)
                .padding(.bottom, PISpacing.s32)
            }
            .piPageBackground()
            .piMessageAlert(title: "操作未完成", message: $actionError)
            .piRootNavBar("项目", onMenu: model.openSidebar) {
                Button(action: openProjectBrowser) {
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(PIColor.text)
                        .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("添加项目")
                .accessibilityIdentifier("projects.add")
                .disabled(!canOpenProjectBrowser)
            }
            .refreshable {
                if connection.state.isOnline { await refresh() }
            }
            .task { await connection.startFixtureCatalogRefreshIfApplicable() }
            .onChange(of: model.currentHost?.id) { _, _ in
                currentProjectId = nil
                selectedProject = nil
                actionError = nil
            }
            .sheet(isPresented: $showingBrowser) {
                ProjectBrowserSheet(
                    initialPath: initialBrowserPath,
                    existingProjects: projectRegistrationTargets
                ) { path, name in
                    try await register(path: path, name: name)
                }
            }
            .sheet(isPresented: projectDetailBinding) {
                if let (project, hostID) = selectedProject {
                    ProjectDetailSheet(
                        project: project,
                        initialName: projectDisplayName(project),
                        onOpenSession: { session in
                            selectedProject = nil
                            Task { await open(session) }
                        },
                        onNewSession: {
                            selectedProject = nil
                            Task { await createSession(projectID: project.id, hostID: hostID) }
                        },
                        onArchive: {
                            archive(project)
                            selectedProject = nil
                        },
                        onDelete: {
                            delete(project, hostID: hostID)
                            selectedProject = nil
                        },
                        onRestore: {
                            restore(project)
                        }
                    )
                }
            }
        }
    }

    private var projectDetailBinding: Binding<Bool> {
        Binding(
            get: { selectedProject != nil },
            set: { if !$0 { selectedProject = nil } }
        )
    }

    private var initialBrowserPath: String? {
        guard let hostID = model.currentHost?.id else { return nil }
        return model.projectBrowserPath(hostID: hostID)
    }

    private var projectRegistrationTargets: [ProjectRegistrationTarget] {
        guard let hostID = model.currentHost?.id else { return [] }
        return connection.projects.filter {
            !model.isProjectDeleted(hostID: hostID, projectID: $0.id)
        }.map { project in
            ProjectRegistrationTarget(
                projectId: project.id,
                displayName: projectDisplayName(project, hostID: hostID),
                path: model.projectBinding(hostID: hostID, projectID: project.id)?.path
            )
        }
    }

    private var activeProjects: [RACPProjectSummary] {
        guard let hostID = model.currentHost?.id else { return [] }
        return connection.projects.filter {
            !model.isProjectDeleted(hostID: hostID, projectID: $0.id)
                && !model.isProjectArchived(hostID: hostID, projectID: $0.id)
        }
    }

    private var archivedProjects: [RACPProjectSummary] {
        guard let hostID = model.currentHost?.id else { return [] }
        return connection.projects.filter {
            !model.isProjectDeleted(hostID: hostID, projectID: $0.id)
                && model.isProjectArchived(hostID: hostID, projectID: $0.id)
        }
    }

    private var activeProjectId: String? {
        if let currentProjectId,
           activeProjects.contains(where: { $0.id == currentProjectId }) {
            return currentProjectId
        }
        if let hostID = model.currentHost?.id,
           let remembered = model.lastProjectID(for: hostID),
           activeProjects.contains(where: { $0.id == remembered }) {
            return remembered
        }
        return activeProjects.first?.id
    }

    @ViewBuilder
    private var content: some View {
        if let stage = connection.catalogLoadStage {
            ProgressView(value: stage == .projects ? 0 : 1, total: 2) {
                Text(stage == .projects ? "正在加载服务器项目" : "正在加载会话")
                    .font(PIFont.captionStrong)
                    .foregroundStyle(PIColor.text)
            }
            .progressViewStyle(.linear)
            // 加载进度不是可交互元素，accent 只留给可交互（quiet-v2 §2）。
            .tint(PIColor.text2)
            .accessibilityIdentifier(stage == .projects ? "projects.catalog.projects" : "projects.catalog.sessions")
        } else if let error = connection.catalogError {
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                PIStatusBanner(
                    kind: connection.hasLoadedCatalog ? .warning : .danger,
                    text: connection.hasLoadedCatalog ? "项目和会话可能不是最新" : "项目未加载",
                    detail: error
                )
                let canRetry = canRetryCatalog
                PISecondaryButton(title: canRetry ? "重试" : connection.state.displayText, isEnabled: canRetry) {
                    Task { await retryCatalog() }
                }
                .accessibilityIdentifier("projects.catalog.retry")
            }
        }

        if connection.hasLoadedCatalog, connection.state.isOnline || connection.isRefreshingCatalog || connection.catalogError != nil {
            projectsSection
            if activeProjectId != nil { sessionsSection }
        } else if !connection.state.isOnline, !connection.isRefreshingCatalog, connection.catalogError == nil {
            // R5：空态只留状态 + 一个动作，不再解释隧道。
            PIEmptyState(
                title: connection.state.displayText,
                actionTitle: "打开设置",
                action: { model.switchRoot(.settings) },
                actionIdentifier: "projects.openSettings"
            )
        }
    }

    private var serverCard: some View {
        // 顶部身份摘要用 inset 表面（分段槽），和下面的项目/会话清单区分开。
        PICard(surface: .inset) {
            if let host = model.currentHost {
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    HStack(alignment: .center, spacing: PISpacing.s12) {
                        Image(systemName: "server.rack")
                            .font(.system(size: 17, weight: .regular))
                            .foregroundStyle(PIColor.text2)
                            .frame(width: 24)
                            .accessibilityHidden(true)
                        Text(host.name)
                            .font(PIFont.listTitle.weight(.semibold))
                            .foregroundStyle(PIColor.text)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: PISpacing.s8)
                        HStack(spacing: 5) {
                            Circle()
                                .fill(connection.state.dotTint)
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                            Text(connection.state.displayText)
                                .font(PIFont.caption)
                                .foregroundStyle(PIColor.text2)
                        }
                        .layoutPriority(1)
                    }
                    Text("\(host.address) · \(host.pairingText)")
                        .font(PIFont.metaMono)
                        .foregroundStyle(PIColor.text2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 36)
                }
            } else {
                Label("未配置服务器", systemImage: "server.rack")
                    .font(PIFont.listTitle)
                    .foregroundStyle(PIColor.text2)
            }
        }
    }

    // MARK: - 项目

    private var projectsSection: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PISectionHeader(text: "项目")
            if activeProjects.isEmpty {
                // R5：一句话 + 一个动作。加号与这里执行同一件事，只保留可见的那个。
                PIEmptyState(
                    title: "没有项目",
                    actionTitle: "添加项目",
                    action: openProjectBrowser,
                    actionIdentifier: "projects.addProject"
                )
            } else {
                PIGroup {
                    ForEach(Array(activeProjects.enumerated()), id: \.element.id) { index, project in
                        ProjectSummaryRow(
                            projectID: project.id,
                            name: projectDisplayName(project),
                            sessionCount: sessionCount(for: project.id),
                            runningCount: statusCount(for: project.id, kind: .running),
                            pendingCount: statusCount(for: project.id, kind: .pending),
                            isCurrent: activeProjectId == project.id,
                            showsDivider: index < activeProjects.count - 1,
                            action: { openProjectDetails(project) }
                        )
                    }
                }

            }
            if !archivedProjects.isEmpty {
                PISectionHeader(text: "已归档 · \(archivedProjects.count)")
                    .padding(.top, PISpacing.s8)
                PIGroup {
                    ForEach(Array(archivedProjects.enumerated()), id: \.element.id) { index, project in
                        PIListRow(
                            title: projectDisplayName(project),
                            value: "恢复",
                            icon: "archivebox",
                            iconTint: PIColor.text3,
                            showsChevron: false,
                            showsDivider: index < archivedProjects.count - 1,
                            action: { restore(project) }
                        )
                        .accessibilityIdentifier("projects.archived.\(project.id)")
                    }
                }
            }
        }
    }

    private func projectDisplayName(_ project: RACPProjectSummary) -> String {
        guard let hostID = model.currentHost?.id else {
            return project.label ?? project.id
        }
        return projectDisplayName(project, hostID: hostID)
    }

    private func projectDisplayName(_ project: RACPProjectSummary, hostID: UUID) -> String {
        model.projectDisplayName(
            hostID: hostID,
            projectID: project.id,
            fallback: project.label ?? project.id
        )
    }

    private func sessionCount(for projectId: String) -> Int {
        let excluded: Set<String>
        if let hostID = model.currentHost?.id {
            excluded = Set(
                model.sessionBindings.lazy
                    .filter { $0.hostID == hostID && $0.isDeleted }
                    .map(\.sessionID)
            )
        } else {
            excluded = []
        }
        return ProjectSessionRules.totalSessionCount(
            connection.sessions,
            projectID: projectId,
            excludingSessionIDs: excluded
        )
    }

    private enum SessionStatusKind {
        case running
        case pending
    }

    private func statusCount(for projectId: String, kind: SessionStatusKind) -> Int {
        sessions(for: projectId).filter { session in
            guard isSessionVisible(projectId: projectId, sessionID: session.id) else { return false }
            switch kind {
            case .running:
                return SessionStatusDisplay.isRunning(session.status)
            case .pending:
                return SessionStatusDisplay.isPending(session.status)
            }
        }.count
    }

    private func sessions(for projectId: String) -> [RACPSessionSummary] {
        connection.sessions.filter { $0.projectId == projectId }
    }

    private func isSessionVisible(projectId: String, sessionID: String) -> Bool {
        guard let hostID = model.currentHost?.id,
              let binding = model.sessionBinding(hostID: hostID, sessionID: sessionID)
        else { return false }
        return !binding.isArchived && !binding.isDeleted
    }

    // MARK: - 会话

    private var sessionsSection: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PISectionHeader(text: "会话")
            let visible = visibleSessions
            PIGroup {
                if visible.isEmpty {
                    PIListRow(
                        title: "没有会话",
                        isReadOnly: true,
                        showsDivider: true
                    )
                } else {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { _, session in
                        PIListRow(
                            title: model.sessionDisplayTitle(for: session, hostID: model.currentHost?.id),
                            subtitle: sessionSubtitle(session),
                            icon: "bubble.left.and.bubble.right",
                            showsChevron: true,
                            showsDivider: true,
                            action: { Task { await open(session) } }
                        )
                        .accessibilityIdentifier("projects.session.\(session.id)")
                    }
                }
                newSessionRow
            }
        }
    }

    private var newSessionRow: some View {
        PIListRow(
            title: "新建会话",
            icon: "plus.circle",
            iconTint: PIColor.accent,
            isEnabled: connection.state.isOnline && activeProjectId != nil && !connection.sessionActionInFlight,
            showsChevron: true,
            showsDivider: false,
            action: {
                guard let projectID = activeProjectId, let hostID = model.currentHost?.id else { return }
                Task { await createSession(projectID: projectID, hostID: hostID) }
            }
        )
        .accessibilityIdentifier("projects.newSession")
    }

    private var visibleSessions: [RACPSessionSummary] {
        guard let activeProjectId else { return [] }
        return connection.sessions.filter {
            $0.projectId == activeProjectId
                && isSessionVisible(projectId: activeProjectId, sessionID: $0.id)
        }
    }

    /// 副标题只放状态数据（R3）：状态 + 消息数。会话 ID 与 revision 属于机器数据，
    /// 用户不需要核对，所以不显示。
    private func sessionSubtitle(_ session: RACPSessionSummary) -> String {
        var parts: [String] = []
        if let status = session.status { parts.append(SessionStatusDisplay.text(status)) }
        if let hostID = model.currentHost?.id,
           let count = model.sessionBinding(hostID: hostID, sessionID: session.id)?.messageCount {
            parts.append("\(count) 条")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - 动作

    private func refresh() async {
        await connection.refreshRemote()
    }

    private func retryCatalog() async {
        if connection.state.isOnline {
            await refresh()
            return
        }
        switch connection.state {
        case .offline, .updateBacklog:
            if let hostID = model.currentHost?.id {
                await model.setCurrentHost(id: hostID)
            }
        default:
            break
        }
    }

    private var canRetryCatalog: Bool {
        switch connection.state {
        case .online, .offline, .updateBacklog: return model.currentHost != nil
        default: return false
        }
    }

    private func openProjectBrowser() {
        guard model.currentHost != nil else {
            model.showToast("请先添加一台服务器")
            model.switchRoot(.settings)
            return
        }
        guard canOpenProjectBrowser else {
            model.showToast(connection.catalogError == nil
                ? "项目列表尚未加载完成，请稍后重试"
                : "项目列表加载失败，请先重试")
            if connection.state.isOnline {
                Task { await refresh() }
            }
            return
        }
        showingBrowser = true
    }

    private var canOpenProjectBrowser: Bool {
        connection.state.isOnline
            && connection.hasLoadedCatalog
            && connection.catalogError == nil
    }

    /// 项目行只有一个去向：详情浮层。会话续接、改名、归档、删除都在浮层里，
    /// 行上不再并列第二个入口（quiet-v2 R10）。
    private func openProjectDetails(_ project: RACPProjectSummary) {
        guard let hostID = model.currentHost?.id else { return }
        currentProjectId = project.id
        model.rememberProject(project.id)
        selectedProject = (project, hostID)
    }

    private func restore(_ project: RACPProjectSummary) {
        guard let hostID = model.currentHost?.id else { return }
        model.setProjectArchived(hostID: hostID, projectID: project.id, archived: false)
        // 恢复**不**改「当前项目」。
        //
        // 归档时 `archive(_:)` 会把 currentProjectId 清掉（被归档的项目不能是当前项目）。
        // 恢复如果再把它设回被恢复的项目，用户原本在看 P1，恢复一下 P2 会静默把
        // 会话区切到 P2 的会话——P1 的会话从列表里消失，用户没做任何选择却丢了上下文。
        //
        // `activeProjectId` 有兜底：当前项目为空时取第一个活跃项目，或取上次记住的。
        // 这里只清掉失效的 currentProjectId，让兜底逻辑接手。
        if currentProjectId == project.id {
            currentProjectId = nil
        }
        // 记住的项目也要清：打开 P2 详情时记下的是 P2，恢复 P2 让它重新变活跃，
        // 兜底就会选中 P2，把用户从 P1 静默切走。清掉后兜底回到第一个活跃项目。
        model.rememberProject(nil)
        model.showToast("已恢复项目「\(projectDisplayName(project))」")
    }

    private func archive(_ project: RACPProjectSummary) {
        guard let hostID = model.currentHost?.id else { return }
        model.setProjectArchived(hostID: hostID, projectID: project.id, archived: true)
        if currentProjectId == project.id {
            currentProjectId = nil
            advanceCurrentProject(excluding: project.id)
        }
        model.showToast("已归档项目「\(projectDisplayName(project))」")
    }

    private func delete(_ project: RACPProjectSummary, hostID: UUID) {
        guard hostID == model.currentHost?.id else { return }
        let name = projectDisplayName(project, hostID: hostID)
        guard model.deleteProjectLocally(hostID: hostID, projectID: project.id, name: name) else {
            if model.saveError == nil { actionError = "项目删除未保存，请重试。" }
            return
        }
        if currentProjectId == project.id {
            currentProjectId = nil
            advanceCurrentProject(excluding: project.id)
        }
        model.showToast("已从本机删除项目「\(name)」")
    }

    private func advanceCurrentProject(excluding projectID: String) {
        if let next = activeProjects.first(where: { $0.id != projectID }) {
            currentProjectId = next.id
            model.rememberProject(next.id)
        } else {
            model.rememberProject(nil)
        }
    }

    private func register(path: String, name: String) async throws {
        guard let hostID = model.currentHost?.id else {
            throw ProjectRegistrationIssue.missingHost
        }
        guard model.isCurrentHostPaired else {
            throw ProjectRegistrationIssue.notPaired
        }
        guard connection.state.isOnline else {
            throw ProjectRegistrationIssue.offline
        }
        guard connection.hasLoadedCatalog, connection.catalogError == nil else {
            throw ProjectRegistrationIssue.catalogUnavailable
        }

        let normalizedPath = ProjectDirectoryRules.normalizedPath(path)
        // Freeze the connection identity before awaiting: the user may switch
        // servers while registerProject is in flight.
        let connectionGeneration = connection.currentConnectionGeneration
        let wasCurrentHost = { model.currentHost?.id == hostID }
        let previous = model.projectBinding(hostID: hostID, path: normalizedPath)
        let listedProjectIDs = Set(connection.projects.map(\.id))
        let registrationTargets = projectRegistrationTargets
        do {
            let project = try await connection.registerProject(path: normalizedPath)
            let wasAlreadyListed = listedProjectIDs.contains(project.id)
                || previous?.projectID == project.id
            let normalizedName = ProjectRegistrationRules.normalizedName(name)
            let unresolvedConflict = registrationTargets.contains {
                $0.projectId != project.id
                    && $0.path == nil
                    && ProjectRegistrationRules.normalizedName($0.displayName) == normalizedName
            }
            let recordedName = unresolvedConflict
                ? ProjectRegistrationRules.uniqueName(
                    base: normalizedName,
                    existing: registrationTargets.filter { $0.projectId != project.id }
                )
                : normalizedName
            model.recordProjectBinding(
                hostID: hostID,
                projectID: project.id,
                path: normalizedPath,
                name: recordedName
            )
            model.rememberProjectBrowserPath(hostID: hostID, path: normalizedPath)
            guard wasCurrentHost(), connection.currentConnectionGeneration == connectionGeneration else {
                // The project was registered on the original server, but the UI
                // is now looking at another one. Do not write A's project id into
                // B's current-project state.
                model.showToast("项目已在原服务器注册；切回该服务器后可继续")
                return
            }
            currentProjectId = project.id
            model.rememberProject(project.id)
            await connection.refreshRemote()
            actionError = nil
            if recordedName != normalizedName {
                model.showToast("名称重复，已改为「\(recordedName)」")
            } else if previous?.projectID == project.id || wasAlreadyListed {
                if previous?.name != recordedName {
                    model.showToast("已更新并切换为当前项目")
                } else {
                    model.showToast("已存在，已切换为当前项目")
                }
            } else {
                model.showToast("已注册项目「\(recordedName)」")
            }
        } catch {
            actionError = ConnectionErrorText.describe(error)
            throw error
        }
    }

    private func createSession(projectID: String, hostID: UUID) async {
        do {
            try await model.createAndOpenSession(projectID: projectID, hostID: hostID)
        } catch {
            actionError = ConnectionErrorText.describe(error)
        }
    }

    private func open(_ summary: RACPSessionSummary) async {
        guard connection.state.isOnline, !connection.sessionActionInFlight else { return }
        if let projectID = summary.projectId {
            currentProjectId = projectID
            model.rememberProject(projectID)
        }
        model.rememberSession(summary.id)
        await connection.session.attach(sessionId: summary.id)
        model.switchRoot(.conversation)
    }
}

// MARK: - 目录浏览（AC-08.4）

private struct ProjectBrowserSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var connection: ConnectionModel
    @Environment(\.dismiss) private var dismiss

    let initialPath: String?
    let existingProjects: [ProjectRegistrationTarget]
    let onRegister: (String, String) async throws -> Void

    @State private var path: String?
    @State private var entries: [BrowserEntry] = []
    @State private var nameDraft = ProjectNameDraft()
    @State private var isLoading = false
    @State private var isRegistering = false
    @State private var directoryError: String?
    @State private var registrationError: String?
    @State private var verifiedPath: String?
    @State private var parentPath: String?
    @State private var loadSequence = 0

    init(
        initialPath: String?,
        existingProjects: [ProjectRegistrationTarget],
        onRegister: @escaping (String, String) async throws -> Void
    ) {
        self.initialPath = initialPath
        self.existingProjects = existingProjects
        self.onRegister = onRegister
    }

    struct BrowserEntry: Identifiable, Equatable {
        let id: String
        let name: String
        let isDirectory: Bool
    }

    private var canUseServer: Bool {
        model.currentHost != nil
            && model.isCurrentHostPaired
            && connection.state.isOnline
            && connection.hasLoadedCatalog
            && connection.catalogError == nil
    }

    var body: some View {
        NavigationStack {
            List {
                if !canUseServer {
                    Section {
                        PIStatusBanner(
                            kind: .warning,
                            text: lockTitle,
                            actionTitle: gateActionTitle,
                            action: performGateAction
                        )
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                    }
                }
                if let directoryError {
                    VStack(alignment: .leading, spacing: PISpacing.s8) {
                        PIInlineMessage(kind: .danger, text: directoryError)
                        if canUseServer, !isLoading {
                            Button("重试") {
                                Task { await load(path, useInitialPath: false) }
                            }
                            .font(PIFont.captionStrong)
                            .accessibilityIdentifier("projectBrowser.retry")
                        }
                    }
                }
                if let registrationError {
                    PIInlineMessage(kind: .danger, text: registrationError)
                }
                Section {
                    TextField("项目名称", text: projectNameBinding)
                        .disabled(isRegistering)
                        .accessibilityIdentifier("projectBrowser.name")
                    if let nameIssue {
                        PIInlineMessage(kind: .danger, text: nameIssue.message)
                    }
                }

                Section {
                    if let path {
                        Text(path)
                            .font(PIFont.meta)
                            .foregroundStyle(PIColor.text2)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("projectBrowser.currentPath")
                    }
                    if isLoading {
                        HStack(spacing: PISpacing.s8) {
                            ProgressView()
                            Text("正在读取目录")
                                .font(PIFont.caption)
                                .foregroundStyle(PIColor.text2)
                        }
                    }
                    if canUseServer, let parentPath {
                        Button {
                            Task { await load(parentPath) }
                        } label: {
                            HStack(spacing: PISpacing.s8) {
                                Image(systemName: "arrow.up")
                                    .foregroundStyle(PIColor.accent)
                                Text("上一级")
                                    .foregroundStyle(PIColor.text)
                                Spacer()
                            }
                        }
                        .disabled(isLoading || isRegistering)
                        .accessibilityIdentifier("projectBrowser.parent")
                    }
                    if canUseServer {
                        ForEach(entries) { entry in
                            Button {
                                if entry.isDirectory { Task { await load(entry.id) } }
                            } label: {
                                HStack(spacing: PISpacing.s8) {
                                    Image(systemName: entry.isDirectory ? "folder" : "doc")
                                        .foregroundStyle(entry.isDirectory ? PIColor.accent : PIColor.text3)
                                    Text(entry.name)
                                        .foregroundStyle(entry.isDirectory ? PIColor.text : PIColor.text3)
                                    Spacer()
                                    if entry.isDirectory {
                                        Image(systemName: "chevron.right")
                                            .font(PIFont.meta)
                                            .foregroundStyle(PIColor.text3)
                                    }
                                }
                            }
                            .disabled(!entry.isDirectory || isLoading || isRegistering)
                            .accessibilityIdentifier("projectBrowser.entry.\(entry.id)")
                        }
                    }
                    if canUseServer, entries.isEmpty, !isLoading, directoryError == nil {
                        Text("这个目录没有子目录")
                            .font(PIFont.caption)
                            .foregroundStyle(PIColor.text3)
                    }
                } header: {
                    Text("当前目录")
                }

            }
            // 标识符挂在这个 List 上，不能挂在外层容器上：容器的 accessibilityIdentifier 会渗到
            // 直接子元素（底部「注册项目」按钮），把 PIPrimaryButton 自己的 projectBrowser.register 覆盖掉。
            .accessibilityIdentifier("projectBrowser.sheet")
            .scrollContentBackground(.hidden)
            .piPageBackground()
            .refreshable {
                await load(path, useInitialPath: false)
            }
            .piDetailNavBar("选择服务器目录")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isRegistering)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                registrationFooter
            }
            .interactiveDismissDisabled(isRegistering)
            .task { await load(initialPath, fallbackToHome: initialPath != nil) }
            .onChange(of: connection.state.isOnline) { _, _ in
                Task { await load(path ?? initialPath, fallbackToHome: path != nil) }
            }
            .onChange(of: connection.hasLoadedCatalog) { _, _ in
                Task { await load(path ?? initialPath, fallbackToHome: path != nil) }
            }
            .onChange(of: connection.catalogError) { _, _ in
                Task { await load(path ?? initialPath, fallbackToHome: path != nil) }
            }
        }
    }

    private var registrationFooter: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PIPrimaryButton(
                title: isRegistering ? "正在注册…" : "注册项目",
                isEnabled: canRegister,
                identifier: "projectBrowser.register"
            ) {
                Task { await submit() }
            }
        }
        .padding(.horizontal, PIMetrics.pageMargin)
        .padding(.top, PISpacing.s12)
        .padding(.bottom, PISpacing.s8)
        .background(PIColor.surface)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(PIColor.separator)
                .frame(height: PIMetrics.hairline)
        }
    }

    private var lockTitle: String {
        if model.currentHost == nil { return "还没有服务器" }
        if !model.isCurrentHostPaired { return "服务器尚未配对" }
        if connection.catalogError != nil { return "项目列表加载失败" }
        if !connection.hasLoadedCatalog { return "项目列表尚未就绪" }
        return "服务器离线"
    }

    private var gateRequiresSettings: Bool {
        model.currentHost == nil
            || !model.isCurrentHostPaired
            || !connection.state.isOnline
    }

    private var gateActionTitle: String {
        gateRequiresSettings ? "打开设置" : "重试"
    }

    private func performGateAction() {
        if gateRequiresSettings {
            dismiss()
            model.showSettings()
        } else {
            Task { await connection.refreshRemote() }
        }
    }

    private var nameIssue: ProjectRegistrationIssue? {
        guard canUseServer, let path else { return nil }
        return ProjectRegistrationRules.validate(
            name: projectName,
            path: path,
            existing: existingProjects,
            allowUnresolvedNameConflicts: true
        )
    }

    private var projectName: String {
        nameDraft.text
    }

    private var projectNameBinding: Binding<String> {
        Binding(
            get: { nameDraft.text },
            set: { nameDraft.edit($0) }
        )
    }

    private var canRegister: Bool {
        canUseServer
            && path != nil
            && verifiedPath == path
            && nameIssue == nil
            && directoryError == nil
            && !isLoading
            && !isRegistering
    }

    private func submit() async {
        guard !isRegistering else { return }
        guard let path else {
            registrationError = ProjectRegistrationIssue.missingPath.message
            return
        }
        guard verifiedPath == path else {
            registrationError = ProjectRegistrationIssue.invalidPath.message
            return
        }
        if let issue = ProjectRegistrationRules.validate(
            name: projectName,
            path: path,
            existing: existingProjects,
            allowUnresolvedNameConflicts: true
        ) {
            registrationError = issue.message
            return
        }
        registrationError = nil
        isRegistering = true
        defer { isRegistering = false }
        do {
            try await onRegister(path, ProjectRegistrationRules.normalizedName(projectName))
            dismiss()
        } catch {
            registrationError = errorText(error)
        }
    }

    private func load(
        _ target: String?,
        fallbackToHome: Bool = false,
        useInitialPath: Bool = true
    ) async {
        guard canUseServer else {
            loadSequence += 1
            isLoading = false
            entries = []
            verifiedPath = nil
            directoryError = nil
            if path == nil {
                path = target ?? initialPath
            }
            suggestNameIfNeeded()
            return
        }
        let sequence = loadSequence + 1
        loadSequence = sequence
        if path == nil, target == nil, useInitialPath {
            path = initialPath
        }
        isLoading = true
        defer {
            if loadSequence == sequence { isLoading = false }
        }
        do {
            let requestPath = target ?? (useInitialPath ? path : nil)
            let result = try await connection.browseProject(path: requestPath)
            guard loadSequence == sequence else { return }
            path = result.path
            verifiedPath = result.path
            // PI-adaptor 的 project/browse 不返回上级目录（docs/api/pi-adaptor.md §5.2），
            // 客户端按当前路径推导，「上一级」才不会变成死按钮；将来服务器补上 parent 时优先用它。
            parentPath = result.parent ?? ProjectDirectoryRules.parent(of: result.path)
            entries = ProjectDirectoryRules.entries(
                from: result.entries,
                currentPath: result.path
            ).map {
                BrowserEntry(
                    id: $0.path,
                    name: $0.name,
                    isDirectory: $0.isDirectory
                )
            }
            suggestNameIfNeeded()
            if let hostID = model.currentHost?.id {
                model.rememberProjectBrowserPath(hostID: hostID, path: result.path)
            }
            directoryError = nil
        } catch {
            guard loadSequence == sequence else { return }
            entries = []
            verifiedPath = nil
            if fallbackToHome {
                directoryError = nil
                path = nil
                parentPath = nil
                await load(nil, useInitialPath: false)
                return
            }
            if let target {
                path = target
                suggestNameIfNeeded()
            } else if path == nil, useInitialPath {
                path = initialPath
                suggestNameIfNeeded()
            }
            parentPath = nil
            directoryError = errorText(error)
        }
    }

    private func suggestNameIfNeeded() {
        guard let path else { return }
        nameDraft.suggestIfNeeded(for: path)
    }

    private func errorText(_ error: Error) -> String {
        if let issue = error as? ProjectRegistrationIssue {
            return issue.message
        }
        return ConnectionErrorText.describe(error)
    }
}
