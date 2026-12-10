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

        XCTAssertNotEqual(hostAName, hostBName, "必须指定两条不同的服务器记录")
        app.openServerList()
        let retainedRow = app.serverRows(named: hostAName).firstMatch
        XCTAssertTrue(retainedRow.waitForExistence(timeout: 10), "先确认服务器 A 存在")
        app.openHost(hostBName)

        let delete = app.buttons["servers.delete"].firstMatch
        for _ in 0..<8 where !delete.isHittable { app.swipeUp() }
        XCTAssertTrue(delete.isHittable)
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
        app.alerts.firstMatch.buttons["删除"].firstMatch.tap()

        XCTAssertTrue(app.buttons["servers.addServer"].firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(app.serverRows(named: hostBName).firstMatch.waitForNonExistence(timeout: 10))
        XCTAssertTrue(retainedRow.waitForExistence(timeout: 10))

        // A 与 B 可以共用 SSH 凭证；删除 B 后不仅要保留 A 的行，还要能用 A 的令牌连上。
        app.openHost(hostAName)
        app.connectSavedHost()
        app.assertCurrentHostIsOnline(hostAName)
    }
}
