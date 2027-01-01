import SwiftUI
import PIiOSCore

/// Shared by all projects on this host. Running tasks keep their snapshots.
struct WorkspaceTaskBudgetDefaults: View {
    @Environment(WorkspaceStore.self) private var store
    let board: WorkspaceBoard
    let close: (() -> Void)?
    @State private var draft: WorkspaceTaskDraft
    @State private var baseline: WorkspaceBoard.TaskBudget
    @State private var pendingDiscard: PIDestructiveRequest?

    static func normalized(_ value: WorkspaceBoard.TaskBudget) -> WorkspaceBoard.TaskBudget {
        WorkspaceBoard.TaskBudget(
            maxRequests: value.maxRequests,
            maxTokens: value.maxTokens,
            maxSeconds: value.maxSeconds,
            maxRepairs: value.maxRepairs,
            unlimitedRepairs: value.unlimitedRepairs,
            toolPolicy: value.effectiveToolPolicy,
            approvalMode: value.approvalMode ?? .ask,
            deliveryMode: value.effectiveDeliveryMode,
            chatReadOnlyTools: value.effectiveChatReadOnlyTools
        )
    }

    init(board: WorkspaceBoard, close: (() -> Void)?) {
        self.board = board
        self.close = close
        _draft = State(initialValue: WorkspaceTaskDraft(seed: .init(), board: board, provider: nil, model: ""))
        _baseline = State(initialValue: Self.normalized(board.taskBudgetDefaults ?? .init()))
    }

    private var latest: WorkspaceBoard.TaskBudget { Self.normalized(board.taskBudgetDefaults ?? .init()) }
    private var proposed: WorkspaceBoard.TaskBudget { draft.defaultsBudget }
    private var initialDefaults: WorkspaceBoard.TaskBudget { Self.normalized(.init()) }
    private var issue: String? { draft.budgetIssue(board: board) }
    private var dirty: Bool { issue != nil || proposed != baseline }
    private var conflict: Bool { baseline != latest }
    private var canSave: Bool {
        board.supportsUnlimitedTaskBudget == true && store.isLibrary && store.current && !store.blocked &&
            store.readError == nil && issue == nil && latest == baseline && proposed != latest
    }

