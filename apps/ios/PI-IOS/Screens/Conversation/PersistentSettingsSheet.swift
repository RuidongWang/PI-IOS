import SwiftUI
import PIiOSCore

struct PersistentSettingsSheet: View {
    @ObservedObject var session: SessionController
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
        let current = target?.base.options ?? session.nextPersistent ?? RACPPersistentOptions()
        _options = State(initialValue: current)
        _draft = State(initialValue: TurnBudgetDraft(target?.base.budget ?? session.nextTurnBudget))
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

    private func flag(_ key: WritableKeyPath<RACPPersistentOptions, Bool?>, _ fallback: Bool) -> Binding<Bool> {
        Binding(get: { options[keyPath: key] ?? fallback }, set: { options[keyPath: key] = $0 })
    }

    private func lines(_ value: String, preserving existing: [String]?) -> [String] {
        if let existing, value.utf8.elementsEqual(existing.joined(separator: "\n").utf8) { return existing }
        return value.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private var configuration: RACPPersistentConfiguration {
        var current = options
        current.acceptanceCriteria = lines(criteria, preserving: target?.base.options.acceptanceCriteria)
        current.requiredText = lines(required, preserving: target?.base.options.requiredText)
        if current.review == false { current.reviewModelId = nil }
        if target == nil && !nativeAvailable { current.nativeReasoning = nil }
        return .init(goal: goal, options: current, budget: draft.budget(persistent: true) ?? .init())
    }

    private var invalidGoal: Bool {
        target != nil && (goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || goal.utf16.count > 16_384)
    }

    private var invalid: Bool {
        let budget = draft.budget(persistent: true)
        return budget?.isValid(persistent: true) == false || (budget?.hasUnlimitedLimit == true && !supports(.persistentUnlimitedBudget))
            || invalidCriteria || invalidGoal
    }

    private var invalidCriteria: Bool {
        let current = configuration.options
        return [current.acceptanceCriteria ?? [], current.requiredText ?? []].contains {
            $0.count > 10 || $0.contains { $0.utf16.count > 480 }
        }
    }

    private func pickerRow(_ title: String, empty: String, selection: Binding<String?>, showsDivider: Bool = true) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: PISpacing.s12) {
                Text(title)
                    .font(PIFont.listTitle)
                    .foregroundStyle(PIColor.text)
                Spacer(minLength: PISpacing.s8)
                Picker(title, selection: selection) {
                    Text(empty).tag(nil as String?)
                    let records = model.currentModelGroups.first { $0.providerId == session.selectedProviderId }?.models ?? []
                    if let id = selection.wrappedValue, !records.contains(where: { $0.modelId == id }) {
                        Text(id).tag(Optional(id))
                    }
                    ForEach(records, id: \.modelId) { record in
                        Text(record.displayName).tag(Optional(record.modelId))
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(PIColor.accent)
            }
            .padding(.horizontal, PISpacing.s16)
            .padding(.vertical, 6)
            .frame(minHeight: PIMetrics.listRowMinHeight)
            if showsDivider { PIRowDivider() }
        }
    }

