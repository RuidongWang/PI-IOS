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
        relaunch("online-model-config")
        app.buttons["sidebar.session.S1"].tap()
        let modelChip = app.buttons["composer.modelChip"]
        XCTAssertTrue(modelChip.waitForExistence(timeout: 8))
        XCTAssertTrue(modelChip.label.contains("Alpha Pro"))
        let thinkingChip = app.buttons["composer.thinkingChip"]
        XCTAssertTrue(thinkingChip.exists)
        XCTAssertTrue(thinkingChip.label.contains("low"))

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
    // MARK: - 默认模型

    /// 回归：编辑「非默认服务」的模型参数不能抢走全局默认。
    /// 旧实现的 `saveSingleModel` 用 `snapshot.defaultModelId ?? merged.id`，
    /// 非默认服务必为 nil，于是只保存一个模型的参数就让该服务变成默认。
    func testEditingModelInNonDefaultProviderDoesNotStealDefault() {
        relaunch("online-model-update")
        openModelsScreen()

        let betaRow = providerRow("Beta Models")
        XCTAssertTrue(betaRow.waitForExistence(timeout: 5), "非默认服务行可见")
        betaRow.tap()
        XCTAssertTrue(app.navigationBars["模型服务详情"].waitForExistence(timeout: 5), "进入 Beta 详情")

        let edit = app.buttons["models.provider.editModel.beta-basic"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5), "Beta 模型可编辑")
        edit.tap()
        XCTAssertTrue(app.navigationBars["编辑模型"].waitForExistence(timeout: 5), "进入编辑模型")
        // 不做任何修改，直接保存：仍然是「编辑模型」而不是「选择默认模型」。
        app.buttons["models.provider.saveModel"].tap()

        let alert = app.alerts["模型服务已更新"]
        XCTAssertTrue(alert.waitForExistence(timeout: 8), "保存成功提示")
        alert.buttons["知道了"].tap()
        XCTAssertTrue(app.buttons["models.provider.setDefault.beta-basic"].exists, "Beta Basic 仍可设为默认")
        app.buttons["完成"].tap()

        let alphaRow = providerRow("Alpha Models")
        XCTAssertTrue(alphaRow.waitForExistence(timeout: 5))
        alphaRow.tap()
        XCTAssertTrue(app.buttons["models.provider.editModel.alpha-pro"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["当前"].exists)
        XCTAssertFalse(app.buttons["models.provider.setDefault.alpha-pro"].exists, "Alpha Pro 仍是默认模型")
    }

    // MARK: - 导航与查询

    private func relaunch(_ scenario: String) {
        app.terminate()
        app.launchEnvironment["PI_IOS_UI_FIXTURE_SCENARIO"] = scenario
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.buttons["sidebar.session.S1"].waitForExistence(timeout: 8))
    }

    /// 会话页 → 侧边栏 → 设置 → 服务器 → 模型服务。
    ///
    /// 设置根只留「服务器 / 本机偏好 / 运行日志」三个入口，模型服务在「服务器」之下。
    private func openModelsScreen() {
        if !app.buttons["sidebar.close"].exists {
            app.buttons["打开侧边栏"].tap()
        }
        let settingsRoot = app.buttons["sidebar.root.settings"]
        if settingsRoot.waitForExistence(timeout: 5) {
            settingsRoot.tap()
        } else {
            app.buttons["设置"].firstMatch.tap()
        }
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 8), "进入设置")

        let serversRow = app.buttons["settings.servers"]
        for _ in 0..<8 where !serversRow.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(serversRow.waitForExistence(timeout: 5), "设置里有服务器入口")
        serversRow.tap()
        XCTAssertTrue(app.navigationBars["服务器"].waitForExistence(timeout: 8), "进入服务器")

        let modelsRow = app.buttons["servers.models"]
        for _ in 0..<8 where !modelsRow.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(modelsRow.waitForExistence(timeout: 5), "服务器页里有模型服务入口")
        modelsRow.tap()
        XCTAssertTrue(app.navigationBars["模型服务"].waitForExistence(timeout: 5), "进入模型服务")
    }

    private func providerRow(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
    }
}
