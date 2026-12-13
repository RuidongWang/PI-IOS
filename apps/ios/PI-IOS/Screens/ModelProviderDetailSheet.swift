import SwiftUI
import PIiOSCore
import PIiOSNet

/// 已配置模型服务的详情页。
///
/// 更新以「单个模型」为粒度：每个模型可以单独编辑，也可以设为当前模型；
/// 服务信息（名称 / Base URL / API Key）单独编辑；模型清单可以随时从
/// 服务端 `/models` 重新获取并合并。
struct ModelProviderDetailSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var connection: ConnectionModel
    @EnvironmentObject private var catalogStore: ModelsDevCatalogStore
    @Environment(\.dismiss) private var dismiss

    @State private(set) var snapshot: StoredModelProvider
    let host: HostRecord
    let onDeleted: (ProviderDeletionNotice) -> Void

    @State private var isDeleting = false
    /// 契约 §4：破坏性确认统一请求。
    @State private var pendingDeleteRequest: PIDestructiveRequest?
    @State private var errorMessage: String?
    @State private var resultMessage: String?
    @State private var isSaving = false
    @State private var keyWarning: String?
    @State private var showingServiceEditor = false
    @State private var editingModel: ModelEditTarget?
    @State private var refetchPresentation: RefetchPresentation?
    @State private var statusMessage: String?

    private var canUpdate: Bool {
        connection.state.isOnline
    }

    private var hasLocalProviderKey: Bool {
        KeychainStore.loadProviderKey(hostID: snapshot.hostID, providerId: snapshot.providerId) != nil
    }

    /// v0.0.3 起服务器不保存 api_key 类服务的密钥；这里只反映本机 Keychain。
    private var keyStatusText: String {
        ProviderSecretDisplay.localText(hasLocalKey: hasLocalProviderKey)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PISpacing.s24) {
                    // 顶部身份摘要用 inset 表面，和下面的模型清单区分开。
                    PICard(surface: .inset) {
                        Text(snapshot.name)
                            .font(PIFont.display)
                            .foregroundStyle(PIColor.text)
                        Text(snapshot.baseURL)
                            .font(PIFont.metaMono)
                            .foregroundStyle(PIColor.text2)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: PISpacing.s8) {
                            Text("\(snapshot.models.count) 个模型")
                                .font(PIFont.meta)
                                .foregroundStyle(PIColor.text3)
                            Text("·")
                                .font(PIFont.meta)
                                .foregroundStyle(PIColor.text3)
                                .accessibilityHidden(true)
                            Text(keyStatusText)
                                .font(PIFont.meta)
                                .foregroundStyle(hasLocalProviderKey ? PIColor.text3 : PIColor.warning)
                                .accessibilityIdentifier("models.provider.keyStatus")
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    if let guidance = ProviderSecretDisplay.missingKeyGuidance(
                        .localOnly(hasLocalKey: hasLocalProviderKey)
                    ) {
                        PIInlineMessage(kind: .warning, text: guidance)
                    }
                    if let keyWarning {
                        PIInlineMessage(kind: .warning, text: keyWarning)
                            .accessibilityIdentifier("models.provider.keyWarning")
                    }
                    if isSaving {
                        PIStatusBanner(kind: .info, text: "正在保存模型更新")
                    }
                    if let statusMessage {
                        PIInlineMessage(kind: .success, text: statusMessage)
                            .accessibilityIdentifier("models.provider.status")
                    }

                    PIGroup("模型") {
                        ForEach(Array(snapshot.models.enumerated()), id: \.element.idBytes) { index, item in
                            modelRow(item, isDefault: snapshot.defaultModelId?.utf8.elementsEqual(item.id.utf8) == true)
                            if index < snapshot.models.count - 1 { PIRowDivider() }
                        }
                    }

                    PIGroup {
                        VStack(alignment: .leading, spacing: PISpacing.s8) {
                            PISecondaryButton(
                                title: isSaving ? "正在更新…" : "重新获取模型",
                                isEnabled: canUpdate && !isDeleting && !isSaving
                            ) {
                                Task { await refetchModels() }
                            }
                            .accessibilityIdentifier("models.provider.refetch")
                            PISecondaryButton(
                                title: "编辑服务信息",
                                isEnabled: canUpdate && !isDeleting && !isSaving
                            ) {
                                showingServiceEditor = true
                            }
                            .accessibilityIdentifier("models.provider.editService")
                        }
                        .padding(PISpacing.s16)
                    }
                    if !connection.state.isOnline {
                        Text("连接后可更新。")
                            .font(PIFont.caption)
                            .foregroundStyle(PIColor.text3)
                    }

                    PIGroup {
                        PIDangerRow(
                            title: isDeleting ? "正在删除…" : "删除模型服务",
                            isEnabled: connection.state.isOnline && !isDeleting,
                            disabledReason: connection.state.isOnline ? nil : "服务器离线，无法确认删除结果",
                            action: {
                                pendingDeleteRequest = PIDestructiveRequest(
                                    id: "model.delete",
                                    title: "删除「\(snapshot.name)」？",
                                    consequence: "服务器记录与本机密钥都会删除。",
                                    confirmIdentifier: "model.delete.confirm",
                                    cancelIdentifier: "model.delete.cancel"
                                )
                            }
                        )
                        .accessibilityIdentifier("models.provider.delete")
                    }
                }
                .padding(.horizontal, PIMetrics.pageMargin)
                .padding(.vertical, PISpacing.s16)
            }
            .piPageBackground()
            .piDetailNavBar("模型服务详情")
            .scrollDismissesKeyboard(.immediately)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showingServiceEditor) {
                ProviderServiceEditSheet(
                    name: snapshot.name,
                    baseURL: snapshot.baseURL,
                    hasStoredKey: hasLocalProviderKey
                ) { name, baseURL, apiKey in
                    await persist(
                        models: snapshot.models.map(\.providerSpec),
                        defaultModelID: snapshot.defaultModelId,
                        name: name,
                        baseURL: baseURL,
                        apiKey: apiKey
                    )
                }
            }
            .sheet(item: $editingModel) { target in
                ProviderModelEditSheet(
                    spec: target.binding.providerSpec,
                    isDefault: snapshot.defaultModelId?.utf8.elementsEqual(target.binding.id.utf8) == true
                ) { spec, makeDefault in
                    await saveSingleModel(spec, replacing: target.binding.id, makeDefault: makeDefault)
                }
            }
            .sheet(item: $refetchPresentation) { presentation in
                RefetchModelsSheet(
                    candidates: presentation.candidates
                ) { selected in
                    await persist(
                        models: selected,
                        defaultModelID: snapshot.defaultModelId,
                        name: snapshot.name,
                        baseURL: snapshot.baseURL,
                        apiKey: nil
                    )
                }
            }
            // 契约 §4：八类破坏性确认统一为同一种系统 alert。
            .piDestructiveConfirmation(request: $pendingDeleteRequest) { _ in
                Task { await deleteProvider() }
            }
            .piMessageAlert(title: "删除未完成", message: $errorMessage)
            .piMessageAlert(title: "模型服务已更新", message: $resultMessage)
        }
    }

    private func modelRow(_ item: StoredModelBinding, isDefault: Bool) -> some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            HStack(alignment: .firstTextBaseline) {
                Text(item.displayName)
                    .font(PIFont.listTitle)
                    .foregroundStyle(PIColor.text)
                Spacer()
                if isDefault {
                    Text("当前")
                        .font(PIFont.meta)
                        .foregroundStyle(PIColor.accent)
                }
            }
            Text(item.id)
                .font(PIFont.codeMono)
                .foregroundStyle(PIColor.text2)
            Text(
                "\(PIFormat.compactTokens(item.contextWindow)) ctx"
                    + " · \(PIFormat.compactTokens(item.maxTokens)) output"
                    + (item.thinkingLevels.isEmpty
                        ? " · 无思考档位"
                        : " · 思考 \(item.thinkingLevels.joined(separator: "/"))")
                    + (item.defaultThinkingLevel.map { " · 默认 \($0)" } ?? "")
            )
            .font(PIFont.meta)
            .foregroundStyle(PIColor.text3)
            HStack(spacing: PISpacing.s8) {
                if !isDefault {
                    Button("设为默认") {
                        Task { await setDefaultModel(item.id) }
                    }
                    .font(PIFont.captionStrong)
                    .foregroundStyle(PIColor.accent)
                    .accessibilityIdentifier("models.provider.setDefault.\(item.id)")
                    .disabled(!canUpdate || isSaving)
                }
                Button("编辑模型") {
                    editingModel = ModelEditTarget(binding: item)
                }
                .font(PIFont.captionStrong)
                .foregroundStyle(PIColor.text2)
                .accessibilityIdentifier("models.provider.editModel.\(item.id)")
                .disabled(!canUpdate || isSaving)
                Spacer()
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, PISpacing.s16)
        .padding(.vertical, PISpacing.s12)
    }

    // MARK: - 更新

    private func saveSingleModel(
        _ spec: ProviderModelSpec,
        replacing originalID: String,
        makeDefault: Bool
    ) async -> String? {
        var models = snapshot.models.map(\.providerSpec)
        guard let index = models.firstIndex(where: { $0.id.utf8.elementsEqual(originalID.utf8) }) else {
            return "要编辑的模型已不在清单中，请重新打开详情页。"
        }
        // 保留本机记录里的扩展能力，只覆盖可编辑字段。
        var merged = models[index]
        merged.contextWindow = spec.contextWindow
        merged.maxTokens = spec.maxTokens
        merged.thinkingLevels = spec.thinkingLevels
        merged.defaultThinkingLevel = mergesDefaultLevel(spec, levels: spec.thinkingLevels)
        merged.alias = spec.alias
        merged.supportsImages = spec.supportsImages
        models[index] = merged
        // 编辑单个模型不是「选择默认模型」：只有用户明确勾选「设为默认」才改；
        // nil 表示不动默认，由 AppModel 按「原默认是否仍存在」决定是否转移。
        // 旧写法 `?? merged.id` 会让用户只改一个模型的参数就把该服务变成默认。
        let defaultID = makeDefault ? merged.id : snapshot.defaultModelId
        return await persist(
            models: models,
            defaultModelID: defaultID,
            name: snapshot.name,
            baseURL: snapshot.baseURL,
            apiKey: nil
        )
    }

    private func mergesDefaultLevel(
        _ spec: ProviderModelSpec,
        levels: [String]
    ) -> String? {
        guard let level = spec.defaultThinkingLevel, levels.contains(level) else { return nil }
        return level
    }

    private func setDefaultModel(_ modelID: String) async {
        guard !isSaving else { return }
        if let error = await persist(
            models: snapshot.models.map(\.providerSpec),
            defaultModelID: modelID,
            name: snapshot.name,
            baseURL: snapshot.baseURL,
            apiKey: nil
        ) {
            // 之前这里丢弃返回值，切换失败时界面没有任何反馈。
            errorMessage = error
        }
    }

    /// 本机记录里两种写法并存：导入时写入的是 legacy `apiStyle`
    /// （`chat_completions` 等），详情页保存后写入的是线路协议 id。
    /// 重新获取模型需要后者，统一在这里折算。
    private var wireProtocol: String {
        switch snapshot.apiStyle {
        case "openai-responses", "responses": return "openai-responses"
        case "anthropic-messages", "anthropic_messages": return "anthropic-messages"
        case "google-generative-ai", "google_generative_ai": return "google-generative-ai"
        default: return "openai-completions"
        }
    }

    private func refetchModels() async {
        guard canUpdate, !isSaving else { return }
        guard let operation = model.providerOperationContext(for: host) else {
            errorMessage = "当前 PI-adaptor 不支持更新或已切换，请在原 PI-adaptor 上重试。"
            return
        }
        let apiKey: String
        if hasLocalProviderKey {
            guard let credential = model.providerCredentialForTurn(providerId: snapshot.providerId, hostID: snapshot.hostID),
                  credential.baseURL == snapshot.baseURL else {
                errorMessage = "请在服务设置中为当前地址重新保存 API Key。"
                return
            }
            apiKey = credential.value
        } else {
            errorMessage = "本机没有保存这条服务的 API Key，请先「编辑服务信息」填写后再重新获取。"
            return
        }
        isSaving = true
        statusMessage = nil
        errorMessage = nil
        defer { isSaving = false }
        do {
            let discovered = try await connection.discoverModels(
                record: host,
                baseURL: snapshot.baseURL,
                apiKey: apiKey,
                protocol: wireProtocol
            )
            let resolved = catalogStore.resolve(discovered)
            guard model.canApplyProviderOperation(operation) else {
                errorMessage = "PI-adaptor 在获取过程中已切换，请重试。"
                return
            }
            var seen = Set(snapshot.models.map(\.idBytes))
            var candidates: [RefetchCandidate] = snapshot.models.map { item in
                RefetchCandidate(spec: item.providerSpec, isNew: false, isSelected: true)
            }
            for candidate in resolved {
                let id = candidate.spec.id
                guard !id.isEmpty, seen.insert(Data(id.utf8)).inserted else { continue }
                candidates.append(
                    RefetchCandidate(spec: candidate.spec, isNew: true, isSelected: true)
                )
            }
            refetchPresentation = RefetchPresentation(candidates: candidates)
            statusMessage = "已获取 \(resolved.count) 个模型"
        } catch {
            errorMessage = ConnectionErrorText.describe(error)
        }
    }

    /// 统一的更新路径：冻结提交值，更新服务器后再写本机记录与 Keychain。
    private func persist(
        models: [ProviderModelSpec],
        defaultModelID: String?,
        name: String,
        baseURL: String,
        apiKey: String?
    ) async -> String? {
        guard snapshot.hostID == host.id,
              let operation = model.providerOperationContext(for: host) else {
            return "当前 PI-adaptor 不支持更新或已切换，请在原 PI-adaptor 上重试。"
        }
        guard !isSaving else { return "正在保存，请稍候。" }
        let intent = ProviderSaveIntent(
            kind: .update(providerId: snapshot.providerId),
            hostID: host.id,
            name: name,
            baseURL: baseURL,
            models: models,
            apiKey: apiKey ?? "",
            apiKeyDraft: apiKey ?? "",
            defaultModelID: defaultModelID
        )
        isSaving = true
        errorMessage = nil
        keyWarning = nil
        defer { isSaving = false }
        do {
            let updated = try await connection.updateAdaptorProvider(
                id: snapshot.providerId,
                input: intent.updateInput()
            )
            guard model.canApplyProviderOperation(operation) else {
                return "PI-adaptor 在保存过程中已切换：本次修改可能已写入原 PI-adaptor，请到该 PI-adaptor 上核对。"
            }
            let createInput = ProviderCreateInput(
                name: updated.name,
                vendorKey: updated.vendorKey,
                type: updated.type,
                protocol: updated.protocolName,
                authKind: updated.authKind,
                baseUrl: updated.baseUrl,
                models: updated.models.map { wire in
                    var spec = ProviderUpdateComposer.modelSpec(wire)
                    // 回执只带部分能力；保留本机已知、服务端没有返回的字段。
                    let previous = snapshot.models.first { $0.id.utf8.elementsEqual(wire.id.utf8) }
                    spec.thinkingProtocol = previous?.thinkingProtocol
                    spec.supportsReasoningEffort = previous?.supportsReasoningEffort
                    spec.supportsDocuments = previous?.supportsDocuments
                    return spec
                },
                // 只传「本次明确想设的默认」：nil 表示不动默认。是否回退到首项由
                // AppModel 按「本机原有默认是否被移出清单」决定——这里再用
                // resolvedDefaultModelID 兜底会把没有默认的服务编辑一次就变成默认。
                defaultModelId: defaultModelID
            )
            guard model.recordImportedProvider(
                context: operation,
                input: createInput,
                providerId: updated.id,
                serverDefaultSet: false
            ), var saved = model.storedProvider(hostID: snapshot.hostID, providerId: updated.id) else {
                return "服务器已更新，但本机记录保存失败。请稍后重新打开详情页核对。"
            }
            if let key = intent.keychainAPIKey {
                if !KeychainStore.saveProviderKey(
                    key,
                    hostID: intent.hostID,
                    providerId: snapshot.providerId,
                    baseURL: updated.baseUrl
                ) {
                    keyWarning = "服务器已更新，但本机密钥保存失败：发送时服务器会拒绝，请重新填写 API Key。"
                }
            }
            // 复用已合并扩展能力和默认项的本机记录。详情页沿用首次导入时间和线路协议。
            saved.importedAt = snapshot.importedAt
            saved.apiStyle = updated.protocolName
            snapshot = saved
            resultMessage = "已更新 \(updated.models.count) 个模型。"
            return nil
        } catch {
            let message = ConnectionErrorText.describe(error)
            errorMessage = message
            return message
        }
    }

    private func deleteProvider() async {
        guard snapshot.hostID == host.id,
              let operation = model.providerOperationContext(for: host) else { return }
        guard !isDeleting else { return }
        isDeleting = true
        errorMessage = nil
        resultMessage = nil
        defer { isDeleting = false }
        // U07：与 PI-adaptor Provider 页共用同一套删除分支与文案。
        let target = ProviderDeletionTarget(
            host: host,
            providerId: snapshot.providerId,
            localRecordId: snapshot.id,
            displayName: snapshot.name,
            keychainProviderIds: [snapshot.providerId]
        )
        let report = await ProviderDeletionUseCase(model: model, connection: connection)
            .delete(target)
        guard model.canApplyProviderOperation(operation) else { return }
        if let failure = report.failureMessage {
            // 失败/结果不确定：本机映射与 Keychain 线索已由用例保留，详情页留在原地。
            errorMessage = failure
            return
        }
        resultMessage = report.message
        // Hand the outcome to the parent: it owns the post-dismiss alert, so a
        // partial result cannot be hidden behind a generic success message.
        onDeleted(report.notice ?? .success(report.message))
    }

}

