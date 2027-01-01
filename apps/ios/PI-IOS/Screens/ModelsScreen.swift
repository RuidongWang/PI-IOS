import CryptoKit
import SwiftUI
import PIiOSCore

extension ModelsDevCatalogStore {
    /// 首次获取和重新获取必须用相同的模型 ID 匹配元数据。
    func resolve(_ discovered: [DiscoveredModel]) -> [ResolvedModelCandidate] {
        let normalized = discovered.map { item in
            var copy = item
            copy.modelId = ECMAScriptString.trim(item.modelId)
            return copy
        }
        return ModelConfigurationResolver.resolve(normalized, catalog: catalog)
    }
}

/// 设置 → 模型服务页面入口（含详情导航栏标题）。
struct ModelsScreen: View {
    var onSelectProvider: ((StoredModelProvider) -> Void)? = nil

    var body: some View {
        ModelsSetupContent(embeddedInOnboarding: false, onSelectProvider: onSelectProvider)
            .piDetailNavBar("模型服务")
    }
}

/// 可复用的模型服务配置内容；支持独立设置页与首次接入向导第 3 步嵌入两种形态。
struct ModelsSetupContent: View {
    var embeddedInOnboarding: Bool = false
    var onSelectProvider: ((StoredModelProvider) -> Void)? = nil

    @Environment(AppModel.self) private var model
    @Environment(ConnectionModel.self) private var connection
    @Environment(ModelsDevCatalogStore.self) private var catalogStore

    @State private var serviceName = ProviderProtocolPreset.defaultServiceName
    @State private var baseURL = ProviderProtocolPreset.defaultBaseURL
    @State private var apiKey = ""
    @State private var filter = ""
    @State private var modelDrafts: [EditableModelDraft] = []
    @State private var selectedDraftIDs = Set<UUID>()
    @State private var isFetching = false
    @State private var isImporting = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var keyWarning: String?
    @State private var selectedProvider: StoredModelProvider?
    @State private var addingService = false
    @State private var showsAdvanced = false
    @State private var keyStatus: (hostID: UUID, present: [Data: Bool])?
    @State private var deletionNotice: ProviderDeletionNotice?
    @State private var servicePreset: ProviderProtocolPreset = .openAIChatCompletions
    @State private var discoveryFingerprint: String?
    @State private var discoveryOperation: ProviderOperationContext?
    @State private var discoveryRequestID: UUID?

    /// 创建模型服务时只选择线路协议；认证统一为 API Key + Base URL。
    enum ProviderProtocolPreset: String, CaseIterable, Identifiable {
        case openAIChatCompletions = "OpenAI Chat Completions"
        case openAIResponses = "OpenAI Responses"
        case anthropicMessages = "Anthropic Messages"
        case googleGenerativeAI = "Google Generative AI"

        var id: String { rawValue }

        static let defaultServiceName = "localhost"
        static let defaultBaseURL = "http://localhost:8080"

        var protocolName: String {
            switch self {
            case .openAIChatCompletions: return "openai-completions"
            case .openAIResponses: return "openai-responses"
            case .anthropicMessages: return "anthropic-messages"
            case .googleGenerativeAI: return "google-generative-ai"
            }
        }
    }

    private var currentHost: HostRecord? { model.currentHost }

    /// 本机模型记录没有服务端 `authKind`，只能按本机 Keychain 判断密钥是否还在。
    private func hasLocalKey(_ provider: StoredModelProvider) -> Bool? {
        guard let keyStatus, keyStatus.hostID == provider.hostID else { return nil }
        return keyStatus.present[Data(provider.providerId.utf8)]
    }

    /// 导入前说明配对和连接状态，避免提交后才显示协议错误。
    private var importBlocker: String? {
        if connection.state.isOnline { return nil }
        if let host = currentHost, host.pairedAt == nil {
            return "这台服务器还没有配对：先在「服务器」用一次性令牌配对。"
        }
        let reason = connection.state.detail.map { "（\($0)）" } ?? ""
        return "PI-adaptor 当前离线（\(connection.state.displayText)）\(reason)：连接后重试。"
    }

