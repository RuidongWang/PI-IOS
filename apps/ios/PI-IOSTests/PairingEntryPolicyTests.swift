import XCTest
import PIiOSNet

@testable import PI_IOS

/// U17：有设备令牌时提供「用新一次性令牌重新配对」；失败被拒绝时把入口置顶；
/// 撤销语义保持不变（策略只读连接状态，不碰凭证）。
final class PairingEntryPolicyTests: XCTestCase {
    func testRepairVisibilityTracksTokenPairingAndAuthFailure() {
        let cases: [(Bool, Bool, PairingAuthFailure, Bool, Bool, Bool)] = [
            (true, true, .none, true, false, false),
            (true, true, .tokenUnauthorized, true, true, true),
            (true, true, .deviceRevoked, true, true, true),
            (false, false, .none, false, false, true),
            (false, false, .tokenUnauthorized, false, false, true),
        ]
        for (token, paired, failure, entry, promoted, settingsRow) in cases {
            let policy = PairingEntryPolicy(hasDeviceToken: token, isPaired: paired, authFailure: failure)
            let scenario = "token=\(token), paired=\(paired), auth=\(failure)"
            XCTAssertEqual(policy.showsRepairEntry, entry, scenario)
            XCTAssertEqual(policy.isRepairPromoted, promoted, scenario)
            XCTAssertEqual(policy.shouldShowSettingsRepairRow, settingsRow, scenario)
        }
    }

    func testRepairCopyExplainsTokenFailureAndRevocation() {
        let online = PairingEntryPolicy(hasDeviceToken: true, isPaired: true, authFailure: .none)
        XCTAssertEqual(online.repairActionTitle, "重新配对")
        XCTAssertTrue(online.repairExplanation.contains("重新配对"))
        XCTAssertFalse(online.settingsRepairTitle.contains("失效"))

        let unauthorized = PairingEntryPolicy(hasDeviceToken: true, isPaired: true, authFailure: .tokenUnauthorized)
        XCTAssertTrue(unauthorized.repairTitle.contains("令牌已失效"))
        XCTAssertTrue(unauthorized.repairExplanation.contains("服务器拒绝了本机的设备令牌"))
        XCTAssertTrue(unauthorized.repairExplanation.contains("一次性令牌重新配对"))
        XCTAssertEqual(unauthorized.settingsRepairTitle, "重新配对")

        let revoked = PairingEntryPolicy(hasDeviceToken: true, isPaired: true, authFailure: .deviceRevoked)
        XCTAssertTrue(revoked.repairTitle.contains("撤销"))
        XCTAssertTrue(revoked.repairExplanation.contains("访问权限已在服务器上撤销"))
    }

    // MARK: - 失败分类（只读 ConnectionStatus）

    func testTokenFailureClassificationUsesRouteAndStage() {
        let sshIdentityFailure = RouteFailure(route: .ssh, phase: .verifyingIdentity(.ssh), category: .authentication)
        let cases: [(String, RouteFailure?, RouteFailure?, PairingAuthFailure)] = [
            ("no connection failure", nil, nil, .none),
            ("Direct rejected token", .init(route: .direct, phase: .authenticating(.direct), category: .authentication), nil, .tokenUnauthorized),
            ("Direct revocation wins", .init(route: .direct, phase: .online(.direct), category: .deviceRevoked), sshIdentityFailure, .deviceRevoked),
            ("SSH credential rejected", nil, .init(route: .ssh, phase: .authenticating(.ssh), category: .authentication), .none),
            ("SSH tunnel rejected token", nil, sshIdentityFailure, .tokenUnauthorized),
        ]
        for (scenario, direct, ssh, expected) in cases {
            var status = ConnectionStatus()
            status.directFailure = direct
            status.sshFailure = ssh
            XCTAssertEqual(PairingEntryPolicy.authFailure(from: status), expected, scenario)
        }
    }

    func testSSHDeviceRevokedIsPromoted() {
        var status = ConnectionStatus()
        status.sshFailure = RouteFailure(
            route: .ssh,
            phase: .verifyingIdentity(.ssh),
            category: .deviceRevoked
        )
        XCTAssertEqual(PairingEntryPolicy.authFailure(from: status), .deviceRevoked)
        let policy = PairingEntryPolicy(
            hasDeviceToken: true,
            isPaired: true,
            authFailure: PairingEntryPolicy.authFailure(from: status)
        )
        XCTAssertTrue(policy.isRepairPromoted)
    }
}
