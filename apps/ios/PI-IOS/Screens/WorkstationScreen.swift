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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var searchText = ""
    @State private var sessionPendingDeleteRequest: PIDestructiveRequest?
    @State private var sessionActionSheet: SessionDeletionTarget?
    @State private var pendingDeleteAfterSheet: SessionDeletionTarget?
    @State private var decidingApprovalIDs: Set<String> = []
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
                            pendingApprovalsSection
                            runningTasksSection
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
                ConversationScreen(session: connection.session)
            }
            .piDestructiveConfirmation(request: $sessionPendingDeleteRequest) { request in
                if let target = request.payload as? SessionDeletionTarget {
                    deleteSession(target)
                }
            }
            .sheet(item: $sessionActionSheet, onDismiss: {
                guard let target = pendingDeleteAfterSheet else { return }
                pendingDeleteAfterSheet = nil
                sessionPendingDeleteRequest = PIDestructiveRequest(
                    id: "workstation.session.delete",
                    title: "删除「\(model.sessionDisplayTitle(for: target.session, hostID: target.hostID))」？",
                    consequence: "服务器会话记录与媒体将永久删除，不可恢复。",
                    confirmIdentifier: "workstation.session.delete.confirm",
                    cancelIdentifier: "workstation.session.delete.cancel",
                    payload: target
                )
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
            HStack(spacing: 6) {
                Circle()
                    .fill(connection.state.dotTint)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(model.currentHost?.name ?? "服务器")
                    .font(PIFont.captionStrong)
                    .foregroundStyle(PIColor.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(PIColor.text3)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 4)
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
        PICard(contentPadding: PISpacing.s24) {
            VStack(alignment: .leading, spacing: PISpacing.s16) {
                Image(systemName: "terminal")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(PIColor.accent)
                    .frame(width: 48, height: 48)
                    .background(PIColor.accentSoft, in: RoundedRectangle(cornerRadius: PIRadius.innerHighlight, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: PISpacing.s4) {
                    Text("连接你的开发主机")
                        .font(PIFont.display)
                        .foregroundStyle(PIColor.text)
                    Text("3 步完成 SSH 连接、PI-adaptor 部署与模型配置。")
                        .font(PIFont.body)
                        .foregroundStyle(PIColor.text2)
                }
                PIPrimaryButton(title: "开始接入", identifier: "workstation.startOnboarding") {
                    PIHaptics.medium()
                    model.openOnboarding()
                }
            }
        }
        .padding(.top, PISpacing.s24)
    }

    // MARK: - 多主机聚合状态条

    private var multiHostStrip: some View {
        let currentID = model.currentHost?.id
        let orderedHosts = model.hosts.sorted { lhs, rhs in
            if lhs.id == currentID, rhs.id != currentID { return true }
            if rhs.id == currentID, lhs.id != currentID { return false }
            return false
        }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: PISpacing.s8) {
                ForEach(orderedHosts) { host in
                    multiHostChip(host)
                }
            }
            .padding(.vertical, 2)
        }
        .contentMargins(.horizontal, PIMetrics.pageMargin, for: .scrollContent)
        .padding(.horizontal, -PIMetrics.pageMargin)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workstation.multiHostStrip")
    }

    private func multiHostChip(_ host: HostRecord) -> some View {
        let isCurrent = host.id == model.currentHost?.id
        let pendingCount: Int = {
            if isCurrent { return model.pendingTaskCount }
            return connection.cachedPendingApprovalCount(for: host.id)
        }()
        let sessionCount: Int = {
            if isCurrent && connection.state.isOnline {
                return connection.sessions.filter { model.taskIsVisible($0, hostID: host.id) }.count
            }
            return connection.cachedSessionIDs(for: host.id).count
        }()
        let dotColor: Color = isCurrent ? connection.state.dotTint : (host.pairedAt != nil ? PIColor.text3 : PIColor.warning)

        return Button {
            guard !isCurrent else { return }
            PIHaptics.selection()
            Task { await model.setCurrentHost(id: host.id) }
        } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(host.name)
                        .font(PIFont.captionStrong)
                        .foregroundStyle(isCurrent ? PIColor.text : PIColor.text2)
                        .lineLimit(1)
                    Text(isCurrent ? connection.state.displayText : "\(sessionCount) 会话")
                        .font(PIFont.metaSmall)
                        .monospacedDigit()
                        .foregroundStyle(PIColor.text3)
                        .lineLimit(1)
                }
                if pendingCount > 0 {
                    Text("\(pendingCount)")
                        .font(PIFont.metaSmall.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(PIColor.onAccent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(PIColor.warning, in: Capsule())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .piGlassSurface(
                cornerRadius: PIRadius.innerHighlight,
                isInteractive: true,
                tint: isCurrent ? PIColor.accentSoft.opacity(0.65) : nil,
                fallback: AnyShapeStyle(isCurrent ? PIColor.surface : PIColor.surface2.opacity(0.8)),
                hairline: isCurrent ? PIColor.accent.opacity(0.32) : PIColor.separator.opacity(0.6)
            )
        }
        .buttonStyle(PIPressableButtonStyle())
        .accessibilityIdentifier("workstation.hostChip.\(host.id.uuidString)")
    }

    // MARK: - 待审批快速处置区

    @ViewBuilder
    private var pendingApprovalsSection: some View {
        let liveApprovals = actionableAttachedApprovals
        let otherPendingSessions = pendingOtherSessions
        if !liveApprovals.isEmpty || !otherPendingSessions.isEmpty {
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                PISectionHeader(text: "待审批 · \(liveApprovals.count + otherPendingSessions.count)")
                ForEach(liveApprovals, id: \.id) { card in
                    inlineApprovalCard(card)
                }
                if !otherPendingSessions.isEmpty {
                    PIGroup {
                        ForEach(Array(otherPendingSessions.enumerated()), id: \.element.id) { idx, row in
                            PIListRow(
                                title: model.sessionDisplayTitle(for: row.session, hostID: model.currentHost?.id),
                                subtitle: row.project,
                                value: "去审批",
                                icon: "hand.raised.fill",
                                iconTint: PIColor.warning,
                                showsChevron: true,
                                showsDivider: idx < otherPendingSessions.count - 1
                            ) {
                                PIHaptics.light()
                                openSession(row.session)
                            }
                            .accessibilityIdentifier("workstation.pending.\(row.session.id)")
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("workstation.approvals")
        }
    }

    private var actionableAttachedApprovals: [RACPApprovalRequest] {
        guard connection.state.isOnline,
              connection.session.attachedSessionId != nil else { return [] }
        return connection.session.pendingApprovals.filter {
            connection.session.availability(for: $0.id).isActionable
        }
    }

    private var pendingOtherSessions: [ActiveTaskRow] {
        guard let hostID = model.currentHost?.id else { return [] }
        let attachedID = connection.session.attachedSessionId
        return model.activeTasks(hostID: hostID).filter {
            $0.status == .pending && ($0.session.id != attachedID || actionableAttachedApprovals.isEmpty)
        }
    }

    private func inlineApprovalCard(_ card: RACPApprovalRequest) -> some View {
        let session = connection.session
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
        let isBusy = session.isBusy || decidingApprovalIDs.contains(card.id)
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
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(assessment.level.tint)
                        .frame(width: 26, height: 26)
                        .background(assessment.level.softTint, in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isContract ? "审核计划" : (card.toolName ?? "工具调用"))
                            .font(PIFont.captionStrong)
                            .foregroundStyle(PIColor.text)
                            .lineLimit(1)
                        Text("\(sessionTitle) · \(assessment.summaryLine)")
                            .font(PIFont.metaSmall)
                            .foregroundStyle(PIColor.text2)
                            .lineLimit(1)
                    }
                    Spacer(minLength: PISpacing.s4)
                    Text(assessment.level.label)
                        .font(PIFont.metaSmall.weight(.semibold))
                        .foregroundStyle(assessment.level.tint)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(assessment.level.softTint, in: Capsule())
                }

                Text(preview)
                    .font(isContract ? PIFont.caption : PIFont.codeMono)
                    .foregroundStyle(PIColor.text)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, PISpacing.s12)
                    .padding(.vertical, 8)
                    .background(PIColor.surface2, in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous))

                if requiresFullReview {
                    PIApprovalPrimaryButton(title: "进入会话审阅参数") {
                        PIHaptics.light()
                        connection.tasks.focusApprovalID = card.id
                        model.openConversation()
                    }
                } else if isContract {
                    HStack(spacing: PISpacing.s8) {
                        PIDangerOutlineButton(title: "驳回", isEnabled: !isBusy) {
                            decideInlineContract(card, decision: .reject)
                        }
                        PIApprovalPrimaryButton(title: "批准", isEnabled: !isBusy) {
                            decideInlineContract(card, decision: .approve)
                        }
                    }
                } else {
                    HStack(spacing: PISpacing.s8) {
                        PIDangerOutlineButton(title: "拒绝", isEnabled: !isBusy) {
                            decideInlineTool(card, decision: .deny)
                        }
                        PIApprovalPrimaryButton(title: "允许一次", isEnabled: !isBusy) {
                            decideInlineTool(card, decision: .allowOnce)
                        }
                    }
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            connection.tasks.focusApprovalID = card.id
            model.openConversation()
        }
        .accessibilityIdentifier("workstation.approval.\(card.id)")
    }

    private func decideInlineTool(_ card: RACPApprovalRequest, decision: RACPApprovalDecision) {
        decidingApprovalIDs.insert(card.id)
        PIHaptics.medium()
        Task {
            defer { decidingApprovalIDs.remove(card.id) }
            await connection.session.decide(approvalId: card.id, decision: decision, displayed: card)
        }
    }

    private func decideInlineContract(_ card: RACPApprovalRequest, decision: RACPContractDecision) {
        decidingApprovalIDs.insert(card.id)
        PIHaptics.medium()
        Task {
            defer { decidingApprovalIDs.remove(card.id) }
            await connection.session.decideContract(approvalId: card.id, decision: decision, displayed: card)
        }
    }

    // MARK: - 运行中任务条

    @ViewBuilder
    private var runningTasksSection: some View {
        if let hostID = model.currentHost?.id {
            let running = model.activeTasks(hostID: hostID).filter { $0.status == .running || $0.status == .queued }
            if !running.isEmpty {
                PIGroup("进行中 · \(running.count)") {
                    ForEach(Array(running.enumerated()), id: \.element.id) { idx, row in
                        PIListRow(
                            title: model.sessionDisplayTitle(for: row.session, hostID: hostID),
                            subtitle: row.project,
                            value: row.status.text,
                            icon: row.status == .running ? "bolt.fill" : "clock",
                            iconTint: row.status == .running ? PIColor.success : PIColor.warning,
                            showsChevron: true,
                            showsDivider: idx < running.count - 1
                        ) {
                            PIHaptics.light()
                            openSession(row.session)
                        }
                        .accessibilityIdentifier("workstation.running.\(row.session.id)")
                    }
                }
            }
        }
    }

    // MARK: - 会话列表（在线 / 离线缓存）

    @ViewBuilder
    private var sessionsSection: some View {
        if connection.state.isOnline {
            let groups = onlineSessionGroups
            if groups.isEmpty {
                PIEmptyState(
                    title: searchQuery.isEmpty ? "暂无会话" : "没有匹配的会话",
                    actionTitle: searchQuery.isEmpty ? "新建任务" : nil,
                    action: searchQuery.isEmpty ? triggerNewSession : nil,
                    icon: "bubble.left.and.text.bubble.right"
                )
                .padding(.top, PISpacing.s24)
            } else {
                ForEach(groups) { group in
                    onlineProjectSection(group)
                }
            }
        } else if !connection.offlineCacheReady {
            HStack(spacing: PISpacing.s8) {
                ProgressView()
                Text("读取本机会话…")
                    .font(PIFont.body)
                    .foregroundStyle(PIColor.text2)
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
                    offlineProjectSection(group)
                }
            }
        }
    }

    private struct SessionDeletionTarget: Identifiable {
        let hostID: UUID
        let session: RACPSessionSummary
        var id: String { session.id }
    }

    private struct OnlineGroup: Identifiable {
        let project: RACPProjectSummary
        let name: String
        let sessions: [RACPSessionSummary]
        var id: String { project.id }
    }

    private struct OfflineGroup: Identifiable {
        let projectID: String
        let name: String
        let sessionIDs: [String]
        var id: String { projectID }
    }

    private var onlineSessionGroups: [OnlineGroup] {
        guard let hostID = model.currentHost?.id else { return [] }
        let projects = usableProjects(hostID: hostID)
        let query = searchQuery
        let byProject = Dictionary(grouping: connection.sessions, by: \.projectId)
        let groups = projects.compactMap { project -> OnlineGroup? in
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
            return OnlineGroup(project: project, name: name, sessions: ordered)
        }
        let activeProject = model.lastProjectID(for: hostID)
        return groups.sorted { left, right in
            if left.project.id == activeProject, right.project.id != activeProject { return true }
            if right.project.id == activeProject, left.project.id != activeProject { return false }
            return left.name.localizedCompare(right.name) == .orderedAscending
        }
    }

    private func offlineSessionGroups(cachedSessionIDs: [String]) -> [OfflineGroup] {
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
            return OfflineGroup(
                projectID: projectID,
                name: name,
                sessionIDs: SessionOrderingPolicy.orderedIDs(sessionIDs, pinnedOrders: pinnedOrders, lastActivity: activity)
            )
        }
        let activeProject = model.lastProjectID(for: hostID)
        return groups.sorted { left, right in
            if left.projectID == activeProject, right.projectID != activeProject { return true }
            if right.projectID == activeProject, left.projectID != activeProject { return false }
            return left.name.localizedCompare(right.name) == .orderedAscending
        }
    }

    private func offlineProjectName(hostID: UUID, projectID: String) -> String {
        projectID == "offline-unassigned"
            ? "未归属项目"
            : model.projectDisplayName(hostID: hostID, projectID: projectID, fallback: projectID)
    }

    private func onlineProjectSection(_ group: OnlineGroup) -> some View {
        let hostID = model.currentHost?.id
        let collapsed = SidebarFilterPolicy.isCollapsed(
            storedCollapsed: hostID.map { model.isProjectGroupCollapsed(hostID: $0, projectID: group.project.id) } == true,
            query: searchQuery
        )
        let isCurrentProject = hostID.map { model.lastProjectID(for: $0) == group.project.id } ?? false

        return VStack(alignment: .leading, spacing: PISpacing.s8) {
            projectGroupHeaderButton(
                projectID: group.project.id,
                name: group.name,
                count: group.sessions.count,
                isCurrent: isCurrentProject,
                isCollapsed: collapsed
            )
            if !collapsed && !group.sessions.isEmpty {
                PIGroup {
                    ForEach(Array(group.sessions.enumerated()), id: \.element.id) { index, session in
                        onlineSessionRow(
                            session,
                            projectID: group.project.id,
                            showsDivider: index < group.sessions.count - 1
                        )
                    }
                }
            }
        }
    }

    private func offlineProjectSection(_ group: OfflineGroup) -> some View {
        let hostID = model.currentHost?.id
        let collapsed = SidebarFilterPolicy.isCollapsed(
            storedCollapsed: hostID.map { model.isProjectGroupCollapsed(hostID: $0, projectID: group.projectID) } == true,
            query: searchQuery
        )
        let isCurrentProject = hostID.map { model.lastProjectID(for: $0) == group.projectID } ?? false

        return VStack(alignment: .leading, spacing: PISpacing.s8) {
            projectGroupHeaderButton(
                projectID: group.projectID,
                name: group.name,
                count: group.sessionIDs.count,
                isCurrent: isCurrentProject,
                isCollapsed: collapsed
            )
            if !collapsed {
                PIGroup {
                    ForEach(Array(group.sessionIDs.enumerated()), id: \.element) { index, sessionID in
                        let hasDraft = hostID.map { !model.offlineDraft(hostID: $0, sessionID: sessionID).isEmpty } ?? false
                        let hasUpdate = hostID.map { model.hasSessionUpdate(hostID: $0, sessionID: sessionID) } ?? false
                        let subtitle = [
                            hasDraft ? "含离线草稿" : "本机缓存",
                            hasUpdate ? "新" : nil,
                        ].compactMap { $0 }.joined(separator: " · ")
                        PIListRow(
                            title: hostID.map { model.sessionDisplayTitle(hostID: $0, sessionID: sessionID, fallback: sessionID) } ?? sessionID,
                            subtitle: subtitle,
                            showsChevron: true,
                            showsDivider: index < group.sessionIDs.count - 1
                        ) {
                            guard let hostID else { return }
                            PIHaptics.light()
                            model.selectCachedSession(hostID: hostID, sessionID: sessionID)
                            model.openConversation()
                        }
                        .accessibilityIdentifier("workstation.cachedSession.\(sessionID)")
                    }
                }
            }
        }
    }

    private func projectGroupHeaderButton(
        projectID: String,
        name: String,
        count: Int,
        isCurrent: Bool,
        isCollapsed: Bool
    ) -> some View {
        Button {
            guard SidebarFilterPolicy.canToggleGroup(query: searchQuery),
                  let hostID = model.currentHost?.id else { return }
            PIHaptics.selection()
            withAnimation(PIMotion.quick) {
                model.toggleProjectGroup(hostID: hostID, projectID: projectID)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(PIColor.text3)
                    .frame(width: 12)
                Text(name)
                    .font(PIFont.captionStrong)
                    .foregroundStyle(PIColor.text2)
                    .lineLimit(1)
                Text("\(count)")
                    .font(PIFont.metaSmall.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(PIColor.text3)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(PIColor.surface2, in: Capsule())
                Spacer(minLength: PISpacing.s4)
                if isCurrent {
                    Circle()
                        .fill(PIColor.accent)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, PISpacing.s4)
            .frame(minHeight: 32)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            "\(name)，\(count) 个会话"
                + (isCurrent ? "，当前项目" : "")
                + (isCollapsed ? "，已折叠" : "")
        )
        .accessibilityIdentifier("workstation.project.\(projectID)")
    }

    private func onlineSessionRow(
        _ session: RACPSessionSummary,
        projectID: String,
        showsDivider: Bool
    ) -> some View {
        let hostID = model.currentHost?.id
        let binding = hostID.flatMap { model.sessionBinding(hostID: $0, sessionID: session.id) }
        let title = model.sessionDisplayTitle(for: session, hostID: hostID)
        let isPinned = binding?.isPinned == true
        let status = connection.sessionListStatus(session)
        let isUnread = hostID.map { model.hasSessionUpdate(hostID: $0, sessionID: session.id) } ?? false
        let isCurrent = connection.session.attachedSessionId == session.id || connection.session.openingSessionID == session.id

        let statusColor: Color? = switch status {
        case .running: PIColor.success
        case .pending, .queued: PIColor.warning
        default: nil
        }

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
                        ZStack {
                            Circle()
                                .fill(statusColor.map { $0.opacity(0.15) } ?? (isCurrent ? PIColor.accentSoft : PIColor.surface2))
                                .frame(width: 34, height: 34)
                            Image(systemName: isPinned ? "pin.fill" : (status == .pending ? "hand.raised.fill" : (status == .running ? "bolt.fill" : "bubble.left")))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(statusColor ?? (isCurrent ? PIColor.accent : PIColor.text2))
                        }
                        .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(title)
                                    .font(PIFont.listTitle)
                                    .foregroundStyle(PIColor.text)
                                    .lineLimit(1)
                                if isUnread {
                                    Circle()
                                        .fill(PIColor.accent)
                                        .frame(width: 6, height: 6)
                                        .accessibilityLabel("有更新")
                                }
                            }
                            if !metaLine.isEmpty {
                                Text(metaLine)
                                    .font(PIFont.metaSmall)
                                    .foregroundStyle(statusColor ?? PIColor.text2)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: PISpacing.s8)
                    }
                    .padding(.leading, PISpacing.s16)
                    .padding(.trailing, PISpacing.s4)
                    .padding(.vertical, PISpacing.s12)
                    .frame(minHeight: 56)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
                        archiveSession(SessionDeletionTarget(hostID: hostID, session: session))
                    } label: {
                        Label("归档", systemImage: "archivebox")
                    }
                    Button(role: .destructive) {
                        sessionPendingDeleteRequest = PIDestructiveRequest(
                            id: "workstation.session.delete",
                            title: "删除「\(title)」？",
                            consequence: "服务器会话记录与媒体将永久删除，不可恢复。",
                            confirmIdentifier: "workstation.session.delete.confirm",
                            cancelIdentifier: "workstation.session.delete.cancel",
                            payload: SessionDeletionTarget(hostID: hostID, session: session)
                        )
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
            if showsDivider {
                PIRowDivider()
            }
        }
    }

    private func sessionActionSheetContent(_ target: SessionDeletionTarget) -> some View {
        let pinned = model.sessionBinding(hostID: target.hostID, sessionID: target.session.id)?.isPinned == true
        let projectID = target.session.projectId ?? model.sessionBinding(hostID: target.hostID, sessionID: target.session.id)?.projectID
        let pinnedSiblings: [String] = {
            guard pinned, let projectID else { return [] }
            let group = onlineSessionGroups.first { $0.project.id == projectID }
            return (group?.sessions ?? []).filter {
                model.sessionBinding(hostID: target.hostID, sessionID: $0.id)?.isPinned == true
            }.map(\.id)
        }()
        let pinnedIndex = pinnedSiblings.firstIndex(of: target.session.id)

        return NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PISpacing.s12) {
                    Text(model.sessionDisplayTitle(for: target.session, hostID: target.hostID))
                        .font(PIFont.display)
                        .foregroundStyle(PIColor.text)
                        .fixedSize(horizontal: false, vertical: true)
                    PIApprovalSecondaryButton(title: pinned ? "取消置顶" : "置顶会话") {
                        sessionActionSheet = nil
                        togglePin(hostID: target.hostID, sessionID: target.session.id, isPinned: pinned)
                    }
                    .accessibilityIdentifier("workstation.pin.\(target.session.id)")

                    if pinned, let projectID, let index = pinnedIndex, pinnedSiblings.count > 1 {
                        HStack(spacing: PISpacing.s8) {
                            PIApprovalSecondaryButton(title: "上移置顶", isEnabled: index > 0) {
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

                            PIApprovalSecondaryButton(title: "下移置顶", isEnabled: index < pinnedSiblings.count - 1) {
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
                    }

                    PIApprovalSecondaryButton(title: "归档") {
                        sessionActionSheet = nil
                        archiveSession(target)
                    }
                    .accessibilityIdentifier("workstation.archive.\(target.session.id)")

                    PIDangerOutlineButton(title: "删除") {
                        pendingDeleteAfterSheet = target
                        sessionActionSheet = nil
                    }
                    .accessibilityIdentifier("workstation.delete.\(target.session.id)")
                }
                .padding(PISpacing.s16)
            }
            .piPageBackground()
            .navigationTitle("会话操作")
            .navigationBarTitleDisplayMode(.inline)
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

    private func archiveSession(_ target: SessionDeletionTarget) {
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
                try await connection.archiveSession(sessionId: session.id, archived: true)
                model.setSessionArchived(hostID: hostID, sessionID: session.id, archived: true)
                finishSessionActionIfCurrent(session.id, hostID: hostID)
                PIHaptics.success()
                model.showToast("会话已归档")
            } catch {
                PIHaptics.error()
                model.showToast(ConnectionErrorText.describeSessionAction(error))
            }
        }
    }

    private func deleteSession(_ target: SessionDeletionTarget) {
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
                try await connection.deleteSession(sessionId: session.id, confirmSessionId: session.id)
                model.deleteSessionLocally(hostID: hostID, sessionID: session.id)
                finishSessionActionIfCurrent(session.id, hostID: hostID)
                PIHaptics.success()
                model.showToast("会话已删除")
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
