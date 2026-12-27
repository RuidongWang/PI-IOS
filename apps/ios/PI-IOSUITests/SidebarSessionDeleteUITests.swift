import XCTest

final class SidebarSessionDeleteUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    override func tearDownWithError() throws {
        app.terminate()
    }

    func testLongPressDeleteRequiresConfirmationAtBothTextSizesAndRemovesSession() {
        app.launchFixture("online-two-sessions")
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.swipeLeft()
        XCTAssertFalse(app.navigationBars["会话操作"].exists)
        XCTAssertFalse(alert.exists)
        // A horizontal swipe on the row button can open its conversation on iOS 27.
        if app.navigationBars["Fixture S1 Alpha"].exists { app.goBack() }
        XCTAssertTrue(row.waitForExistence(timeout: 5))

        checkCancellingDeletionKeepsSession()
        openSessionActions()
        deleteButton.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["删除"].firstMatch.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["会话已删除"].waitForExistence(timeout: 3))

        app.terminate()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let group = app.buttons["workstation.project.fixture-online-project"]
        XCTAssertTrue(group.waitForExistence(timeout: 8))
        XCTAssertGreaterThan(group.frame.width, 330)
        checkCancellingDeletionKeepsSession()
    }

    private var alert: XCUIElement { app.alerts["删除「Fixture S1 Alpha」？"] }

    private func checkCancellingDeletionKeepsSession() {
        openSessionActions()
        deleteButton.tap()
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        XCTAssertTrue(row.exists)
    }

    func testLongPressPinnedSessionCanArchiveIt() {
        app.launchFixture("online-two-sessions")
        openSessionActions()
        let pin = app.buttons["workstation.pin.S1"]
        XCTAssertTrue(pin.waitForExistence(timeout: 8))
        pin.tap()
        XCTAssertTrue(pin.waitForNonExistence(timeout: 4))
        openSessionActions()
        archiveButton.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        app.showRoot("项目")
        let project = app.buttons["projects.row.fixture-online-project"]
        XCTAssertTrue(project.waitForExistence(timeout: 5))
        project.tap()
        XCTAssertTrue(app.buttons["projectDetail.restoreSession.S1"].waitForExistence(timeout: 5))
    }

    private var row: XCUIElement { app.buttons["workstation.session.S1"] }
    private var moreButton: XCUIElement { app.buttons["workstation.session.S1.more"] }
    private var archiveButton: XCUIElement { app.buttons["workstation.archive.S1"] }
    private var deleteButton: XCUIElement { app.buttons["workstation.delete.S1"] }

    private func openSessionActions() {
        XCTAssertTrue(moreButton.waitForExistence(timeout: 8))
        moreButton.tap()
        XCTAssertTrue(app.navigationBars["会话操作"].waitForExistence(timeout: 5))
        XCTAssertTrue(archiveButton.exists)
        XCTAssertTrue(deleteButton.exists)
    }
}
