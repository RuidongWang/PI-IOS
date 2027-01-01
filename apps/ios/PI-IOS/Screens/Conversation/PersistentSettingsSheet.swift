import SwiftUI
import PIiOSCore

struct PersistentSettingsSheet: View {
    let session: SessionController
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var options: RACPPersistentOptions
    @State private var draft: TurnBudgetDraft
    @State private var goal: String
    @State private var criteria: String
    @State private var required: String
    @State private var previewing = false
    @State private var saving = false
    @State private var error: String?
    private let selection: Int
    private let target: PersistentEditTarget?

    init(session: SessionController, model: AppModel, target: PersistentEditTarget? = nil) {
        self.session = session
        self.model = model
        self.target = target
        selection = session.attachmentSelectionGeneration
        let defaults: (options: RACPPersistentOptions, budget: RACPTurnBudget?)
        if target != nil || session.nextPersistent != nil {
            defaults = (session.nextPersistent ?? RACPPersistentOptions(), session.nextTurnBudget)
        } else {
            let stored = model.currentHost?.persistentDefaults
            defaults = stored.map { model.resolvedPersistentDefaults($0,
                providerId: session.selectedProviderId, modelId: session.selectedModelId) }
                ?? (RACPPersistentOptions(), nil)
        }
        let current = target?.base.options ?? defaults.options
        _options = State(initialValue: current)
        _draft = State(initialValue: TurnBudgetDraft(target?.base.budget ?? defaults.budget))
        _goal = State(initialValue: target?.base.goal ?? "")
        _criteria = State(initialValue: current.acceptanceCriteria?.joined(separator: "\n") ?? "")
        _required = State(initialValue: current.requiredText?.joined(separator: "\n") ?? "")
    }

    private func supports(_ capability: RACPServerCapability) -> Bool {
        model.connection.info?.supports(capability) == true
    }

    private var canEdit: Bool {
        supports(.persistentEditing) && session.view.summary?.readOnlyReason == nil
    }

    private var nativeAvailable: Bool {
        model.currentModelProviders.contains {
            $0.providerId == session.selectedProviderId && $0.supportsNativePersistentReasoning(modelID: session.selectedModelId)
        }
    }

    private var configuration: RACPPersistentConfiguration {
        var current = options
        current.acceptanceCriteria = PersistentAcceptanceValidation.lines(
            criteria,
            preserving: target?.base.options.acceptanceCriteria
        )
        current.requiredText = PersistentAcceptanceValidation.lines(
            required,
            preserving: target?.base.options.requiredText
        )
        if current.review == false { current.reviewModelId = nil }
        if target == nil && !nativeAvailable { current.nativeReasoning = nil }
        return .init(goal: goal, options: current, budget: draft.budget(persistent: true) ?? .init())
    }

    private var invalidGoal: Bool {
        target != nil && (goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || goal.utf16.count > 16_384)
    }

    private var criteriaError: String? {
        PersistentAcceptanceValidation.errorMessage(for: configuration.options.acceptanceCriteria ?? [])
    }

    private var requiredError: String? {
        PersistentAcceptanceValidation.errorMessage(for: configuration.options.requiredText ?? [])
    }

    private var invalid: Bool {
        let budget = draft.budget(persistent: true)
        return budget?.isValid(persistent: true) == false || (budget?.hasUnlimitedLimit == true && !supports(.persistentUnlimitedBudget))
            || criteriaError != nil || requiredError != nil || invalidGoal
    }

    private var providerModelGroups: [ProviderModelGroup] {
        model.currentModelGroups.filter { $0.providerId == session.selectedProviderId }
    }

