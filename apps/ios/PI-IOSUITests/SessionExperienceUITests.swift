import XCTest

final class SessionExperienceUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        app.launchEnvironment["PI_IOS_UI_FIXTURE_SCENARIO"] = "online-session-experience"
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.buttons["sidebar.session.S1"].waitForExistence(timeout: 8))
    }

    override func tearDownWithError() throws { app.terminate() }

    func testCompactComposerShowsOneLineHintAndKeepsMultilineInput() {
        app.buttons["sidebar.session.S1"].tap()
        let input = app.textFields["conversation.composer"]
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        XCTAssertEqual(input.placeholderValue, "输入任务…")
        let originalHeight = input.frame.height
        XCTAssertLessThanOrEqual(originalHeight, 44)
        XCTAssertFalse(app.buttons["conversation.enhancePrompt"].exists)
        XCTAssertFalse(app.buttons["composer.thinkingChip"].exists)
        input.tap()
        input.typeText("A long instruction that should wrap as the user keeps typing without changing the original content of their draft.")
        XCTAssertTrue((input.value as? String)?.hasSuffix("of their draft.") == true)
        XCTAssertGreaterThan(input.frame.height, originalHeight)
        app.buttons["composer.actions"].tap()
        XCTAssertTrue(app.buttons["添加图片"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["引用项目文件"].exists)
        XCTAssertTrue(app.buttons["优化提示词"].exists)
        XCTAssertTrue(app.buttons["设置任务预算"].exists)
    }

    func testFileReferencePreviewsTextAndInsertsOnlyTheRelativePath() {
        app.buttons["sidebar.session.S1"].tap()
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

    func testUsageAndOneShotBudgetPreserveTheDraft() {
        app.buttons["sidebar.session.S1"].tap()
        let input = app.textFields["conversation.composer"]
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        app.buttons["会话操作"].tap()
        let usage = app.buttons["任务用量"].firstMatch
        XCTAssertTrue(usage.waitForExistence(timeout: 3))
        usage.tap()
        XCTAssertTrue(app.navigationBars["任务用量"].waitForExistence(timeout: 3))
        let total = app.descendants(matching: .any)["usage.turnTotal"].firstMatch
        XCTAssertTrue(total.waitForExistence(timeout: 3))
        XCTAssertEqual(total.value as? String, "25 Token")
        app.navigationBars["任务用量"].buttons["完成"].tap()
        input.tap()
        input.typeText("Keep my draft")
        app.buttons["composer.actions"].tap()
        app.buttons["设置任务预算"].tap()
        let requests = app.textFields["budget.requests"]
        XCTAssertTrue(requests.waitForExistence(timeout: 3))
        requests.tap()
        requests.typeText("3")
        app.navigationBars["下次发送预算"].buttons["应用"].tap()
        let chip = app.buttons["composer.pendingBudget"]
        XCTAssertTrue(waitForLabel(chip, containing: "3 次请求"))
        XCTAssertEqual(input.value as? String, "Keep my draft")
        chip.tap()
        app.buttons["移除预算"].tap()
        XCTAssertTrue(chip.waitForNonExistence(timeout: 4))
        XCTAssertEqual(input.value as? String, "Keep my draft")
    }

    func testEnhancementPreviewsAndCanReplaceTheDraftWithoutSending() {
        app.buttons["sidebar.session.S1"].tap()
        let input = app.textFields["conversation.composer"]
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        let actions = app.buttons["composer.actions"]
        let enhance = app.buttons["优化提示词"]
        XCTAssertFalse(enhance.exists)
        input.tap()
        input.typeText("Keep the API unchanged")
        actions.tap()
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in enhance.isEnabled }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [enabled], timeout: 5), .completed)
        XCTAssertGreaterThanOrEqual(enhance.frame.width, 44)
        XCTAssertLessThan(actions.frame.midX, app.buttons["conversation.send"].frame.midX)
        enhance.tap()
        let preview = app.staticTexts["conversation.enhancedDraft"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertEqual(preview.label, "请明确完成这项任务：Keep the API unchanged")
        app.buttons["conversation.keepOriginalDraft"].tap()
        XCTAssertTrue(input.waitForExistence(timeout: 4))
        XCTAssertEqual(input.value as? String, "Keep the API unchanged")
        actions.tap()
        enhance.tap()
        let replace = app.buttons["conversation.applyEnhancedDraft"]
        XCTAssertTrue(replace.waitForExistence(timeout: 5))
        replace.tap()
        XCTAssertTrue(input.waitForExistence(timeout: 4))
        XCTAssertEqual(input.value as? String, "请明确完成这项任务：Keep the API unchanged")
        XCTAssertFalse(app.staticTexts["请明确完成这项任务：Keep the API unchanged"].exists, "增强不得新增聊天消息")
    }

    func testProjectRowNavigatesWhileTheSessionIsStillLoading() {
        app.buttons["sidebar.root.projects"].tap()
        XCTAssertTrue(app.buttons["sidebar.close"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.navigationBars["项目"].waitForExistence(timeout: 5))
        app.buttons["projects.row.P1"].tap()
        let target = app.buttons["projectDetail.session.S1"]
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        target.tap()
        XCTAssertTrue(app.navigationBars["Alpha One"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.descendants(matching: .any)["conversation.sessionOpening"].firstMatch.exists)
        XCTAssertTrue(app.textFields["conversation.composer"].waitForExistence(timeout: 8))
    }

    func testNewSessionUsesChosenDefaultsWithoutChangingAnExistingSession() {
        app.buttons["sidebar.root.settings"].tap()
        let preferences = app.buttons["settings.preferences"]
        XCTAssertTrue(preferences.waitForExistence(timeout: 5))
        preferences.tap()
        app.buttons["preferences.sessionDefaults"].tap()
        XCTAssertTrue(app.navigationBars["会话默认设置"].waitForExistence(timeout: 5))
        app.buttons["sessionDefaults.model.prv_beta.beta-basic"].tap()
        let automatic = app.buttons["sessionDefaults.permission.auto"]
        for _ in 0..<3 where !automatic.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(automatic.isEnabled)
        automatic.tap()
        app.navigationBars["会话默认设置"].buttons.firstMatch.tap()
        app.navigationBars["本机偏好"].buttons.firstMatch.tap()
        app.buttons["打开侧边栏"].tap()
        app.buttons["sidebar.session.S1"].tap()
        let input = app.textFields["conversation.composer"]
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        let modelChip = app.buttons["composer.modelChip"]
        XCTAssertTrue(waitForLabel(modelChip, containing: "Alpha Pro"))
        app.buttons["打开侧边栏"].tap()
        app.buttons["sidebar.newSession"].tap()
        XCTAssertTrue(app.navigationBars["新会话"].waitForExistence(timeout: 5))
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        XCTAssertTrue(waitForLabel(modelChip, containing: "Beta Basic"))
        modelChip.tap()
        let automaticMode = app.buttons["conversation.config.permission.auto"]
        XCTAssertTrue(automaticMode.waitForExistence(timeout: 5))
        XCTAssertTrue(automaticMode.isSelected)
    }

    private func waitForLabel(_ element: XCUIElement, containing text: String) -> Bool {
        let expected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            element.exists && element.label.contains(text)
        }, object: nil)
        return XCTWaiter.wait(for: [expected], timeout: 5) == .completed
    }
}
