import SwiftUI
import PIiOSCore

/// A local edit never mutates the model selected for other chats or new tasks.
struct WorkspaceBotModelDraft {
    private(set) var providerID: String
    private(set) var baseURL: String
    private(set) var modelID: String
    var thinking: String

    init(bot: WorkspaceBoard.Bot? = nil) {
        providerID = bot?.providerId ?? ""
        baseURL = bot?.baseUrl ?? ""
        modelID = bot?.modelId ?? ""
        thinking = bot?.thinking ?? ""
    }

    var followsDefault: Bool { providerID.isEmpty && modelID.isEmpty && baseURL.isEmpty }
    var legacyModel: Bool { providerID.isEmpty && baseURL.isEmpty && !modelID.isEmpty }

    func provider(in providers: [RACPV2Provider]) -> RACPV2Provider? {
        providers.first { $0.id == providerID && $0.baseUrl == baseURL }
    }

    /// A new service must be chosen explicitly, even if it lists an identical model ID.
    mutating func chooseProvider(_ provider: RACPV2Provider?) {
        if let provider, provider.id == providerID, provider.baseUrl == baseURL { return }
        self = Self()
        providerID = provider?.id ?? ""
        baseURL = provider?.baseUrl ?? ""
    }

    mutating func chooseModel(_ id: String) {
        if modelID != id { thinking = "" }
        modelID = id
    }

    func issue(in providers: [RACPV2Provider], supportsPinning: Bool) -> String? {
        if followsDefault || legacyModel { return nil }
        guard supportsPinning else { return "当前主机不支持独立的服务配置，请更新主机。" }
        guard let provider = provider(in: providers) else {
            if providers.contains(where: { $0.id == providerID }) {
                return "服务地址已变化。请核对新地址后重新绑定，或选择其他服务。"
            }
            return "原服务已不可用。请下拉刷新，或重新选择服务。"
        }
        guard !modelID.isEmpty else { return "请选择该服务下的模型。" }
        guard let model = provider.models.first(where: { $0.id == modelID }) else {
            return "原模型已不可用。请选择其他模型，或改为跟随默认。"
        }
        if !thinking.isEmpty && thinking != "off" && !model.thinkingLevels.contains(thinking) {
            return "此模型已不支持原思考强度，请重新选择档位。"
        }
        return nil
    }

    func summary(in providers: [RACPV2Provider]) -> String {
        if followsDefault { return "跟随默认模型" }
        if legacyModel { return "跟随服务 · " + modelID }
        guard let provider = provider(in: providers) else { return "服务需重新绑定 · " + modelID }
        guard !modelID.isEmpty else { return provider.name + " · 请选择模型" }
        guard let model = provider.models.first(where: { $0.id == modelID }) else {
            return provider.name + " · 模型不可用 · " + modelID
        }
        return Self.providerTitle(provider, in: providers) + " · " + Self.modelTitle(model, in: provider.models)
    }

    static func providerTitle(_ provider: RACPV2Provider, in providers: [RACPV2Provider]) -> String {
        guard providers.contains(where: { $0.id != provider.id && $0.name == provider.name }) else { return provider.name }
        return provider.name + " · " + provider.baseUrl
    }

    static func modelTitle(_ model: RACPV2ProviderModel, in models: [RACPV2ProviderModel]) -> String {
        if model.displayName.isEmpty { return model.id }
        if models.contains(where: { $0.id != model.id && $0.displayName == model.displayName }) {
            return model.displayName + " · " + model.id
        }
        return model.displayName
    }

    func configure(_ command: inout WorkspaceCommand, supportsPinning: Bool) {
        command.modelId = modelID
        command.thinking = thinking
        // An explicit empty pair clears a saved binding. Omission preserves a legacy model-only record.
        if supportsPinning && !legacyModel {
            command.providerId = providerID
            command.baseUrl = baseURL
        }
    }
}

