import XCTest
@testable import PIiOSCore

final class ProviderOperationContextTests: XCTestCase {
    private let hostID = UUID()

    func testReceiptRequiresMatchingHostIdentityAndGenerations() {
        let original = context()
        XCTAssertTrue(original.canApply(to: context()))
        let changes: [(String, ProviderOperationContext?)] = [
            ("deleted host", nil),
            ("different host at the same address", context(host: UUID())),
            ("switch away and back", context(hostGeneration: 3)),
            ("reconnect", context(connectionGeneration: 3)),
            ("restore edited identity", context(identityGeneration: 4)),
            ("address", context(address: "other.example")),
            ("SSH port", context(sshPort: 2222)),
            ("username", context(username: "other")),
            ("Host port", context(hostPort: 45124)),
            ("authentication", context(authKind: "password")),
        ]
        for (change, edited) in changes {
            XCTAssertFalse(original.canApply(to: edited), change)
        }
    }

    private func context(
        host: UUID? = nil, address: String = "server.example", sshPort: Int = 22,
        username: String = "ubuntu", hostPort: Int? = 45123, authKind: String = "private_key",
        hostGeneration: Int = 1, identityGeneration: Int = 1, connectionGeneration: Int = 1
    ) -> ProviderOperationContext {
        ProviderOperationContext(
            hostID: host ?? hostID, address: address, sshPort: sshPort, username: username,
            hostPort: hostPort, authKind: authKind, hostGeneration: hostGeneration,
            identityGeneration: identityGeneration,
            connectionGeneration: connectionGeneration
        )
    }
}
