import XCTest
import UIKit

extension XCUIElement {
    /// SwiftUI exposes the whole row. Tap the switch at its trailing edge.
    func tapSwitch() {
        coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    }

    func replaceFocusedText(with value: String) {
        let existing = self.value as? String ?? ""
        if !existing.isEmpty {
            typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        if !value.isEmpty { typeText(value) }
    }
}

extension XCTestCase {
    func attachScreenshot(_ name: String, of app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

extension XCUIApplication {
    func launchFixture(_ scenario: String) {
        launchEnvironment["PI_IOS_UI_FIXTURE_SCENARIO"] = scenario
        launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        launch()
    }

    static func launchProjectsFixture(_ scenario: String) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["PI_IOS_UI_FIXTURE_ROOT"] = "projects"
        app.launchEnvironment["PI_IOS_UI_FIXTURE_SIDEBAR"] = "0"
        app.launchFixture(scenario)
        return app
    }

    func openFixtureHost(_ name: String, scenario: String) {
        launchFixture(scenario)
        if !buttons["sidebar.close"].waitForExistence(timeout: 5) {
            buttons["打开侧边栏"].tap()
        }
        let settings = buttons["设置"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertTrue(navigationBars["设置"].waitForExistence(timeout: 5))
        let servers = buttons["settings.servers"].firstMatch
        XCTAssertTrue(servers.waitForExistence(timeout: 5))
        servers.tap()
        XCTAssertTrue(navigationBars["服务器"].waitForExistence(timeout: 5))
        let host = serverRows(named: name).firstMatch
        XCTAssertTrue(host.waitForExistence(timeout: 5), name)
        host.tap()
        XCTAssertTrue(navigationBars["服务器"].waitForExistence(timeout: 5))
        XCTAssertTrue(buttons["servers.install"].waitForExistence(timeout: 5))
    }

    func openFixtureInstaller() {
        let install = buttons.matching(NSPredicate(format: "label CONTAINS %@", "安装或修复 PI-adaptor")).firstMatch
        for _ in 0..<10 where !install.isHittable { swipeUp() }
        XCTAssertTrue(install.isHittable)
        install.tap()
        XCTAssertTrue(navigationBars["安装 PI-adaptor"].waitForExistence(timeout: 5))
    }

    func goBack() {
        let back = navigationBars.buttons.element(boundBy: 0)
        if back.exists {
            back.tap()
        } else {
            swipeRight()
        }
    }

    func showRoot(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        if navigationBars[title].waitForExistence(timeout: 8) { return }
        // 恢复上次会话时，通知提示会遮住侧栏按钮。
        let later = buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "notifications.later", "稍后")).firstMatch
        if later.exists && later.isHittable { later.tap() }
        let menu = buttons["打开侧边栏"]
        XCTAssertTrue(menu.waitForExistence(timeout: 8), file: file, line: line)
        menu.tap()
        let identifier = ["项目": "sidebar.root.projects", "设置": "sidebar.root.settings"][title]
        let root = buttons[identifier ?? title].firstMatch
        XCTAssertTrue(root.waitForExistence(timeout: 5), file: file, line: line)
        root.tap()
        XCTAssertTrue(navigationBars[title].waitForExistence(timeout: 10), file: file, line: line)
    }

    func userMessage(matching prompt: String) -> XCUIElement {
        descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND (label == %@ OR value == %@)", "conversation.userMessage.", prompt, prompt
        )).firstMatch
    }

    func assistantReply(matching marker: String) -> XCTNSPredicateExpectation {
        let replies = descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "conversation.agentMessage."
        ))
        let label = NSPredicate(format: "label == %@", marker)
        return XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            replies.matching(label).firstMatch.exists || replies.containing(label).firstMatch.exists
        }, object: nil)
    }

    func pasteLivePairingToken(_ token: String, into field: XCUIElement, submit: XCUIElement) {
        // typeText 会把实际字符写进 XCTest 活动；只把令牌短暂放进剪贴板和 SecureField。
        UIPasteboard.general.string = token
        defer { UIPasteboard.general.string = nil }
        field.tap()
        field.typeKey("v", modifierFlags: .command)
        let enabled = NSPredicate(format: "enabled == true")
        if XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: enabled, object: submit)], timeout: 3) == .completed { return }
        // 部分模拟器的软键盘不接收快捷键；保留剪贴板直到编辑菜单粘贴完成。
        field.press(forDuration: 1)
        let paste = menuItems.matching(NSPredicate(format: "label IN %@", ["粘贴", "Paste"])).firstMatch
        if paste.waitForExistence(timeout: 4) { paste.tap() }
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: enabled, object: submit)], timeout: 5), .completed, "已将令牌粘贴进安全输入框")
    }

    func openServerList(file: StaticString = #filePath, line: UInt = #line) {
        showRoot("设置", file: file, line: line)
        let servers = buttons["settings.servers"].firstMatch
        XCTAssertTrue(servers.waitForExistence(timeout: 8), file: file, line: line)
        servers.tap()
        XCTAssertTrue(buttons["servers.addServer"].firstMatch.waitForExistence(timeout: 10), file: file, line: line)
    }

    func serverRows(named name: String) -> XCUIElementQuery {
        buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "servers.host.", name
        ))
    }

    func openHost(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let rows = serverRows(named: name)
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10), file: file, line: line)
        XCTAssertEqual(rows.count, 1, "服务器名称必须唯一匹配", file: file, line: line)
        rows.firstMatch.tap()
        XCTAssertTrue(textFields["servers.host"].waitForExistence(timeout: 10), file: file, line: line)
    }

    func backToServerList(file: StaticString = #filePath, line: UInt = #line) {
        let back = navigationBars["服务器"].buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5), file: file, line: line)
        back.tap()
        XCTAssertTrue(buttons["servers.addServer"].firstMatch.waitForExistence(timeout: 10), file: file, line: line)
    }

    func connectSavedHost(file: StaticString = #filePath, line: UInt = #line) {
        let connect = buttons["servers.connect"].firstMatch
        for _ in 0..<8 where !connect.isHittable { swipeUp() }
        XCTAssertTrue(connect.isHittable && connect.isEnabled, file: file, line: line)
        connect.tap()
    }

    /// 详情页的令牌行显示的是全局连接状态；回到列表后核对「当前」确实在目标行。
    func assertCurrentHostIsOnline(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        backToServerList(file: file, line: line)
        let row = serverRows(named: name).firstMatch
        let expectation = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "当前"), object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 15), .completed, file: file, line: line)
        XCTAssertTrue(buttons["servers.disconnect"].firstMatch.waitForExistence(timeout: 30), file: file, line: line)
    }

    func openSession(_ id: String, fromConversation: Bool = true, file: StaticString = #filePath, line: UInt = #line) {
        if fromConversation { buttons["打开侧边栏"].tap() }
        let row = buttons["sidebar.session.\(id)"]
        if !row.waitForExistence(timeout: 2), buttons["打开侧边栏"].exists {
            buttons["打开侧边栏"].tap()
        }
        XCTAssertTrue(row.waitForExistence(timeout: 5), file: file, line: line)
        row.tap()
        XCTAssertTrue(buttons["sidebar.close"].waitForNonExistence(timeout: 5), file: file, line: line)
    }
}
