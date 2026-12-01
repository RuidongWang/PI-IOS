import XCTest

final class HostDeletionIsolationUITests: XCTestCase {
    private var app: XCUIApplication!

    /// 门禁必须在 `launch()` 之前：应用启动会读取真实状态并自动连接已配对 host。
    override func setUpWithError() throws {
        continueAfterFailure = false
        guard ProcessInfo.processInfo.environment["PI_IOS_DELETE_HOST_B"] == "1" else {
            throw XCTSkip("Set PI_IOS_DELETE_HOST_B=1 for the real PI-adaptor deletion isolation run.")
        }
        app = XCUIApplication()
        app.launch()
    }

    func testDeletingHostBOnlyRemovesLocalRecord() throws {
        let hostAName = ProcessInfo.processInfo.environment["PI_IOS_HOST_A_NAME"] ?? "嗷嗷"
        let hostBName = ProcessInfo.processInfo.environment["PI_IOS_HOST_B_NAME"] ?? "QA PI-adaptor B"

        app.showRoot("设置")
        app.openHost(hostBName)

        let delete = app.buttons["servers.delete"].firstMatch.exists
            ? app.buttons["servers.delete"].firstMatch
            : app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "删除这台服务器")).firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 10))
        delete.tap()
        // quiet-v2 R7：标题说清对象，message 一行说清后果（不再有安抚性长段）。
        XCTAssertTrue(
            app.staticTexts
                .matching(NSPredicate(format: "label CONTAINS %@", "的本机记录？"))
                .firstMatch
                .waitForExistence(timeout: 5),
            "删除确认框标题必须说明只删除本机记录"
        )
        XCTAssertTrue(
            app.staticTexts
                .matching(NSPredicate(format: "label CONTAINS %@", "只清本机记录"))
                .firstMatch
                .waitForExistence(timeout: 5),
            "删除确认框必须一行写清后果"
        )
        app.buttons["删除"].firstMatch.tap()

        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 15))
        let deletedRow = app.buttons
            .matching(NSPredicate(format: "label CONTAINS %@", hostBName))
            .firstMatch
        XCTAssertTrue(deletedRow.waitForNonExistence(timeout: 10))
        XCTAssertTrue(
            app.buttons
                .matching(NSPredicate(format: "label CONTAINS %@", hostAName))
                .firstMatch
                .waitForExistence(timeout: 10)
        )
    }
}
