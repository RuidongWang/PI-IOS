import Foundation
import Observation
import PIiOSNet

@MainActor
@Observable
final class CredentialChanges {
    var hosts: UInt64 = 0
    var providers: UInt64 = 0
}

struct HostCredentialQuery: Equatable, Sendable {
    let hostID: UUID
    let username: String
    let host: String
    let port: Int
    let hostPort: Int?
    let revision: UInt64

    @MainActor
    init(_ record: HostRecord) {
        hostID = record.id
        username = record.username
        host = record.host
        port = record.port
        hostPort = record.hostPort
        revision = KeychainStore.changes.hosts
    }

    var account: String { KeychainStore.account(username: username, host: host, port: port) }
}

struct HostCredentialDisplay: Sendable {
    let query: HostCredentialQuery
    let account: String
    let fingerprint: String?
    let hasDeviceToken: Bool
    let hasDirectToken: Bool
    let directPin: DirectTLSTrustPin?
}

@MainActor
@Observable
final class HostCredentialCache {
    private var displays: [UUID: HostCredentialDisplay] = [:]

    subscript(_ query: HostCredentialQuery?) -> HostCredentialDisplay? {
        guard let query, let display = displays[query.hostID], display.query == query else { return nil }
        return display
    }

    func load(_ query: HostCredentialQuery?) async {
        guard let query, self[query] == nil else { return }
        let display = await CredentialReader.shared.display(for: query, fixturePin: UITestFixture.current?.directTrustPin)
        guard !Task.isCancelled, query.revision == KeychainStore.changes.hosts else { return }
        displays[query.hostID] = display
    }
}

struct ProviderKeyQuery: Equatable, Sendable {
    let hostID: UUID
    let ids: [String]
    let revision: UInt64

    static func == (left: Self, right: Self) -> Bool {
        left.hostID == right.hostID && left.revision == right.revision
            && left.ids.elementsEqual(right.ids) { $0.utf8.elementsEqual($1.utf8) }
    }
}

struct ConnectKeychainCredentials: Sendable {
    let deviceToken: String?
    let directPin: DirectTLSTrustPin?
    let sshCredential: SSHCredential?
    let pinnedHostKey: SSHHostKey?
}

actor CredentialReader {
    static let shared = CredentialReader()

    func display(for query: HostCredentialQuery, fixturePin: DirectTLSTrustPin?) -> HostCredentialDisplay {
        let account = query.account
        let token = KeychainStore.loadDeviceToken(hostID: query.hostID)
        return HostCredentialDisplay(
            query: query,
            account: account,
            fingerprint: KeychainStore.loadHostKey(account: account)?.fingerprint,
            hasDeviceToken: token != nil,
            hasDirectToken: fixturePin != nil || token?.hasPrefix("pdt2.") == true,
            directPin: fixturePin ?? KeychainStore.loadDirectTLSTrustPin(hostID: query.hostID)
        )
    }

    func hasSSHCredential(for query: HostCredentialQuery) -> Bool {
        KeychainStore.loadCredential(account: query.account) != nil
    }

    func sshCredentials(account: String) -> (SSHCredential, SSHHostKey?)? {
        guard let credential = KeychainStore.loadCredential(account: account) else { return nil }
        return (credential, KeychainStore.loadHostKey(account: account))
    }

    func connectCredentials(
        hostID: UUID,
        account: String,
        needsDirectPin: Bool
    ) -> ConnectKeychainCredentials {
        ConnectKeychainCredentials(
            deviceToken: KeychainStore.loadDeviceToken(hostID: hostID),
            directPin: needsDirectPin ? KeychainStore.loadDirectTLSTrustPin(hostID: hostID) : nil,
            sshCredential: KeychainStore.loadCredential(account: account),
            pinnedHostKey: KeychainStore.loadHostKey(account: account)
        )
    }

    func deviceToken(hostID: UUID) -> String? {
        KeychainStore.loadDeviceToken(hostID: hostID)
    }

    func directTLSTrustPin(hostID: UUID) -> DirectTLSTrustPin? {
        KeychainStore.loadDirectTLSTrustPin(hostID: hostID)
    }

    func deviceIds(hostIDs: [UUID]) -> [UUID: String] {
        var resolved: [UUID: String] = [:]
        resolved.reserveCapacity(hostIDs.count)
        for hostID in hostIDs {
            if Task.isCancelled { break }
            if let deviceID = KeychainStore.loadDeviceId(hostID: hostID) {
                resolved[hostID] = deviceID
            }
        }
        return resolved
    }

    func pendingInstalls(hostIDs: [UUID]) -> [UUID: BootstrapPairingCommit] {
        var resolved: [UUID: BootstrapPairingCommit] = [:]
        for hostID in hostIDs {
            if Task.isCancelled { break }
            if let commit = KeychainStore.pendingInstall(hostID: hostID) {
                resolved[hostID] = commit
            }
        }
        return resolved
    }

    func cleanupHostCredentials(
        pending: [UUID: String],
        activeAccounts: Set<String>,
        pairedHostIDs: Set<UUID>
    ) -> [UUID: String] {
        var remaining = pending
        for (id, account) in pending {
            if pairedHostIDs.contains(id) { continue }
            let shared = activeAccounts.contains(account)
            guard shared || (KeychainStore.deleteCredential(account: account) && KeychainStore.deleteHostKey(account: account)),
                  KeychainStore.deleteDeviceToken(hostID: id, legacyAccount: account, deleteLegacy: !shared),
                  KeychainStore.deleteDirectTLSTrustPin(hostID: id),
                  KeychainStore.deleteAllProviderKeys(hostID: id) else { continue }
            remaining[id] = nil
        }
        return remaining
    }

    struct LegacyDeviceTokenCandidate: Sendable {
        let hostID: UUID
        let isPaired: Bool
        let hasHostPort: Bool
    }

    func migrateLegacyDeviceTokens(
        groups: [String: [LegacyDeviceTokenCandidate]]
    ) -> Set<UUID> {
        var unattributableHostIDs: Set<UUID> = []
        for (legacyAccount, group) in groups {
            let unscoped = group.filter { !KeychainStore.hasScopedDeviceToken(hostID: $0.hostID) }
            if group.count == 1,
               let host = group.first,
               host.isPaired,
               host.hasHostPort {
                if KeychainStore.migrateLegacyDeviceToken(
                    hostID: host.hostID,
                    legacyAccount: legacyAccount
                ) {
                    KeychainStore.deleteLegacyDeviceToken(account: legacyAccount)
                    continue
                }
            }
            for host in unscoped where host.isPaired {
                unattributableHostIDs.insert(host.hostID)
            }
            KeychainStore.deleteLegacyDeviceToken(account: legacyAccount)
        }
        return unattributableHostIDs
    }

    func providerKeyRecord(hostID: UUID, providerId: String) -> KeychainStore.ProviderKeyRecord? {
        KeychainStore.loadProviderKeyRecord(hostID: hostID, providerId: providerId)
    }

    func providerKeys(hostID: UUID, ids: [String]) -> [Data: Bool] {
        var present: [Data: Bool] = [:]
        for id in ids {
            if Task.isCancelled { break }
            present[Data(id.utf8)] = KeychainStore.loadProviderKey(hostID: hostID, providerId: id) != nil
        }
        return present
    }
}
