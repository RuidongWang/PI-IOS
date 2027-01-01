import SwiftUI
import PIiOSCore

/// 持续模式验收条件与必含原文的统一校验规则，供单轮设置与主机默认设置复用。
enum PersistentAcceptanceValidation {
    static let maxItemCount = 10
    static let maxItemUTF16Length = 480

    static func lines(_ value: String, preserving existing: [String]? = nil) -> [String] {
        if let existing, value.utf8.elementsEqual(existing.joined(separator: "\n").utf8) {
            return existing
        }
        return value
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    static func errorMessage(for items: [String]) -> String? {
        if items.count > maxItemCount {
            return "最多 \(maxItemCount) 条（当前 \(items.count) 条）。"
        }
        if items.contains(where: { $0.utf16.count > maxItemUTF16Length }) {
            return "每条最多 \(maxItemUTF16Length) 个字符。"
        }
        return nil
    }
}

/// 持续模式「执行配置」共享表单（单轮浮层与主机默认页复用）。
struct PersistentExecutionFields: View {
    let sectionTitle: String
    let helpIdentifier: String
    let autoPlan: Bool
    var showsProviderScopeHelp: Bool = false
    @Binding var options: RACPPersistentOptions
    let modelGroups: [ProviderModelGroup]
    let showsGroupSections: Bool
    let plannerIdentifier: String
    let reviewIdentifier: String
    let showsNativeReasoning: Bool
    let showsAdaptiveThinking: Bool
    var locksRuntimeModes: Bool = false
    var nativeReasoningNote: String? = nil

    private func flag(_ key: WritableKeyPath<RACPPersistentOptions, Bool?>, _ fallback: Bool) -> Binding<Bool> {
        Binding(get: { options[keyPath: key] ?? fallback }, set: { options[keyPath: key] = $0 })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s4) {
            PersistentSectionHelp(title: sectionTitle, identifier: helpIdentifier) {
                if autoPlan {
                    Text("默认由当前模型拆分目标、生成验收条件。验收未通过时继续执行，连续无进展时调整计划或停止。")
                }
                Text("规划和审查可选同一服务商的其他模型，共用本轮预算。")
                if showsProviderScopeHelp {
                    Text("保存的规划与审查模型仅对同一服务商的会话生效，其他服务商会回退为默认。")
                }
                Text("开启纯文本模式后不调用工具。")
                Text("验收条件和必含原文各限 10 条，每条最多 480 个字符。审查模型判断条件，服务器逐条匹配原文。")
            }
            PIGroup {
                modelPicker(
                    "规划模型",
                    empty: autoPlan ? "自动规划" : "直接执行",
                    selection: $options.plannerModelId,
                    identifier: plannerIdentifier
                )
                toggleRow("独立审查结果", isOn: flag(\.review, true))
                if options.review != false {
                    modelPicker(
                        "审查模型",
                        empty: "当前模型",
                        selection: $options.reviewModelId,
                        identifier: reviewIdentifier
                    )
                }
                toggleRow(
                    "纯文本模式",
                    subtitle: options.textOnly == true ? "不调用工具" : nil,
                    isOn: flag(\.textOnly, false),
                    disabled: locksRuntimeModes,
                    showsDivider: showsNativeReasoning || showsAdaptiveThinking
                )
                if showsNativeReasoning {
                    toggleRow(
                        "原生持续推理",
                        subtitle: options.nativeReasoning == true ? nativeReasoningNote : nil,
                        isOn: flag(\.nativeReasoning, false),
                        disabled: locksRuntimeModes,
                        showsDivider: showsAdaptiveThinking
                    )
                }
                if showsAdaptiveThinking {
                    toggleRow(
                        "自动调节思考档位",
                        isOn: flag(\.adaptiveThinking, true),
                        showsDivider: false
                    )
                }
            }
            if locksRuntimeModes {
                PIInlineMessage(
                    kind: .info,
                    text: showsNativeReasoning ? "暂停后可切换纯文本模式和原生持续推理。" : "暂停后可切换纯文本模式。"
                )
            }
        }
    }

    /// 单独排版当前值，避免系统菜单把长模型名换行并盖住下一行开关。
    private func modelPicker(
        _ title: String,
        empty: String,
        selection: Binding<String?>,
        identifier: String
    ) -> some View {
        let allModels = modelGroups.flatMap(\.models)
        let selected = allModels.first { $0.modelId == selection.wrappedValue }
        let value = selected?.displayName ?? selection.wrappedValue ?? empty
        return PIFormRow(verticalPadding: 0, minHeight: PIMetrics.listRowMinHeight) {
            Menu {
                Picker(title, selection: selection) {
                    Text(empty).tag(nil as String?)
                    if let id = selection.wrappedValue, selected == nil {
                        Text(id).tag(Optional(id))
                    }
                    if showsGroupSections {
                        ForEach(modelGroups.indices, id: \.self) { index in
                            let group = modelGroups[index]
                            Section(group.name) {
                                ForEach(group.models, id: \.modelId) { record in
                                    Text(record.displayName).tag(Optional(record.modelId))
                                }
                            }
                        }
                    } else {
                        ForEach(allModels, id: \.modelId) { record in
                            Text(record.displayName).tag(Optional(record.modelId))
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

    private func toggleRow(
        _ title: String,
        subtitle: String? = nil,
        isOn: Binding<Bool>,
        disabled: Bool = false,
        showsDivider: Bool = true
    ) -> some View {
        PIFormRow(showsDivider: showsDivider, verticalPadding: PISpacing.s8, minHeight: PIMetrics.listRowMinHeight) {
            VStack(alignment: .leading, spacing: PISpacing.s4) {
                Toggle(title, isOn: isOn)
                    .font(PIFont.listTitle)
                    .foregroundStyle(disabled ? PIColor.text2 : PIColor.text)
                    .tint(PIColor.accent)
                    .disabled(disabled)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).piCaption()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// 持续模式「验收条件与必含原文」共享表单，采用 `PIFormField` 统一展示就地字段校验错误。
struct PersistentAcceptanceFields: View {
    @Binding var criteria: String
    @Binding var required: String
    let criteriaIdentifier: String
    let requiredIdentifier: String
    let criteriaError: String?
    let requiredError: String?
    var showsReviewDisabledNote: Bool = false
    var editingClearNote: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PIGroup {
                PIFormRow(showsDivider: true) {
                    PIFormField(label: "验收条件", error: criteriaError, isPill: false) {
                        TextField("每行一条，最多 10 条", text: $criteria, axis: .vertical)
                            .font(PIFont.body)
                            .foregroundStyle(PIColor.text)
                            .lineLimit(2...6)
                            .accessibilityLabel("验收条件")
                            .accessibilityIdentifier(criteriaIdentifier)
                    }
                }
                PIFormRow(showsDivider: false) {
                    PIFormField(label: "回答必须包含", error: requiredError, isPill: false) {
                        TextField("每行一条，逐条匹配原文", text: $required, axis: .vertical)
                            .font(PIFont.body)
                            .foregroundStyle(PIColor.text)
                            .lineLimit(2...6)
                            .accessibilityLabel("回答必须包含")
                            .accessibilityIdentifier(requiredIdentifier)
                    }
                }
            }
            if editingClearNote && criteriaError == nil && requiredError == nil {
                PIInlineMessage(kind: .info, text: "清空验收条件会一并移除自动生成的条件。")
            }
            if showsReviewDisabledNote {
                PIInlineMessage(kind: .info, text: "关闭审查后，验收条件仅作执行要求，仍会逐条匹配指定原文。")
            }
        }
    }
}
