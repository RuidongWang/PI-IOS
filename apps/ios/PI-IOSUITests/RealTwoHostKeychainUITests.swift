import XCTest
import UIKit

final class RealTwoHostKeychainUITests: XCTestCase {
    private var app: XCUIApplication!

    /// 这台用例会真实配对、连接两台 host；必须先过显式门禁再启动，
    /// 否则默认跑全量套件时应用会读取真实状态并自动连接已配对 host。
    override func setUpWithError() throws {
        continueAfterFailure = false
        guard ProcessInfo.processInfo.environment["PI_IOS_TWO_HOST_KEYCHAIN"] == "1" else {
            throw XCTSkip("Set PI_IOS_TWO_HOST_KEYCHAIN=1 for the real two-host keychain run.")
        }
        app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
    }

    func testPairTwoRealHostsAndReconnectEachScopedToken() throws {
        let environment = ProcessInfo.processInfo.environment
        let hostAName = environment["PI_IOS_HOST_A_NAME"] ?? "嗷嗷"
        let hostBName = environment["PI_IOS_HOST_B_NAME"] ?? "QA PI-adaptor B"
        XCTAssertNotEqual(hostAName, hostBName, "必须指定两条不同的服务器记录")

        app.openServerList()
        guard app.serverRows(named: hostBName).firstMatch.waitForExistence(timeout: 10),
              app.serverRows(named: hostAName).firstMatch.exists else {
            throw XCTSkip("Configure both real PI-adaptor records for the two-PI-adaptor keychain run.")
        }
        app.openHost(hostBName)

        let field = app.secureTextFields["servers.pairing.token"].firstMatch
        if field.waitForExistence(timeout: 5) {
            let token = try pairingToken(environment)
            for _ in 0..<8 where !field.isHittable { app.swipeUp() }
            XCTAssertTrue(field.isHittable)
            UIPasteboard.general.string = token
            defer { UIPasteboard.general.string = nil }
            field.tap()
            field.press(forDuration: 1)
            let paste = app.menuItems["粘贴"].firstMatch
            if paste.waitForExistence(timeout: 2) {
                paste.tap()
            } else {
                app.menuItems["Paste"].firstMatch.tap()
            }
            UIPasteboard.general.string = nil

            // SwiftUI can expose the enclosing form identifier on the button.
            let pair = app.buttons.matching(NSPredicate(
                format: "identifier == %@ OR label == %@", "servers.pairing.submit", "配对并连接"
            )).firstMatch
            for _ in 0..<5 where !pair.isHittable { app.swipeUp() }
            XCTAssertTrue(pair.isHittable && pair.isEnabled, "配对令牌粘贴后应可提交")
            pair.tap()
            let receipt = app.staticTexts.matching(NSPredicate(
                format: "identifier == %@ AND label == %@", "servers.pairing.message", "配对成功；设备令牌已保存"
            )).firstMatch
            XCTAssertTrue(receipt.waitForExistence(timeout: 40), "服务器 B 必须配对并保存设备令牌")
        }
        XCTAssertTrue(app.descendants(matching: .any)["servers.pairing.tokenState"].firstMatch.waitForExistence(timeout: 10))
        app.connectSavedHost()
        app.assertCurrentHostIsOnline(hostBName)

        app.openHost(hostAName)
        app.connectSavedHost()
        app.assertCurrentHostIsOnline(hostAName)

        app.openHost(hostBName)
        app.connectSavedHost()
        app.assertCurrentHostIsOnline(hostBName)
    }

    private func pairingToken(_ environment: [String: String]) throws -> String {
        let raw: String
        if let path = environment["PI_IOS_HOST_B_PAIRING_TOKEN_FILE"], !path.isEmpty {
            // 真实令牌不放进测试环境字典，避免它随 xcresult 持久化。
            raw = try String(contentsOfFile: path, encoding: .utf8)
        } else {
            raw = environment["PI_IOS_HOST_B_PAIRING_TOKEN"] ?? ""
        }
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            throw XCTSkip("Provide PI_IOS_HOST_B_PAIRING_TOKEN_FILE (or PI_IOS_HOST_B_PAIRING_TOKEN) for first pairing.")
        }
        return token
    }
}
