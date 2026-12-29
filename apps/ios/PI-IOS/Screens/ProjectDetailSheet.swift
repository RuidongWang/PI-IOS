import SwiftUI
import PIiOSCore

/// 项目行：名称 + 计数/状态数据。
///
/// quiet-v2 §10「用布局替代解释」：一行只有一个点击目标——整行进项目详情浮层，
/// chevron 是唯一的可点提示。详情浮层里再开会话、改名、归档、删除。
/// 图标单色，不带色块 chip（§2）。
struct ProjectSummaryRow: View {
    let projectID: String
    let name: String
    let sessionCount: Int
    let isCurrent: Bool
    let showsDivider: Bool
    let action: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Button(action: action) {
                HStack(alignment: .center, spacing: PISpacing.s12) {
                    Image(systemName: "folder.fill")
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(isCurrent ? PIColor.accent : PIColor.text2)
                        .frame(width: 24)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(name)
                            .font(PIFont.listTitle)
                            .foregroundStyle(PIColor.text)
                            .multilineTextAlignment(.leading)
                        Text("\(sessionCount) 个会话")
                            .font(PIFont.caption)
                            .monospacedDigit()
                            .foregroundStyle(PIColor.text2)
                    }
                    Spacer(minLength: PISpacing.s8)
                    if isCurrent {
                        Text("当前")
                            .font(PIFont.metaSmall.weight(.semibold))
                            .foregroundStyle(PIColor.accent)
                            .padding(.horizontal, PISpacing.s8)
                            .padding(.vertical, 3)
                            .background(PIColor.surface.opacity(0.85), in: Capsule())
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PIColor.text3.opacity(0.85))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, isCurrent ? 12 : PISpacing.s16)
                .padding(.vertical, isCurrent ? 10 : PISpacing.s12)
                .frame(maxWidth: .infinity, minHeight: PIMetrics.listRowMinHeight)
                .background(
                    isCurrent ? PIColor.accentSoft : Color.clear,
                    in: RoundedRectangle(cornerRadius: PIRadius.innerHighlight, style: .continuous)
                )
                .padding(.horizontal, isCurrent ? 4 : 0)
                .padding(.vertical, isCurrent ? 4 : 0)
                .contentShape(Rectangle())
            }
            .buttonStyle(PIPressableButtonStyle())
            .accessibilityLabel("\(name)，\(isCurrent ? "当前项目，" : "")\(sessionCount) 个会话")
            .accessibilityIdentifier("projects.row.\(projectID)")
            if showsDivider { PIRowDivider(leadingInset: 52) }
        }
    }

}