    private struct EditableModelDraft: Identifiable, Equatable {
        let id = UUID()
        var source: ResolvedModelCandidate
        var modelId: String
        var displayName: String
        var contextWindow: String
        var maxTokens: String
        var thinkingLevels: [String]
        var defaultThinkingLevel: String

        init(candidate: ResolvedModelCandidate) {
            source = candidate
            modelId = candidate.spec.id
            displayName = candidate.spec.alias ?? candidate.discovered.displayName
            contextWindow = String(candidate.spec.contextWindow)
            maxTokens = String(candidate.spec.maxTokens)
            thinkingLevels = candidate.spec.thinkingLevels
            defaultThinkingLevel = candidate.spec.defaultThinkingLevel ?? ""
        }

        var editedSpec: ProviderModelSpec {
            ProviderImportComposer.modelSpec(from: ProviderModelDraftInput(
                base: source.spec,
                modelId: modelId,
                displayName: displayName,
                contextWindow: contextWindow,
                maxTokens: maxTokens,
                thinkingLevels: thinkingLevels.joined(separator: ", "),
                defaultThinkingLevel: defaultThinkingLevel
            ))
        }
    }

    private var canFetchModels: Bool {
        currentHost != nil && !apiKey.isEmpty && !isFetching && !isImporting
    }

    private var canImportModels: Bool {
        !isImporting && !isFetching && !selectedDraftIDs.isEmpty && !apiKey.isEmpty && importBlocker == nil
    }

