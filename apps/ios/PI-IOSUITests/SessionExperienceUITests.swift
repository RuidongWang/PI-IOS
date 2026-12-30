import XCTest

final class PersistentRecoveryUITests: XCTestCase {
    func testRunningTaskUsesOneStatusBarAndSingleLineModelChoices() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchFixture("online-persistent-running")
        defer { app.terminate() }
        app.openSession("S1", fromConversation: false)
        let edit = app.buttons["persistent.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["persistent.pause"].isHittable)
        XCTAssertFalse(app.buttons["composer.persistent"].exists)
        XCTAssertTrue(app.buttons["composer.modelChip"].exists)
        edit.tap()
        let planner = app.buttons["persistent.plannerModel"]
        XCTAssertTrue(planner.waitForExistence(timeout: 4))
        XCTAssertEqual(planner.value as? String, "自动规划")
        let initialHeight = planner.frame.height
        let review = app.switches["独立审查结果"].firstMatch
        let reviewY = review.frame.minY
        planner.tap()
        let model = "Project Planner · Extended Context 2026-12"
        let option = app.buttons[model].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 3))
        option.tap()
        XCTAssertEqual(planner.value as? String, model)
        XCTAssertEqual(planner.frame.height, initialHeight, accuracy: 1)
        XCTAssertEqual(review.frame.minY, reviewY, accuracy: 1)
        XCTAssertLessThanOrEqual(planner.frame.maxY, review.frame.minY + 1)
        XCTAssertTrue(app.buttons["persistent.preview"].isEnabled)
    }

    func testPersistentEditComparesOriginalAndKeepsDraftOnCancel() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchFixture("online-persistent-recovery")
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["workstation.session.S1"].waitForExistence(timeout: 8))
        app.openSession("S1", fromConversation: false)
        let edit = app.buttons["persistent.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        let input = app.textFields["conversation.composer"]
        input.tap()
        input.typeText("Unchecked draft")
        edit.tap()
        let preview = app.buttons["persistent.preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 4))
        XCTAssertFalse(preview.isEnabled)
        app.buttons["persistent.original"].tap()
        XCTAssertTrue(app.staticTexts["首次构建要求"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["构建成功"].exists)
        app.navigationBars["原始内容"].buttons.element(boundBy: 0).tap()
        let goal = app.textFields["persistent.goal"]
        XCTAssertTrue(goal.waitForExistence(timeout: 4))
        XCTAssertEqual(goal.value as? String, "核对构建结果")
        goal.tap()
        goal.typeText("123")
        let editedGoal = goal.value as? String ?? ""
        XCTAssertTrue(editedGoal.contains("123"), editedGoal)
        let criteria = app.textFields["persistent.criteria"]
        XCTAssertEqual(criteria.value as? String, "核对测试记录")
        criteria.tap()
        criteria.typeText("456")
        let editedCriteria = criteria.value as? String ?? ""
        XCTAssertTrue(editedCriteria.contains("456"), editedCriteria)
        preview.tap()
        XCTAssertTrue(app.buttons["persistent.apply"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["核对构建结果"].exists)
        XCTAssertTrue(app.staticTexts[editedGoal].exists, app.staticTexts.debugDescription)
        XCTAssertTrue(app.staticTexts["核对测试记录"].exists)
        XCTAssertTrue(app.staticTexts[editedCriteria].exists, app.staticTexts.debugDescription)
        XCTAssertFalse(app.staticTexts["规划模型"].exists)
        app.navigationBars["核对变更"].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(goal.waitForExistence(timeout: 4))
        XCTAssertEqual(goal.value as? String, editedGoal)
        app.navigationBars["编辑持续任务"].buttons["取消"].tap()
        XCTAssertTrue(preview.waitForNonExistence(timeout: 4))
        XCTAssertEqual(input.value as? String, "Unchecked draft")
        XCTAssertTrue(app.buttons["persistent.resume"].exists)
    }

    func testNeedsInputOpensChoiceAndResumesWithDraft() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchFixture("online-persistent-input")
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["workstation.session.S1"].waitForExistence(timeout: 8))
        app.openSession("S1", fromConversation: false)
        let choice = app.buttons["persistent.choice.B"]
        XCTAssertTrue(choice.waitForExistence(timeout: 10))
        let prepare = app.buttons["persistent.confirmInput"]
        XCTAssertFalse(prepare.isEnabled)
        // Wait until the sheet finishes sliding into the safe area, not just until AX exposes it.
        let bottom = app.frame.maxY
        let fullyVisible = NSPredicate { element, _ in
            guard let button = element as? XCUIElement else { return false }
            return !button.frame.isEmpty && button.frame.maxY < bottom
        }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: fullyVisible, object: prepare)], timeout: 4), .completed)
        attachScreenshot("等待补充信息-选择下一步", of: app)
        choice.tap()
        app.buttons["persistent.dismissInput"].tap()
        XCTAssertTrue(choice.waitForNonExistence(timeout: 3))
        let input = app.textFields["conversation.composer"]
        input.tap()
        input.typeText("Keep draft")
        app.buttons["persistent.resume"].tap()
        XCTAssertTrue(choice.waitForExistence(timeout: 4))
        choice.tap()
        app.buttons["persistent.confirmInput"].tap()
        XCTAssertTrue(choice.waitForNonExistence(timeout: 4))
        XCTAssertTrue(app.buttons["取消恢复"].waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons["composer.persistent"].value as? String, "开")
        let reply = input.value as? String ?? ""
        XCTAssertTrue(reply.contains("选择 B") && reply.contains("不接入实盘") && reply.contains("Keep draft"), reply)
        XCTAssertFalse(reply.contains("建议选择"))
        attachScreenshot("持续执行-核对恢复回复", of: app)
        app.buttons["conversation.send"].tap()
        XCTAssertTrue(app.staticTexts["测试连接发送失败，草稿已保留"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["composer.persistent"].value as? String, "开")
        XCTAssertEqual(input.value as? String, reply)
        app.buttons["取消恢复"].tap()
        XCTAssertTrue(app.buttons["persistent.resume"].waitForExistence(timeout: 3), app.buttons.debugDescription)
        XCTAssertTrue(app.buttons["conversation.send"].isEnabled)
        app.buttons["conversation.send"].tap()
        XCTAssertTrue(app.buttons["persistent.sendSeparately"].waitForExistence(timeout: 4), app.buttons.debugDescription)
        app.buttons["persistent.confirmInput"].tap()
        XCTAssertTrue(app.buttons["取消恢复"].waitForExistence(timeout: 4))
        XCTAssertEqual(input.value as? String, reply)
    }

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

