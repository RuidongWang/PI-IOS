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

    /// 单独排版当前值，避免系统菜单把长模型名换行并盖住下一行开关。
    private func pickerRow(_ title: String, empty: String, selection: Binding<String?>, identifier: String) -> some View {
        let records = model.currentModelGroups.first { $0.providerId == session.selectedProviderId }?.models ?? []
        let selected = records.first { $0.modelId == selection.wrappedValue }
        let value = selected?.displayName ?? selection.wrappedValue ?? empty
        return PIFormRow(verticalPadding: 0, minHeight: PIMetrics.listRowMinHeight) {
            Menu {
                Picker(title, selection: selection) {
                    Text(empty).tag(nil as String?)
                    if let id = selection.wrappedValue, selected == nil { Text(id).tag(Optional(id)) }
                    ForEach(records, id: \.modelId) { record in
                        Text(record.displayName).tag(Optional(record.modelId))
                    }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: PISpacing.s8) {
                    Text(title).piRowTitle().fixedSize()
                    Spacer(minLength: 0)
                    Text(value).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold))
                }
                .foregroundStyle(PIColor.accent)
                .frame(minHeight: PIMetrics.listRowMinHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(value)
            .accessibilityIdentifier(identifier)
        }
    }

    private func toggleRow(_ title: String, isOn: Binding<Bool>, disabled: Bool = false, showsDivider: Bool = true) -> some View {
        PIFormRow(showsDivider: showsDivider, verticalPadding: PISpacing.s8, minHeight: PIMetrics.listRowMinHeight) {
            Toggle(title, isOn: isOn)
                .font(PIFont.listTitle)
                .foregroundStyle(PIColor.text)
                .tint(PIColor.accent)
                .disabled(disabled)
        }
    }

    var body: some View {
        NavigationStack {
            PIPage {
                if let target {
                    original(target)
                    if canEdit {
                        VStack(alignment: .leading, spacing: PISpacing.s8) {
                            PIGroup("目标") {
                                TextField("描述任务目标", text: $goal, axis: .vertical)
                                    .font(PIFont.body)
                                    .foregroundStyle(PIColor.text)
                                    .lineLimit(2...10)
                                    .piRowInsets(vertical: 14)
                                    .accessibilityLabel("目标")
                                    .accessibilityIdentifier("persistent.goal")
                            }
                            if invalidGoal {
                                Text("请填写目标，最多 16384 个字符。")
                                    .font(PIFont.caption)
                                    .foregroundStyle(PIColor.danger)
                                    .padding(.horizontal, PISpacing.s8)
                            } else if target.running {
                                WorkspaceFieldNote(text: "更改目标后会重新规划，保留已执行的操作和用量。")
                            } else if target.state.canResume {
                                WorkspaceFieldNote(text: "保存后仍暂停，恢复时使用新配置。")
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
        let autoPlan = supports(.persistentAutoPlan)
        return VStack(alignment: .leading, spacing: PISpacing.s4) {
            PersistentSectionHelp(title: "本轮执行", identifier: "persistent.executionHelp") {
                if autoPlan {
                    Text("默认由当前模型拆分目标、生成验收条件。验收未通过时继续执行，连续无进展时调整计划或停止。")
                }
                Text("规划和审查可选同一服务商的其他模型，共用本轮预算。")
                Text("开启纯文本模式后不调用工具。")
                Text("验收条件和必含原文各限 10 条，每条最多 480 个字符。审查模型判断条件，服务器逐条匹配原文。")
            }
            PIGroup {
                pickerRow("规划模型", empty: autoPlan ? "自动规划" : "直接执行", selection: $options.plannerModelId,
                          identifier: "persistent.plannerModel")
                toggleRow("独立审查结果", isOn: flag(\.review, true))
                if options.review != false {
                    pickerRow("审查模型", empty: "当前模型", selection: $options.reviewModelId, identifier: "persistent.reviewModel")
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
                WorkspaceFieldNote(text: showsNative ? "暂停后可切换纯文本模式和原生持续推理。" : "暂停后可切换纯文本模式。")
            }
            if options.textOnly == true {
                WorkspaceFieldNote(text: "纯文本模式下不调用工具。")
            }
            if options.nativeReasoning == true {
                WorkspaceFieldNote(text: "原生持续推理最长 24 小时，选择「不限」时仍适用。")
            }
        }
    }

    private func acceptanceField(_ title: LocalizedStringKey, prompt: LocalizedStringKey, text: Binding<String>, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            Text(title).piCaptionStrong()
            TextField(prompt, text: text, axis: .vertical)
                .font(PIFont.body)
                .foregroundStyle(PIColor.text)
                .lineLimit(2...6)
                .accessibilityLabel(Text(title))
                .accessibilityIdentifier(identifier)
        }
        .piRowInsets()
    }

    private var acceptance: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PIGroup {
                acceptanceField("验收条件", prompt: "每行一条，最多 10 条", text: $criteria, identifier: "persistent.criteria")
                PIRowDivider()
                acceptanceField("回答必须包含", prompt: "每行一条，逐条匹配原文", text: $required, identifier: "persistent.required")
            }
            if invalidCriteria {
                PIInlineMessage(kind: .danger, text: "每项最多 10 条，每条最多 480 个字符。")
            } else if target != nil {
                WorkspaceFieldNote(text: "清空验收条件会一并移除自动生成的条件。")
            }
            if options.review == false {
                WorkspaceFieldNote(text: "关闭审查后，验收条件仅作执行要求，仍会逐条匹配指定原文。")
            }
        }
    }

    private func preview(_ target: PersistentEditTarget) -> some View {
        PIPage(spacing: PISpacing.s8) {
            PIGroup {
                PersistentConfigurationSummary(value: configuration, before: target.base)
                    .piRowInsets(vertical: PISpacing.s4)
            }
            if target.running {
                WorkspaceFieldNote(text: configuration.budget == target.base.budget
                    ? "当前调用继续执行，下一次调用使用新要求。"
                    : "预算立即生效。当前调用继续执行，下一次调用使用新要求。")
            } else if target.state.canResume {
                WorkspaceFieldNote(text: "应用变更不会自动恢复任务。")
            }
        }
        .piDetailNavBar("核对变更")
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
