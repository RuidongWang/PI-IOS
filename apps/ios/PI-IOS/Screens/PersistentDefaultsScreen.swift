import SwiftUI
import PIiOSCore

/// Local, per-Host defaults applied each time persistent mode is enabled.
/// Does not alter running or already queued tasks.
struct PersistentDefaultsScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var connection: ConnectionModel
    let host: HostRecord
    @State private var options: RACPPersistentOptions
    @State private var draft: TurnBudgetDraft
    @State private var criteria: String
    @State private var required: String
    @State private var baseline: PersistentDefaults
    @State private var saved = false
    @State private var saveFailed = false

    init(host: HostRecord) {
        self.host = host
        let stored = (host.persistentDefaults ?? PersistentDefaults()).normalized()
        _options = State(initialValue: stored.options)
        _draft = State(initialValue: TurnBudgetDraft(stored.budget))
        _criteria = State(initialValue: stored.acceptanceCriteria?.joined(separator: "\n") ?? "")
        _required = State(initialValue: stored.requiredText?.joined(separator: "\n") ?? "")
        _baseline = State(initialValue: stored)
    }

    private var autoPlan: Bool {
        connection.info.map { $0.supports(.persistentAutoPlan) } ?? true
    }

    private var allowsUnlimited: Bool {
        connection.info.map { $0.supports(.persistentUnlimitedBudget) } ?? true
    }

    private func flag(_ key: WritableKeyPath<RACPPersistentOptions, Bool?>, _ fallback: Bool) -> Binding<Bool> {
        Binding(get: { options[keyPath: key] ?? fallback }, set: { options[keyPath: key] = $0 })
    }

    private func lines(_ value: String) -> [String] {
        value.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private var parsed: PersistentDefaults {
        var value = PersistentDefaults(
            budget: draft.budget(persistent: true),
            plannerModelId: options.plannerModelId,
            review: options.review,
            reviewModelId: options.reviewModelId,
            textOnly: options.textOnly,
            nativeReasoning: options.nativeReasoning,
            adaptiveThinking: options.adaptiveThinking,
            acceptanceCriteria: lines(criteria),
            requiredText: lines(required)
        )
        if value.review == false { value.reviewModelId = nil }
        return value.normalized()
    }

    private var invalidCriteria: Bool {
        [parsed.acceptanceCriteria ?? [], parsed.requiredText ?? []].contains {
            $0.count > 10 || $0.contains { $0.utf16.count > 480 }
        }
    }

    private var invalidBudget: Bool {
        let budget = draft.budget(persistent: true)
        return budget?.isValid(persistent: true) == false
            || (budget?.hasUnlimitedLimit == true && !allowsUnlimited)
    }

    private var invalid: Bool { invalidCriteria || invalidBudget }

    private var dirty: Bool { parsed != baseline }

    private var canSave: Bool { !invalid && dirty }

    var body: some View {
        PIPage(spacing: PISpacing.s16) {
            Text("仅对「\(host.name)」开启持续模式时生效，每次开启自动带入；不会更改正在执行的任务。")
                .piMetadata()
                .fixedSize(horizontal: false, vertical: true)
            budget
            execution
            acceptance
            PIGroup {
                PIListRow(title: "恢复默认配置", icon: "arrow.counterclockwise", iconTint: PIColor.accent,
                          isEnabled: dirty || !invalid, showsDivider: false) {
                    PIHaptics.selection()
                    options = RACPPersistentOptions()
                    draft = TurnBudgetDraft(nil)
                    criteria = ""
                    required = ""
                    saved = false
                    saveFailed = false
                }
                .accessibilityIdentifier("persistentDefaults.reset")
            }
            if saved {
                PIInlineMessage(kind: .success, text: "已保存，下次开启持续模式时会使用这些默认设置。")
                    .accessibilityIdentifier("persistentDefaults.saved")
            }
            if saveFailed {
                PIInlineMessage(kind: .warning, text: model.saveError ?? "未能保存设置，请确认当前服务器后重试。")
            }
        }
        .piDetailNavBar("持续模式默认设置")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            PIBottomActionBar {
                if invalidCriteria {
                    PIInlineMessage(kind: .danger, text: "每项最多 10 条，每条最多 480 个字符。")
                } else if invalidBudget {
                    PIInlineMessage(kind: .danger, text: allowsUnlimited
                        ? "请填写有效的预算上限。" : "当前服务器不支持不限预算，请改为默认或自定义上限。")
                }
                PIPrimaryButton(title: "保存默认设置", isEnabled: canSave,
                                identifier: "persistentDefaults.save", action: save)
            }
        }
        .onChange(of: parsed) { _, _ in
            saved = false
            saveFailed = false
        }
    }

    @ViewBuilder private var budget: some View {
        if connection.info?.supports(.turnBudget) != false {
            TurnBudgetFields(draft: $draft, persistent: true, allowsUnlimited: allowsUnlimited)
        }
    }

    private var execution: some View {
        VStack(alignment: .leading, spacing: PISpacing.s4) {
            PersistentSectionHelp(title: "默认执行", identifier: "persistentDefaults.executionHelp") {
                if autoPlan {
                    Text("默认由当前模型拆分目标、生成验收条件。验收未通过时继续执行，连续无进展时调整计划或停止。")
                }
                Text("规划和审查可选同一服务商的其他模型，共用本轮预算。")
                Text("保存的规划与审查模型仅对同一服务商的会话生效，其他服务商会回退为默认。")
                Text("开启纯文本模式后不调用工具。")
                Text("验收条件和必含原文各限 10 条，每条最多 480 个字符。审查模型判断条件，服务器逐条匹配原文。")
            }
            PIGroup {
                modelPicker("规划模型", empty: autoPlan ? "自动规划" : "直接执行",
                            selection: $options.plannerModelId, identifier: "persistentDefaults.plannerModel")
                toggleRow("独立审查结果", isOn: flag(\.review, true))
                if options.review != false {
                    modelPicker("审查模型", empty: "当前模型", selection: $options.reviewModelId,
                                identifier: "persistentDefaults.reviewModel")
                }
                toggleRow("纯文本模式", isOn: flag(\.textOnly, false))
                toggleRow("原生持续推理", isOn: flag(\.nativeReasoning, false))
                toggleRow("自动调节思考档位", isOn: flag(\.adaptiveThinking, true), showsDivider: false)
            }
            if options.textOnly == true {
                WorkspaceFieldNote(text: "纯文本模式下不调用工具。")
            }
            if options.nativeReasoning == true {
                WorkspaceFieldNote(text: "原生持续推理仅在选择支持该能力的模型时生效。")
            }
            if options.review == false {
                WorkspaceFieldNote(text: "关闭审查后，验收条件仅作执行要求，仍会逐条匹配指定原文。")
            }
        }
    }

    /// Single-line value like the per-task sheet, choosing from all providers on this Host.
    /// When applied to a session, a model outside the session's provider is ignored.
    private func modelPicker(_ title: String, empty: String, selection: Binding<String?>, identifier: String) -> some View {
        let groups = model.currentModelGroups
        let selected = groups.flatMap(\.models).first { $0.modelId == selection.wrappedValue }
        let value = selected?.displayName ?? selection.wrappedValue ?? empty
        return PIFormRow(verticalPadding: 0, minHeight: PIMetrics.listRowMinHeight) {
            Menu {
                Picker(title, selection: selection) {
                    Text(empty).tag(nil as String?)
                    if let id = selection.wrappedValue, selected == nil { Text(id).tag(Optional(id)) }
                    ForEach(groups.indices, id: \.self) { index in
                        let group = groups[index]
                        Section(group.name) {
                            ForEach(group.models, id: \.modelId) { record in
                                Text(record.displayName).tag(Optional(record.modelId))
                            }
                        }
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

    private func toggleRow(_ title: String, isOn: Binding<Bool>, showsDivider: Bool = true) -> some View {
        PIFormRow(showsDivider: showsDivider, verticalPadding: PISpacing.s8, minHeight: PIMetrics.listRowMinHeight) {
            Toggle(title, isOn: isOn)
                .font(PIFont.listTitle)
                .foregroundStyle(PIColor.text)
                .tint(PIColor.accent)
        }
    }

    private func acceptanceField(_ title: LocalizedStringKey, prompt: LocalizedStringKey,
                                 text: Binding<String>, identifier: String) -> some View {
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
        PIGroup {
            acceptanceField("验收条件", prompt: "每行一条，最多 10 条", text: $criteria,
                            identifier: "persistentDefaults.criteria")
            PIRowDivider()
            acceptanceField("回答必须包含", prompt: "每行一条，逐条匹配原文", text: $required,
                            identifier: "persistentDefaults.required")
        }
    }

    private func save() {
        guard canSave else { return }
        let value = parsed
        saved = false
        saveFailed = false
        if model.setPersistentDefaults(value, hostID: host.id) {
            baseline = value
            saved = true
        } else {
            saveFailed = true
        }
    }
}