    private func toggleRow(_ title: String, isOn: Binding<Bool>, disabled: Bool = false, showsDivider: Bool = true) -> some View {
        VStack(spacing: 0) {
            Toggle(title, isOn: isOn)
                .font(PIFont.listTitle)
                .foregroundStyle(PIColor.text)
                .tint(PIColor.accent)
                .disabled(disabled)
                .padding(.horizontal, PISpacing.s16)
                .padding(.vertical, PISpacing.s12)
                .frame(minHeight: PIMetrics.listRowMinHeight)
            if showsDivider { PIRowDivider() }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PISpacing.s24) {
                    if let target {
                        original(target)
                        if canEdit {
                            VStack(alignment: .leading, spacing: PISpacing.s8) {
                                PIGroup("目标") {
                                    TextField("描述任务目标", text: $goal, axis: .vertical)
                                        .font(PIFont.body)
                                        .foregroundStyle(PIColor.text)
                                        .lineLimit(2...10)
                                        .padding(.horizontal, PISpacing.s16)
                                        .padding(.vertical, 14)
                                        .accessibilityLabel("目标")
                                        .accessibilityIdentifier("persistent.goal")
                                }
                                if invalidGoal {
                                    Text("请填写目标，最多 16384 个字符。")
                                        .font(PIFont.caption)
                                        .foregroundStyle(PIColor.danger)
                                        .padding(.horizontal, PISpacing.s8)
                                } else if target.running {
                                    WorkspaceFieldNote(text: "修改后按新目标重新规划。已执行的操作和已用预算会保留。")
                                } else if target.state.canResume {
                                    WorkspaceFieldNote(text: "保存后仍保持暂停，恢复时使用新要求和预算。")
                                } else {
                                    WorkspaceFieldNote(text: "任务出队后使用新要求和预算。")
                                }
                            }
                            acceptance
                            execution
                            budget
                        } else {
                            PIGroup("当前要求与配置") {
                                PersistentConfigurationSummary(value: target.base)
                                    .padding(.horizontal, PISpacing.s16)
                                    .padding(.vertical, PISpacing.s4)
                            }
                        }
                    } else {
                        if let projectID = session.view.summary?.projectId, supports(.workspace) {
                            VStack(alignment: .leading, spacing: PISpacing.s8) {
                                PISectionHeader(text: "执行方式")
                                WorkspaceEntry(projectID: projectID, destination: .compose(WorkspaceSeed(goal: goal)))
                            }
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
                .padding(.horizontal, PIMetrics.pageMargin)
                .padding(.top, PISpacing.s12)
                .padding(.bottom, PISpacing.s32)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .piDismissKeyboardOnTap()
            .piPageBackground()
            .navigationTitle(target == nil ? "持续执行" : canEdit ? "编辑持续任务" : "持续任务")
            .navigationBarTitleDisplayMode(.inline)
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
                    ScrollView {
                        PIGroup("首次发送") {
                            PersistentConfigurationSummary(value: target.state.originalConfiguration(budget: target.turn.budget))
                                .padding(.horizontal, PISpacing.s16)
                                .padding(.vertical, PISpacing.s4)
                        }
                        .padding(.horizontal, PIMetrics.pageMargin)
                        .padding(.vertical, PISpacing.s16)
                    }
                    .piPageBackground()
                    .navigationTitle("原始内容").navigationBarTitleDisplayMode(.inline)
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
                WorkspaceFieldNote(text: "当前服务器仅支持查看，更新 PI-adaptor 后可编辑。")
            }
        }
    }

    @ViewBuilder private var budget: some View {
        if supports(.turnBudget) {
            TurnBudgetFields(draft: $draft, persistent: true, allowsUnlimited: supports(.persistentUnlimitedBudget))
        }
    }

    private var execution: some View {
        let showsNative = nativeAvailable || options.nativeReasoning == true
        let showsAdaptive = options.nativeReasoning != true
        return VStack(alignment: .leading, spacing: PISpacing.s8) {
            PIGroup("本轮执行") {
                pickerRow("规划模型", empty: supports(.persistentAutoPlan) ? "当前模型自动规划" : "由执行模型直接处理", selection: $options.plannerModelId)
                toggleRow("独立审查结果", isOn: flag(\.review, true))
                if options.review != false {
                    pickerRow("审查模型", empty: "当前模型", selection: $options.reviewModelId)
                }
                toggleRow("纯文本模式", isOn: flag(\.textOnly, false), disabled: target?.running == true,
                          showsDivider: showsNative || showsAdaptive)
                if showsNative {
                    toggleRow("原生持续推理", isOn: flag(\.nativeReasoning, false), disabled: target?.running == true,
                              showsDivider: showsAdaptive)
                }
                if showsAdaptive {
                    toggleRow("自动调节思考档位", isOn: flag(\.adaptiveThinking, true), showsDivider: false)
                }
            }
            if target?.running == true {
                WorkspaceFieldNote(text: "执行中不能切换纯文本模式或原生持续推理。暂停后可修改。")
            } else if supports(.persistentAutoPlan) {
                WorkspaceFieldNote(text: "根据任务自动拆分目标并生成验收条件。未通过时自动续跑，连续无进展会调整计划或停止。")
            }
            WorkspaceFieldNote(text: "规划和审查使用同一服务商的模型，共用本轮预算。纯文本模式关闭执行工具。")
            if options.nativeReasoning == true {
                WorkspaceFieldNote(text: "原生持续推理有 24 小时的服务商时限，运行时间选「不限」时也适用。")
            }
        }
    }

    private var acceptance: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PIGroup("验收") {
                VStack(alignment: .leading, spacing: 4) {
                    if target != nil {
                        Text("验收条件")
                            .font(PIFont.metaSmall.weight(.semibold))
                            .foregroundStyle(PIColor.text3)
                    }
                    TextField("验收条件，每行一条", text: $criteria, axis: .vertical)
                        .font(PIFont.body)
                        .foregroundStyle(PIColor.text)
                        .lineLimit(2...6)
                        .accessibilityIdentifier("persistent.criteria")
                }
                .padding(.horizontal, PISpacing.s16)
                .padding(.vertical, 12)
                PIRowDivider()
                VStack(alignment: .leading, spacing: 4) {
                    if target != nil {
                        Text("回答必须包含")
                            .font(PIFont.metaSmall.weight(.semibold))
                            .foregroundStyle(PIColor.text3)
                    }
                    TextField("回答必须包含的原文，每行一条", text: $required, axis: .vertical)
                        .font(PIFont.body)
                        .foregroundStyle(PIColor.text)
                        .lineLimit(2...6)
                        .accessibilityIdentifier("persistent.required")
                }
                .padding(.horizontal, PISpacing.s16)
                .padding(.vertical, 12)
            }
            if target != nil {
                WorkspaceFieldNote(text: "这里包含自动规划的条件。修改后按新清单验收，清空可移除全部条件。")
            }
            Text(options.review == false
                 ? "每项最多 10 条，每条最多 480 个字符。服务器逐条匹配原文。关闭审查后，其他条件仅作为执行要求。"
                 : "每项最多 10 条，每条最多 480 个字符。原文由服务器逐条匹配，其他条件交给审查模型判断。")
                .font(PIFont.caption)
                .foregroundStyle(invalidCriteria ? PIColor.danger : PIColor.text3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, PISpacing.s8)
        }
    }

    private func preview(_ target: PersistentEditTarget) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                PIGroup {
                    PersistentConfigurationSummary(value: configuration, before: target.base)
                        .padding(.horizontal, PISpacing.s16)
                        .padding(.vertical, PISpacing.s4)
                }
                if target.running {
                    WorkspaceFieldNote(text: "预算立即调整。正在执行的调用会继续，后续调用使用新要求。")
                } else if target.state.canResume {
                    WorkspaceFieldNote(text: "应用变更不会自动恢复任务。")
                }
            }
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.vertical, PISpacing.s16)
        }
        .piPageBackground()
        .navigationTitle("核对变更").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(saving)
        .safeAreaInset(edge: .top) {
            if let error { PIInlineMessage(kind: .warning, text: error).padding(.horizontal) }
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
