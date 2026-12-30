import XCTest

final class TaskReportUITests: XCTestCase {
    func testBotsManagementOpensUsageWithoutSessionHistory() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["PI_IOS_UI_FIXTURE_ROOT"] = "workspace"
        app.launchEnvironment["PI_IOS_UI_FIXTURE_COLOR_THEME"] = "cool"
        app.launchArguments += ["-pi.appearance", "light"]
        app.launchFixture("token-activity-bots-only")
        defer { app.terminate() }
        let management = app.buttons["管理"]
        XCTAssertTrue(management.waitForExistence(timeout: 6))
        management.tap()
        let entry = app.buttons["workspace.tokenActivity"]
        XCTAssertTrue(entry.waitForExistence(timeout: 4) && entry.isHittable)
        attachScreenshot("bots-management", of: app)
        entry.tap()
        let total = app.descendants(matching: .any)["tokens.total"].firstMatch
        XCTAssertTrue(total.waitForExistence(timeout: 5))
        XCTAssertEqual(total.value as? String, "1,234")
        XCTAssertEqual(app.descendants(matching: .any)["tokens.periodBots"].firstMatch.value as? String, "1,234")
        attachScreenshot("bots-only", of: app)
        app.goBack()
        XCTAssertTrue(entry.waitForExistence(timeout: 4))
    }

    func testBotsUsageIsIncludedOnceInOfflineCharts() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["PI_IOS_UI_FIXTURE_COLOR_THEME"] = "cool"
        app.launchArguments += ["-pi.appearance", "light"]
        app.launchFixture("token-activity-bots")
        defer { app.terminate() }
        app.buttons["tasks.center"].tap()
        app.buttons["tasks.tokenActivity"].tap()
        let bots = app.descendants(matching: .any)["tokens.periodBots"].firstMatch
        let period = app.descendants(matching: .any)["tokens.periodTotal"].firstMatch
        XCTAssertTrue(bots.waitForExistence(timeout: 6))
        XCTAssertEqual(bots.value as? String, "1,234")
        XCTAssertEqual(period.value as? String, "6,234 Token")
        let summary = app.descendants(matching: .any)["tokens.botsTotal"].firstMatch
        XCTAssertTrue(summary.label.contains("Bots"))
        XCTAssertEqual(summary.value as? String, "1,234")
        attachScreenshot("token-bots", of: app)
        app.buttons["每周"].tap()
        XCTAssertEqual(bots.value as? String, "1,234")
        app.buttons["累计总量"].tap()
        XCTAssertEqual(bots.value as? String, "1,234")
        let total = app.descendants(matching: .any)["tokens.total"].firstMatch
        XCTAssertEqual(period.value as? String, (total.value as? String ?? "") + " Token")
        attachScreenshot("token-bots-cumulative", of: app)
    }

    func testTokenActivityShowsDailyWeeklyAndCumulativeUsageOffline() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["PI_IOS_UI_FIXTURE_COLOR_THEME"] = "cool"
        app.launchArguments += ["-pi.appearance", "light"]
        app.launchFixture("token-activity")
        defer { app.terminate() }
        let center = app.buttons["tasks.center"]
        XCTAssertTrue(center.waitForExistence(timeout: 8))
        center.tap()
        let link = app.buttons["tasks.tokenActivity"]
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        attachScreenshot("token-entry", of: app)
        link.tap()
        let total = app.descendants(matching: .any)["tokens.total"].firstMatch
        XCTAssertTrue(total.waitForExistence(timeout: 5))
        let selected = app.descendants(matching: .any)["tokens.periodTotal"].firstMatch
        XCTAssertTrue(selected.waitForExistence(timeout: 5))
        attachScreenshot("token-day", of: app)
        XCTAssertEqual(selected.value as? String, "5,000 Token")
        if app.buttons["上一天"].isEnabled {
            app.buttons["上一天"].tap()
            XCTAssertEqual(selected.value as? String, "22,000 Token")
        }
        app.buttons["每周"].tap()
        XCTAssertTrue(app.buttons["上一周"].waitForExistence(timeout: 3))
        attachScreenshot("token-week", of: app)
        let date = app.staticTexts["tokens.period"]
        let week = date.label
        let trend = app.descendants(matching: .any)["tokens.trend"].firstMatch
        if app.buttons["上一周"].isEnabled {
            trend.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.65)).tap()
            XCTAssertNotEqual(date.label, week)
        }
        app.buttons["累计总量"].tap()
        XCTAssertTrue(app.buttons["上一天"].waitForExistence(timeout: 3))
        let overall = total.value as? String
        XCTAssertNotNil(overall)
        XCTAssertEqual(selected.value as? String, (overall ?? "") + " Token")
        attachScreenshot("token-cumulative", of: app)
        app.buttons["tokens.year"].tap()
        let priorYear = Calendar(identifier: .gregorian).component(.year, from: Date()) - 1
        app.buttons["\(String(priorYear)) 年"].firstMatch.tap()
        XCTAssertNotEqual(selected.value as? String, (overall ?? "") + " Token")
    }

    func testPendingTaskOpensDecisionDirectlyAndSessionGrantRequiresConfirmation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchFixture("task-center-approval")
        defer { app.terminate() }
        let center = app.buttons["tasks.center"]
        XCTAssertTrue(center.waitForExistence(timeout: 8))
        XCTAssertEqual(center.value as? String, "1 项待处理")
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
        attachScreenshot("approval", of: app)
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
        app.launchFixture("task-report-long")
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["tasks.center"].waitForExistence(timeout: 8))
        app.buttons["tasks.center"].tap()
        app.buttons["tasks.turn.long-result"].tap()
        XCTAssertTrue(app.staticTexts["src/file-3.swift"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.staticTexts["src/file-4.swift"].exists)
        XCTAssertEqual(app.descendants(matching: .any)["tasks.verification"].firstMatch.label, "测试失败 · 1 项")
        let accept = app.buttons["tasks.accept"]
        let more = app.buttons["tasks.expandFiles"]
        XCTAssertTrue(accept.isHittable)
        attachScreenshot("report", of: app)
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
        let app = XCUIApplication.launchProjectsFixture("task-report-history")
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
