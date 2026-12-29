import XCTest
import NIOCore
@testable import PIiOSNet

/// 网络层错误必须翻译成用户能照着排查的原因：
/// 之前 `ChannelError.eof` 会原样显示成「未能完成操作。（NIOCore.ChannelError错误9）」。
final class SSHErrorMappingTests: XCTestCase {
    func testSSHTimeoutsAndFailuresPreservePhaseAndPortGuidance() async {
        await checkTimeoutReturnsWithoutWaitingForNonCancellableBody()
        checkTransportAndProbeErrorsPreserveCategoryAndPhase()
        checkTunnelRefusedMessageNamesPortCheckAndRandomPortPitfall()
    }

    private func checkTimeoutReturnsWithoutWaitingForNonCancellableBody() async {
        let started = Date()
        do {
            let _: Int = try await withTimeout(seconds: 0.1, phase: "测试超时") {
                try await withCheckedThrowingContinuation { continuation in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 0.6) {
                        continuation.resume(returning: 42)
                    }
                }
            }
            XCTFail("Expected timeout")
        } catch let error as SSHTransportError {
            XCTAssertEqual(error, .timedOut("测试超时"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.4)
    }

    private func checkTransportAndProbeErrorsPreserveCategoryAndPhase() {
        let handshake = "SSH 握手与认证"
        let forwarding = "打开 direct-tcpip 通道"
        let connect = "建立 TCP 连接"
        let unsupported = ChannelError.operationUnsupported
        let detail = String(describing: unsupported)
        XCTAssertFalse(detail.isEmpty)
        let cases: [(original: Error, phase: String, expected: SSHTransportError)] = [
            (ChannelError.eof, handshake, .closedByPeer(phase: handshake)),
            (ChannelError.inputClosed, forwarding, .closedByPeer(phase: forwarding)),
            (ChannelError.outputClosed, forwarding, .closedByPeer(phase: forwarding)),
            (ChannelError.alreadyClosed, forwarding, .closedByPeer(phase: forwarding)),
            (ChannelError.ioOnClosedChannel, forwarding, .closedByPeer(phase: forwarding)),
            (ChannelError.connectTimeout(.seconds(1)), connect, .timedOut(connect)),
            (unsupported, connect, .networkFailure(phase: connect, detail: detail)),
            (SSHTransportError.authenticationFailed, handshake, .authenticationFailed),
        ]
        for (original, phase, expected) in cases {
            let mapped = SSHTransport.mapTransportError(original, phase: phase)
            XCTAssertEqual(mapped as? SSHTransportError, expected, "\(phase), \(original)")
        }

        let message = SSHTransportError.closedByPeer(phase: handshake).description
        for hint in ["EOF", "SSH 端口", "sshd"] {
            XCTAssertTrue(message.contains(hint), "缺少握手 EOF 排查提示：\(hint)")
        }

        // S4：`probeActivation` 的兜底 catch 以前把一切都改写成 timedOut，
        // 导致真实认证/握手失败被当成超时（无限退避而非报「认证失败」）。
        do {
            let phase = "SSH 握手与认证"
            let cases: [(original: Error, expected: SSHTransportError)] = [
                (ChannelError.eof, .closedByPeer(phase: phase)),
                (SSHTransportError.authenticationFailed, .authenticationFailed),
                (SSHTransportError.hostKeyAlgorithmUnsupported, .hostKeyAlgorithmUnsupported),
                (CancellationError(), .timedOut(phase)),
            ]
            for (original, expected) in cases {
                XCTAssertEqual(SSHTransport.probeActivationFailure(original) as? SSHTransportError, expected, "\(original)")
            }
        }
    }
}