// MARK: - 单个模型编辑

private struct ModelEditTarget: Identifiable {
    let binding: StoredModelBinding
    var id: Data { binding.idBytes }
}

/// 三种编辑表单都在保存期间锁定，失败留在原页，成功才关闭。
private struct ProviderEditSheet<Fields: View>: View {
    @Environment(\.dismiss) private var dismiss
    @State private var isSaving = false
    @State private var errorMessage: String?

    let title: String
    let saveTitle: String
    let saveIdentifier: String
    var canSave = true
    var keyboardDismissal: ScrollDismissesKeyboardMode = .automatic
    let save: () async -> String?
    @ViewBuilder let fields: () -> Fields

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PISpacing.s16) {
                    fields()
                    if let errorMessage {
                        PIInlineMessage(kind: .danger, text: errorMessage)
                    }
                    PIPrimaryButton(title: isSaving ? "正在保存…" : saveTitle, isEnabled: canSave && !isSaving) {
                        Task { await submit() }
                    }
                    .accessibilityIdentifier(saveIdentifier)
                }
                .padding(.horizontal, PIMetrics.pageMargin)
                .padding(.vertical, PISpacing.s16)
            }
            .piPageBackground()
            .piDetailNavBar(title)
            .scrollDismissesKeyboard(keyboardDismissal)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }.disabled(isSaving)
                }
            }
            .disabled(isSaving)
        }
    }

    private func submit() async {
        guard canSave, !isSaving else { return }
        isSaving = true
        defer { isSaving = false }
        if let error = await save() {
            errorMessage = error
        } else {
            dismiss()
        }
    }
}

