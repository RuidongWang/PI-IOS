import XCTest

extension XCUIApplication {
    func waitForClipboard(
        timeout: TimeInterval = 4,
        matches: @escaping (String) -> Bool
    ) -> String? {
        var matched: String?
        let element = descendants(matching: .any)["uitest.clipboard.contents"]
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                let value = element.label
                guard matches(value) else { return false }
                matched = value
                return true
            },
            object: nil
        )
        guard XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed else { return nil }
        return matched
    }
}
