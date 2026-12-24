import XCTest

final class DirectConnectionUITests: XCTestCase {
    private let app = XCUIApplication()

    override func tearDownWithError() throws {
        app.terminate()
    }

    func testSavedDirectRouteAndInstallerShowMatchingTrustBeforeSSHOnlyChoice() {
        app.launchEnvironment["PI_IOS_INSTALL_FIXTURE_DIRECT"] = "confirm"
        openHost(scenario: "online-direct-ssh")
        let endpoint = anyElement("directConnection.endpoint")
        for _ in 0..<6 where !endpoint.isHittable { app.swipeUp() }
        XCTAssertTrue(endpoint.waitForExistence(timeout: 5))
        XCTAssertEqual(endpoint.value as? String, "wss://host.example:9443/v1/racp/ws")
        XCTAssertEqual(
            anyElement("directConnection.certificateSHA256").label,
            String(repeating: "a", count: 64)
        )
        XCTAssertEqual(anyElement("directConnection.hostId").label, "host_fixture_direct")
        XCTAssertTrue(anyElement("directConnection.activeRoute").label.contains("SSH"))
        XCTAssertTrue(anyElement("directConnection.retry").isEnabled)

        app.openFixtureInstaller()
        XCTAssertEqual(anyElement("installHost.directEndpoint").value as? String, "wss://host.example:9443/v1/racp/ws")
        let trustPin = anyElement("installHost.directTrustPin")
        XCTAssertTrue(trustPin.waitForExistence(timeout: 5))
        XCTAssertEqual(trustPin.label, String(repeating: "a", count: 64))
        XCTAssertEqual(anyElement("installHost.directTrustHostId").label, "host_fixture_direct")
        XCTAssertTrue(anyElement("installHost.directAuthorize").exists)
        anyElement("installHost.directSSHOnly").tap()
        XCTAssertTrue(anyElement("installHost.directTrustPin").waitForNonExistence(timeout: 3))
    }

    func testSelectingDirectPreferredFillsTheSavedSSHServerAddress() {
        openHost(scenario: "online-project-lifecycle")
        let mode = app.buttons["直连优先"].firstMatch
        for _ in 0..<6 where !mode.isHittable { app.swipeUp() }
        XCTAssertTrue(mode.isHittable)
        mode.tap()
        XCTAssertTrue(app.navigationBars["安装 PI-adaptor"].waitForExistence(timeout: 5))
        let endpoint = anyElement("installHost.directEndpoint")
        XCTAssertTrue(endpoint.waitForExistence(timeout: 5))
        XCTAssertEqual(endpoint.value as? String, "wss://fixture-lifecycle.invalid:9443/v1/racp/ws")
    }

    func testDirectFailureRequiresExplicitSSHOnlyCompletionAndKeepsDiagnostic() {
        app.launchEnvironment["PI_IOS_INSTALL_FIXTURE_DIRECT"] = "failed"
        openHost(scenario: "online-direct-ssh")
        app.openFixtureInstaller()
        XCTAssertTrue(anyElement("installHost.directError").waitForExistence(timeout: 5))
        XCTAssertTrue(anyElement("installHost.completeSSHOnly").exists)
        XCTAssertFalse(app.staticTexts["安装与设备验证完成"].exists)
        let retry = anyElement("installHost.start")
        for _ in 0..<6 where !retry.isHittable { app.swipeUp() }
        XCTAssertTrue(retry.isHittable)
        retry.tap()
        XCTAssertTrue(
            app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", "仅重试 Direct 首验，不重新配对")
            ).firstMatch.waitForExistence(timeout: 5),
            "重试只走 Direct 首验，不重新执行安装或配对"
        )
        anyElement("installHost.completeSSHOnly").tap()
        XCTAssertTrue(
            app.staticTexts.matching(
                NSPredicate(format: "label CONTAINS %@", "已明确选择仅使用 SSH")
            ).firstMatch.waitForExistence(timeout: 5)
        )
        XCTAssertTrue(anyElement("installHost.directError").exists)
    }

    private func openHost(scenario: String) {
        app.openFixtureHost("Fixture Lifecycle PI-adaptor", scenario: scenario)
    }

    private func anyElement(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any)[identifier].firstMatch
    }
}
