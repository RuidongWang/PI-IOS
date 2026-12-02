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

    func openHost(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let row = buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), file: file, line: line)
        row.tap()
        XCTAssertTrue(navigationBars["服务器"].waitForExistence(timeout: 10), file: file, line: line)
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
