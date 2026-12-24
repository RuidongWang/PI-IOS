import XCTest

/// 置顶顺序必须在未打开任何会话的初始活动顺序下验证。
/// 主回归的 SID-01 已打开 S1，会改变后续活动排序，因此这里保持独立夹具启动。
final class SidebarPinUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        app.launchFixture("online-two-sessions")
        XCTAssertTrue(app.buttons["sidebar.project.fixture-online-project"].waitForExistence(timeout: 5))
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

        let handle = app.descendants(matching: .any)["sidebar.reorder.S1"].firstMatch
        XCTAssertTrue(handle.waitForExistence(timeout: 5))
        func dragS1(toHeight fraction: CGFloat) {
            let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let drop = row("S2").coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: fraction))
            start.press(forDuration: 0.8, thenDragTo: drop)
        }
        dragS1(toHeight: 0.8)
        assertOrder("S2", before: "S1")
        XCTAssertFalse(app.navigationBars["会话操作"].exists)

        // Restore insertion order first so unpinning S1 must visibly change the order.
        dragS1(toHeight: 0.2)
        assertOrder("S1", before: "S2")
        changePin("S1", expecting: "取消置顶")
        assertOrder("S2", before: "S1")
        changePin("S2", expecting: "取消置顶")
        assertOrder("S2", before: "S1")
    }

    private func row(_ id: String) -> XCUIElement { app.buttons["sidebar.session.\(id)"] }
    private func changePin(_ id: String, expecting title: String) {
        let action = app.buttons["sidebar.pin.\(id)"]
        XCTAssertFalse(action.exists)
        row(id).press(forDuration: 0.8)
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
