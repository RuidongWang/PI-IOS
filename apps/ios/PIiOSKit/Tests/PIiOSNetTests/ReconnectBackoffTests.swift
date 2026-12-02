import XCTest

@testable import PIiOSNet

final class ReconnectBackoffTests: XCTestCase {
    func testContractSchedule() {
        let backoff = ReconnectBackoff()
        let schedule: [(attempt: Int, delay: TimeInterval)] = [
            (-3, 0), (0, 0), (1, 1), (2, 2), (3, 4), (4, 8), (5, 16), (6, 30), (20, 30),
        ]
        for (attempt, delay) in schedule {
            XCTAssertEqual(backoff.delay(forAttempt: attempt), delay, "attempt \(attempt)")
        }
    }
}
