import Foundation

public struct ProviderBindingStatus: Equatable, Sendable {
    public var sessionId: String
    public var pinnedProviderId: String?
    public var pinnedModelId: String?
    public var pinnedThinkingLevel: String?
    public var effectiveProviderId: String?
    public var effectiveModelId: String?
    public var available: Bool?
    public var unavailableReason: String?
    public var unknownInputs: [String]
    public var observedAt: String

    public init(
        sessionId: String,
        pinnedProviderId: String?,
        pinnedModelId: String?,
        pinnedThinkingLevel: String?,
        effectiveProviderId: String?,
        effectiveModelId: String?,
        available: Bool?,
        unavailableReason: String?,
        unknownInputs: [String],
        observedAt: String
    ) {
        self.sessionId = sessionId
        self.pinnedProviderId = pinnedProviderId
        self.pinnedModelId = pinnedModelId
        self.pinnedThinkingLevel = pinnedThinkingLevel
        self.effectiveProviderId = effectiveProviderId
        self.effectiveModelId = effectiveModelId
        self.available = available
        self.unavailableReason = unavailableReason
        self.unknownInputs = unknownInputs
        self.observedAt = observedAt
    }
}

public enum ProviderBindingReceipt: Equatable, Sendable {
    case success(ProviderBindingStatus)
    case failure(ProviderImportFailureCode)
    case unparseable(reason: String)
}
