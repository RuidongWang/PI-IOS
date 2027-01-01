import XCTest

final class WorkspaceRoutineEditUITests: XCTestCase {
    private func openPausedRoutine() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["PI_IOS_UI_FIXTURE_ROOT"] = "workspace"
        app.launchArguments += ["-pi.appearance", "light"]
        app.launchFixture("bots-edit-routine")
        let management = app.buttons["管理"]
        XCTAssertTrue(management.waitForExistence(timeout: 7))
        management.tap()
        let routines = app.buttons["workspace.management.routines"]
        XCTAssertTrue(routines.waitForExistence(timeout: 5))
        routines.tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "项目日报")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let edit = app.buttons["workspace.routine.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        return app
    }

    func testRunNowConfirmationLeavesPausedScheduleAlone() {
        let app = openPausedRoutine()
        defer { app.terminate() }
        let immediate = app.buttons["workspace.routine.runNow"]
        XCTAssertTrue(immediate.waitForExistence(timeout: 4) && immediate.isHittable)
        XCTAssertTrue(app.buttons["workspace.routine.toggle"].exists)
        attachScreenshot("run-once-paused", of: app)
        immediate.tap()
        let confirm = app.buttons["workspace.routine.confirmRunNow"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "定时计划保持暂停")).firstMatch.exists)
        attachScreenshot("run-once-confirm", of: app)
        app.buttons["pi.confirmSheet.cancel"].tap()
        XCTAssertTrue(confirm.waitForNonExistence(timeout: 4))
        XCTAssertTrue(immediate.isEnabled)
        XCTAssertTrue(app.buttons["workspace.routine.toggle"].exists)
    }

    func testPausedPlanEditShowsSavedValuesAndRequiresConfirmation() {
        let app = openPausedRoutine()
        defer { app.terminate() }
        let edit = app.buttons["workspace.routine.edit"]
        edit.tap()
        let name = app.textFields["workspace.routine.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "项目日报")
        let goal = app.textFields["workspace.goal"].firstMatch
        XCTAssertTrue(goal.waitForExistence(timeout: 3))
        XCTAssertEqual(goal.value as? String, "检查项目变更")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "开发助手")).firstMatch.exists)
        let save = app.buttons["workspace.routine.save"]
        XCTAssertFalse(save.isEnabled)
        attachScreenshot("routine-edit-top", of: app)

        let repeatPicker = app.buttons["workspace.routine.schedule"]
        for _ in 0..<3 where !repeatPicker.isHittable { app.swipeUp() }
        XCTAssertTrue(repeatPicker.isHittable)
        repeatPicker.tap()
        app.buttons["固定间隔"].tap()
        let intervalPicker = app.buttons["workspace.routine.interval"]
        for _ in 0..<2 where !intervalPicker.isHittable { app.swipeUp() }
        intervalPicker.tap()
        app.buttons["自定义"].tap()
        let custom = app.textFields["workspace.routine.customMinutes"]
        XCTAssertTrue(custom.waitForExistence(timeout: 3))
        custom.tap()
        custom.typeText("5")
        XCTAssertEqual(custom.value as? String, "5")
        XCTAssertFalse(save.isEnabled)
        custom.typeText("0")
        XCTAssertEqual(custom.value as? String, "50")
        XCTAssertTrue(save.isEnabled)
        attachScreenshot("routine-edit-interval", of: app)

        app.staticTexts["间隔（至少 15 分钟）"].tap()
        for _ in 0..<2 where !repeatPicker.isHittable { app.swipeDown() }
        repeatPicker.tap()
        app.buttons["每周"].tap()
        XCTAssertTrue(save.isEnabled)
        attachScreenshot("routine-edit-weekly", of: app)

        let policy = app.buttons["workspace.composer.toolPolicy"]
        for _ in 0..<4 where !policy.isHittable { app.swipeUp() }
        XCTAssertTrue(policy.isHittable)
        policy.tap()
        app.buttons["完全权限"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["workspace.composer.fullAccessWarning"].firstMatch.waitForExistence(timeout: 4))
        attachScreenshot("routine-edit-permission", of: app)

        save.tap()
        let confirmSave = app.buttons["workspace.routine.confirmSave"]
        XCTAssertTrue(confirmSave.waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "保存后仍暂停")).firstMatch.exists)
        attachScreenshot("routine-edit-confirm", of: app)
        app.buttons["pi.confirmSheet.cancel"].tap()
        XCTAssertTrue(confirmSave.waitForNonExistence(timeout: 4))
        XCTAssertTrue(save.isEnabled)

        app.navigationBars["编辑例行任务"].buttons.firstMatch.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 4))
        edit.tap()
        XCTAssertTrue(name.waitForExistence(timeout: 4))
        XCTAssertFalse(save.isEnabled)
        let criteria = app.textFields["workspace.criteria"].firstMatch
        for _ in 0..<2 where !criteria.isHittable { app.swipeUp() }
        XCTAssertEqual(goal.value as? String, "检查项目变更")
        XCTAssertEqual(criteria.value as? String, "contains:进度")
        goal.tap()
        goal.typeText(" ABC")
        XCTAssertTrue((goal.value as? String)?.contains("ABC") == true)
        XCTAssertTrue(save.isEnabled)
        criteria.tap()
        criteria.typeText(" XYZ")
        XCTAssertTrue((criteria.value as? String)?.contains("XYZ") == true)
        save.tap()
        XCTAssertTrue(confirmSave.waitForExistence(timeout: 4))
        app.buttons["pi.confirmSheet.cancel"].tap()
        XCTAssertTrue(confirmSave.waitForNonExistence(timeout: 4))
        XCTAssertTrue((criteria.value as? String)?.contains("XYZ") == true)
    }
}
