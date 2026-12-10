import XCTest

extension XCUIElement {
    func replaceFocusedText(with value: String) {
        let existing = self.value as? String ?? ""
        if !existing.isEmpty {
            typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: existing.count))
        }
        if !value.isEmpty { typeText(value) }
    }
}

extension XCUIApplication {
    func showRoot(_ title: String, file: StaticString = #filePath, line: UInt = #line) {
        if navigationBars[title].waitForExistence(timeout: 8) { return }
        let menu = buttons["打开侧边栏"]
        XCTAssertTrue(menu.waitForExistence(timeout: 8), file: file, line: line)
        menu.tap()
        let root = buttons[title].firstMatch
        XCTAssertTrue(root.waitForExistence(timeout: 5), file: file, line: line)
        root.tap()
        XCTAssertTrue(navigationBars[title].waitForExistence(timeout: 10), file: file, line: line)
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
