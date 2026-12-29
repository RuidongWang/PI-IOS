import Foundation
import XCTest
@testable import PIiOSCore

final class ProviderSaveIntentTests: XCTestCase {
    private let hostID = UUID(uuidString: "6f1c2a3e-4b5d-4c7e-8f90-a1b2c3d4e5f6")!

    private func model(_ id: String = "alpha") -> ProviderModelSpec {
        ProviderModelSpec(id: id, contextWindow: 128_000, maxTokens: 16_384, thinkingLevels: [])
    }

    private func intent(
        kind: ProviderSaveIntent.Kind = .update(providerId: "provider-1"),
        apiKey: String?,
        apiKeyDraft: String? = nil,
        models: [ProviderModelSpec]? = nil
    ) -> ProviderSaveIntent {
        ProviderSaveIntent(
            kind: kind,
            hostID: hostID,
            name: "DeepSeek",
            baseURL: "https://api.deepseek.com",
            models: models ?? [model()],
            apiKey: apiKey,
            apiKeyDraft: apiKeyDraft,
            defaultModelID: "alpha"
        )
    }

    func testProviderEditsPreserveDefaultsAndCommitOnlyToTheFrozenTarget() {
        checkSavingFreezesNormalizedCredentialsAndModelsAcrossDraftEdits()
        XCTAssertNoThrow(try checkUpdatePreservesProviderAndModelDefaultsAndRejectsInvalidReplacements())
        checkDefaultSelectionPrecedenceAndOwnership()
        ProviderOperationContextChecks().checkReceiptRequiresMatchingHostIdentityAndGenerations()
    }

    private func checkSavingFreezesNormalizedCredentialsAndModelsAcrossDraftEdits() {
        // 相同的空值在更新时表示不改密钥，创建时则必须拒绝。
        for input in [nil, "", "  ", "   ", "\n\t"] as [String?] {
            let label = String(reflecting: input)
            XCTAssertEqual(ProviderAPIKeyChange(input: input), .unchanged, label)
            let update = intent(kind: .update(providerId: "provider-9"), apiKey: input)
            XCTAssertEqual(update.providerId, "provider-9", label)
            XCTAssertNil(update.createRejection, label)
            XCTAssertNil(update.requestAPIKey, label)
            XCTAssertNil(update.keychainAPIKey, label)
            XCTAssertNil(update.updateInput().apiKey, label)
            XCTAssertNotNil(intent(kind: .create, apiKey: input).createRejection, label)
        }
        let created = intent(kind: .create, apiKey: "test-key-create")
        XCTAssertNil(created.createRejection)
        XCTAssertNil(created.providerId)

        XCTAssertEqual(ProviderAPIKeyChange(input: "  sk-live-123  "), .replace("sk-live-123"))
        // 内部换行由后续校验拒绝，规范化时不能静默删除。
        XCTAssertEqual(ProviderAPIKeyChange(input: "sk-li\nve"), .replace("sk-li\nve"))

        let normalized = intent(apiKey: " sk-live-123 ")
        XCTAssertEqual(normalized.requestAPIKey, "sk-live-123")
        XCTAssertEqual(normalized.keychainAPIKey, normalized.requestAPIKey)
        XCTAssertEqual(normalized.updateInput().apiKey, normalized.requestAPIKey)

        var models = [model("alpha")]
        let intent = self.intent(apiKey: "sk-live-A", models: models)
        // 模拟保存期间界面继续编辑：改的是新的数组/字符串，不应影响已冻结的意图。
        models[0].id = "beta"
        let laterDraft = "sk-live-B"
        XCTAssertEqual(intent.models.map(\.id), ["alpha"])
        XCTAssertEqual(intent.requestAPIKey, "sk-live-A")
        XCTAssertEqual(intent.keychainAPIKey, "sk-live-A")
        XCTAssertNotEqual(intent.requestAPIKey, laterDraft)
        XCTAssertEqual(intent.updateInput(), ProviderUpdateInput(
            name: "DeepSeek", baseURL: "https://api.deepseek.com", apiKey: "sk-live-A",
            models: [model()], defaultModelID: "alpha"
        ))

        let submitted = self.intent(apiKey: "A", apiKeyDraft: "A")
        XCTAssertTrue(submitted.apiKeyDraftIsUnchanged("A"))
        XCTAssertFalse(submitted.apiKeyDraftIsUnchanged("B"))
    }
}
