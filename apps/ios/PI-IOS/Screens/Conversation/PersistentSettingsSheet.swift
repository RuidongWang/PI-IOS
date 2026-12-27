import SwiftUI
import PIiOSCore

struct PersistentSettingsSheet: View {
    @ObservedObject var session: SessionController
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var options: RACPPersistentOptions
    @State private var criteria: String
    @State private var required: String
    private let selection: Int

    init(session: SessionController, model: AppModel) {
        self.session = session
        self.model = model
        selection = session.attachmentSelectionGeneration
        let current = session.nextPersistent ?? RACPPersistentOptions()
        _options = State(initialValue: current)
        _criteria = State(initialValue: current.acceptanceCriteria?.joined(separator: "\n") ?? "")
        _required = State(initialValue: current.requiredText?.joined(separator: "\n") ?? "")
    }

    private var nativeAvailable: Bool {
        model.currentModelProviders.contains {
            $0.providerId == session.selectedProviderId && $0.supportsNativePersistentReasoning(modelID: session.selectedModelId)
        }
    }

    private func flag(_ key: WritableKeyPath<RACPPersistentOptions, Bool?>, _ fallback: Bool) -> Binding<Bool> {
        Binding(get: { options[keyPath: key] ?? fallback }, set: { options[keyPath: key] = $0 })
    }

    private func lines(_ value: String) -> [String] {
        value.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private var invalid: Bool {
        [lines(criteria), lines(required)].contains { $0.count > 10 || $0.contains { $0.utf16.count > 480 } }
    }

    private func picker(_ title: String, empty: String, selection: Binding<String?>) -> some View {
        Picker(title, selection: selection) {
            Text(empty).tag(nil as String?)
            let records = model.currentModelGroups.first { $0.providerId == session.selectedProviderId }?.models ?? []
            ForEach(records, id: \.modelId) { record in
                Text(record.displayName).tag(Optional(record.modelId))
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    picker("规划模型", empty: "由执行模型直接处理", selection: $options.plannerModelId)
                    Toggle("独立审查结果", isOn: flag(\.review, true))
                    if options.review != false { picker("审查模型", empty: "当前模型", selection: $options.reviewModelId) }
                    Toggle("纯文本模式", isOn: flag(\.textOnly, false))
                    if nativeAvailable { Toggle("原生持续推理", isOn: flag(\.nativeReasoning, false)) }
                    if !nativeAvailable || options.nativeReasoning != true {
                        Toggle("自动调节思考档位", isOn: flag(\.adaptiveThinking, true))
                    }
                } header: { Text("本轮执行") } footer: {
                    Text("规划和审查使用同一服务商的模型，计入本轮用量。纯文本模式关闭执行工具。可在加号菜单调整预算，默认 2 小时、100 次请求、100 万 Token。")
                }
                Section {
                    TextField("验收条件，每行一条", text: $criteria, axis: .vertical).lineLimit(2...6)
                    TextField("回答必须包含的原文，每行一条", text: $required, axis: .vertical).lineLimit(2...6)
                } header: { Text("验收") } footer: {
                    Text(options.review == false
                         ? "每项最多 10 条，每条最多 480 个字符。服务器逐条匹配原文。关闭审查后，其他条件仅作为执行要求。"
                         : "每项最多 10 条，每条最多 480 个字符。原文由服务器逐条匹配，其他条件交给审查模型判断。")
                        .foregroundStyle(invalid ? PIColor.danger : PIColor.text2)
                }
                if session.nextPersistent != nil { Button("关闭持续执行", role: .destructive) { save(nil) } }
            }
            .navigationTitle("持续执行").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("启用") {
                        options.acceptanceCriteria = lines(criteria)
                        options.requiredText = lines(required)
                        if options.review == false { options.reviewModelId = nil }
                        if !nativeAvailable { options.nativeReasoning = nil }
                        save(options)
                    }.disabled(invalid || session.isBusy)
                }
            }
        }
        .onChange(of: session.attachmentSelectionGeneration) { _, _ in dismiss() }
    }

    private func save(_ value: RACPPersistentOptions?) {
        if selection == session.attachmentSelectionGeneration, session.isOnline, !session.isBusy { session.nextPersistent = value }
        dismiss()
    }
}
