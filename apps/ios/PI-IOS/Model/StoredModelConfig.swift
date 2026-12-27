import Foundation
import PIiOSCore

/// Local, non-secret projection of one server-side provider import.
struct StoredModelBinding: Codable, Equatable, Identifiable {
    var id: String
    var alias: String?
    var contextWindow: Int
    var maxTokens: Int
    var thinkingLevels: [String]
    var defaultThinkingLevel: String?
    var thinkingProtocol: String?
    var supportsReasoningEffort: Bool?
    var supportsImages: Bool?
    var supportsDocuments: Bool?

    init(spec: ProviderModelSpec) {
        id = spec.id
        alias = spec.alias
        contextWindow = spec.contextWindow
        maxTokens = spec.maxTokens
        thinkingLevels = spec.thinkingLevels
        defaultThinkingLevel = spec.defaultThinkingLevel
        thinkingProtocol = spec.thinkingProtocol
        supportsReasoningEffort = spec.supportsReasoningEffort
        supportsImages = spec.supportsImages
        supportsDocuments = spec.supportsDocuments
    }

    var displayName: String { alias ?? id }
    var idBytes: Data { Data(id.utf8) }

    var providerSpec: ProviderModelSpec {
        ProviderModelSpec(
            id: id,
            contextWindow: contextWindow,
            maxTokens: maxTokens,
            thinkingLevels: thinkingLevels,
            defaultThinkingLevel: defaultThinkingLevel,
            alias: alias,
            thinkingProtocol: thinkingProtocol,
            supportsReasoningEffort: supportsReasoningEffort,
            supportsImages: supportsImages,
            supportsDocuments: supportsDocuments
        )
    }

}

/// Local provider metadata. The API key lives in the device Keychain.
struct StoredModelProvider: Codable, Equatable, Identifiable {
    var providerId: String
    var hostID: UUID
    var name: String
    var baseURL: String
    var apiStyle: String
    var models: [StoredModelBinding]
    var defaultModelId: String?
    var importedAt: Date

    var id: String { "\(hostID.uuidString):\(providerId)" }

    /// 本机记录里两种写法并存：导入时写入的是 legacy `apiStyle`
    /// （`chat_completions` 等），详情页保存后写入的是线路协议 id。
    var wireProtocol: String {
        switch apiStyle {
        case "openai-responses", "responses": return "openai-responses"
        case "anthropic-messages", "anthropic_messages": return "anthropic-messages"
        case "google-generative-ai", "google_generative_ai": return "google-generative-ai"
        default: return "openai-completions"
        }
    }

    func supportsNativePersistentReasoning(modelID: String?) -> Bool {
        wireProtocol == "openai-responses" && modelID == "gpt-6.3-astra"
    }

    func records(defaultModelId: String?) -> [ModelRecord] {
        models.map { binding in
            ModelRecord(
                providerId: providerId,
                modelId: binding.id,
                alias: binding.alias,
                contextWindow: binding.contextWindow,
                maxTokens: binding.maxTokens,
                thinkingLevels: binding.thinkingLevels,
                defaultThinkingLevel: binding.defaultThinkingLevel,
                isDefault: defaultModelId?.utf8.elementsEqual(binding.id.utf8) == true
            )
        }
    }
}
