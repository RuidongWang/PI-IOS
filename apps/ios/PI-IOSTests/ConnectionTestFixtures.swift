import PIiOSNet

func makeDisconnectedClient() -> RACPClient {
    RACPClient(
        configuration: .init(ssh: nil, hostPort: nil, deviceToken: nil),
        confirmer: RejectHostKey()
    )
}

private struct RejectHostKey: HostKeyConfirming {
    func confirmHostKey(_ key: SSHHostKey, status: HostKeyTrustStatus) async -> HostKeyConfirmation { .reject }
}
