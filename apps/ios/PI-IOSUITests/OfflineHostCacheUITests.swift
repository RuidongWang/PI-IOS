import XCTest

/// Runs entirely from synthetic in-memory records; no server or credentials.
final class OfflineHostCacheUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
        app.launchEnvironment["TZ"] = "UTC"
        app.launchFixture("offline-two-hosts")
    }

    override func tearDownWithError() throws {
        app.terminate()
    }

    func testOfflineHostSwitchRestoresPrivateAndCollidingSessionIDs() {
        checkHostSwitch(kind: "private", sessionB: "fixture-session-B", sessionA: "fixture-session-A")
        XCTAssertFalse(app.staticTexts["Fixture B shared history"].exists)

        app.goBack()
        checkHostSwitch(kind: "shared", sessionB: "fixture-shared-session", sessionA: "fixture-shared-session")
    }

    private func checkHostSwitch(kind: String, sessionB: String, sessionA: String) {
        assertWorkstation(host: "B", absent: "A")
        cachedRow(sessionB).tap()
        assertReadOnlyConversation(host: "B", kind: kind, absent: "A")

        app.goBack()
        switchHost(to: "A")
        assertWorkstation(host: "A", absent: "B")
        cachedRow(sessionA).tap()
        assertReadOnlyConversation(host: "A", kind: kind, absent: "B")

        app.goBack()
        switchHost(to: "B")
        assertWorkstation(host: "B", absent: "A")
        cachedRow(sessionB).tap()
        assertReadOnlyConversation(host: "B", kind: kind, absent: "A")
    }

    private func cachedRow(_ id: String) -> XCUIElement {
        app.buttons["workstation.cachedSession.\(id)"]
    }

    private func assertWorkstation(host: String, absent: String) {
        XCTAssertTrue(app.buttons["workstation.host"].waitForExistence(timeout: 5))
        let projectGroup = app.buttons["workstation.project.fixture-project-\(host)"]
        XCTAssertTrue(projectGroup.waitForExistence(timeout: 5))
        XCTAssertTrue(projectGroup.label.contains("当前项目"))
        XCTAssertTrue(cachedRow("fixture-session-\(host)").exists)
        XCTAssertTrue(cachedRow("fixture-shared-session").exists)
        XCTAssertFalse(cachedRow("fixture-session-\(absent)").exists)
        XCTAssertTrue(
            (app.buttons["workstation.host"].value as? String ?? "").contains("未连接"),
            "服务器选择器显示实时连接状态"
        )
        XCTAssertTrue(
            cachedRow("fixture-session-\(host)").label.contains("本机缓存"),
            "缓存状态写在缓存行内"
        )
    }

    private func assertReadOnlyConversation(host: String, kind: String, absent: String) {
        XCTAssertTrue(app.staticTexts["conversation.offlineNotice"].waitForExistence(timeout: 5))
        let input = app.textFields["conversation.composer"]
        XCTAssertFalse(input.exists)
        XCTAssertFalse(app.buttons["conversation.send"].exists)
        XCTAssertTrue(app.buttons["tasks.reconnect"].exists)
        XCTAssertTrue(app.textFields["conversation.offlineDraftComposer"].exists, "离线会话提供离线草稿暂存栏")

        for label in ["允许一次", "本会话允许", "拒绝"] {
            XCTAssertFalse(app.buttons[label].exists)
        }
        for identifier in [
            "composer.modeChip",
            "composer.permissionChip",
            "composer.modelChip",
            "composer.thinkingChip",
        ] {
            let chip = app.buttons[identifier]
            if chip.exists {
                XCTAssertFalse(chip.isEnabled, "\(identifier) must be disabled offline")
            }
        }
        XCTAssertTrue(app.staticTexts["Fixture \(host) approval"].exists)
        assertNoContext(from: absent)

        let history = app.staticTexts["Fixture \(host) \(kind) history"]
        for _ in 0..<5 where !history.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(history.isHittable, "The selected PI-adaptor's original cache text must be visible.")
        XCTAssertTrue(app.staticTexts["Fixture \(host) unsent draft"].exists)
        let time = Date(timeIntervalSince1970: 1_704_164_640 + (kind == "shared" ? 60 : 0))
        let originalTimestamp = time.formatted(Date.FormatStyle(
            date: .abbreviated, time: .shortened,
            locale: Locale(identifier: "zh_CN"), timeZone: TimeZone(secondsFromGMT: 0)!
        ))
        XCTAssertTrue(app.staticTexts[originalTimestamp].exists,
                      "Cached messages must retain their original timestamp: \(originalTimestamp)")
        assertNoContext(from: absent)
    }

    private func assertNoContext(from host: String) {
        let leaked = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ OR label CONTAINS %@ OR label CONTAINS %@ OR label CONTAINS %@",
            "Fixture \(host) ", "fixture-session-\(host)",
            "Fixture Project \(host)", "fixture-project-\(host)"
        ))
        XCTAssertEqual(leaked.count, 0, "The other PI-adaptor's titles, IDs and cache payloads must be absent.")
    }

    private func switchHost(to host: String) {
        app.buttons["workstation.host"].tap()
        let choice = app.buttons["Fixture PI-adaptor \(host)"]
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        choice.tap()
        XCTAssertTrue(app.buttons["workstation.project.fixture-project-\(host)"].waitForExistence(timeout: 5))
    }
}
