import XCTest

/// Pi 的 compaction 记录必须在会话时间线里可见，并以默认折叠的摘要卡展示，
/// 不能被工具分组吞掉。
final class CompactionTimelineUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        app.launchEnvironment["PI_IOS_UI_FIXTURE_SCENARIO"] = "online-compaction"
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.buttons["sidebar.session.S1"].waitForExistence(timeout: 8))
        app.buttons["sidebar.session.S1"].tap()
        XCTAssertTrue(app.buttons["sidebar.close"].waitForNonExistence(timeout: 5))
    }

    override func tearDownWithError() throws {
        app.terminate()
    }

    func testCompactionCardStartsCollapsedAndShowsSummaryOnDemand() {
        let toggle = app.descendants(matching: .any)["compaction.compaction_1.toggle"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 8), "压缩记录不能被历史投影过滤掉")
        XCTAssertEqual(toggle.value as? String, "collapsed", "摘要卡默认必须折叠")
        XCTAssertEqual(app.staticTexts["compaction.compaction_1.title"].label, "上下文已压缩")
        XCTAssertEqual(app.staticTexts["compaction.compaction_1.tokens"].label, "压缩前 48K tokens")
        let body = app.descendants(matching: .any)["compaction.compaction_1.body"]
        XCTAssertFalse(body.exists)

        toggle.tap()
        XCTAssertTrue(body.waitForExistence(timeout: 2), "展开后应显示完整摘要")
        XCTAssertTrue(body.staticTexts["保留摘要"].exists)
        XCTAssertTrue(body.staticTexts["目标：分析日志"].exists)
        XCTAssertTrue(body.staticTexts["下一步：检查错误"].exists)
        XCTAssertEqual(toggle.value as? String, "expanded")

        toggle.tap()
        XCTAssertTrue(body.waitForNonExistence(timeout: 2), "再次点击应收回摘要")
        XCTAssertEqual(toggle.value as? String, "collapsed")
    }
}
