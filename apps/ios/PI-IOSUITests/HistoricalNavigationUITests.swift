import PIHistoryTestSupport
import XCTest

final class HistoricalNavigationUITests: XCTestCase {
    func testReplacingTheDefaultSSHPortNeverAppendsToItsPlaceholder() throws {
        let run = try HistoryStressRun(defaultCases: 2, casesKey: "PI_STRESS_UI_CASES")
        let app = XCUIApplication()
        app.launchEnvironment["PI_IOS_UI_FIXTURE_SCENARIO"] = "empty-state"
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        continueAfterFailure = false
        app.launch()
        defer { app.terminate() }
        if app.buttons["sidebar.close"].exists { app.buttons["sidebar.close"].tap() }
        // 契约 §5.1：设置根空态的「添加服务器」先进服务器列表，列表里再进新增表单。
        let rootAdd = app.buttons["settings.addServer"].firstMatch
        XCTAssertTrue(rootAdd.waitForExistence(timeout: 8), "设置根空态的添加入口")
        rootAdd.tap()
        let add = app.buttons["servers.addServer"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        add.tap()
        let port = app.textFields["servers.port"]
        XCTAssertTrue(port.waitForExistence(timeout: 5))
        XCTAssertEqual(port.value as? String, "22")
        port.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 3))
        for trial in run.trials {
            var random = trial.random
            let value = String(random.pick([1, 22, 65535, random.int(in: 1...65535)]))
            port.replaceFocusedText(with: value)
            XCTAssertEqual(port.value as? String, value, trial.label)
            port.replaceFocusedText(with: "22")
            XCTAssertEqual(port.value as? String, "22", trial.label)
        }
    }

    func testCachedSessionsWithCollidingIDsAlwaysStayWithSelectedHost() throws {
        let run = try HistoryStressRun(defaultCases: 2, casesKey: "PI_STRESS_UI_CASES")
        let app = XCUIApplication()
        app.launchEnvironment["PI_IOS_UI_FIXTURE_SCENARIO"] = "offline-two-hosts"
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        defer { app.terminate() }
        continueAfterFailure = false
        var selected = "B"
        for trial in run.trials {
            var random = trial.random
            let host = trial.index == 0 ? "A" : random.pick(["A", "B"])
            let other = host == "A" ? "B" : "A"
            let shared = trial.index == 0 || random.bool()
            let id = shared ? "fixture-shared-session" : "fixture-session-\(host)"
            let kind = shared ? "shared" : "private"
            let evidence = "\(trial.label) host=\(host) session=\(id)"
            if !app.buttons["sidebar.close"].exists { app.buttons["打开侧边栏"].tap() }
            let selector = app.buttons["切换服务器"]
            XCTAssertTrue(selector.waitForExistence(timeout: 5), evidence)
            if host != selected {
                selector.tap()
                let option = app.buttons["Fixture PI-adaptor \(host)"]
                XCTAssertTrue(option.waitForExistence(timeout: 5), evidence)
                option.tap()
                selected = host
            }
            XCTAssertTrue(app.staticTexts["Fixture PI-adaptor \(host)"].waitForExistence(timeout: 5), evidence)
            XCTAssertFalse(app.buttons["sidebar.cachedSession.fixture-session-\(other)"].exists, evidence)
            let row = app.buttons["sidebar.cachedSession.\(id)"]
            XCTAssertTrue(row.waitForExistence(timeout: 5), evidence)
            row.tap()
            XCTAssertTrue(app.buttons["sidebar.close"].waitForNonExistence(timeout: 5), evidence)
            XCTAssertTrue(app.staticTexts["Fixture \(host) \(kind) history"].waitForExistence(timeout: 5), evidence)
            XCTAssertFalse(app.staticTexts["Fixture \(other) \(kind) history"].exists, evidence)
            XCTAssertTrue(app.staticTexts["conversation.offlineNotice"].exists, evidence)
            XCTAssertTrue(app.buttons["tasks.reconnect"].exists, evidence)
            XCTAssertFalse(app.textFields["conversation.composer"].exists, evidence)
            XCTAssertFalse(app.buttons["conversation.send"].exists, evidence)
        }
    }
}
