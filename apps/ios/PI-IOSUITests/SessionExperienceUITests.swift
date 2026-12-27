import XCTest

final class PersistentRecoveryUITests: XCTestCase {
    func testRecoveryRequiresConfirmationAndKeepsDraft() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchFixture("online-persistent-recovery")
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["workstation.session.S1"].waitForExistence(timeout: 8))
        app.openSession("S1", fromConversation: false)
        let resume = app.buttons["persistent.resume"]
        XCTAssertTrue(resume.waitForExistence(timeout: 8))
        let input = app.textFields["conversation.composer"]
        input.tap()
        input.typeText("Already checked")
        resume.tap()
        let confirm = app.buttons["已核对，准备恢复"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons["composer.persistent"].value as? String, "关")
        confirm.tap()
        let cancel = app.buttons["取消恢复"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 4))
        XCTAssertEqual(input.value as? String, "Already checked")
        cancel.tap()
        XCTAssertTrue(resume.waitForExistence(timeout: 4))
        XCTAssertEqual(app.buttons["composer.persistent"].value as? String, "关")
        XCTAssertEqual(input.value as? String, "Already checked")
    }
}

final class SessionExperienceUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        app.launchFixture("online-session-experience")
        XCTAssertTrue(app.buttons["workstation.session.S1"].waitForExistence(timeout: 8))
    }

    override func tearDownWithError() throws { app.terminate() }

    func testPersistentToggleAndSettingsPreserveDraft() {
        let input = openComposer()
        let toggle = app.buttons["composer.persistent"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 4))
        XCTAssertEqual(toggle.value as? String, "关")
        input.tap()
        input.typeText("Check results")
        toggle.tap()
        let options = app.buttons["persistent.options"]
        XCTAssertTrue(options.waitForExistence(timeout: 3))
        options.tap()
        let settings = app.navigationBars["持续执行"]
        XCTAssertTrue(settings.waitForExistence(timeout: 4))
        XCTAssertTrue(app.switches["独立审查结果"].firstMatch.exists)
        settings.buttons["启用"].tap()
        XCTAssertTrue(settings.waitForNonExistence(timeout: 4))
        XCTAssertEqual(toggle.value as? String, "开")
        XCTAssertEqual(input.value as? String, "Check results")
        toggle.tap()
        XCTAssertTrue(options.waitForNonExistence(timeout: 3))
        XCTAssertEqual(input.value as? String, "Check results")
    }

    func testCompactComposerExpandsAndPreservesDraftThroughUsageAndBudgetChanges() {
        let input = openComposer()
        XCTAssertEqual(input.placeholderValue, "输入任务…")
        let originalHeight = input.frame.height
        XCTAssertLessThanOrEqual(originalHeight, 44)
        XCTAssertFalse(app.buttons["conversation.voiceInput"].exists, "已移除内置语音输入按钮")
        XCTAssertFalse(app.buttons["conversation.enhancePrompt"].exists, "空草稿时提示词增强按钮不占位")
        XCTAssertFalse(app.buttons["composer.thinkingChip"].exists)
        app.buttons["会话操作"].tap()
        let usage = app.buttons["任务用量"].firstMatch
        XCTAssertTrue(usage.waitForExistence(timeout: 3))
        usage.tap()
        XCTAssertTrue(app.navigationBars["任务用量"].waitForExistence(timeout: 3))
        let total = app.descendants(matching: .any)["usage.turnTotal"].firstMatch
        XCTAssertTrue(total.waitForExistence(timeout: 3))
        XCTAssertEqual(total.value as? String, "25 Token")
        app.buttons["usage.activity"].tap()
        XCTAssertTrue(app.navigationBars["Token 活动"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["暂无统计数据"].exists)
        app.navigationBars["Token 活动"].buttons.firstMatch.tap()
        app.navigationBars["任务用量"].buttons["完成"].tap()

        let draft = "A long instruction that should wrap as the user keeps typing without changing the original content of their draft."
        input.tap()
        input.typeText(draft)
        XCTAssertEqual(input.value as? String, draft)
        XCTAssertGreaterThan(input.frame.height, originalHeight)
        app.buttons["composer.actions"].tap()
        XCTAssertTrue(app.buttons["添加图片"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["引用项目文件"].exists)
        XCTAssertTrue(app.buttons["设置任务预算"].exists)
        app.buttons["设置任务预算"].tap()
        let requests = app.textFields["budget.requests"]
        XCTAssertTrue(requests.waitForExistence(timeout: 3))
        requests.tap()
        requests.typeText("3")
        app.navigationBars["下次发送预算"].buttons["应用"].tap()
        let chip = app.buttons["composer.pendingBudget"]
        XCTAssertTrue(waitForLabel(chip, containing: "3 次请求"))
        XCTAssertEqual(input.value as? String, draft)
        chip.tap()
        app.buttons["移除预算"].tap()
        XCTAssertTrue(chip.waitForNonExistence(timeout: 4))
        XCTAssertEqual(input.value as? String, draft)
    }

    func testOpeningProjectSessionShowsLoadingThenPreviewsAndInsertsRelativeFilePath() {
        app.showRoot("项目")
        XCTAssertTrue(app.navigationBars["项目"].waitForExistence(timeout: 5))
        app.buttons["projects.row.P1"].tap()
        let target = app.buttons["projectDetail.session.S1"]
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        target.tap()
        XCTAssertTrue(app.navigationBars["Alpha One"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["conversation.sessionOpening"].firstMatch.exists)

        let input = app.textFields["conversation.composer"]
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        input.tap()
        input.typeText("Read @main")
        let suggestion = app.buttons["composer.previewFile"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 4))
        XCTAssertTrue(suggestion.label.contains("src/main.ts"))
        suggestion.tap()
        XCTAssertTrue(app.staticTexts["fixture_main();"].waitForExistence(timeout: 4))
        app.buttons["composer.insertFile"].tap()
        XCTAssertTrue(input.waitForExistence(timeout: 3))
        XCTAssertEqual(input.value as? String, "Read \"./src/main.ts\" ")
        XCTAssertFalse(suggestion.exists)
    }

    func testEnhancementPreviewsAndCanReplaceTheDraftWithoutSending() {
        let input = openComposer()
        let enhance = app.buttons["conversation.enhancePrompt"]
        XCTAssertFalse(app.buttons["conversation.voiceInput"].exists, "已移除内置语音输入按钮")
        XCTAssertFalse(enhance.exists)
        input.tap()
        input.typeText("Keep the API unchanged")
        XCTAssertTrue(enhance.waitForExistence(timeout: 5), "输入文字后发送键左侧切换为提示词强化")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in enhance.isEnabled }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed)
        XCTAssertLessThan(enhance.frame.midX, app.buttons["conversation.send"].frame.midX)
        enhance.tap()
        let preview = app.staticTexts["conversation.enhancedDraft"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertEqual(preview.label, "请明确完成这项任务：Keep the API unchanged")
        app.buttons["conversation.keepOriginalDraft"].tap()
        XCTAssertTrue(input.waitForExistence(timeout: 4))
        XCTAssertEqual(input.value as? String, "Keep the API unchanged")
        enhance.tap()
        let replace = app.buttons["conversation.applyEnhancedDraft"]
        XCTAssertTrue(replace.waitForExistence(timeout: 5))
        replace.tap()
        XCTAssertTrue(input.waitForExistence(timeout: 4))
        XCTAssertEqual(input.value as? String, "请明确完成这项任务：Keep the API unchanged")
        XCTAssertFalse(app.staticTexts["请明确完成这项任务：Keep the API unchanged"].exists, "增强不得新增聊天消息")
    }

    func testNewSessionUsesChosenDefaultsWithoutChangingAnExistingSession() {
        app.showRoot("设置")
        let sessionDefaults = app.buttons["settings.sessionDefaults"]
        XCTAssertTrue(sessionDefaults.waitForExistence(timeout: 5))
        sessionDefaults.tap()
        XCTAssertTrue(app.navigationBars["会话默认设置"].waitForExistence(timeout: 5))
        app.buttons["sessionDefaults.model.prv_beta.beta-basic"].tap()
        let automatic = app.buttons["sessionDefaults.permission.auto"]
        for _ in 0..<3 where !automatic.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(automatic.isEnabled)
        automatic.tap()
        app.navigationBars["会话默认设置"].buttons.firstMatch.tap()
        app.showRoot("工作台")
        let input = openComposer()
        let modelChip = app.buttons["composer.modelChip"]
        XCTAssertTrue(waitForLabel(modelChip, containing: "Alpha Pro"))
        app.goBack()
        let newButton = app.buttons["workstation.newSession"]
        XCTAssertTrue(newButton.waitForExistence(timeout: 5))
        newButton.tap()
        XCTAssertTrue(app.navigationBars["新会话"].waitForExistence(timeout: 5))
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        XCTAssertTrue(waitForLabel(modelChip, containing: "Beta Basic"))
        modelChip.tap()
        let automaticMode = app.buttons["conversation.config.permission.auto"]
        XCTAssertTrue(automaticMode.waitForExistence(timeout: 5))
        XCTAssertTrue(automaticMode.isSelected)
    }

    private func openComposer() -> XCUIElement {
        app.openSession("S1", fromConversation: false)
        let input = app.textFields["conversation.composer"]
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        return input
    }

    private func waitForLabel(_ element: XCUIElement, containing text: String) -> Bool {
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            element.exists && element.label.contains(text)
        }, object: nil)
        return XCTWaiter.wait(for: [expected], timeout: 5) == .completed
    }
}
