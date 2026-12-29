import Foundation
import XCTest
import PIiOSCore

@testable import PI_IOS

/// 默认模型是 host 级单选项：用户点「设为默认」后必须真正落到本机记录，
/// 而不是被本机旧默认覆盖；编辑服务信息等旁路操作也不能顺手改默认。
///
/// 回归的是真实故障：ModelProviderDetailSheet 的「设为默认」在写本机记录时，
/// `AppModel.recordImportedProvider` 用 previousDefault 覆盖了这次明确选择，
/// 详情页本地快照看似切换、退出后仍是旧默认。
@MainActor
final class DefaultModelRecordingTests: XCTestCase {
    private var root: URL!
    private var stateURL: URL!
    private var logStore: PILogger!
    private let hostID = UUID(uuidString: "55555555-5555-5555-5555-555555555555")!

    override func setUpWithError() throws { try createFixture() }
    override func tearDownWithError() throws { try removeFixture() }

    private func resetFixture() throws {
        try removeFixture()
        try createFixture()
    }

    private func createFixture() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("default-model-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        stateURL = root.appendingPathComponent(StateFile.fileName)
        logStore = PILogger(directoryURL: root.appendingPathComponent("logs", isDirectory: true))
    }

    private func removeFixture() throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        try? FileManager.default.removeItem(at: root)
    }

    func testProviderEditsResolveLocalKeysAndPreserveValidModelDefaults() throws {
        checkNativePersistentReasoningForImportedAndEditedResponsesProviders()
        try resetFixture()
        XCTAssertNoThrow(try checkProviderEditsApplyOnlyValidExplicitDefaultsAndRetainOrReplacePriorSelection())
        try resetFixture()
        XCTAssertNoThrow(try checkOnlyFirstImportAdoptsServerDefaultAndNewSessionsUseItsModelAndThinking())
        checkLookupNeverWaitsForAConnection()
    }

    private func checkNativePersistentReasoningForImportedAndEditedResponsesProviders() {
        let id = "gpt-6.3-astra"
        var record = provider("prv_alpha", defaultModel: id, models: [id, "other"])
        XCTAssertFalse(record.supportsNativePersistentReasoning(modelID: id))
        for style in ["responses", "openai-responses"] {
            record.apiStyle = style
            XCTAssertTrue(record.supportsNativePersistentReasoning(modelID: id))
            XCTAssertFalse(record.supportsNativePersistentReasoning(modelID: "other"))
        }
    }

    // MARK: - 用户明确选择

    private func checkProviderEditsApplyOnlyValidExplicitDefaultsAndRetainOrReplacePriorSelection() throws {
        XCTAssertNoThrow(try checkExplicitDefaultUpdatesRecordAndMovesHostDefault())
        try resetFixture()
        XCTAssertNoThrow(try checkEditingServiceWithoutExplicitDefaultKeepsDefaultUnchanged())

        let both = ["alpha-pro", "alpha-mini"]
        let cases: [(existing: [String], edited: [String], explicit: String?, expected: String)] = [
            (both, both, "alpha-mini", "alpha-mini"),                 // 显式选择优先于旧默认
            (both, ["alpha-mini"], nil, "alpha-mini"),                // 移除原默认后留在同一服务
            (["alpha-pro"], ["alpha-pro"], "ghost-model", "alpha-pro"), // 无效选择保留原默认
        ]
        for item in cases {
            try resetFixture()
            let model = makeModel(providers: [provider("prv_alpha", defaultModel: "alpha-pro", models: item.existing)])
            let input = importInput(name: "Alpha Models", baseURL: "https://alpha.invalid",
                                    models: item.edited.map(spec), defaultModelId: item.explicit)
            XCTAssertTrue(model.recordImportedProvider(
                context: try operationContext(model), input: input, providerId: "prv_alpha", serverDefaultSet: false
            ), "\(item)")
            XCTAssertEqual(model.storedProvider(hostID: hostID, providerId: "prv_alpha")?.defaultModelId,
                           item.expected, "\(item)")
        }
    }

    private func checkExplicitDefaultUpdatesRecordAndMovesHostDefault() throws {
        let model = makeModel(providers: [
            provider("prv_alpha", defaultModel: "alpha-pro", models: ["alpha-pro", "alpha-mini"]),
            provider("prv_beta", defaultModel: nil, models: ["beta-basic"]),
        ])
        let target = try XCTUnwrap(model.storedProvider(hostID: hostID, providerId: "prv_beta"))

        XCTAssertTrue(model.recordImportedProvider(
            context: try operationContext(model),
            input: createInput(provider: target, defaultModelId: "beta-basic"),
            providerId: "prv_beta",
            serverDefaultSet: false
        ))

        XCTAssertEqual(
            model.storedProvider(hostID: hostID, providerId: "prv_beta")?.defaultModelId,
            "beta-basic",
            "点「设为默认」后本机记录必须切到新模型"
        )
        XCTAssertNil(
            model.storedProvider(hostID: hostID, providerId: "prv_alpha")?.defaultModelId,
            "同一 Host 上只能有一个默认模型：旧默认必须让位"
        )
        XCTAssertEqual(
            model.defaultModelSelection?.label,
            "Beta Models · beta-basic",
            "当前默认模型应切到 Beta 服务"
        )

        let reloaded = StateFile.load(from: stateURL)
        XCTAssertEqual(
            reloaded.state.modelProviders.first { $0.providerId == "prv_beta" }?.defaultModelId,
            "beta-basic",
            "默认模型必须写进 state 文件，重启后仍生效"
        )
        XCTAssertNil(
            reloaded.state.modelProviders.first { $0.providerId == "prv_alpha" }?.defaultModelId
        )
    }

    // MARK: - 旁路操作不得改默认

    private func checkEditingServiceWithoutExplicitDefaultKeepsDefaultUnchanged() throws {
        let model = makeModel(providers: [
            provider("prv_alpha", defaultModel: "alpha-pro", models: ["alpha-pro"]),
            provider("prv_beta", defaultModel: nil, models: ["beta-basic"]),
        ])
        let target = try XCTUnwrap(model.storedProvider(hostID: hostID, providerId: "prv_beta"))

        XCTAssertTrue(model.recordImportedProvider(
            context: try operationContext(model),
            input: createInput(provider: target, defaultModelId: nil),
            providerId: "prv_beta",
            serverDefaultSet: true
        ))

        XCTAssertNil(
            model.storedProvider(hostID: hostID, providerId: "prv_beta")?.defaultModelId,
            "编辑一条本来没有默认的服务，不能把首项模型变成默认"
        )
        XCTAssertEqual(
            model.storedProvider(hostID: hostID, providerId: "prv_alpha")?.defaultModelId,
            "alpha-pro",
            "已有默认模型不得被旁路操作抢走"
        )
    }

    // MARK: - 新会话默认绑定

    private func checkDefaultSelectionExposesProviderModelAndThinking() throws {
        var alpha = provider("prv_alpha", defaultModel: "alpha-mini", models: ["alpha-pro", "alpha-mini"])
        alpha.models[0].thinkingLevels = ["off", "low"]
        alpha.models[0].defaultThinkingLevel = nil
        alpha.models[1].thinkingLevels = ["off", "low"]
        alpha.models[1].defaultThinkingLevel = "low"
        alpha.models[1].alias = "Alpha Mini"
        let model = makeModel(providers: [alpha])

        let selection = try XCTUnwrap(model.defaultModelSelection)
        XCTAssertEqual(selection.providerId, "prv_alpha")
        XCTAssertEqual(selection.modelId, "alpha-mini")
        XCTAssertEqual(selection.thinkingLevel, "low")
        XCTAssertTrue(selection.label.contains("Alpha Mini"))
        XCTAssertEqual(model.defaultModelSelectionForNewSession?.modelId, "alpha-mini")
    }

    // MARK: - 首条导入

    private func checkOnlyFirstImportAdoptsServerDefaultAndNewSessionsUseItsModelAndThinking() throws {
        XCTAssertNoThrow(try checkDefaultSelectionExposesProviderModelAndThinking())
        let alpha = provider("prv_alpha", defaultModel: "alpha-pro", models: ["alpha-pro"])
        let cases: [(existing: [StoredModelProvider], providerID: String, input: ProviderCreateInput, expected: String?)] = [
            ([], "prv_first", importInput(name: "First Models", baseURL: "https://first.invalid",
                                          models: [spec("first-a"), spec("first-b")]), "first-a"),
            ([alpha], "prv_beta", importInput(name: "Beta Models", baseURL: "https://beta.invalid",
                                             models: [spec("beta-basic")]), nil),
        ]
        for item in cases {
            try resetFixture()
            let model = makeModel(providers: item.existing)
            XCTAssertTrue(model.recordImportedProvider(
                context: try operationContext(model), input: item.input,
                providerId: item.providerID, serverDefaultSet: true
            ), item.providerID)
            XCTAssertEqual(model.storedProvider(hostID: hostID, providerId: item.providerID)?.defaultModelId,
                           item.expected, item.providerID)
            if !item.existing.isEmpty {
                XCTAssertEqual(model.storedProvider(hostID: hostID, providerId: "prv_alpha")?.defaultModelId,
                               "alpha-pro", "第二条服务导入不能抢走已有默认")
            }
        }
    }

    // MARK: - Helpers

    private func makeModel(providers: [StoredModelProvider]) -> AppModel {
        let host = HostRecord(
            id: hostID,
            name: "Test Host",
            host: "127.0.0.1",
            port: 22,
            username: "tester",
            authKind: .password,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            isCurrent: true,
            pairedAt: nil
        )
        let seed = PersistedState(hosts: [host], modelProviders: providers)
        return AppModel(seed: seed, stateFileURL: stateURL, logStore: logStore)
    }

    private func operationContext(_ model: AppModel) throws -> ProviderOperationContext {
        let host = try XCTUnwrap(model.currentHost)
        return try XCTUnwrap(model.providerOperationContext(for: host))
    }

    private func createInput(
        provider: StoredModelProvider,
        defaultModelId: String?
    ) -> ProviderCreateInput {
        importInput(name: provider.name, baseURL: provider.baseURL,
                    models: provider.models.map(\.providerSpec), defaultModelId: defaultModelId)
    }

    private func importInput(
        name: String, baseURL: String, models: [ProviderModelSpec], defaultModelId: String? = nil
    ) -> ProviderCreateInput {
        ProviderCreateInput(
            name: name,
            vendorKey: "custom",
            type: "openai_compatible",
            protocol: "openai_completions",
            authKind: "api_key",
            baseUrl: baseURL,
            models: models,
            defaultModelId: defaultModelId
        )
    }

    private func provider(
        _ providerId: String,
        defaultModel: String?,
        models: [String]
    ) -> StoredModelProvider {
        StoredModelProvider(
            providerId: providerId,
            hostID: hostID,
            name: providerId == "prv_alpha" ? "Alpha Models" : "Beta Models",
            baseURL: "https://\(providerId).invalid",
            apiStyle: "chat_completions",
            models: models.map { StoredModelBinding(spec: spec($0)) },
            defaultModelId: defaultModel,
            importedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    private func spec(_ id: String) -> ProviderModelSpec {
        ProviderModelSpec(
            id: id,
            contextWindow: 128_000,
            maxTokens: 8_192,
            thinkingLevels: ["off", "low"],
            alias: id
        )
    }
}
