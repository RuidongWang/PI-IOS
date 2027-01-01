import XCTest

final class WorkspaceDiscussionUITests: XCTestCase {
    func testNewGroupOffersChiefReplyAndFreeDiscussion() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["PI_IOS_UI_FIXTURE_ROOT"] = "workspace"
        app.launchArguments += ["-pi.appearance", "light"]
        app.launchFixture("bots-free-discussion")
        defer { app.terminate() }
        let newGroup = app.buttons["workspace.newGroupChat"].firstMatch
        XCTAssertTrue(newGroup.waitForExistence(timeout: 8))
        newGroup.tap()
        let picker = app.buttons["workspace.newTopic.replyMode"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        picker.tap()
        XCTAssertTrue(app.buttons["群首席回复"].waitForExistence(timeout: 4))
        app.buttons["自由讨论"].tap()
        let team = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "开发组")).firstMatch
        team.tap()
        XCTAssertTrue(app.buttons["开始群聊"].isEnabled)
        attachScreenshot("discussion-new-group", of: app)
    }

    func testSwitchReplyModePreserveDraftAndTurnIdeaIntoEditableTask() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["PI_IOS_UI_FIXTURE_ROOT"] = "workspace"
        app.launchArguments += ["-pi.appearance", "light"]
        app.launchFixture("bots-free-discussion")
        defer { app.terminate() }
        let group = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "草稿保存方案")).firstMatch
        XCTAssertTrue(group.waitForExistence(timeout: 8))
        group.tap()
        let mode = app.buttons["workspace.discussion.mode"]
        XCTAssertTrue(mode.waitForExistence(timeout: 5))
        XCTAssertEqual(mode.value as? String, "@群首席")
        mode.tap()
        let discussion = app.buttons["自由讨论"]
        XCTAssertTrue(discussion.waitForExistence(timeout: 3))
        attachScreenshot("discussion-menu", of: app)
        discussion.tap()
        let hint = app.staticTexts["workspace.discussion.hint"]
        XCTAssertTrue(hint.waitForExistence(timeout: 3))
        XCTAssertEqual(mode.value as? String, "自由讨论")
        XCTAssertTrue(hint.label.contains("开发助手"))
        attachScreenshot("discussion-selected", of: app)
        let tools = app.buttons["workspace.discussion.tools"]
        XCTAssertEqual(tools.value as? String, "仅读取")
        tools.tap()
        let ask = app.buttons["命令与修改 · 逐次确认"]
        XCTAssertTrue(ask.waitForExistence(timeout: 4))
        attachScreenshot("discussion-tools", of: app)
        ask.tap()
        XCTAssertEqual(tools.value as? String, "逐次确认")
        let field = app.textFields["workspace.discussion.message"].firstMatch
        field.tap()
        field.typeText("Compare choices")
        let send = app.buttons["workspace.discussion.send"]
        XCTAssertTrue(send.isEnabled)
        XCTAssertEqual(send.label, "发起自由讨论")
        mode.tap()
        app.buttons["@测试工程师"].tap()
        XCTAssertTrue(hint.waitForNonExistence(timeout: 3))
        XCTAssertEqual(mode.value as? String, "@测试工程师")
        XCTAssertEqual(field.value as? String, "Compare choices")
        XCTAssertEqual(send.label, "发送")
        mode.tap()
        discussion.tap()
        XCTAssertTrue(hint.waitForExistence(timeout: 3))
        XCTAssertEqual(tools.value as? String, "仅读取")
        let menu = app.buttons["workspace.discussion.actions.b"].firstMatch
        if !menu.isHittable { app.swipeUp() }
        menu.tap()
        let transfer = app.buttons["workspace.discussion.toTask"].firstMatch
        XCTAssertTrue(transfer.waitForExistence(timeout: 3))
        transfer.tap()
        let goal = app.textFields["workspace.goal"].firstMatch
        XCTAssertTrue(goal.waitForExistence(timeout: 5))
        let value = goal.value as? String ?? ""
        XCTAssertTrue(value.contains("草稿要自动保存吗？"))
        XCTAssertTrue(value.contains("还要按账号隔离"))
        XCTAssertFalse(value.contains("Compare choices"))
        XCTAssertFalse(value.contains("先验证断网"))
        XCTAssertTrue(app.buttons["立即开始"].exists)
        attachScreenshot("discussion-editable", of: app)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(mode.waitForExistence(timeout: 5))
        XCTAssertEqual(mode.value as? String, "自由讨论")
        XCTAssertEqual(field.value as? String, "Compare choices")
    }

    func testHomeTopicMenuOpensDeleteConfirmation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["PI_IOS_UI_FIXTURE_ROOT"] = "workspace"
        app.launchArguments += ["-pi.appearance", "light"]
        app.launchFixture("bots-free-discussion")
        defer { app.terminate() }

        let moreButton = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@", "workspace.topic.", ".more")).firstMatch
        XCTAssertTrue(moreButton.waitForExistence(timeout: 8))
        attachScreenshot("bots-home-with-delete-entry", of: app)
        moreButton.tap()

        let deleteItem = app.buttons["删除讨论"].firstMatch
        XCTAssertTrue(deleteItem.waitForExistence(timeout: 4))
        deleteItem.tap()

        let alert = app.alerts["删除「草稿保存方案」？"]
        XCTAssertTrue(alert.waitForExistence(timeout: 4))
        XCTAssertTrue(alert.buttons["workspace.home.topic.delete.confirm"].exists)
        attachScreenshot("bots-home-delete-confirm", of: app)
        alert.buttons["取消"].firstMatch.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "草稿保存方案")).firstMatch.waitForExistence(timeout: 4))
    }

    func testHomeTopicDeleteBlockedByLinkedSoloRoutine() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["PI_IOS_UI_FIXTURE_ROOT"] = "workspace"
        app.launchArguments += ["-pi.appearance", "light"]
        app.launchFixture("bots-edit-routine")
        defer { app.terminate() }

        let moreButton = app.buttons["workspace.topic.dm.more"].firstMatch
        XCTAssertTrue(moreButton.waitForExistence(timeout: 8))
        moreButton.tap()

        let deleteItem = app.buttons["删除讨论"].firstMatch
        XCTAssertTrue(deleteItem.waitForExistence(timeout: 4))
        deleteItem.tap()

        let alert = app.alerts["无法删除「开发助手」"]
        XCTAssertTrue(alert.waitForExistence(timeout: 4))
        XCTAssertTrue(alert.buttons["查看例行任务"].exists)
        attachScreenshot("bots-home-delete-blocked-routine", of: app)
        alert.buttons["查看例行任务"].tap()
        XCTAssertTrue(app.buttons["workspace.routine.edit"].waitForExistence(timeout: 5))
    }
}