    var body: some View {
        NavigationStack {
            PIPage {
                if let target {
                    original(target)
                    if canEdit {
                        VStack(alignment: .leading, spacing: PISpacing.s8) {
                            PIGroup {
                                PIFormRow(showsDivider: false) {
                                    PIFormField(
                                        label: "目标",
                                        error: invalidGoal ? "请填写目标，最多 16384 个字符。" : nil,
                                        isPill: false
                                    ) {
                                        TextField("描述任务目标", text: $goal, axis: .vertical)
                                            .font(PIFont.body)
                                            .foregroundStyle(PIColor.text)
                                            .lineLimit(2...10)
                                            .accessibilityLabel("目标")
                                            .accessibilityIdentifier("persistent.goal")
                                    }
                                }
                            }
                            if !invalidGoal {
                                PIInlineMessage(
                                    kind: .info,
                                    text: target.running
                                        ? "更改目标后会重新规划，保留已执行的操作和用量。"
                                        : target.state.canResume
                                            ? "保存后仍暂停，恢复时使用新配置。"
                                            : "任务出队后使用新要求和预算。"
                                )
                            }
                        }
                        acceptance
                        execution
                        budget
                    } else {
                        PIGroup("当前要求与配置") {
                            PersistentConfigurationSummary(value: target.base)
                                .piRowInsets(vertical: PISpacing.s4)
                        }
                    }
                } else {
                    if let projectID = session.view.summary?.projectId, supports(.workspace) {
                        WorkspaceEntry(projectID: projectID, destination: .compose(WorkspaceSeed(goal: goal)))
                    }
                    budget
                    execution
                    acceptance
                    if session.nextPersistent != nil {
                        PIGroup {
                            PIDangerRow(title: "关闭持续执行", showsDivider: false) { save(nil) }
                        }
                    }
                }
            }
            .piDetailNavBar(target == nil ? "持续执行" : canEdit ? "编辑持续任务" : "持续任务")
            .piKeyboardDoneToolbar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(target != nil && !canEdit ? "完成" : "取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if let target {
                        if canEdit {
                            Button("核对变更") { error = nil; previewing = true }
                                .disabled(invalid || configuration.changes(from: target.base).isEmpty || saving)
                                .accessibilityIdentifier("persistent.preview")
                        }
                    } else {
                        Button("启用") { save(configuration.options) }.disabled(invalid || session.isBusy)
                    }
                }
            }
            .navigationDestination(isPresented: $previewing) { if let target { preview(target) } }
        }
        .interactiveDismissDisabled(saving)
        .onChange(of: session.attachmentSelectionGeneration) { _, _ in dismiss() }
    }

    private func original(_ target: PersistentEditTarget) -> some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PIGroup {
                NavigationLink {
                    PIPage {
                        PIGroup("首次发送") {
                            PersistentConfigurationSummary(value: target.state.originalConfiguration(budget: target.turn.budget))
                                .piRowInsets(vertical: PISpacing.s4)
                        }
                    }
                    .piDetailNavBar("原始内容")
                } label: {
                    PIListRow(
                        title: "查看原始内容",
                        icon: "doc.text",
                        iconTint: PIColor.accent,
                        showsChevron: true,
                        showsDivider: false
                    )
                }
                .buttonStyle(PIPressableButtonStyle())
                .accessibilityIdentifier("persistent.original")
            }
            if !supports(.persistentEditing) {
                PIInlineMessage(kind: .info, text: "当前服务器仅支持查看，更新 PI-adaptor 后可编辑。")
            }
        }
    }

    @ViewBuilder private var budget: some View {
        if supports(.turnBudget) {
            TurnBudgetFields(draft: $draft, persistent: true, allowsUnlimited: supports(.persistentUnlimitedBudget))
        }
    }

    private var execution: some View {
        PersistentExecutionFields(
            sectionTitle: "本轮执行",
            helpIdentifier: "persistent.executionHelp",
            autoPlan: supports(.persistentAutoPlan),
            options: $options,
            modelGroups: providerModelGroups,
            showsGroupSections: false,
            plannerIdentifier: "persistent.plannerModel",
            reviewIdentifier: "persistent.reviewModel",
            showsNativeReasoning: nativeAvailable || options.nativeReasoning == true,
            showsAdaptiveThinking: options.nativeReasoning != true,
            locksRuntimeModes: target?.running == true,
            nativeReasoningNote: "最长 24 小时，选择「不限」时仍适用"
        )
    }

    private var acceptance: some View {
        PersistentAcceptanceFields(
            criteria: $criteria,
            required: $required,
            criteriaIdentifier: "persistent.criteria",
            requiredIdentifier: "persistent.required",
            criteriaError: criteriaError,
            requiredError: requiredError,
            showsReviewDisabledNote: options.review == false,
            editingClearNote: target != nil
        )
    }

    private func preview(_ target: PersistentEditTarget) -> some View {
        PIPage(spacing: PISpacing.s8) {
            PIGroup {
                PersistentConfigurationSummary(value: configuration, before: target.base)
                    .piRowInsets(vertical: PISpacing.s4)
            }
            if target.running {
                PIInlineMessage(
                    kind: .info,
                    text: configuration.budget == target.base.budget
                        ? "当前调用继续执行，下一次调用使用新要求。"
                        : "预算立即生效。当前调用继续执行，下一次调用使用新要求。"
                )
            } else if target.state.canResume {
                PIInlineMessage(kind: .info, text: "应用变更不会自动恢复任务。")
            }
        }
        .piDetailNavBar("核对变更")
        .navigationBarBackButtonHidden(saving)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let error {
                PIInlineMessage(kind: .warning, text: error)
                    .padding(.horizontal, PIMetrics.pageMargin)
                    .padding(.vertical, PISpacing.s8)
                    .background(PIColor.page)
            }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if saving { ProgressView() }
                else {
                    Button("应用") { Task { await apply(target) } }
                        .disabled(!canEdit || !session.isOnline || session.isBusy || invalid)
                        .accessibilityIdentifier("persistent.apply")
                }
            }
        }
    }

    private func apply(_ target: PersistentEditTarget) async {
        guard !saving, selection == session.attachmentSelectionGeneration else { return }
        saving = true
        error = nil
        defer { saving = false }
        do {
            let turn = try await session.updatePersistent(target.turn, changes: configuration.changes(from: target.base))
            if model.connection.tasks.continuation?.id == turn.id { model.connection.tasks.continuation = turn }
            model.connection.scheduleTaskSync()
            dismiss()
        } catch {
            switch SessionController.serverCode(from: error) {
            case .conflict, .notFound:
                self.error = "任务已变更或结束。请复制需要保留的内容，关闭后重新查看。"
                model.connection.scheduleTaskSync()
            case .invalidArgument:
                self.error = "请返回核对模型和配置。运行中的预算上限须高于已用量。"
            default:
                self.error = "未能确认变更。请检查连接并重试，或重新打开任务核对。"
            }
        }
    }

    private func save(_ value: RACPPersistentOptions?) {
        if selection == session.attachmentSelectionGeneration, session.isOnline, !session.isBusy {
            session.nextPersistent = value
            if value != nil { session.nextTurnBudget = draft.budget(persistent: true) }
        }
        dismiss()
    }
}
