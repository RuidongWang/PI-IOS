import SwiftUI
import Foundation
import PIiOSCore
import PIiOSNet

/// 工作台（默认根页）：单手拇指热区的远程 Coding Agent 驾驶舱。
///
/// 聚合多主机状态、待审批快速处置、运行中任务与按项目分组的在线/离线会话；
/// 点选任意会话后在原生 NavigationStack 中推入会话页，支持边缘右滑返回。
struct WorkstationScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var connection: ConnectionModel
    @ObservedObject var session: SessionController
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var searchText = ""
    @State private var sessionPendingDeleteRequest: PIDestructiveRequest?
    @State private var sessionActionSheet: SessionDeletionTarget?
    @State private var pendingDeleteAfterSheet: SessionDeletionTarget?
    @State private var showingNewSessionPicker = false

    private var searchQuery: String {
        SidebarFilterPolicy.normalizedQuery(searchText)
    }

    private var conversationPresented: Binding<Bool> {
        Binding(
            get: { model.navigation.isShowingConversation },
            set: { model.navigation.isShowingConversation = $0 }
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: PISpacing.s16) {
                    if model.hosts.isEmpty {
                        emptyHostsHero
                    } else {
                        if model.hosts.count > 1 && searchQuery.isEmpty {
                            multiHostStrip
                        }
                        if !connection.state.isOnline {
                            TaskRecoveryRow()
                        }
                        if searchQuery.isEmpty {
                            let active = model.currentHost.map { model.activeTasks(hostID: $0.id) } ?? []
                            pendingApprovalsSection(active)
                            runningTasksSection(active)
                        }
                        sessionsSection
                    }
                }
                .padding(.horizontal, PIMetrics.pageMargin)
                .padding(.top, PISpacing.s8)
                .padding(.bottom, PISpacing.s32)
            }
            .piPageBackground()
            .refreshable {
                if connection.state.isOnline {
                    await connection.refreshTasks()
                    _ = await connection.refreshRemote()
                } else if let host = model.currentHost {
                    await model.setCurrentHost(id: host.id)
                }
            }
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "搜索会话或项目")
            .navigationTitle("工作台")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !model.hosts.isEmpty {
                        hostSwitcherPill
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: PISpacing.s4) {
                        TaskCenterButton()
                        if !model.hosts.isEmpty {
                            newSessionToolbarButton
                        }
                    }
                }
            }
            .navigationDestination(isPresented: conversationPresented) {
                ConversationScreen(session: session)
            }
            .piDestructiveConfirmation(request: $sessionPendingDeleteRequest) { request in
                if let target = request.payload as? SessionDeletionTarget {
                    perform(.delete, on: target)
                }
            }
            .sheet(item: $sessionActionSheet, onDismiss: {
                guard let target = pendingDeleteAfterSheet else { return }
                pendingDeleteAfterSheet = nil
                confirmDelete(target, title: model.sessionDisplayTitle(for: target.session, hostID: target.hostID))
            }) { target in
                sessionActionSheetContent(target)
            }
            .confirmationDialog("选择项目新建会话", isPresented: $showingNewSessionPicker) {
                if let hostID = model.currentHost?.id {
                    ForEach(usableProjects(hostID: hostID), id: \.id) { project in
                        Button(model.projectDisplayName(hostID: hostID, projectID: project.id, fallback: project.label ?? project.id)) {
                            createSession(projectID: project.id, hostID: hostID)
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            }
            .onChange(of: model.currentHost?.id) { _, _ in
                sessionActionSheet = nil
                pendingDeleteAfterSheet = nil
                sessionPendingDeleteRequest = nil
            }
        }
    }

    // MARK: - 顶部主机切换与新建

    private var hostSwitcherPill: some View {
        Menu {
            ForEach(model.hosts) { host in
                Button {
                    PIHaptics.selection()
                    Task { await model.setCurrentHost(id: host.id) }
                } label: {
                    if host.isCurrent {
                        Label(host.name, systemImage: "checkmark")
                    } else {
                        Text(host.name)
                    }
                }
            }
            Divider()
            Button {
                model.openOnboarding()
            } label: {
                Label("接入新服务器", systemImage: "plus.circle")
            }
            Button {
                model.showSettings(.servers)
            } label: {
                Label("服务器管理", systemImage: "server.rack")
            }
        } label: {
            PIHostBadge(
                name: model.currentHost?.name ?? "服务器",
                statusDot: connection.state.dotTint,
                showsChevron: true
            )
        }
        .accessibilityLabel("切换服务器")
        .accessibilityValue("\(model.currentHost?.name ?? "")，\(connection.state.displayText)")
        .accessibilityIdentifier("workstation.host")
    }

    private var newSessionToolbarButton: some View {
        Button {
            PIHaptics.light()
            triggerNewSession()
        } label: {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(connection.state.isOnline ? PIColor.accent : PIColor.text3)
                .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                .contentShape(Rectangle())
        }
        .disabled(!connection.state.isOnline || connection.sessionActionInFlight)
        .accessibilityLabel("新建任务")
        .accessibilityIdentifier("workstation.newSession")
    }

    // MARK: - 无服务器空态

    private var emptyHostsHero: some View {
        PIEmptyState(
            title: "连接你的开发主机",
            detail: "3 步完成 SSH 连接、PI-adaptor 部署与模型配置。",
            actionTitle: "开始接入",
            action: {
                PIHaptics.medium()
                model.openOnboarding()
            },
            actionIdentifier: "workstation.startOnboarding",
            icon: "terminal"
        )
    }

    // MARK: - 其他主机待审批提醒（常规切换统一收敛在左上角主机菜单）

    @ViewBuilder
    private var multiHostStrip: some View {
        let currentID = model.currentHost?.id
        let pendingHosts = model.hosts.filter {
            $0.id != currentID && connection.cachedPendingApprovalCount(for: $0.id) > 0
        }
        if !pendingHosts.isEmpty {
            PIGroup {
                ForEach(Array(pendingHosts.enumerated()), id: \.element.id) { index, host in
                    let pendingCount = connection.cachedPendingApprovalCount(for: host.id)
                    PIListRow(
                        title: host.name,
                        icon: "hand.raised.fill",
                        iconTint: PIColor.warning,
                        showsChevron: true,
                        showsDivider: index < pendingHosts.count - 1
                    ) {
                        PIHaptics.selection()
                        Task { await model.setCurrentHost(id: host.id) }
                    } trailing: {
                        PIStatusPill(text: "\(pendingCount) 待审批", tone: .warning)
                    }
                    .accessibilityIdentifier("workstation.hostChip.\(host.id.uuidString)")
                }
            }
            .accessibilityIdentifier("workstation.multiHostStrip")
        }
    }

    // MARK: - 待审批快速处置区

    @ViewBuilder
    private func pendingApprovalsSection(_ active: [ActiveTaskRow]) -> some View {
        let liveApprovals = actionableAttachedApprovals
        let otherPendingSessions = active.filter {
            $0.status == .pending && ($0.session.id != session.attachedSessionId || liveApprovals.isEmpty)
        }
        if !liveApprovals.isEmpty || !otherPendingSessions.isEmpty {
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                PISectionHeader(text: "待审批 · \(liveApprovals.count + otherPendingSessions.count)")
                ForEach(liveApprovals, id: \.id) { card in
                    inlineApprovalCard(card)
                }
                if !otherPendingSessions.isEmpty {
                    PIGroup {
                        ActiveTaskList(rows: otherPendingSessions, hostID: model.currentHost?.id,
                                       identifier: "workstation.pending", open: openActiveSession)
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("workstation.approvals")
        }
    }

    private var actionableAttachedApprovals: [RACPApprovalRequest] {
        guard connection.state.isOnline,
              session.attachedSessionId != nil else { return [] }
        return session.pendingApprovals.filter {
            session.availability(for: $0.id).isActionable
        }
    }

    private func openActiveSession(_ session: RACPSessionSummary) {
        PIHaptics.light()
        openSession(session)
    }

    private func inlineApprovalCard(_ card: RACPApprovalRequest) -> some View {
        let isContract = SessionController.isContract(card)
        let preview = ApprovalInputPreview.text(from: card.payload)
            ?? card.payload.value(at: ["summary"])?.stringValue
            ?? card.toolName
            ?? "等待确认"
        let assessment = ApprovalRiskClassifier.assess(
            toolName: card.toolName,
            commandOrPreview: preview,
            isContract: isContract
        )
        let requiresFullReview = card.inputByteLength != nil
        let isBusy = session.openingSessionID != nil || session.decidingApprovalIDs.contains(card.id)
        let sessionTitle = session.attachedSessionId.flatMap { sid in
            model.currentHost.map { host in
                model.sessionDisplayTitle(
                    hostID: host.id,
                    sessionID: sid,
                    fallback: connection.catalog.title(for: sid) ?? "当前会话"
                )
            }
        } ?? "当前会话"

        return PICard(contentPadding: PISpacing.s16) {
            VStack(alignment: .leading, spacing: PISpacing.s12) {
                HStack(spacing: PISpacing.s8) {
                    Image(systemName: assessment.level.icon)
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(assessment.level.tint)
                        .frame(width: 22)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isContract ? "审核计划" : (card.toolName ?? "工具调用")).piCaptionStrong(PIColor.text)
                            .lineLimit(1)
                        Text("\(sessionTitle) · \(assessment.summaryLine)")
                            .font(PIFont.metaSmall)
                            .foregroundStyle(PIColor.text2)
                            .lineLimit(1)
                    }
                    Spacer(minLength: PISpacing.s4)
                    PIStatusPill(text: assessment.level.label, tone: assessment.level.pillTone)
                }

                Text(preview)
                    .font(isContract ? PIFont.caption : PIFont.codeMono)
                    .foregroundStyle(PIColor.text)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, PISpacing.s12)
                    .padding(.vertical, 8)
                    .background(PIColor.surface2, in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        connection.tasks.focusApprovalID = card.id
                        model.openConversation()
                    }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint("打开会话审阅")

                if requiresFullReview {
                    PIDecisionButton(kind: .primary, title: "进入会话审阅参数") {
                        PIHaptics.light()
                        connection.tasks.focusApprovalID = card.id
                        model.openConversation()
                    }
                } else {
                    ApprovalDecisions(
                        isContract: isContract, canDeny: !isBusy, canAllow: !isBusy,
                        deny: {
                            if isContract { decideInlineContract(card, decision: .reject) }
                            else { decideInlineTool(card, decision: .deny) }
                        },
                        allow: {
                            if isContract { decideInlineContract(card, decision: .approve) }
                            else { decideInlineTool(card, decision: .allowOnce) }
                        }
                    )
                }
            }
        }
        .accessibilityIdentifier("workstation.approval.\(card.id)")
    }

    private func decideInlineTool(_ card: RACPApprovalRequest, decision: RACPApprovalDecision) {
        Task {
            await session.decide(approvalId: card.id, decision: decision, displayed: card)
            if let error = session.lastError {
                model.showToast(error)
            }
        }
    }

    private func decideInlineContract(_ card: RACPApprovalRequest, decision: RACPContractDecision) {
        Task {
            await session.decideContract(approvalId: card.id, decision: decision, displayed: card)
            if let error = session.lastError {
                model.showToast(error)
            }
        }
    }

    // MARK: - 运行中任务条

    @ViewBuilder
    private func runningTasksSection(_ active: [ActiveTaskRow]) -> some View {
        let running = active.filter { $0.status == .running || $0.status == .queued }
        if !running.isEmpty {
            PIGroup("进行中 · \(running.count)") {
                ActiveTaskList(rows: running, hostID: model.currentHost?.id,
                               identifier: "workstation.running", open: openActiveSession)
            }
        }
    }

    // MARK: - 会话列表（在线 / 离线缓存）

    @ViewBuilder
    private var sessionsSection: some View {
        if connection.state.isOnline {
            let groups = onlineSessionGroups
            if let error = connection.catalogError, !connection.isRefreshingCatalog {
                PIStatusBanner(
                    kind: connection.hasLoadedCatalog ? .warning : .danger,
                    text: connection.hasLoadedCatalog ? "项目和会话可能不是最新" : "会话未加载",
                    detail: error, actionTitle: "重试",
                    action: { Task { await connection.refreshRemote() } },
                    actionIdentifier: "workstation.catalog.retry"
                )
            }
            if groups.isEmpty && connection.isRefreshingCatalog {
                ProgressView("正在加载会话…").font(PIFont.caption)
            } else if groups.isEmpty && connection.catalogError == nil {
                PIEmptyState(
                    title: searchQuery.isEmpty ? "暂无会话" : "没有匹配的会话",
                    actionTitle: searchQuery.isEmpty ? "新建任务" : nil,
                    action: searchQuery.isEmpty ? triggerNewSession : nil,
                    icon: "bubble.left.and.text.bubble.right"
                )
                .padding(.top, PISpacing.s24)
            } else {
                ForEach(groups) { group in
                    projectSection(group) {
                        ForEach(Array(group.sessions.enumerated()), id: \.element.id) { index, session in
                            onlineSessionRow(session, showsDivider: index < group.sessions.count - 1)
                        }
                    }
                }
            }
        } else if !connection.offlineCacheReady {
            HStack(spacing: PISpacing.s8) {
                ProgressView()
                Text("读取本机会话…").piBody(PIColor.text2)
            }
            .padding(.top, PISpacing.s16)
            .accessibilityIdentifier("workstation.cache.loading")
        } else if let error = connection.offlineCacheLoadError {
            PIInlineMessage(kind: .danger, text: error)
                .accessibilityIdentifier("workstation.cache.error")
        } else {
            let cachedIDs = connection.cachedSessionIds()
            let groups = offlineSessionGroups(cachedSessionIDs: cachedIDs)
            if groups.isEmpty {
                PIEmptyState(
                    title: SidebarFilterPolicy.offlineEmptyMessage(hasCachedSessions: !cachedIDs.isEmpty, query: searchQuery),
                    icon: "tray"
                )
                .padding(.top, PISpacing.s24)
            } else {
                ForEach(groups) { group in
                    projectSection(group) {
                        ForEach(Array(group.sessions.enumerated()), id: \.element) { index, sessionID in
                            cachedSessionRow(sessionID, showsDivider: index < group.sessions.count - 1)
                        }
                    }
                }
            }
        }
    }

    private struct SessionDeletionTarget: Identifiable {
        let hostID: UUID
        let session: RACPSessionSummary
        var id: String { session.id }
    }

    private struct SessionGroup<Item>: Identifiable {
        let id: String
        let name: String
        let sessions: [Item]
    }

    private func orderedGroups<Item>(_ groups: [SessionGroup<Item>], hostID: UUID) -> [SessionGroup<Item>] {
        let active = model.lastProjectID(for: hostID)
        return groups.sorted { left, right in
            if left.id == active, right.id != active { return true }
            if right.id == active, left.id != active { return false }
            return left.name.localizedCompare(right.name) == .orderedAscending
        }
    }

    private var onlineSessionGroups: [SessionGroup<RACPSessionSummary>] {
        guard let hostID = model.currentHost?.id else { return [] }
        let projects = usableProjects(hostID: hostID)
        let query = searchQuery
        let byProject = Dictionary(grouping: connection.sessions, by: \.projectId)
        let groups = projects.compactMap { project -> SessionGroup<RACPSessionSummary>? in
            let name = model.projectDisplayName(hostID: hostID, projectID: project.id, fallback: project.label ?? project.id)
            var byID: [String: RACPSessionSummary] = [:]
            var pinnedOrders: [String: Int] = [:]
            var activity: [String: Date] = [:]
            for session in byProject[project.id] ?? [] {
                guard let binding = model.sessionBinding(hostID: hostID, sessionID: session.id),
                      !binding.isArchived, !binding.isDeleted else { continue }
                if !query.isEmpty {
                    let title = model.sessionDisplayTitle(for: session, hostID: hostID)
                    guard SidebarFilterPolicy.matches(title: title, projectName: name, query: query) else { continue }
                }
                byID[session.id] = session
                pinnedOrders[session.id] = binding.pinOrder
                activity[session.id] = binding.lastActivityAt
            }
            let ordered = SessionOrderingPolicy.orderedIDs(
                Array(byID.keys),
                pinnedOrders: pinnedOrders,
                lastActivity: activity
            ).compactMap { byID[$0] }
            guard !ordered.isEmpty || query.isEmpty else { return nil }
            return SessionGroup(id: project.id, name: name, sessions: ordered)
        }
        return orderedGroups(groups, hostID: hostID)
    }

    private func offlineSessionGroups(cachedSessionIDs: [String]) -> [SessionGroup<String>] {
        guard let hostID = model.currentHost?.id else { return [] }
        var byProject: [String: [String]] = [:]
        for sessionID in cachedSessionIDs {
            let binding = model.sessionBinding(hostID: hostID, sessionID: sessionID)
            guard binding?.isArchived != true, binding?.isDeleted != true else { continue }
            let projectID = binding?.projectID ?? "offline-unassigned"
            if let project = model.projectBinding(hostID: hostID, projectID: projectID),
               project.isArchived || project.isDeleted {
                continue
            }
            let projectName = offlineProjectName(hostID: hostID, projectID: projectID)
            let title = model.sessionDisplayTitle(hostID: hostID, sessionID: sessionID, fallback: sessionID)
            guard SidebarFilterPolicy.matches(title: title, projectName: projectName, query: searchQuery) else { continue }
            byProject[projectID, default: []].append(sessionID)
        }
        let groups = byProject.map { projectID, sessionIDs in
            let name = offlineProjectName(hostID: hostID, projectID: projectID)
            let pinnedOrders = Dictionary(uniqueKeysWithValues: sessionIDs.compactMap { sid in
                model.sessionBinding(hostID: hostID, sessionID: sid)?.pinOrder.map { (sid, $0) }
            })
            let activity = Dictionary(uniqueKeysWithValues: sessionIDs.map { sid in
                (sid, model.sessionBinding(hostID: hostID, sessionID: sid)?.lastActivityAt ?? .distantPast)
            })
            return SessionGroup(
                id: projectID,
                name: name,
                sessions: SessionOrderingPolicy.orderedIDs(sessionIDs, pinnedOrders: pinnedOrders, lastActivity: activity)
            )
        }
        return orderedGroups(groups, hostID: hostID)
    }

    private func offlineProjectName(hostID: UUID, projectID: String) -> String {
        projectID == "offline-unassigned"
            ? "未归属项目"
            : model.projectDisplayName(hostID: hostID, projectID: projectID, fallback: projectID)
    }

    private func projectSection<Item, Rows: View>(
        _ group: SessionGroup<Item>, @ViewBuilder rows: @escaping () -> Rows
    ) -> some View {
        let hostID = model.currentHost?.id
        let collapsed = SidebarFilterPolicy.isCollapsed(
            storedCollapsed: hostID.map { model.isProjectGroupCollapsed(hostID: $0, projectID: group.id) } == true,
            query: searchQuery
        )
        return VStack(alignment: .leading, spacing: 0) {
            projectGroupHeaderButton(
                projectID: group.id,
                name: group.name,
                count: group.sessions.count,
                isCurrent: hostID.map { model.lastProjectID(for: $0) == group.id } == true,
                isCollapsed: collapsed
            )
            if !collapsed && !group.sessions.isEmpty { PIGroup(content: rows) }
        }
    }

    private func cachedSessionRow(_ sessionID: String, showsDivider: Bool) -> some View {
        let hostID = model.currentHost?.id
        let hasDraft = hostID.map { !model.offlineDraft(hostID: $0, sessionID: sessionID).isEmpty } ?? false
        let hasUpdate = hostID.map { model.hasSessionUpdate(hostID: $0, sessionID: sessionID) } ?? false
        return PIListRow(
            title: hostID.map { model.sessionDisplayTitle(hostID: $0, sessionID: sessionID, fallback: sessionID) } ?? sessionID,
            subtitle: (hasDraft ? "含离线草稿" : "本机缓存") + (hasUpdate ? " · 新" : ""),
            icon: hasDraft ? "square.and.pencil" : "bubble.left",
            showsChevron: true,
            showsDivider: showsDivider
        ) {
            guard let hostID else { return }
            PIHaptics.light()
            model.selectCachedSession(hostID: hostID, sessionID: sessionID)
            model.openConversation()
        }
        .accessibilityIdentifier("workstation.cachedSession.\(sessionID)")
    }

    private func projectGroupHeaderButton(
        projectID: String,
        name: String,
        count: Int,
        isCurrent: Bool,
        isCollapsed: Bool
    ) -> some View {
        let canToggle = count > 0 && SidebarFilterPolicy.canToggleGroup(query: searchQuery)
        return Button {
            guard let hostID = model.currentHost?.id else { return }
            PIHaptics.selection()
            withAnimation(PIMotion.quick) {
                model.toggleProjectGroup(hostID: hostID, projectID: projectID)
            }
        } label: {
            HStack(spacing: 6) {
                if canToggle {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(PIColor.text3)
                        .frame(width: 12)
                }
                Text("\(name) · \(count)")
                    .font(PIFont.section)
                    .monospacedDigit()
                    .foregroundStyle(PIColor.text2)
                    .lineLimit(1)
                Spacer(minLength: PISpacing.s4)
            }
            .padding(.horizontal, PISpacing.s8)
            .frame(minHeight: PIMetrics.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canToggle)
        .accessibilityLabel(
            "\(name)，\(count) 个会话"
                + (isCurrent ? "，当前项目" : "")
                + (isCollapsed ? "，已折叠" : "")
        )
        .accessibilityIdentifier("workstation.project.\(projectID)")
    }

    private func onlineSessionRow(
        _ session: RACPSessionSummary,
        showsDivider: Bool
    ) -> some View {
        let hostID = model.currentHost?.id
        let binding = hostID.flatMap { model.sessionBinding(hostID: $0, sessionID: session.id) }
        let title = model.sessionDisplayTitle(for: session, hostID: hostID)
        let isPinned = binding?.isPinned == true
        let status = connection.sessionListStatus(session)
        let isUnread = hostID.map { model.hasSessionUpdate(hostID: $0, sessionID: session.id) } ?? false
        let isCurrent = self.session.attachedSessionId == session.id || self.session.openingSessionID == session.id

        let metaLine: String = {
            var parts: [String] = []
            if status != .idle { parts.append(status.text) }
            if let count = binding?.messageCount, count > 0 { parts.append("\(count) 条") }
            if let lastAt = binding?.lastActivityAt {
                parts.append(lastAt.formatted(.relative(presentation: .named)))
            }
            return parts.joined(separator: " · ")
        }()

        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                Button {
                    PIHaptics.light()
                    openSession(session)
                } label: {
                    HStack(spacing: PISpacing.s12) {
                        PIRowIcon(
                            systemName: isPinned ? "pin.fill" : status.sessionIcon,
                            tint: status.activityTint ?? (isCurrent || isPinned ? PIColor.accent : PIColor.text2)
                        )

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(title).piRowTitle()
                                    .lineLimit(1)
                                if isUnread {
                                    Circle()
                                        .fill(PIColor.accent)
                                        .frame(width: 6, height: 6)
                                        .accessibilityLabel("有更新")
                                }
                            }
                            if !metaLine.isEmpty {
                                Text(metaLine).piCaption()
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: PISpacing.s8)
                    }
                    .padding(.leading, PISpacing.s16)
                    .padding(.trailing, PISpacing.s4)
                    .padding(.vertical, PISpacing.s12)
                    .frame(minHeight: PIMetrics.listRowMinHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PIPressableButtonStyle())
                .disabled(connection.sessionActionInFlight)
                .accessibilityIdentifier("workstation.session.\(session.id)")

                if let hostID {
                    Button {
                        PIHaptics.selection()
                        sessionActionSheet = SessionDeletionTarget(hostID: hostID, session: session)
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(PIColor.text3)
                            .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("会话操作")
                    .accessibilityIdentifier("workstation.session.\(session.id).more")
                    .padding(.trailing, 4)
                }
            }
            .contextMenu {
                if let hostID {
                    Button {
                        togglePin(hostID: hostID, sessionID: session.id, isPinned: isPinned)
                    } label: {
                        Label(isPinned ? "取消置顶" : "置顶会话", systemImage: isPinned ? "pin.slash" : "pin")
                    }
                    Button {
                        perform(.archive, on: SessionDeletionTarget(hostID: hostID, session: session))
                    } label: {
                        Label("归档", systemImage: "archivebox")
                    }
                    Button(role: .destructive) {
                        confirmDelete(SessionDeletionTarget(hostID: hostID, session: session), title: title)
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
            if showsDivider {
                PIRowDivider(leadingInset: 52)
            }
        }
    }

    private func sessionActionSheetContent(_ target: SessionDeletionTarget) -> some View {
        let binding = model.sessionBinding(hostID: target.hostID, sessionID: target.session.id)
        let pinned = binding?.isPinned == true
        let projectID = target.session.projectId ?? binding?.projectID
        let pinnedSiblings: [String] = {
            guard pinned, let projectID else { return [] }
            let group = onlineSessionGroups.first { $0.id == projectID }
            return (group?.sessions ?? []).filter {
                model.sessionBinding(hostID: target.hostID, sessionID: $0.id)?.isPinned == true
            }.map(\.id)
        }()
        let pinnedIndex = pinnedSiblings.firstIndex(of: target.session.id)

        return NavigationStack {
            PIPage {
                PIGroup(model.sessionDisplayTitle(for: target.session, hostID: target.hostID)) {
                    PIListRow(title: pinned ? "取消置顶" : "置顶会话", icon: pinned ? "pin.slash" : "pin") {
                        sessionActionSheet = nil
                        togglePin(hostID: target.hostID, sessionID: target.session.id, isPinned: pinned)
                    }
                    .accessibilityIdentifier("workstation.pin.\(target.session.id)")

                    if pinned, let projectID, let index = pinnedIndex, pinnedSiblings.count > 1 {
                        HStack(spacing: PISpacing.s8) {
                            PIDecisionButton(kind: .secondary, title: "上移置顶", isEnabled: index > 0) {
                                sessionActionSheet = nil
                                if index > 0 {
                                    PIHaptics.selection()
                                    model.movePinnedSession(
                                        hostID: target.hostID,
                                        projectID: projectID,
                                        sessionID: target.session.id,
                                        before: pinnedSiblings[index - 1]
                                    )
                                }
                            }
                            .accessibilityIdentifier("workstation.moveUp.\(target.session.id)")

                            PIDecisionButton(kind: .secondary, title: "下移置顶", isEnabled: index < pinnedSiblings.count - 1) {
                                sessionActionSheet = nil
                                if index + 1 < pinnedSiblings.count {
                                    PIHaptics.selection()
                                    let nextID = pinnedSiblings[index + 1]
                                    if index + 2 < pinnedSiblings.count {
                                        model.movePinnedSession(
                                            hostID: target.hostID,
                                            projectID: projectID,
                                            sessionID: target.session.id,
                                            before: pinnedSiblings[index + 2]
                                        )
                                    } else {
                                        model.movePinnedSession(
                                            hostID: target.hostID,
                                            projectID: projectID,
                                            sessionID: nextID,
                                            before: target.session.id
                                        )
                                    }
                                }
                            }
                            .accessibilityIdentifier("workstation.moveDown.\(target.session.id)")
                        }
                        .piRowInsets(vertical: PISpacing.s8)
                        PIRowDivider()
                    }

                    PIListRow(title: "归档", icon: "archivebox", showsDivider: false) {
                        sessionActionSheet = nil
                        perform(.archive, on: target)
                    }
                    .accessibilityIdentifier("workstation.archive.\(target.session.id)")
                }
                PIGroup {
                    PIDangerRow(title: "删除") {
                        pendingDeleteAfterSheet = target
                        sessionActionSheet = nil
                    }
                    .accessibilityIdentifier("workstation.delete.\(target.session.id)")
                }
            }
            .piDetailNavBar("会话操作")
            .presentationDetents(dynamicTypeSize.isAccessibilitySize ? [.large] : [.height(pinned && pinnedSiblings.count > 1 ? 390 : 330)])
            .presentationDragIndicator(.visible)
        }
    }

    // MARK: - 操作逻辑

    private func usableProjects(hostID: UUID) -> [RACPProjectSummary] {
        connection.projects.filter {
            !model.isProjectDeleted(hostID: hostID, projectID: $0.id)
                && !model.isProjectArchived(hostID: hostID, projectID: $0.id)
        }
    }

    private func triggerNewSession() {
        guard let hostID = model.currentHost?.id else {
            model.openOnboarding()
            return
        }
        if let projectID = model.focusedProjectForNewSession(hostID: hostID) {
            createSession(projectID: projectID, hostID: hostID)
            return
        }
        let projects = usableProjects(hostID: hostID)
        if projects.isEmpty {
            model.switchRoot(.projects)
        } else if projects.count == 1, let only = projects.first {
            createSession(projectID: only.id, hostID: hostID)
        } else {
            showingNewSessionPicker = true
        }
    }

    private func createSession(projectID: String, hostID: UUID) {
        Task {
            do {
                try await model.createAndOpenSession(projectID: projectID, hostID: hostID)
                PIHaptics.success()
            } catch {
                PIHaptics.error()
                model.showToast(ConnectionErrorText.describe(error))
            }
        }
    }

    private func openSession(_ session: RACPSessionSummary) {
        model.openCatalogSession(session, source: "workstation")
    }

    private func togglePin(hostID: UUID, sessionID: String, isPinned: Bool) {
        guard model.currentHost?.id == hostID else { return }
        PIHaptics.selection()
        if isPinned {
            model.unpinSession(hostID: hostID, sessionID: sessionID)
        } else {
            model.pinSession(hostID: hostID, sessionID: sessionID)
        }
    }

    private func confirmDelete(_ target: SessionDeletionTarget, title: String) {
        sessionPendingDeleteRequest = PIDestructiveRequest(
            id: "workstation.session.delete",
            title: "删除「\(title)」？",
            consequence: "服务器会话记录与媒体将永久删除，不可恢复。",
            cancelIdentifier: "workstation.session.delete.cancel",
            payload: target
        )
    }

    private enum SessionAction { case archive, delete }

    private func perform(_ action: SessionAction, on target: SessionDeletionTarget) {
        let (hostID, session) = (target.hostID, target.session)
        guard model.currentHost?.id == hostID, connection.currentCatalogHostID == hostID else { return }
        guard connection.beginSessionAction() else {
            model.showToast("正在处理上一个会话操作，请稍候")
            return
        }
        Task {
            defer { connection.endSessionAction() }
            guard model.currentHost?.id == hostID, connection.currentCatalogHostID == hostID else { return }
            do {
                let message: String
                switch action {
                case .archive:
                    _ = try await connection.archiveSession(sessionId: session.id, archived: true)
                    model.setSessionArchived(hostID: hostID, sessionID: session.id, archived: true)
                    message = "会话已归档"
                case .delete:
                    _ = try await connection.deleteSession(sessionId: session.id, confirmSessionId: session.id)
                    model.deleteSessionLocally(hostID: hostID, sessionID: session.id)
                    message = "会话已删除"
                }
                finishSessionActionIfCurrent(session.id, hostID: hostID)
                PIHaptics.success()
                model.showToast(message)
            } catch {
                PIHaptics.error()
                model.showToast(ConnectionErrorText.describeSessionAction(error))
            }
        }
    }

    private func finishSessionActionIfCurrent(_ sessionID: String, hostID: UUID) {
        guard model.currentHost?.id == hostID, connection.currentCatalogHostID == hostID else { return }
        connection.session.cancelPendingAttach(for: sessionID)
        guard connection.session.attachedSessionId == sessionID else { return }
        connection.session.detach()
        model.rememberSession(nil)
        model.closeConversation()
    }
}
