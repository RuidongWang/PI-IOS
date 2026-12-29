import XCTest
@testable import PIiOSNet

/// 自动重连纪律：认证失败/端口被拒这类“重试也没用”的失败必须停止重连，
/// 否则会持续冲击 sshd（MaxStartups / fail2ban），把用户后续的正常连接一起封掉。
///
/// 但握手期 EOF（`.closedByPeer`）是**瞬时**的：移动网络切换、NAT 超时、sshd
/// MaxStartups 都会造成它。S6 把它移出确定性集合，否则一次网络抖动在三次之后
/// 就会永久停连，只能靠用户手点「连接」恢复。
final class ReconnectPolicyTests: XCTestCase {
    func testReconnectAttemptsRespectStageBackoffAndSafeDiagnostics() {
        checkRetryBudgetDependsOnConnectionStageAndServiceAvailability()
        checkContractSchedule()
        checkDiagnosticsBoundHistoryAndExposeOnlyStableNonSecretLabels()
    }

    private func checkRetryBudgetDependsOnConnectionStageAndServiceAvailability() {
        let cases: [(error: Error, countsTowardLimit: Bool)] = [
            (SSHTransportError.tunnelRefused(phase: "打开 direct-tcpip 通道", detail: "refused"), true),
            (SSHTransportError.authenticationFailed, true),
            (SSHTransportError.hostKeyAlgorithmUnsupported, true),
            (SSHTransportError.hostKeyUnreadable, true),
            (SSHTransportError.timedOut("SSH 握手与认证"), false),
            (SSHTransportError.networkFailure(phase: "建立 TCP 连接", detail: "unreachable"), false),
            (RACPClientError.notConnected, false),
            (SSHTransportError.closedByPeer(phase: "SSH 握手与认证"), false),
        ]
        for (error, countsTowardLimit) in cases {
            XCTAssertEqual(RACPClient.isConnectionStageFailure(error), countsTowardLimit, "\(error)")
        }
        XCTAssertEqual(RACPClient.maxConnectionStageFailures, 3)

        // 「远端端口没在监听」是可恢复的失败：服务端重启期间 SSH 通道是通的，
        // 只是目标端口暂时没人监听。它必须拿到比硬失败更长的重试窗口，
        // 否则 App 会在服务端起来之前就永久停连。
        let refused = SSHTransportError.tunnelRefused(phase: "打开 direct-tcpip 通道", detail: "refused")
        XCTAssertTrue(RACPClient.isConnectionStageFailure(refused))
        XCTAssertTrue(RACPClient.isServiceUnavailableFailure(refused))

        XCTAssertFalse(RACPClient.isServiceUnavailableFailure(SSHTransportError.authenticationFailed))
        XCTAssertFalse(RACPClient.isServiceUnavailableFailure(SSHTransportError.networkFailure(
            phase: "建立 TCP 连接", detail: "unreachable"
        )))
        XCTAssertFalse(RACPClient.isServiceUnavailableFailure(RACPClientError.notConnected))

        XCTAssertGreaterThan(RACPClient.maxServiceUnavailableFailures, RACPClient.maxConnectionStageFailures)
        XCTAssertEqual(RACPClient.maxServiceUnavailableFailures, 10)
    }
}
