import XCTest

func waitForCondition(timeout: TimeInterval = 8, _ condition: @escaping () -> Bool) -> Bool {
    let expectation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
    return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
}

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
