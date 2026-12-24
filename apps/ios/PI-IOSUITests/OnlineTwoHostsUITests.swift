import XCTest

final class OnlineTwoHostsUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        app.launchFixture("online-two-hosts")
        XCTAssertTrue(app.buttons["workstation.session.B-session"].waitForExistence(timeout: 8))
    }

    override func tearDownWithError() throws {
        app.terminate()
    }

    func testProjectSessionAndProviderContextFollowEachHost() {
        assertHost("B")
        app.buttons["workstation.session.B-session"].tap()
        XCTAssertTrue(app.navigationBars["PI-adaptor B Session"].waitForExistence(timeout: 5))
        assertModelGroup("PI-adaptor B Models", absent: "PI-adaptor A Models")

        app.goBack()
        switchHost(to: "A")
        assertHost("A")
        app.buttons["workstation.session.A-session"].tap()
        XCTAssertTrue(app.navigationBars["PI-adaptor A Session"].waitForExistence(timeout: 5))
        assertModelGroup("PI-adaptor A Models", absent: "PI-adaptor B Models")

        app.goBack()
        switchHost(to: "B")
        assertHost("B")
        XCTAssertFalse(app.buttons["workstation.session.A-session"].exists)
    }

    private func assertHost(_ suffix: String) {
        let project = app.buttons["workstation.project.\(suffix)-project"]
        XCTAssertTrue(project.waitForExistence(timeout: 8))
        XCTAssertTrue(project.label.contains("当前项目"))
        XCTAssertTrue(app.buttons["workstation.session.\(suffix)-session"].exists)
        let other = suffix == "A" ? "B" : "A"
        XCTAssertFalse(app.buttons["workstation.project.\(other)-project"].exists)
        XCTAssertFalse(app.buttons["workstation.session.\(other)-session"].exists)
    }

    private func assertModelGroup(_ expected: String, absent: String) {
        let chip = app.buttons["composer.modelChip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        chip.tap()
        XCTAssertTrue(app.navigationBars["会话配置"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[expected].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts[absent].exists)
        app.buttons["完成"].tap()
        XCTAssertTrue(app.navigationBars["会话配置"].waitForNonExistence(timeout: 5))
    }

    private func switchHost(to suffix: String) {
        let switcher = app.buttons["workstation.host"]
        XCTAssertTrue(switcher.waitForExistence(timeout: 5))
        switcher.tap()
        let host = app.buttons["Fixture Online PI-adaptor \(suffix)"]
        XCTAssertTrue(host.waitForExistence(timeout: 5))
        host.tap()
        XCTAssertTrue(app.buttons["workstation.session.\(suffix)-session"].waitForExistence(timeout: 8))
    }
}