    private var visibleDrafts: [EditableModelDraft] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return modelDrafts }
        return modelDrafts.filter {
            $0.modelId.lowercased().contains(query)
                || $0.displayName.lowercased().contains(query)
        }
    }

    private var selectedDrafts: [EditableModelDraft] {
        modelDrafts.filter { selectedDraftIDs.contains($0.id) }
    }

    private var configurationFingerprint: String {
        let fields = [ECMAScriptString.trim(baseURL), ECMAScriptString.trim(apiKey)]
        let data = fields.map { "\($0.utf8.count):\($0)" }.joined()
        return SHA256.hash(data: Data(data.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private func invalidateDiscovery() {
        discoveryFingerprint = nil
        discoveryOperation = nil
        discoveryRequestID = nil
        modelDrafts = []
        selectedDraftIDs = []
        isFetching = false
    }

    var body: some View {
        let providers = model.currentModelProviders
        let query = currentHost.map {
            ProviderKeyQuery(hostID: $0.id, ids: providers.map(\.providerId), revision: KeychainStore.changes.providers)
        }
        PIPage(spacing: PISpacing.s16, topPadding: PISpacing.s12) {
            if !providers.isEmpty { configuredProviders(providers) }
            if providers.isEmpty || addingService || !modelDrafts.isEmpty || keyWarning != nil || statusMessage != nil || errorMessage != nil {
                addService
                if !modelDrafts.isEmpty { discoveredModels }
            } else {
                PISecondaryButton(title: "添加模型服务") { addingService = true }
                    .accessibilityIdentifier("models.addService")
            }
            if !embeddedInOnboarding {
                PIGroup {
                    // 展开按钮与导航行同级，避免外层标识覆盖子项的无障碍标识。
                    PIListRow(
                        title: "高级设置",
                        showsDivider: showsAdvanced,
                        action: { withAnimation(PIMotion.quick) { showsAdvanced.toggle() } }
                    ) {
                        PIRowChevron().rotationEffect(.degrees(showsAdvanced ? 90 : 0))
                    }
                    .accessibilityValue(showsAdvanced ? "已展开" : "已收起")
                    .accessibilityIdentifier("models.advanced")
                    if showsAdvanced {
                        catalogEntry
                        serverRecords
                    }
                }
            }
        }
        .task(id: query) {
            guard let query else {
                keyStatus = nil
                return
            }
            let present = await CredentialReader.shared.providerKeys(hostID: query.hostID, ids: query.ids)
            guard !Task.isCancelled, currentHost?.id == query.hostID,
                  KeychainStore.changes.providers == query.revision else { return }
            keyStatus = (query.hostID, present)
        }
        .onChange(of: configurationFingerprint) { _, _ in invalidateDiscovery() }
        .onChange(of: currentHost.flatMap { model.providerOperationContext(for: $0) }) { _, _ in
            invalidateDiscovery()
        }
        .onChange(of: servicePreset) { _, _ in invalidateDiscovery() }
        .onChange(of: providers) { _, providers in
            if let selected = selectedProvider {
                guard let updated = providers.first(where: { $0.id == selected.id }) else {
                    selectedProvider = nil
                    return
                }
                selectedProvider = updated
            }
        }
        .piMessageAlert(title: "模型服务已删除", message: Binding(
            get: {
                guard selectedProvider == nil, case .success(let message)? = deletionNotice else { return nil }
                return message
            },
            set: { if $0 == nil { deletionNotice = nil } }
        ))
        .piMessageAlert(title: "删除后需要处理", message: Binding(
            get: {
                guard selectedProvider == nil, case .needsAttention(let message)? = deletionNotice else { return nil }
                return message
            },
            set: { if $0 == nil { deletionNotice = nil } }
        ))
        .sheet(isPresented: Binding(
            get: { selectedProvider != nil },
            set: { if !$0 { selectedProvider = nil } }
        )) {
            if let provider = selectedProvider, let host = currentHost, provider.hostID == host.id {
                ModelProviderDetailSheet(
                    snapshot: provider,
                    host: host,
                    hasLocalProviderKey: hasLocalKey(provider),
                    presentsInSheet: true,
                    onDeleted: { notice in
                        deletionNotice = notice
                        selectedProvider = nil
                    }
                )
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        Group {
            if let errorMessage {
                PIInlineMessage(kind: .danger, text: errorMessage)
            } else if let statusMessage {
                PIInlineMessage(kind: .success, text: statusMessage)
            }
            // Keychain 写入失败属于「服务器已完成、本机密钥不可用」的部分结果，必须单独可见。
            if let keyWarning {
                PIInlineMessage(kind: .warning, text: keyWarning)
                    .accessibilityIdentifier("models.keyWarning")
            }
        }
    }

    private func configuredProviders(_ providers: [StoredModelProvider]) -> some View {
        PIGroup("已配置") {
            ForEach(Array(providers.enumerated()), id: \.element.id) { index, provider in
                PIListRow(
                    title: provider.name,
                    subtitle: "\(provider.models.count) 个模型",
                    icon: "cpu", iconTint: PIColor.accent,
                    showsChevron: true, showsDivider: index != providers.count - 1,
                    action: {
                        if let onSelectProvider {
                            onSelectProvider(provider)
                        } else {
                            selectedProvider = provider
                        }
                    }
                ) {
                    if hasLocalKey(provider) == false {
                        PIStatusPill(
                            text: ProviderSecretDisplay.localText(hasLocalKey: false),
                            icon: "key.fill",
                            tone: .warning
                        )
                    }
                }
                .accessibilityIdentifier("models.providerRow.\(provider.providerId)")
            }
        }
    }

    /// models.dev 目录的本机副本：只影响之后获取/导入模型时的默认参数。
    ///
    /// 它和「本机模型清单」是同一域的事，所以收在这一页，而不是设置根页再占一行。
    private var catalogEntry: some View {
        NavigationLink(value: SettingsRoute.modelsCatalog) {
            PIListRow(
                title: "模型元数据",
                value: catalogStore.snapshot.source == .downloaded ? "已更新" : "内置快照",
                icon: "arrow.triangle.2.circlepath",
                showsChevron: true,
                showsDivider: showsServerRecords
            )
        }
        .buttonStyle(PIPressableButtonStyle())
        .accessibilityIdentifier("models.catalog")
    }

    private var addService: some View {
        PIGroup("添加模型服务") {
            PIPickerRow(
                title: "协议",
                selection: $servicePreset,
                displayValue: servicePreset.rawValue,
                identifier: "models.servicePreset"
            ) {
                ForEach(ProviderProtocolPreset.allCases) { preset in
                    Text(preset.rawValue).tag(preset)
                }
            }
            VStack(alignment: .leading, spacing: PISpacing.s12) {
                PIFormField(label: "服务名称") {
                    TextField("localhost", text: $serviceName)
                        .piLiteralInput()
                        .accessibilityIdentifier("models.serviceName")
                }
                PIFormField(label: "Base URL") {
                    TextField(ProviderProtocolPreset.defaultBaseURL, text: $baseURL)
                        .keyboardType(.URL)
                        .piLiteralInput()
                        .accessibilityIdentifier("models.baseURL")
                }
                if let warning = EndpointPolicy.hostCompatibilityWarning(baseUrl: baseURL) {
                    PIInlineMessage(kind: .warning, text: warning)
                        .accessibilityIdentifier("models.baseURLWarning")
                }
                PIFormField(label: "API Key", isPill: false) {
                    VStack(alignment: .leading, spacing: PISpacing.s4) {
                        SecureField("sk-…", text: $apiKey)
                            .piLiteralInput()
                            .piFieldChrome()
                            .accessibilityIdentifier("models.apiKey")
                        // 全 App 唯一一处说明密钥归属：用户第一次输入 API Key 就在这里。
                        // 上一轮只留「只存在本机」是错的：发现/导入确实会把它临时发给
                        // PI-adaptor。一句说清「存哪、会不会离开本机、服务器落不落盘」。
                        Text("只存本机；发现/导入时临时发给 PI-adaptor，不落盘").piMetadata()
                            .accessibilityIdentifier("models.apiKeyNote")
                    }
                }
                PIPrimaryButton(
                    title: isFetching ? "正在获取…" : "获取模型",
                    isEnabled: canFetchModels
                ) {
                    fetchModels()
                }
                .accessibilityIdentifier("models.fetchModels")
                if currentHost == nil {
                    Text("先在「服务器」添加并连接。").piCaption()
                } else if let importBlocker {
                    PIInlineMessage(kind: .warning, text: "无法导入模型服务。\(importBlocker)")
                        .accessibilityIdentifier("models.importBlocked")
                }
                status
            }
            .padding(PISpacing.s16)
        }
    }

    private var discoveredModels: some View {
        PIGroup("可用模型（\(modelDrafts.count)）") {
            VStack(alignment: .leading, spacing: PISpacing.s12) {
                TextField("搜索模型 ID 或名称", text: $filter)
                    .piLiteralInput()
                    .piFieldChrome()
                    .accessibilityIdentifier("models.modelFilter")
                HStack(spacing: PISpacing.s8) {
                    Button {
                        selectedDraftIDs.formUnion(visibleDrafts.map(\.id))
                    } label: {
                        Text("全选")
                            .font(PIFont.captionStrong)
                            .foregroundStyle(PIColor.accent)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, PISpacing.s4)
                            .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("models.selectAll")
                    Button {
                        selectedDraftIDs.subtract(visibleDrafts.map(\.id))
                    } label: {
                        Text("取消全选")
                            .font(PIFont.captionStrong)
                            .foregroundStyle(PIColor.text2)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, PISpacing.s4)
                            .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("models.selectNone")
                    Spacer()
                }

                let visible = visibleDrafts
                if visible.isEmpty { Text("没有匹配的模型").piCaption() }
                ForEach(visible) { draft in
                    modelRow(draft)
                    if draft.id != visible.last?.id {
                        PIRowDivider(leadingInset: 0)
                    }
                }

                PIPrimaryButton(
                    title: isImporting ? "正在导入…" : "导入 \(selectedDraftIDs.count) 个模型",
                    isEnabled: canImportModels
                ) {
                    importModels()
                }
                .accessibilityIdentifier("models.importModels")
            }
            .padding(PISpacing.s16)
        }
    }

    /// quiet-v2 §0.2 第 2 条：v2 provider 记录不再是设置页的并列一级入口，
    /// 而是「模型服务」页内部的「服务器记录」。
    ///
    /// 只在**当前连接的** host 真支持 v2 provider 记录时出现。
    ///
    /// 判据按可信度从高到低：服务器声明的 `capabilities.providers` → 本机已有
    /// `hostV2Mirror` 记录（说明这个 host 以前确实给过 v2 provider）→ serverName 兜底。
    /// 第三条必须留：老版本 PI-adaptor 不返回 `capabilities`，只看第一条会把入口永久藏起来。
    /// 离线时不出现——记录存在服务器上，点开只能是失败。
    private var showsServerRecords: Bool {
        guard connection.state.isOnline, let info = connection.info else { return false }
        if let supportsProviders = info.capabilities?.value(at: ["providers"])?.boolValue {
            return supportsProviders
        }
        if !model.currentModelProviders.isEmpty { return true }
        return info.serverName == PIAdaptorRelease.runtimeServerName
    }

    /// 这一行只负责「把门放在正确的位置」，不为了副标题再多打一次 provider/list。
    @ViewBuilder
    private var serverRecords: some View {
        if showsServerRecords {
            NavigationLink(value: SettingsRoute.adaptorProviders) {
                PIListRow(
                    title: "服务器记录",
                    icon: "server.rack",
                    showsChevron: true,
                    showsDivider: false
                )
            }
            .buttonStyle(PIPressableButtonStyle())
            .accessibilityIdentifier("models.serverRecords")
        }
    }

    private func modelRow(_ draft: EditableModelDraft) -> some View {
        // 列表被重新获取替换时，正在退出的行只读原值，不能回写到新草稿。
        let binding = Binding(
            get: { modelDrafts.first { $0.id == draft.id } ?? draft },
            set: { updated in
                guard let index = modelDrafts.firstIndex(where: { $0.id == draft.id }) else { return }
                modelDrafts[index] = updated
            }
        )
        return VStack(alignment: .leading, spacing: PISpacing.s8) {
            Toggle(isOn: Binding(
                get: { selectedDraftIDs.contains(draft.id) },
                set: { enabled in
                    if enabled {
                        selectedDraftIDs.insert(draft.id)
                    } else {
                        selectedDraftIDs.remove(draft.id)
                    }
                }
            )) {
                VStack(alignment: .leading, spacing: PISpacing.s4) {
                    Text(draft.displayName.isEmpty ? draft.modelId : draft.displayName).piRowTitle()
                    if !draft.displayName.isEmpty && !draft.displayName.utf8.elementsEqual(draft.modelId.utf8) {
                        Text(draft.modelId)
                            .font(PIFont.metaMono)
                            .foregroundStyle(PIColor.text2)
                    }
                    Text(summary(draft)).piMetadata()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(PIColor.accent)
            .accessibilityIdentifier("models.draft.toggle.\(draft.modelId)")

            if selectedDraftIDs.contains(draft.id) {
                DisclosureGroup("编辑模型参数") {
                    VStack(alignment: .leading, spacing: PISpacing.s8) {
                        PIFormField(label: "模型 ID") {
                            TextField("模型 ID", text: binding.modelId)
                                .piLiteralInput()
                                .accessibilityIdentifier("models.draft.modelId.\(draft.modelId)")
                        }
                        PIFormField(label: "显示名") {
                            TextField("显示名称", text: binding.displayName)
                                .accessibilityIdentifier("models.draft.displayName.\(draft.modelId)")
                        }
                        ModelTokenFields(
                            contextWindow: binding.contextWindow, maxTokens: binding.maxTokens,
                            contextIdentifier: "models.draft.contextWindow.\(draft.modelId)",
                            outputIdentifier: "models.draft.maxTokens.\(draft.modelId)"
                        )
                        ThinkingLevelFields(
                            levels: binding.thinkingLevels,
                            defaultLevel: binding.defaultThinkingLevel,
                            identifierPrefix: "models"
                        )
                    }
                    .padding(.top, PISpacing.s8)
                }
                .font(PIFont.caption)
            }
        }
        .onChange(of: draft.thinkingLevels) { _, levels in
            // 档位被取消勾选后，默认档位不能继续指向一个不存在的值。
            if !levels.contains(binding.defaultThinkingLevel.wrappedValue) {
                binding.defaultThinkingLevel.wrappedValue = ""
            }
        }
    }

    private func summary(_ draft: EditableModelDraft) -> String {
        let spec = draft.editedSpec
        var parts = [
            "\(PIFormat.compactTokens(spec.contextWindow)) ctx",
            "\(PIFormat.compactTokens(spec.maxTokens)) output",
        ]
        if !spec.thinkingLevels.isEmpty {
            parts.append("思考 \(spec.thinkingLevels.joined(separator: "/"))")
        }
        if spec.supportsImages == true { parts.append("图片") }
        if spec.supportsDocuments == true { parts.append("PDF") }
        return parts.joined(separator: " · ")
    }

    private func fetchModels() {
        guard let host = currentHost,
              let operation = model.providerOperationContext(for: host) else { return }
        let normalizedBaseURL = ECMAScriptString.trim(baseURL)
        let validation = EndpointPolicy.validate(baseUrl: normalizedBaseURL, vendorKey: "custom")
        guard validation.isValid else {
            errorMessage = validation.displayReason
            return
        }
        let normalizedAPIKey = ECMAScriptString.trim(apiKey)
        guard !normalizedAPIKey.isEmpty else {
            errorMessage = "请填写 API Key"
            return
        }
        invalidateDiscovery()
        let requestID = UUID()
        let fingerprint = configurationFingerprint
        discoveryRequestID = requestID
        isFetching = true
        statusMessage = nil
        errorMessage = nil
        Task {
            do {
                let discovered = try await connection.discoverModels(
                    record: host,
                    baseURL: normalizedBaseURL,
                    apiKey: normalizedAPIKey,
                    protocol: servicePreset.protocolName
                )
                let resolved = catalogStore.resolve(discovered)
                await MainActor.run {
                    guard discoveryRequestID == requestID else { return }
                    guard model.canApplyProviderOperation(operation),
                          configurationFingerprint == fingerprint else {
                        isFetching = false
                        return
                    }
                    discoveryFingerprint = fingerprint
                    discoveryOperation = operation
                    modelDrafts = resolved.map(EditableModelDraft.init(candidate:))
                    selectedDraftIDs = Set(modelDrafts.map(\.id))
                    if ECMAScriptString.trim(serviceName).isEmpty {
                        serviceName = ProviderImportComposer.defaultServiceName(for: normalizedBaseURL)
                    }
                    statusMessage = resolved.isEmpty ? "未发现可用模型" : nil
                    isFetching = false
                }
            } catch {
                await MainActor.run {
                    guard discoveryRequestID == requestID else { return }
                    isFetching = false
                    guard model.canApplyProviderOperation(operation),
                          configurationFingerprint == fingerprint else { return }
                    errorMessage = ConnectionErrorText.describe(error)
                }
            }
        }
    }

    private func importModels() {
        guard let host = currentHost,
              let operation = model.providerOperationContext(for: host) else { return }
        if let importBlocker {
            errorMessage = importBlocker
            return
        }
        guard discoveryFingerprint == configurationFingerprint,
              discoveryOperation == operation else {
            invalidateDiscovery()
            errorMessage = "配置已变化，请重新获取模型"
            return
        }
        let normalizedBaseURL = ECMAScriptString.trim(baseURL)
        let validation = EndpointPolicy.validate(baseUrl: normalizedBaseURL, vendorKey: "custom")
        guard validation.isValid else {
            errorMessage = validation.displayReason
            return
        }
        let selected = selectedDrafts
        guard !selected.isEmpty else {
            errorMessage = "请至少选择一个模型"
            return
        }
        let normalizedAPIKey = ECMAScriptString.trim(apiKey)
        guard !normalizedAPIKey.isEmpty else {
            errorMessage = "请填写 API Key"
            return
        }
        let selectedSpecs = selected.map(\.editedSpec)
        let isFirstProvider = model.currentModelProviders.isEmpty
        let composition = ProviderImportComposer.compose(
            serviceName: serviceName,
            baseURL: normalizedBaseURL,
            apiKey: normalizedAPIKey,
            models: selectedSpecs,
            setDefaultModel: isFirstProvider,
            vendorKey: ProviderImportComposer.vendorKey(
                for: servicePreset.protocolName,
                baseURL: normalizedBaseURL
            ),
            wireProtocol: servicePreset.protocolName
        )
        guard composition.isValid else {
            errorMessage = composition.issues.map(\.description).joined(separator: "\n")
            return
        }
        let input = composition.input
        let payload = composition.payload
        let importFingerprint = configurationFingerprint
        guard let data = try? ProviderImportEncoder.encode(payload) else {
            errorMessage = "提交内容无法编码，请重试"
            return
        }

        isImporting = true
        statusMessage = nil
        errorMessage = nil
        keyWarning = nil
        Task {
            do {
                let receipt = try await connection.importProvider(record: host, payload: data)
                let sourceId = payload.providers[0].sourceId
                await MainActor.run {
                    isImporting = false
                    guard model.canApplyProviderOperation(operation) else { return }
                    switch receipt {
                    case .success(let success):
                        switch success.outcome(forSourceId: sourceId) {
                        case .imported(let providerId):
                            guard model.recordImportedProvider(
                                context: operation,
                                input: input,
                                providerId: providerId,
                                serverDefaultSet: success.defaultSet
                            ) else { return }
                            // 服务器已导入后密钥只落本机 Keychain；写入失败必须可见，
                            // 不能只留下一条“已导入”让发送时才失败。
                            if !KeychainStore.saveProviderKey(
                                normalizedAPIKey,
                                hostID: operation.hostID,
                                providerId: providerId,
                                baseURL: input.baseUrl ?? ""
                            ) {
                                keyWarning = "已导入 \(input.models.count) 个模型，但密钥未存上：请重新填写 API Key。"
                            }
                            if configurationFingerprint == importFingerprint {
                                apiKey = ""
                            }
                            statusMessage = "已导入 \(input.models.count) 个模型"
                            if isFirstProvider, success.defaultSet, let firstModel = input.models.first {
                                statusMessage = "已导入 \(input.models.count) 个模型，默认模型为 \(firstModel.alias ?? firstModel.id)"
                            }
                        case .skipped(let reason):
                            errorMessage = "服务器跳过了这条服务：\(reason.clientGuidance)"
                        case .missing:
                            errorMessage = "服务器没有返回导入结果"
                        }
                    case .failure(let failure):
                        errorMessage = "导入失败：\(failure.displayMessage)"
                    case .unparseable(let reason):
                        errorMessage = "无法解析服务器回执：\(reason)"
                    }
                }
            } catch {
                await MainActor.run {
                    isImporting = false
                    guard model.canApplyProviderOperation(operation) else { return }
                    errorMessage = ConnectionErrorText.describe(error)
                }
            }
        }
    }

}