private struct ProviderServiceEditSheet: View {
    @State var name: String
    @State var baseURL: String
    @State private var apiKey = ""
    let hasStoredKey: Bool
    let save: (String, String, String?) async -> String?

    var body: some View {
        ProviderEditSheet(
            title: "编辑服务信息", saveTitle: "保存服务信息", saveIdentifier: "models.provider.saveService",
            save: { await save(name, baseURL, apiKey.isEmpty ? nil : apiKey) }
        ) {
            PIGroup("服务信息") {
                VStack(alignment: .leading, spacing: PISpacing.s16) {
                    PIFormField(label: "服务名称") {
                        TextField("服务名称", text: $name)
                            .accessibilityIdentifier("models.provider.editName")
                    }
                    PIFormField(label: "Base URL") {
                        TextField("http://localhost:8080", text: $baseURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("models.provider.editBaseURL")
                    }
                    if let warning = EndpointPolicy.hostCompatibilityWarning(baseUrl: baseURL) {
                        PIInlineMessage(kind: .warning, text: warning)
                    }
                    PIFormField(label: "新 API Key") {
                        SecureField(hasStoredKey ? "留空保持不变" : "sk-…", text: $apiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("models.provider.editAPIKey")
                    }
                }
                .padding(PISpacing.s16)
            }
        }
    }
}

private struct ProviderModelEditSheet: View {
    let isDefault: Bool
    let save: (ProviderModelSpec, Bool) async -> String?

    @State private var modelID: String
    @State private var displayName: String
    @State private var contextWindow: String
    @State private var maxTokens: String
    @State private var thinkingLevels: [String]
    @State private var defaultThinkingLevel: String
    @State private var supportsImages: Bool
    @State private var makeDefault: Bool

    init(
        spec: ProviderModelSpec,
        isDefault: Bool,
        save: @escaping (ProviderModelSpec, Bool) async -> String?
    ) {
        self.isDefault = isDefault
        self.save = save
        _modelID = State(initialValue: spec.id)
        _displayName = State(initialValue: spec.alias ?? spec.id)
        _contextWindow = State(initialValue: String(spec.contextWindow))
        _maxTokens = State(initialValue: String(spec.maxTokens))
        _thinkingLevels = State(initialValue: spec.thinkingLevels)
        _defaultThinkingLevel = State(initialValue: spec.defaultThinkingLevel ?? "")
        _supportsImages = State(initialValue: spec.supportsImages ?? false)
        _makeDefault = State(initialValue: isDefault)
    }

    var body: some View {
        ProviderEditSheet(
            title: "编辑模型", saveTitle: "保存这个模型", saveIdentifier: "models.provider.saveModel",
            keyboardDismissal: .immediately, save: { await save(editedSpec, makeDefault) }
        ) {
            PIGroup("模型参数") {
                VStack(alignment: .leading, spacing: PISpacing.s16) {
                    PIFormField(label: "模型 ID") {
                        Text(modelID)
                            .font(PIFont.codeMono)
                            .foregroundStyle(PIColor.text2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    PIFormField(label: "显示名") {
                        TextField("模型显示名", text: $displayName)
                            .accessibilityIdentifier("models.provider.editDisplayName")
                    }
                    HStack(spacing: PISpacing.s12) {
                        PIFormField(label: "上下文") {
                            TextField("128000", text: $contextWindow)
                                .keyboardType(.numberPad)
                                .accessibilityIdentifier("models.provider.contextWindow")
                        }
                        PIFormField(label: "输出上限") {
                            TextField("16384", text: $maxTokens)
                                .keyboardType(.numberPad)
                                .accessibilityIdentifier("models.provider.maxTokens")
                        }
                    }
                    ThinkingLevelFields(
                        levels: $thinkingLevels,
                        defaultLevel: $defaultThinkingLevel,
                        identifierPrefix: "models.provider"
                    )
                    Toggle("支持图片输入", isOn: $supportsImages)
                        .font(PIFont.body)
                        .tint(PIColor.accent)
                        .accessibilityIdentifier("models.provider.supportsImages")
                    if !isDefault {
                        Toggle("设为默认", isOn: $makeDefault)
                            .font(PIFont.body)
                            .tint(PIColor.accent)
                            .accessibilityIdentifier("models.provider.makeDefault")
                    }
                }
                .padding(PISpacing.s16)
            }
        }
        .onChange(of: thinkingLevels) { _, levels in
            if !levels.contains(defaultThinkingLevel) { defaultThinkingLevel = "" }
        }
    }

    private var editedSpec: ProviderModelSpec {
        let alias = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        return ProviderModelSpec(
            id: modelID,
            contextWindow: Int(contextWindow.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1,
            maxTokens: Int(maxTokens.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1,
            thinkingLevels: thinkingLevels,
            defaultThinkingLevel: defaultThinkingLevel.isEmpty ? nil : defaultThinkingLevel,
            alias: alias.isEmpty ? nil : alias,
            supportsImages: supportsImages
        )
    }
}

// MARK: - 重新获取模型

private struct RefetchCandidate: Identifiable {
    let spec: ProviderModelSpec
    let isNew: Bool
    var isSelected: Bool
    var id: Data { Data(spec.id.utf8) }
}

private struct RefetchPresentation: Identifiable {
    let id = UUID()
    let candidates: [RefetchCandidate]
}

private struct RefetchModelsSheet: View {
    @State var candidates: [RefetchCandidate]
    @State private var filter = ""
    let save: ([ProviderModelSpec]) async -> String?

    private var visible: [RefetchCandidate] {
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return candidates }
        return candidates.filter {
            $0.spec.id.lowercased().contains(query)
                || ($0.spec.alias ?? "").lowercased().contains(query)
        }
    }

    private var selectedSpecs: [ProviderModelSpec] {
        candidates.filter(\.isSelected).map(\.spec)
    }

    var body: some View {
        let selected = selectedSpecs
        ProviderEditSheet(
            title: "重新获取模型", saveTitle: "保存 \(selected.count) 个模型",
            saveIdentifier: "models.refetch.save", canSave: !selected.isEmpty,
            save: { await save(selected) }
        ) {
            Text("已有模型保持原参数；新模型默认勾选。")
                .font(PIFont.caption)
                .foregroundStyle(PIColor.text2)
                .fixedSize(horizontal: false, vertical: true)
            TextField("搜索模型 ID 或名称", text: $filter)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .piFieldChrome()
                .accessibilityIdentifier("models.refetch.filter")
            PIGroup("模型清单（\(candidates.count)）") {
                let rows = visible
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, candidate in
                    Toggle(isOn: binding(for: candidate.id)) {
                        VStack(alignment: .leading, spacing: PISpacing.s4) {
                            HStack(spacing: PISpacing.s8) {
                                Text(candidate.spec.alias ?? candidate.spec.id)
                                    .font(PIFont.listTitle)
                                if candidate.isNew {
                                    Text("新增")
                                        .font(PIFont.meta)
                                        .foregroundStyle(PIColor.text2)
                                        .accessibilityIdentifier("models.refetch.new.\(candidate.spec.id)")
                                }
                            }
                            Text(candidate.spec.id)
                                .font(PIFont.codeMono)
                                .foregroundStyle(PIColor.text2)
                            Text("\(candidate.spec.contextWindow) ctx · \(candidate.spec.maxTokens) output")
                                .font(PIFont.meta)
                                .foregroundStyle(PIColor.text3)
                        }
                    }
                    .tint(PIColor.accent)
                    .accessibilityIdentifier("models.refetch.toggle.\(candidate.spec.id)")
                    .padding(.horizontal, PISpacing.s16)
                    .padding(.vertical, PISpacing.s12)
                    if index < rows.count - 1 { PIRowDivider() }
                }
            }
        }
    }

    private func binding(for id: Data) -> Binding<Bool> {
        Binding(
            get: { candidates.first { $0.id == id }?.isSelected ?? false },
            set: { value in
                guard let index = candidates.firstIndex(where: { $0.id == id }) else { return }
                candidates[index].isSelected = value
            }
        )
    }
}
