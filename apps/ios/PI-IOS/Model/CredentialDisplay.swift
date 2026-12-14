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

    func providerKeys(hostID: UUID, ids: [String]) -> [Data: Bool] {
        var present: [Data: Bool] = [:]
        for id in ids {
            if Task.isCancelled { break }
            present[Data(id.utf8)] = KeychainStore.loadProviderKey(hostID: hostID, providerId: id) != nil
        }
        return present
    }
}
