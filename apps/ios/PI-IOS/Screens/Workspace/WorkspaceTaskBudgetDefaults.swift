import SwiftUI
import PIiOSCore

/// Shared by projects on this host for the authenticated device. Running tasks keep their snapshots.
struct WorkspaceTaskBudgetDefaults: View {
    @EnvironmentObject private var store: WorkspaceStore
    let board: WorkspaceBoard
    let close: (() -> Void)?
    @State private var draft: WorkspaceTaskDraft
    @State private var baseline: WorkspaceBoard.TaskBudget
    @State private var confirmDiscard = false

    init(board: WorkspaceBoard, close: (() -> Void)?) {
        self.board = board
        self.close = close
        _draft = State(initialValue: WorkspaceTaskDraft(seed: .init(), board: board, provider: nil, model: ""))
        _baseline = State(initialValue: board.taskBudgetDefaults ?? .init())
    }

    private var latest: WorkspaceBoard.TaskBudget { board.taskBudgetDefaults ?? .init() }
    private var proposed: WorkspaceBoard.TaskBudget {
        .init(maxRequests: draft.requestLimit, maxTokens: draft.tokenLimit,
              maxSeconds: draft.secondsLimit, maxRepairs: draft.repairs)
    }
    private var issue: String? { draft.budgetIssue(board: board) }
    private var dirty: Bool { issue != nil || proposed != baseline }
    private var conflict: Bool { baseline != latest }
    private var canSave: Bool {
        board.supportsUnlimitedTaskBudget == true && store.isLibrary && store.current && !store.blocked &&
            store.readError == nil && issue == nil && latest == baseline && proposed != latest
    }

    var body: some View {
        WorkspacePage(spacing: PISpacing.s16) {
            if board.supportsUnlimitedTaskBudget == true {
                PIStatusBanner(kind: .info, text: "当前主机 · 所有项目",
                               detail: "默认预算按配对设备保存。其他设备可以使用各自的设置。")
                if conflict { conflictNotice }
                WorkspaceTaskBudgetFields(draft: $draft, supportsUnlimited: true,
                                          supportsUnlimitedTaskBudget: true, isDefaults: true)
                    .disabled(store.blocked)
                PIGroup {
                    PIListRow(title: "恢复初始值", subtitle: summary(.init()), icon: "arrow.counterclockwise",
                              iconTint: PIColor.accent, isEnabled: !store.blocked && (conflict || issue != nil || proposed != .init()),
                              showsDivider: false) {
                        PIHaptics.selection()
                        // An explicit reset replaces all four fields relative to the displayed server values.
                        baseline = latest
                        draft.applyBudget(.init())
                    }
                    .accessibilityIdentifier("workspace.taskBudgetDefaults.reset")
                }
            } else {
                PIEmptyState(title: "请更新 PI-adaptor 以使用任务默认预算", icon: "arrow.down.circle")
            }
        }
        .navigationTitle("任务默认预算")
        .navigationBarBackButtonHidden(close != nil)
        .toolbar {
            if let close {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        if dirty { confirmDiscard = true } else { close() }
                    }
                    .disabled(store.blocked)
                }
            }
        }
        .confirmationDialog("放弃未保存的预算修改？", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("放弃修改", role: .destructive) { close?() }
            Button("继续编辑", role: .cancel) {}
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
            // Refresh untouched fields, or accept a confirmed save (including a retried receipt).
            if !dirty || (issue == nil && proposed == value) {
                draft.applyBudget(value)
                baseline = value
            }
        }
    }

    private func summary(_ value: WorkspaceBoard.TaskBudget) -> String {
        WorkspaceBudgetText.limits(requests: value.maxRequests, tokens: value.maxTokens,
                                   seconds: value.maxSeconds, repairs: value.maxRepairs)
    }

    private var conflictNotice: some View {
        VStack(spacing: PISpacing.s8) {
            PIStatusBanner(kind: .warning, text: "主机默认预算已更新，以下仍是你的草稿", detail: summary(latest))
            HStack(spacing: PISpacing.s12) {
                PISecondaryButton(title: "采用主机设置") {
                    draft.applyBudget(latest)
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
        command.maxRequests = value.maxRequests
        command.maxTokens = value.maxTokens
        command.maxSeconds = value.maxSeconds
        command.maxRepairs = value.maxRepairs
        Task {
            guard let result = await store.apply(command, snapshot: board), result.taskBudgetDefaults == value,
                  store.board?.taskBudgetDefaults == value else { return }
            baseline = value
            close?()
        }
    }
}
