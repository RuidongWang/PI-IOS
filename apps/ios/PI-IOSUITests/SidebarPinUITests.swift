import XCTest

/// 置顶顺序必须在未打开任何会话的初始活动顺序下验证。
/// 主回归的 SID-01 已打开 S1，会改变后续活动排序，因此这里保持独立夹具启动。
final class SidebarPinUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        app.launchFixture("online-two-sessions")
        XCTAssertTrue(app.buttons["workstation.project.fixture-online-project"].waitForExistence(timeout: 8))
        assertOrder("S2", before: "S1")
    }

    override func tearDownWithError() throws {
        app.terminate()
    }

    func testPinOrderCanBeRearrangedAndUnpinningRestoresActivityOrder() {
        changePin("S1", expecting: "置顶会话")
        assertOrder("S1", before: "S2")

        changePin("S2", expecting: "置顶会话")
        assertOrder("S1", before: "S2")

        openActions("S1")
        let moveDown = app.buttons["workstation.moveDown.S1"]
        XCTAssertTrue(moveDown.waitForExistence(timeout: 5))
        moveDown.tap()
        XCTAssertTrue(moveDown.waitForNonExistence(timeout: 4))
        assertOrder("S2", before: "S1")

        openActions("S1")
        let moveUp = app.buttons["workstation.moveUp.S1"]
        XCTAssertTrue(moveUp.waitForExistence(timeout: 5))
        moveUp.tap()
        XCTAssertTrue(moveUp.waitForNonExistence(timeout: 4))
        assertOrder("S1", before: "S2")

        changePin("S1", expecting: "取消置顶")
        assertOrder("S2", before: "S1")
        changePin("S2", expecting: "取消置顶")
        assertOrder("S2", before: "S1")
    }

    private func row(_ id: String) -> XCUIElement { app.buttons["workstation.session.\(id)"] }
    private func openActions(_ id: String) {
        let more = app.buttons["workstation.session.\(id).more"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        XCTAssertTrue(app.navigationBars["会话操作"].waitForExistence(timeout: 4))
    }

    private func changePin(_ id: String, expecting title: String) {
        let action = app.buttons["workstation.pin.\(id)"]
        XCTAssertFalse(action.exists)
        openActions(id)
        XCTAssertTrue(action.waitForExistence(timeout: 4))
        XCTAssertEqual(action.label, title)
        action.tap()
        XCTAssertTrue(action.waitForNonExistence(timeout: 4))
    }

    private func assertOrder(_ first: String, before second: String, file: StaticString = #filePath, line: UInt = #line) {
        let upper = row(first)
        let lower = row(second)
        XCTAssertTrue(upper.exists, file: file, line: line)
        XCTAssertTrue(lower.exists, file: file, line: line)
        XCTAssertLessThan(upper.frame.midY, lower.frame.midY, "Expected \(first) above \(second)", file: file, line: line)
    }
}