    var body: some View {
        WorkspacePage {
            if board.supportsUnlimitedTaskBudget == true {
                if conflict { conflictNotice }
                WorkspaceTaskBudgetFields(draft: $draft, supportsUnlimited: true,
                                          supportsUnlimitedTaskBudget: true, isDefaults: true)
                    .disabled(store.blocked)

                if !store.usesLegacyWorkspace {
                    policyGroup
                    if draft.toolPolicy == .fullAccess {
                        PIInlineMessage(kind: .warning, text: draft.deliveryMode == .proposal
                            ? "副本模式下任务保持只读。改为直接交付后将启用完全权限。"
                            : "这台主机上的新任务和例行计划都会继承完全权限。" + WorkspacePolicyLabel.toolPolicy(.fullAccess).hint)
                    }
                }

                PIGroup {
                    PIListRow(
                        title: "恢复初始值",
                        subtitle: summary(initialDefaults),
                        icon: "arrow.counterclockwise",
                        iconTint: PIColor.accent,
                        isEnabled: !store.blocked && (conflict || issue != nil || proposed != initialDefaults),
                        showsDivider: false
                    ) {
                        PIHaptics.selection()
                        baseline = latest
                        draft.applyDefaults(.init())
                    }
                    .accessibilityIdentifier("workspace.taskBudgetDefaults.reset")
                }
            } else {
                PIEmptyState(title: "请更新 PI-adaptor 以使用任务默认预算", icon: "arrow.down.circle")
            }
        }
        .navigationTitle("任务默认预算")
        .navigationBarBackButtonHidden(close != nil)
        .piKeyboardDoneToolbar()
        .toolbar {
            if let close {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        if dirty {
                            pendingDiscard = PIDestructiveRequest(
                                id: "workspace.taskBudgetDefaults.discard",
                                title: "放弃未保存的默认设置修改？",
                                consequence: "未保存的预算与策略调整将会丢失。",
                                confirmTitle: "放弃修改"
                            )
                        } else {
                            close()
                        }
                    }
                    .disabled(store.blocked)
                }
            }
        }
        .piDestructiveConfirmation(request: $pendingDiscard) { _ in
            close?()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if board.supportsUnlimitedTaskBudget == true && !store.blocked && store.readError == nil {
                PIBottomActionBar {
                    if let issue { PIInlineMessage(kind: .warning, text: issue) }
                    PIPrimaryButton(title: "保存默认预算", isEnabled: canSave,
                                    identifier: "workspace.taskBudgetDefaults.save", action: save)
                }
            }
        }
        .onChange(of: latest) { _, value in
            // Refresh untouched fields or accept a confirmed save, including a retried receipt.
            if !dirty || (issue == nil && proposed == value) {
                draft.applyDefaults(value)
                baseline = value
            }
        }
    }

    private var policyGroup: some View {
        PIGroup("默认工具与交付策略") {
            PIPickerRow(
                title: "默认工具权限",
                selection: $draft.toolPolicy,
                displayValue: WorkspacePolicyLabel.toolPolicy(draft.toolPolicy).title,
                showsDivider: true,
                identifier: "workspace.taskBudgetDefaults.toolPolicy"
            ) {
                ForEach(store.availableToolPolicies, id: \.self) { policy in
                    Text(WorkspacePolicyLabel.toolPolicy(policy).title).tag(policy)
                }
            }
            if draft.toolPolicy != .fullAccess {
                PIPickerRow(
                    title: "写文件与命令审批",
                    selection: $draft.approvalMode,
                    displayValue: WorkspacePolicyLabel.approvalMode(draft.approvalMode).title,
                    showsDivider: true,
                    identifier: "workspace.taskBudgetDefaults.approvalMode"
                ) {
                    ForEach(WorkspaceApprovalMode.allCases, id: \.self) { mode in
                        Text(WorkspacePolicyLabel.approvalMode(mode).title).tag(mode)
                    }
                }
            }
            PIPickerRow(
                title: "默认交付方式",
                selection: $draft.deliveryMode,
                displayValue: WorkspacePolicyLabel.deliveryMode(draft.deliveryMode).shortTitle,
                showsDivider: true,
                identifier: "workspace.taskBudgetDefaults.deliveryMode"
            ) {
                ForEach(WorkspaceDeliveryMode.allCases, id: \.self) { mode in
                    Text(WorkspacePolicyLabel.deliveryMode(mode).shortTitle).tag(mode)
                }
            }
            WorkspaceToggleRow(
                title: "普通讨论默认启用只读代码工具",
                subtitle: "允许助手自动读取与搜索项目代码，零审批打扰",
                isOn: $draft.chatReadOnlyTools,
                showsDivider: false
            )
            .accessibilityIdentifier("workspace.taskBudgetDefaults.chatReadOnlyTools")
        }
        .disabled(store.blocked)
    }

    private func summary(_ value: WorkspaceBoard.TaskBudget) -> String {
        WorkspacePolicyLabel.defaultsSummary(value)
    }

    private var conflictNotice: some View {
        VStack(spacing: PISpacing.s8) {
            PIStatusBanner(kind: .warning, text: "主机默认设置已更新，以下仍是你的草稿", detail: summary(latest))
            HStack(spacing: PISpacing.s12) {
                PISecondaryButton(title: "采用主机设置") {
                    draft.applyDefaults(latest)
                    baseline = latest
                }
                PISecondaryButton(title: "保留我的修改") { baseline = latest }
            }
        }
        .disabled(store.blocked)
    }

    private func save() {
        guard canSave else { return }
        let value = proposed
        var command = WorkspaceCommand(.taskBudgetDefaults)
        if store.usesLegacyWorkspace { command.setBudget(value) }
        else { command.setDefaults(value) }
        Task {
            guard let result = await store.apply(command, snapshot: board),
                  let saved = result.taskBudgetDefaults,
                  Self.normalized(saved) == Self.normalized(value),
                  let current = store.board?.taskBudgetDefaults,
                  Self.normalized(current) == Self.normalized(value) else { return }
            baseline = Self.normalized(current)
            close?()
        }
    }
}
