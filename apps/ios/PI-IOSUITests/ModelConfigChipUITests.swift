import XCTest

final class ModelConfigChipUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    override func tearDownWithError() throws {
        app.terminate()
    }

    func testModelAndThinkingChipsFollowPersistedBinding() {
        app.launchFixture("online-model-config")
        XCTAssertTrue(app.buttons["sidebar.session.S1"].waitForExistence(timeout: 8))
        app.buttons["sidebar.session.S1"].tap()
        for id in ["conversation.send", "composer.actions"] {
            let button = app.buttons[id]
            XCTAssertTrue(button.waitForExistence(timeout: 5), id)
            XCTAssertGreaterThanOrEqual(button.frame.width, 44, id)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44, id)
        }
        let modelChip = app.buttons["composer.modelChip"]
        XCTAssertTrue(modelChip.waitForExistence(timeout: 8))
        XCTAssertTrue(modelChip.label.contains("Alpha Pro"))
        let thinkingChip = app.buttons["composer.thinkingChip"]
        XCTAssertFalse(thinkingChip.exists)
        XCTAssertTrue(modelChip.label.contains("low"))

        modelChip.tap()
        XCTAssertTrue(app.navigationBars["会话配置"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Alpha Pro"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Beta Basic"].exists)
        XCTAssertTrue(
            app.staticTexts["权限模式"].exists
                && app.staticTexts["会话模式"].exists
                && app.staticTexts["模型"].exists
                && app.staticTexts["思考档位"].exists,
            "会话配置必须保留四个分组"
        )
        XCTAssertTrue(app.descendants(matching: .any)["conversation.config.mode.agent"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["conversation.config.mode.plan"].exists)
        XCTAssertFalse(
            app.descendants(matching: .any)["conversation.config.mode.goal"].exists,
            "Goal 是审批类型，不能作为 Host 不支持的会话模式展示"
        )
        app.buttons["完成"].tap()

        app.buttons["打开侧边栏"].tap()
        app.buttons["sidebar.session.S2"].tap()
        XCTAssertTrue(app.navigationBars["Alpha Two"].waitForExistence(timeout: 5))
        // 顶部运行文案已移除；S2 运行中且输入为空时，发送按钮显示为中止按钮。
        XCTAssertTrue(app.buttons["conversation.interrupt"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["conversation.runningTurn"].exists)
        XCTAssertFalse(app.staticTexts["conversation.queueHint"].exists)
        XCTAssertTrue(modelChip.waitForExistence(timeout: 5))
        XCTAssertTrue(modelChip.label.contains("Beta Basic"))
        XCTAssertFalse(app.buttons["composer.thinkingChip"].exists, "无档位模型不得显示档位 chip")
        XCTAssertFalse(app.buttons["composer.permissionChip"].exists, "权限 chip 已从输入栏移除")
        XCTAssertFalse(modelChip.isEnabled)
    }
}
