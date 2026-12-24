import XCTest

/// 每个会话各自恢复自己的阅读位置。
///
/// quiet-v2：仍然靠 `conversation.debugTopVisibleItem` 探针判定视口首条，
/// 「回到最新」按钮改由 `conversation.scrollToLatest` 定位，不再依赖按钮文案。
final class OnlineReadingPositionUITests: XCTestCase {
    private let app = XCUIApplication()
    private var latest: XCUIElement {
        app.buttons["conversation.scrollToLatest"]
    }

    override func setUpWithError() throws {
        continueAfterFailure = false
        app.launchFixture("online-reading-two-sessions")
        XCTAssertTrue(app.buttons["workstation.session.S1"].waitForExistence(timeout: 8))
    }

    override func tearDownWithError() throws { app.terminate() }

    func testEachSessionRestoresItsOwnScrolledHistory() throws {
        openSession("S1", fromConversation: false)
        scrollToLatest("S1")
        scrollToEarlierItem("S1", number: 20)
        let s1Top = try XCTUnwrap(stableTopItem(prefix: "reading-S1-"))

        openSession("S2")
        scrollToLatest("S2")
        XCTAssertFalse(item("S1", 20).exists)
        scrollToEarlierItem("S2", number: 10)
        let s2Top = try XCTUnwrap(stableTopItem(prefix: "reading-S2-"))

        openSession("S1")
        assertRestored("S1", itemID: s1Top, absent: "S2")
        openSession("S2")
        assertRestored("S2", itemID: s2Top, absent: "S1")

        latest.tap()
        XCTAssertTrue(waitForCondition { self.item("S2", 40).isHittable && !self.latest.exists })
        openSession("S1")
        assertRestored("S1", itemID: s1Top, absent: "S2")
    }

    private func item(_ session: String, _ number: Int) -> XCUIElement {
        let prefix = String(format: "Reading %@ item %03d\n", session, number)
        return app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
    }

    private func openSession(_ id: String, fromConversation: Bool = true) {
        app.openSession(id, fromConversation: fromConversation)
        let title = id == "S1" ? "Fixture S1 Alpha" : "Fixture S2 Beta"
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
    }

    private func scrollToEarlierItem(_ session: String, number: Int) {
        let target = item(session, number)
        let timeline = app.scrollViews["conversation.timeline"]
        for _ in 0..<24 {
            if target.exists && target.isHittable { break }
            guard let top = Int(topItemProbe.suffix(3)) else { continue }
            let targetIsBelow = top < number
            if abs(top - number) <= 4 {
                let start = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: targetIsBelow ? 0.70 : 0.30))
                let end = timeline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.50))
                start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
            } else if targetIsBelow {
                timeline.swipeUp(velocity: .slow)
            } else {
                timeline.swipeDown(velocity: .slow)
            }
        }
        XCTAssertTrue(target.isHittable, "The chosen history item must be visibly reached by scrolling.")
        XCTAssertTrue(latest.waitForExistence(timeout: 5))
    }

    private func scrollToLatest(_ session: String) {
        for _ in 0..<20 where !item(session, 40).isHittable {
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(item(session, 40).isHittable)
    }

    private var topItemProbe: String {
        app.staticTexts["conversation.debugTopVisibleItem"].label
    }

    private func stableTopItem(prefix: String) -> String? {
        let deadline = Date().addingTimeInterval(6)
        var last = ""
        var stableSince = Date()
        while Date() < deadline {
            let current = topItemProbe
            if current != last {
                last = current
                stableSince = Date()
            } else if current.hasPrefix(prefix),
                      Date().timeIntervalSince(stableSince) >= 0.8 {
                return current
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return last.hasPrefix(prefix) ? last : nil
    }

    private func assertRestored(_ session: String, itemID: String, absent: String) {
        let number = Int(itemID.suffix(3)) ?? 0
        let restored = waitForCondition {
            self.topItemProbe == itemID
                && self.item(session, number).isHittable
                && self.latest.exists
        }
        XCTAssertTrue(
            restored,
            "Expected \(itemID) to be restored; probe=\(topItemProbe), debug=\(restorationDebug), latest=\(latest.exists), item=\(item(session, number).isHittable)"
        )
        XCTAssertFalse(item(session, 40).isHittable, "Restoration must not jump to the newest message.")
        XCTAssertFalse(item(absent, 20).exists, "The previous session's items must be removed.")
    }

    private var restorationDebug: String {
        let element = app.staticTexts["conversation.debugRestorationState"]
        return element.exists ? element.label : "missing"
    }
}