struct ProjectDetailSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var connection: ConnectionModel
    @Environment(\.dismiss) private var dismiss

    let project: RACPProjectSummary
    let initialName: String
    let onOpenSession: (RACPSessionSummary) -> Void
    let onNewSession: () -> Void
    let onArchive: () -> Void
    let onDelete: () -> Void
    let onRestore: () -> Void

    @State private var projectName: String
    @State private var renaming = false
    @State private var nameError: String?
    /// 契约 §4：破坏性确认统一请求。
    @State private var pendingDeleteRequest: PIDestructiveRequest?
    @State private var sessionActionError: String?
    @State private var isRestoringSession = false

    init(
        project: RACPProjectSummary,
        initialName: String,
        onOpenSession: @escaping (RACPSessionSummary) -> Void,
        onNewSession: @escaping () -> Void,
        onArchive: @escaping () -> Void,
        onDelete: @escaping () -> Void,
        onRestore: @escaping () -> Void
    ) {
        self.project = project
        self.initialName = initialName
        self.onOpenSession = onOpenSession
        self.onNewSession = onNewSession
        self.onArchive = onArchive
        self.onDelete = onDelete
        self.onRestore = onRestore
        _projectName = State(initialValue: initialName)
    }

    private var hostID: UUID? { model.currentHost?.id }

    private var binding: StoredProjectBinding? {
        guard let hostID else { return nil }
        return model.projectBinding(hostID: hostID, projectID: project.id)
    }

    private var isArchived: Bool {
        binding?.isArchived ?? false
    }

    private var canCreateSession: Bool {
        connection.state.isOnline
            && !isArchived
            && !connection.sessionActionInFlight
    }

    var body: some View {
        let group = model.projectSessions(only: project.id)[project.id] ?? ProjectSessions()
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PISpacing.s24) {
                    if let path = binding?.path {
                        PICard(surface: .inset, contentPadding: PISpacing.s12) {
                            HStack(spacing: PISpacing.s8) {
                                Image(systemName: "folder")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(PIColor.text3)
                                    .accessibilityHidden(true)
                                Text(path)
                                    .font(PIFont.metaMono)
                                    .foregroundStyle(PIColor.text2)
                                    .textSelection(.enabled)
                                    .lineLimit(2)
                                    .truncationMode(.middle)
                                Spacer(minLength: PISpacing.s4)
                                Button {
                                    UIPasteboard.general.string = path
                                    model.showToast("路径已复制")
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                        .font(.system(size: 13, weight: .medium))
                                        .foregroundStyle(PIColor.text2)
                                        .frame(width: 32, height: 32)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(PIPressableButtonStyle())
                                .accessibilityLabel("复制路径")
                            }
                        }
                    }

                    if !isArchived { WorkspaceEntry(projectID: project.id) }
                    if !connection.state.isOnline {
                        TaskRecoveryRow()
                    } else if let catalogError = connection.catalogError {
                        VStack(alignment: .leading, spacing: PISpacing.s8) {
                            PIInlineMessage(
                                kind: .warning,
                                text: "数据可能不是最新：\(catalogError)"
                            )
                            Button(connection.isRefreshingCatalog ? "正在重试…" : "重试") {
                                Task { await connection.refreshRemote() }
                            }
                            .font(PIFont.captionStrong)
                            .disabled(connection.isRefreshingCatalog)
                            .accessibilityIdentifier("projectDetail.retry")
                        }
                    }

                    if let nameError {
                        PIInlineMessage(kind: .danger, text: nameError)
                    }
                    PIPrimaryButton(title: "新建任务", isEnabled: canCreateSession, identifier: "projectDetail.newSession", action: onNewSession)
                    PIGroup("会话") {
                        if !connection.hasLoadedCatalog {
                            PIListRow(
                                title: "正在读取会话",
                                isReadOnly: true,
                                showsDivider: false
                            )
                        } else if group.all.isEmpty {
                            PIListRow(
                                title: "没有会话",
                                isReadOnly: true,
                                showsDivider: false
                            )
                        } else {
                            ForEach(group.all, id: \.id) { session in
                                sessionRow(session, showsDivider: session.id != group.all.last?.id)
                            }
                        }
                    }
                }
                .padding(.horizontal, PIMetrics.pageMargin)
                .padding(.vertical, PISpacing.s16)
            }
            .piPageBackground()
            .piDetailNavBar(displayName)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                        .disabled(isRestoringSession)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("重命名项目", systemImage: "pencil") {
                            projectName = displayName
                            nameError = nil
                            renaming = true
                        }
                        .accessibilityIdentifier("projectDetail.rename")
                        Button(isArchived ? "恢复项目" : "归档项目", systemImage: "archivebox", action: isArchived ? onRestore : onArchive)
                            .accessibilityIdentifier("projectDetail.archive")
                        Button("从本机删除项目", systemImage: "trash", role: .destructive) {
                            pendingDeleteRequest = PIDestructiveRequest(
                                id: "project.delete", title: "删除「\(displayName)」？",
                                consequence: "本机的项目记录、会话记录与缓存都会清除。",
                                confirmIdentifier: "project.delete.confirm", cancelIdentifier: "project.delete.cancel"
                            )
                        }
                        .accessibilityIdentifier("projectDetail.delete")
                    } label: { Image(systemName: "ellipsis") }
                    .disabled(isRestoringSession)
                    .accessibilityLabel("项目操作")
                    .accessibilityIdentifier("projectDetail.actions")
                }
            }
            .alert("重命名项目", isPresented: $renaming) {
                TextField("项目名称", text: $projectName).accessibilityIdentifier("projectDetail.name")
                Button("取消", role: .cancel) {}
                Button("保存", action: saveName).disabled(!canSaveName)
            }
            // R7：确认框只说后果。标题写动作，一行 message 写会失去什么；不写安抚性保证。
            // 契约 §4：八类破坏性确认统一为同一种系统 alert。
            .piDestructiveConfirmation(request: $pendingDeleteRequest) { _ in
                onDelete()
                dismiss()
            }
            .piMessageAlert(title: "操作未完成", message: $sessionActionError)
            .interactiveDismissDisabled(isRestoringSession)
            .onChange(of: model.projectBindings) { _, _ in
                if let current = binding?.name, projectName != current {
                    projectName = current
                }
            }
        }
    }

    /// 确认框与卡片使用同一份「本机显示名」。
    private var displayName: String {
        binding?.name ?? initialName
    }

    private var canSaveName: Bool {
        let trimmed = projectName.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != (binding?.name ?? initialName)
    }

    private func saveName() {
        guard let hostID else { return }
        let generation = model.persistenceGeneration
        if model.renameProject(hostID: hostID, projectID: project.id, name: projectName) {
            nameError = nil
            model.showToast("项目名称已更新")
        } else if generation != model.persistenceGeneration {
            nameError = model.saveError ?? "项目名称未能保存"
        } else {
            nameError = "项目名称不能为空，且同一 PI-adaptor 内不能重名"
        }
    }

    private func sessionRow(_ session: RACPSessionSummary, showsDivider: Bool) -> some View {
        let hostID = self.hostID
        let binding = hostID.flatMap { model.sessionBinding(hostID: $0, sessionID: session.id) }
        let archived = binding?.isArchived ?? false
        let title = model.sessionDisplayTitle(for: session, hostID: hostID)
        return VStack(spacing: 0) {
            HStack(spacing: PISpacing.s8) {
                Button {
                    if archived { restoreSession(session) } else { onOpenSession(session) }
                } label: {
                    HStack(spacing: PISpacing.s12) {
                        Image(systemName: "bubble.left.and.bubble.right")
                            .font(.system(size: 17, weight: .regular))
                            .foregroundStyle(PIColor.text2)
                            .frame(width: 24)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: PISpacing.s4) {
                            Text(title)
                                .font(PIFont.listTitle)
                                .foregroundStyle(PIColor.text)
                            Text(archived ? "已归档" : connection.sessionListStatus(session).text)
                                .font(PIFont.caption)
                                .foregroundStyle(archived ? PIColor.text3 : PIColor.text2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!connection.state.isOnline || isRestoringSession)
                .accessibilityIdentifier("projectDetail.session.\(session.id)")
                if archived {
                    Button("恢复") { restoreSession(session) }
                        .font(PIFont.captionStrong)
                        .foregroundStyle(PIColor.accent)
                        .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                        .contentShape(Rectangle())
                        .disabled(!connection.state.isOnline || isRestoringSession)
                        .accessibilityIdentifier("projectDetail.restoreSession.\(session.id)")
                }
            }
            .padding(.horizontal, PISpacing.s16)
            .padding(.vertical, PISpacing.s12)
            if showsDivider { PIRowDivider(leadingInset: 52) }
        }
    }

    private func restoreSession(_ session: RACPSessionSummary) {
        guard let hostID, connection.beginSessionAction() else { return }
        isRestoringSession = true
        Task {
            let restored: RACPSessionSummary
            do {
                defer {
                    isRestoringSession = false
                    connection.endSessionAction()
                }
                restored = try await connection.archiveSession(
                    sessionId: session.id,
                    archived: false
                )
                model.setSessionArchived(hostID: hostID, sessionID: session.id, archived: false)
            } catch {
                sessionActionError = ConnectionErrorText.describeSessionAction(error)
                return
            }
            // Opening a session requires the restore action to have released its lock.
            onOpenSession(restored)
        }
    }
}