struct WorkspaceBotModelEditor: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Binding var draft: WorkspaceBotModelDraft
    let supportsPinning: Bool

    private var provider: RACPV2Provider? {
        draft.provider(in: store.providers)
    }

    private var models: [RACPV2ProviderModel] {
        if !supportsPinning || draft.legacyModel || draft.followsDefault { return store.provider?.models ?? [] }
        return provider?.models ?? []
    }

    private var levels: [String] {
        let selectedID = draft.followsDefault ? store.modelID : draft.modelID
        let supported = models.first { $0.id == selectedID }?.thinkingLevels ?? []
        return ProviderVendorSchema.thinkingLevels.filter {
            ($0 == "off" && draft.thinking == "off") || (supported.contains($0) && (supportsPinning || $0 != "max"))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PIGroup("助手模型") {
                if supportsPinning { providerPicker }
                if !supportsPinning || provider != nil { modelPicker }
                if !levels.isEmpty || !draft.thinking.isEmpty {
                    WorkspacePickerRow(title: "思考强度", selection: $draft.thinking, showsDivider: false) {
                        Text("跟随模型").tag("")
                        if !draft.thinking.isEmpty && !levels.contains(draft.thinking) {
                            Text("当前不可用 · " + draft.thinking).tag(draft.thinking)
                        }
                        ForEach(levels, id: \.self) { Text($0).tag($0) }
                    }
                    .accessibilityIdentifier("workspace.bot.thinking")
                }
            }
            if let issue = draft.issue(in: store.providers, supportsPinning: supportsPinning) {
                PIInlineMessage(kind: .warning, text: issue)
                if provider == nil, let replacement = store.providers.first(where: { $0.id == draft.providerID }) {
                    WorkspaceFieldNote(text: "原地址 " + draft.baseURL + "\n新地址 " + replacement.baseUrl)
                    PISecondaryButton(title: "重新绑定并选择模型") { draft.chooseProvider(replacement) }
                        .accessibilityIdentifier("workspace.bot.rebind")
                }
            } else if store.providers.isEmpty {
                WorkspaceFieldNote(text: "请先在设置中添加模型服务，再下拉刷新。")
            } else if !supportsPinning {
                WorkspaceFieldNote(text: "当前主机只支持在默认服务内指定模型。更新 PI-adaptor 后可独立选择服务。")
            } else if draft.legacyModel {
                WorkspaceFieldNote(text: "已保留原有模型 ID，服务跟随对话或任务。选择服务商后可固定服务与模型。")
            } else if draft.followsDefault {
                WorkspaceFieldNote(text: "当前跟随默认模型，选择服务商即可单独指定。")
            } else {
                WorkspaceFieldNote(text: "修改仅作用于新消息与新任务，已有任务保留原配置。")
            }
        }
    }

    private var providerPicker: some View {
        WorkspacePickerRow(title: "服务商", selection: Binding(
            get: { draft.legacyModel ? nil : draft.providerID },
            set: { (id: String?) in
                guard let id else { return }
                if id.isEmpty { draft.chooseProvider(nil) }
                else if let chosen = store.providers.first(where: { $0.id == id }) { draft.chooseProvider(chosen) }
            }), showsDivider: provider != nil || !levels.isEmpty || !draft.thinking.isEmpty) {
                Text("跟随默认").tag(Optional(""))
                if draft.legacyModel { Text("沿用原模型").tag(nil as String?) }
                if provider == nil && !draft.providerID.isEmpty && !store.providers.contains(where: { $0.id == draft.providerID }) {
                    Text("服务不可用").tag(Optional(draft.providerID))
                }
                ForEach(store.providers) { item in
                    Text(WorkspaceBotModelDraft.providerTitle(item, in: store.providers)).tag(Optional(item.id))
                }
            }
            .accessibilityIdentifier("workspace.bot.provider")
    }

    private var modelPicker: some View {
        WorkspacePickerRow(title: "模型", selection: Binding(get: { draft.modelID }, set: { draft.chooseModel($0) }),
                           showsDivider: !levels.isEmpty || !draft.thinking.isEmpty) {
            if !supportsPinning { Text("跟随默认").tag("") }
            else if draft.modelID.isEmpty { Text("请选择").tag("") }
            if !draft.modelID.isEmpty && !models.contains(where: { $0.id == draft.modelID }) {
                Text("不可用 · " + draft.modelID).tag(draft.modelID)
            }
            ForEach(models, id: \.id) { model in
                Text(WorkspaceBotModelDraft.modelTitle(model, in: models)).tag(model.id)
            }
        }
        .accessibilityIdentifier("workspace.bot.model")
    }
}
