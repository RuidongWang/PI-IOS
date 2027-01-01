import Foundation

/// Unified async provider API key lookup shared by `SessionController`, `WorkspaceStore`,
/// and provider management sheets.
///
/// Enforces two invariants in one place:
/// 1. Keychain reads run off `@MainActor` through `CredentialReader.shared`;
/// 2. Hosts with pending credential cleanup (`pendingHostCredentialCleanup[hostID] != nil`)
///    never yield stale keys, and legacy keys without an embedded `baseURL` consistently
///    fall back to the locally stored provider endpoint.
@MainActor
final class ProviderCredentialService {
    private let reader: CredentialReader
    private var isHostCleanupPending: (UUID) -> Bool
    private var storedBaseURL: (UUID, String) -> String?

    init(
        reader: CredentialReader = .shared,
        isHostCleanupPending: @escaping (UUID) -> Bool = { _ in false },
        storedBaseURL: @escaping (UUID, String) -> String? = { _, _ in nil }
    ) {
        self.reader = reader
        self.isHostCleanupPending = isHostCleanupPending
        self.storedBaseURL = storedBaseURL
    }

    /// Attaches app-level host cleanup and legacy endpoint lookups without
    /// overwriting closures on downstream consumers like `SessionController`.
    func bindHostState(
        isHostCleanupPending: @escaping (UUID) -> Bool,
        storedBaseURL: @escaping (UUID, String) -> String?
    ) {
        self.isHostCleanupPending = isHostCleanupPending
        self.storedBaseURL = storedBaseURL
    }

    /// Resolves the provider key record off `@MainActor`, applying cleanup gating
    /// and legacy `baseURL` fallback consistently.
    func credential(hostID: UUID, providerId: String) async -> KeychainStore.ProviderKeyRecord? {
        guard !isHostCleanupPending(hostID) else { return nil }
        let fallbackBaseURL = storedBaseURL(hostID, providerId)
        var record = await reader.providerKeyRecord(hostID: hostID, providerId: providerId)
        // Re-check after suspension in case host deletion/rebinding started mid-read.
        guard !isHostCleanupPending(hostID) else { return nil }
        if record?.baseURL == nil, let endpoint = fallbackBaseURL, !endpoint.isEmpty {
            record?.baseURL = endpoint
        }
        return record
    }

    /// Resolves an API key that strictly matches `expectedBaseURL`.
    func verifiedAPIKey(
        hostID: UUID,
        providerId: String,
        expectedBaseURL: String
    ) async -> String? {
        guard !expectedBaseURL.isEmpty,
              let record = await credential(hostID: hostID, providerId: providerId),
              record.baseURL == expectedBaseURL,
              !record.value.isEmpty
        else { return nil }
        return record.value
    }
}
