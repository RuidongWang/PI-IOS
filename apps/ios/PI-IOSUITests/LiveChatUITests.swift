import XCTest

final class LiveChatUITests: XCTestCase {
    private var app: XCUIApplication!

    /// 门禁必须在 `launch()` 之前：应用启动会读取真实状态并自动连接已配对 host，
    /// 放到测试方法里再跳过已经产生了真实网络访问。
    override func setUpWithError() throws {
        continueAfterFailure = false
        guard ProcessInfo.processInfo.environment["PI_IOS_LIVE_CHAT"] == "1" else {
            throw XCTSkip("Set PI_IOS_LIVE_CHAT=1 after importing a provider whose key works.")
        }
        app = XCUIApplication()
        app.launch()
    }

    func testLiveChatRoundTrip() throws {
        app.showRoot("项目")
        let project = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "projects.row.", "当前项目")).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 15))
        project.tap()
        let session = app.buttons
            .matching(NSPredicate(format: "identifier BEGINSWITH %@ AND NOT label CONTAINS %@", "projectDetail.session.", "已归档"))
            .firstMatch
        for _ in 0..<4 where !session.exists {
            app.swipeUp()
        }
        if session.waitForExistence(timeout: 10) {
            session.tap()
        } else {
            let create = app.buttons["projectDetail.newSession"]
            for _ in 0..<4 where !create.exists {
                app.swipeUp()
            }
            XCTAssertTrue(create.waitForExistence(timeout: 10), "项目页必须能新建会话")
            create.tap()
        }

        let modelChip = app.buttons["composer.modelChip"]
        XCTAssertTrue(modelChip.waitForExistence(timeout: 15))
        modelChip.tap()
        XCTAssertTrue(app.navigationBars["会话配置"].waitForExistence(timeout: 10))

        // 模型由已导入的 provider 决定：默认取环境里的 PI_IOS_LIVE_LLM_MODEL。
        let modelName = ProcessInfo.processInfo.environment["PI_IOS_LIVE_LLM_MODEL"] ?? ""
        let model = app.buttons
            .matching(NSPredicate(format: "label CONTAINS %@", modelName))
            .firstMatch
        XCTAssertTrue(
            model.waitForExistence(timeout: 10),
            "The imported provider must expose a model matching \"\(modelName)\" (set PI_IOS_LIVE_LLM_MODEL)."
        )
        model.tap()
        app.buttons["完成"].tap()
        XCTAssertTrue(app.navigationBars["会话配置"].waitForNonExistence(timeout: 10))

        // The marker is unique per run so a previous run's history cannot satisfy the
        // assertion, and the reply query excludes the user bubble (which contains the
        // whole prompt). Previously a `CONTAINS` over any static text matched the user's
        // own message even when no assistant reply ever arrived.
        let marker = "Orchid-\(UUID().uuidString.prefix(8))"
        let prompt = "For a chat display test, reply with only this fictional flower name in plain text: \(marker)"
        // Prefer the stable identifier: the composer's accessibility type flips
        // between TextField/TextView, so a label-only query is flaky.
        let composer = app.descendants(matching: .any)["conversation.composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 10), "输入框必须有稳定 identifier")
        composer.tap()
        composer.replaceFocusedText(with: prompt)
        // quiet-v2：发送/中止按钮按 identifier 定位，文案不再参与定位。
        let send = app.buttons["conversation.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertTrue(send.isEnabled)
        send.tap()

        XCTAssertTrue(
            app.userMessage(matching: prompt).waitForExistence(timeout: 10),
            "The typed prompt must appear in the conversation before waiting for a reply."
        )
        let reply = app.assistantReply(matching: marker)
        XCTAssertEqual(
            XCTWaiter.wait(for: [reply], timeout: 90), .completed,
            "The imported provider key must produce a real assistant response."
        )
    }
}
