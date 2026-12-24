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
        showRoot("设置")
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
        let tabTitle = title == "会话" ? "工作台" : title
        if navigationBars[tabTitle].waitForExistence(timeout: 2) { return }
        let later = buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "notifications.later", "稍后")).firstMatch
        if later.exists && later.isHittable { later.tap() }
        // 若当前在隐藏底部标签栏的会话详情页，先返回工作台露出 TabBar。
        if !tabBars.buttons[tabTitle].exists {
            goBack()
        }
        let tab = tabBars.buttons[tabTitle].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 8), "找不到底部标签「\(tabTitle)」", file: file, line: line)
        tab.tap()
        XCTAssertTrue(navigationBars[tabTitle].waitForExistence(timeout: 10), file: file, line: line)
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
        if fromConversation && !navigationBars["工作台"].exists {
            goBack()
        }
        if !navigationBars["工作台"].exists, tabBars.buttons["工作台"].exists {
            tabBars.buttons["工作台"].firstMatch.tap()
        }
        let row = buttons["workstation.session.\(id)"].firstMatch
        if !row.waitForExistence(timeout: 3) {
            for _ in 0..<4 where !row.exists {
                scrollViews.firstMatch.swipeUp()
            }
        }
        XCTAssertTrue(row.waitForExistence(timeout: 6), "工作台找不到会话 \(id)", file: file, line: line)
        if !row.isHittable {
            for _ in 0..<4 where !row.isHittable {
                scrollViews.firstMatch.swipeUp()
            }
        }
        row.tap()
    }
}
