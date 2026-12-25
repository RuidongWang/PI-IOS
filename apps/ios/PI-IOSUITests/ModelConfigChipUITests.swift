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
        app.openSession("S1", fromConversation: false)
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
        XCTAssertFalse(modelChip.label.contains("low"), "左侧已有独立思考档位调节时，右侧模型胶囊不得重复显示思考档位")
        let quickThinking = app.buttons["composer.thinkingQuickMenu"]
        XCTAssertTrue(quickThinking.exists, "支持思考档位的模型提供单点快捷切换菜单")
        XCTAssertTrue(quickThinking.label.contains("low"))

        quickThinking.tap()
        let highOption = app.buttons["high"].firstMatch
        XCTAssertTrue(highOption.waitForExistence(timeout: 4))
        highOption.tap()
        let switched = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in quickThinking.label.contains("high") },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [switched], timeout: 5), .completed, "点击快捷思考强度选项后应立即生效")
        XCTAssertFalse(modelChip.label.contains("high"), "切换后右侧模型胶囊仍不得重复显示思考档位")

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

        app.openSession("S2", fromConversation: true)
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
