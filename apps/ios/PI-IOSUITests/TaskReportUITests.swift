import XCTest

final class TaskReportUITests: XCTestCase {
    func testPendingTaskOpensDecisionDirectlyAndSessionGrantRequiresConfirmation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["PI_IOS_UI_FIXTURE_SCENARIO"] = "task-center-approval"
        app.launch()
        defer { app.terminate() }
        let center = app.buttons["sidebar.tasks"]
        XCTAssertTrue(center.waitForExistence(timeout: 8))
        XCTAssertTrue(center.label.contains("1 项待处理"))
        center.tap()
        let row = app.buttons["tasks.turn.turn-pending-approval"]
        XCTAssertTrue(row.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["刷新任务"].exists)
        row.tap()
        let prefix = "conversation.approval.approval-bash-1."
        let deny = app.buttons[prefix + "deny"]
        XCTAssertTrue(deny.waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["任务报告"].exists)
        XCTAssertFalse(app.staticTexts["等待工具审批"].exists)
        XCTAssertFalse(app.buttons["本会话允许"].exists)
        XCTAssertTrue(app.staticTexts["$ echo test"].exists)
        XCTAssertTrue(deny.isHittable && app.buttons[prefix + "allowOnce"].isHittable)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "approval"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons[prefix + "more"].tap()
        app.buttons["本会话允许"].tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 4))
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "同名工具")).firstMatch.exists)
        alert.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(deny.isHittable)
    }

    func testLongReportKeepsDecisionBarVisibleWhenExpandingFiles() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["PI_IOS_UI_FIXTURE_SCENARIO"] = "task-report-long"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["sidebar.tasks"].waitForExistence(timeout: 8))
        app.buttons["sidebar.tasks"].tap()
        app.buttons["tasks.turn.long-result"].tap()
        XCTAssertTrue(app.staticTexts["src/file-3.swift"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["src/file-4.swift"].exists)
        XCTAssertEqual(app.descendants(matching: .any)["tasks.verification"].firstMatch.label, "测试失败 · 1 项")
        let accept = app.buttons["tasks.accept"]
        let more = app.buttons["tasks.expandFiles"]
        XCTAssertTrue(accept.isHittable)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "report"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        if !more.isHittable { app.swipeUp() }
        more.tap()
        XCTAssertTrue(app.staticTexts["src/file-4.swift"].exists)
        app.swipeUp()
        XCTAssertTrue(accept.isHittable)
        app.buttons["tasks.continue"].tap()
        XCTAssertTrue(app.navigationBars["Fixture S1 Alpha"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["继续修改 · 接在最新消息后"].exists)
    }

    func testOfflineReportsOpenExactRoundWithoutEnablingActions() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["PI_IOS_UI_FIXTURE_SCENARIO"] = "task-report-history"
        app.launchEnvironment["PI_IOS_UI_FIXTURE_ROOT"] = "projects"
        app.launchEnvironment["PI_IOS_UI_FIXTURE_SIDEBAR"] = "0"
        app.launch()
        defer { app.terminate() }
        let entry = app.buttons["tasks.center"]
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        entry.tap()
        for (round, file, other, outcome) in [("first", "before.ts", "after.ts", "测试失败"), ("second", "after.ts", "before.ts", "测试通过")] {
            let row = app.buttons["tasks.turn.\(round)"]
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            row.tap()
            XCTAssertTrue(app.staticTexts[file].waitForExistence(timeout: 5))
            XCTAssertFalse(app.staticTexts[other].exists)
            let verification = app.descendants(matching: .any)["tasks.verification"].firstMatch
            XCTAssertTrue(verification.waitForExistence(timeout: 3))
            XCTAssertTrue(verification.label.contains(outcome), verification.label)
            XCTAssertFalse(app.buttons["tasks.accept"].exists)
            XCTAssertFalse(app.buttons["tasks.continue"].exists)
            app.navigationBars["任务报告"].buttons.firstMatch.tap()
        }
    }
}