final class PersistentBudgetCompatibilityUITests: XCTestCase {
    func testLegacyHostExplainsDisabledUnlimitedBudget() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchFixture("online-persistent-legacy")
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["workstation.session.S1"].waitForExistence(timeout: 8))
        app.openSession("S1", fromConversation: false)
        let actions = app.buttons["composer.actions"]
        XCTAssertTrue(actions.waitForExistence(timeout: 8))
        actions.tap()
        let settings = app.buttons["持续执行设置"]
        XCTAssertTrue(settings.waitForExistence(timeout: 3))
        settings.tap()
        let shortcut = app.buttons["budget.toggleAll"]
        XCTAssertTrue(shortcut.waitForExistence(timeout: 4))
        XCTAssertFalse(shortcut.isEnabled)
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "请更新 PI-adaptor 后重新连接")).firstMatch.exists)
        XCTAssertTrue(app.buttons["budget.seconds.mode"].isEnabled)
        XCTAssertTrue(app.navigationBars["持续执行"].buttons["启用"].isEnabled)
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

    func testPersistentUnlimitedAndCustomBudgetsStayBoundToNextMessage() {
        let input = openComposer()
        input.tap()
        input.typeText("Plan and verify")
        let toggle = app.buttons["composer.persistent"]
        toggle.tap()
        app.buttons["persistent.options"].tap()
        let settings = app.navigationBars["持续执行"]
        XCTAssertTrue(settings.waitForExistence(timeout: 4))
        let shortcut = app.buttons["budget.toggleAll"]
        XCTAssertTrue(shortcut.waitForExistence(timeout: 3))
        XCTAssertTrue(shortcut.isHittable && shortcut.isEnabled)
        XCTAssertTrue(app.buttons["budget.help"].isHittable)
        XCTAssertTrue(app.buttons["persistent.executionHelp"].isHittable)
        let warning = app.descendants(matching: .any)["budget.unlimitedWarning"].firstMatch
        XCTAssertFalse(warning.exists)
        attachScreenshot("PersistentBudgetSettings", of: app)
        shortcut.tap()
        XCTAssertTrue(app.buttons["恢复默认预算"].waitForExistence(timeout: 3))
        XCTAssertTrue(warning.waitForExistence(timeout: 3))
        attachScreenshot("PersistentBudgetUnlimited", of: app)
        settings.buttons["启用"].tap()
        let chip = app.buttons["composer.pendingBudget"]
        XCTAssertTrue(waitForLabel(chip, containing: "时间不限 · Token 不限 · 请求不限"))
        chip.tap()
        let apply = app.navigationBars["下次发送预算"].buttons["应用"]
        let time = app.buttons["budget.seconds.mode"]
        XCTAssertTrue(time.waitForExistence(timeout: 3))
        time.tap()
        app.buttons["自定义"].firstMatch.tap()
        let seconds = app.textFields["budget.seconds"]
        XCTAssertTrue(seconds.waitForExistence(timeout: 3))
        XCTAssertFalse(apply.isEnabled)
        seconds.tap()
        seconds.typeText("600")
        apply.tap()
        XCTAssertTrue(waitForLabel(chip, containing: "600 秒 · Token 不限 · 请求不限"))
        chip.tap()
        let tokenMode = app.buttons["budget.tokens.mode"]
        XCTAssertTrue(tokenMode.waitForExistence(timeout: 3))
        tokenMode.tap()
        app.buttons["自定义"].firstMatch.tap()
        let tokens = app.textFields["budget.tokens"]
        XCTAssertTrue(tokens.waitForExistence(timeout: 3))
        tokens.tap()
        tokens.typeText("0")
        XCTAssertFalse(apply.isEnabled)
        tokens.typeText(XCUIKeyboardKey.delete.rawValue + "25000")
        apply.tap()
        XCTAssertTrue(waitForLabel(chip, containing: "600 秒 · 25K Token · 请求不限"))
        toggle.tap()
        XCTAssertTrue(waitForLabel(chip, containing: "600 秒 · 25K Token"))
        XCTAssertFalse(chip.label.contains("不限"))
        XCTAssertEqual(input.value as? String, "Plan and verify")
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

    func testPersistentDefaultsPrefillNewPersistentTask() {
        app.showRoot("设置")
        let sessionDefaults = app.buttons["settings.sessionDefaults"]
        XCTAssertTrue(sessionDefaults.waitForExistence(timeout: 5))
        sessionDefaults.tap()
        XCTAssertTrue(app.navigationBars["会话默认设置"].waitForExistence(timeout: 5))
        let defaultsLink = app.buttons["sessionDefaults.persistentDefaults"]
        for _ in 0..<5 where !defaultsLink.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(defaultsLink.waitForExistence(timeout: 3))
        defaultsLink.tap()
        XCTAssertTrue(app.navigationBars["持续模式默认设置"].waitForExistence(timeout: 5))

        let shortcut = app.buttons["budget.toggleAll"]
        for _ in 0..<3 where !shortcut.isHittable { app.scrollViews.firstMatch.swipeDown() }
        XCTAssertTrue(shortcut.waitForExistence(timeout: 4))
        shortcut.tap()
        XCTAssertTrue(app.buttons["恢复默认预算"].waitForExistence(timeout: 3))

        let planner = app.buttons["persistentDefaults.plannerModel"]
        for _ in 0..<4 where !planner.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(planner.waitForExistence(timeout: 4))
        planner.tap()
        let alpha = app.buttons["Alpha Pro"].firstMatch
        XCTAssertTrue(alpha.waitForExistence(timeout: 3))
        alpha.tap()
        XCTAssertEqual(planner.value as? String, "Alpha Pro")

        let review = app.switches["独立审查结果"].firstMatch
        for _ in 0..<4 where !review.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(review.waitForExistence(timeout: 3))
        review.tapSwitch()
        XCTAssertTrue(app.buttons["persistentDefaults.reviewModel"].waitForNonExistence(timeout: 3))

        let textOnly = app.switches["纯文本模式"].firstMatch
        for _ in 0..<3 where !textOnly.isHittable { app.scrollViews.firstMatch.swipeUp() }
        textOnly.tapSwitch()
        let adaptive = app.switches["自动调节思考档位"].firstMatch
        for _ in 0..<3 where !adaptive.isHittable { app.scrollViews.firstMatch.swipeUp() }
        adaptive.tapSwitch()

        let criteria = app.textFields["persistentDefaults.criteria"]
        for _ in 0..<4 where !criteria.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(criteria.waitForExistence(timeout: 3))
        criteria.tap()
        criteria.typeText("检查测试")
        let save = app.buttons["persistentDefaults.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 3))
        XCTAssertTrue(save.isEnabled)
        save.tap()
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == false"), object: save)
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 4), .completed)
        app.navigationBars["持续模式默认设置"].buttons.firstMatch.tap()
        app.navigationBars["会话默认设置"].buttons.firstMatch.tap()
        app.showRoot("工作台")

        let input = openComposer()
        input.tap()
        input.typeText("Apply defaults")
        let toggle = app.buttons["composer.persistent"]
        toggle.tap()
        XCTAssertTrue(waitForLabel(app.buttons["composer.pendingBudget"], containing: "时间不限 · Token 不限 · 请求不限"))
        let options = app.buttons["persistent.options"]
        XCTAssertTrue(options.waitForExistence(timeout: 3))
        options.tap()
        XCTAssertTrue(app.navigationBars["持续执行"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["恢复默认预算"].exists)
        XCTAssertEqual(app.buttons["persistent.plannerModel"].value as? String, "Alpha Pro")
        XCTAssertEqual(app.switches["独立审查结果"].firstMatch.value as? String, "0")
        XCTAssertFalse(app.buttons["persistent.reviewModel"].exists)
        XCTAssertEqual(app.switches["纯文本模式"].firstMatch.value as? String, "1")
        XCTAssertEqual(app.switches["自动调节思考档位"].firstMatch.value as? String, "0")
        XCTAssertEqual(app.textFields["persistent.criteria"].value as? String, "检查测试")
        app.navigationBars["持续执行"].buttons["取消"].tap()
        XCTAssertEqual(input.value as? String, "Apply defaults")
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
