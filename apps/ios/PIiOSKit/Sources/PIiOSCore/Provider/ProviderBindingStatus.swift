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

public enum ProviderBindingStatusParser {
    private static let reasons: Set<String> = [
        "provider_missing", "provider_disabled", "models_empty", "model_removed",
        "secret_missing", "oauth_unsupported", "no_candidate", "unknown",
    ]

    public static func parse(_ data: Data) throws -> ProviderBindingStatus {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let root = object as? [String: Any]
        else { throw ProviderRemoveParseError.invalidJSON }
        let required = Set([
            "sessionId", "pinned", "effective", "available", "unavailableReason", "checks",
            "unknownInputs", "consistency", "isDefault", "revision", "sessionUpdatedAt",
            "maxAgeMs", "observedAt",
        ])
        guard Set(root.keys) == required,
              let sessionId = root["sessionId"] as? String,
              !sessionId.isEmpty,
              let pinned = root["pinned"] as? [String: Any],
              Set(pinned.keys) == Set(["providerId", "modelId", "thinkingLevel"]),
              isNullableString(pinned["providerId"]),
              isNullableString(pinned["modelId"]),
              isNullableString(pinned["thinkingLevel"]),
              root["available"] is NSNull || root["available"] is Bool,
              root["unavailableReason"] is NSNull || root["unavailableReason"] is String,
              let unknownInputs = root["unknownInputs"] as? [String],
              unknownInputs.allSatisfy({
                  ["providers.list", "providers.get", "settings.get", "session.get", "providers.getSecret"]
                      .contains($0)
              }),
              let observedAt = root["observedAt"] as? String,
              !observedAt.isEmpty
        else { throw ProviderRemoveParseError.invalidShape }
        let available = root["available"] as? Bool
        let reason = root["unavailableReason"] as? String
        guard reason == nil || reasons.contains(reason!) else {
            throw ProviderRemoveParseError.invalidShape
        }

        var effectiveProviderId: String?
        var effectiveModelId: String?
        if !(root["effective"] is NSNull) {
            guard let effective = root["effective"] as? [String: Any],
                  Set(effective.keys) == Set(["providerId", "modelId", "providerSource", "modelSource"]),
                  let providerId = effective["providerId"] as? String,
                  let modelId = effective["modelId"] as? String
            else { throw ProviderRemoveParseError.invalidShape }
            effectiveProviderId = providerId
            effectiveModelId = modelId
        }

        guard let checks = root["checks"] as? [String: Any],
              Set(checks.keys) == Set([
                  "providerKnown", "providerEnabled", "modelsEmpty", "modelPresent",
                  "secretPresent", "oauth", "pluginOwned", "secretMismatch",
              ]),
              // Each check is a tri-state (true/false/null); a number/string/array
              // used to be silently treated as nil and the receipt still accepted.
              checks.values.allSatisfy({ $0 is NSNull || $0 is Bool }),
              let consistency = root["consistency"] as? [String: Any],
              Set(consistency.keys) == Set(["reads", "snapshotStable"]),
              consistency["snapshotStable"] is Bool,
              let reads = consistency["reads"] as? NSNumber,
              CFGetTypeID(reads) != CFBooleanGetTypeID()
        else { throw ProviderRemoveParseError.invalidShape }

        return ProviderBindingStatus(
            sessionId: sessionId,
            pinnedProviderId: pinned["providerId"] as? String,
            pinnedModelId: pinned["modelId"] as? String,
            pinnedThinkingLevel: pinned["thinkingLevel"] as? String,
            effectiveProviderId: effectiveProviderId,
            effectiveModelId: effectiveModelId,
            available: available,
            unavailableReason: reason,
            unknownInputs: unknownInputs,
            observedAt: observedAt
        )
    }

    /// True only for JSON null or a string; other types are a malformed receipt.
    private static func isNullableString(_ value: Any?) -> Bool {
        value is NSNull || value is String
    }

}

public enum ProviderBindingReceipt: Equatable, Sendable {
    case success(ProviderBindingStatus)
    case failure(ProviderImportFailureCode)
    case unparseable(reason: String)
}

public enum ProviderBindingReceiptParser {
    public static let successPrefix = "PI_HOST_BINDING"
    public static let failurePrefix = ProviderReceiptLine.failurePrefix

    public static func parse(stdout: String, exitCode: Int32? = nil) -> ProviderBindingReceipt {
        ProviderReceiptLine.parse(
            stdout, exitCode: exitCode, prefix: successPrefix,
            success: { .success(try ProviderBindingStatusParser.parse($0)) },
            failure: { code, _ in .failure(.init(raw: code)) },
            unparseable: ProviderBindingReceipt.unparseable
        )
    }
}
