import Foundation
import XCTest
@testable import PIiOSCore

final class SessionOrderingPolicyTests: XCTestCase {
    func testSidebarFilteringAndOrderingRespectPinsAndProjectBoundaries() {
        checkPinnedOrderPrecedesRecencyAndSupportsStableMoves()
        checkDragActivationAndDropRespectGesturePinAndProjectBoundaries()
        checkSearchMatchesTitlesAndProjectsAndControlsGroupVisibilityAndEmptyState()
    }

    private func checkPinnedOrderPrecedesRecencyAndSupportsStableMoves() {
        let now = Date()
        let ids = ["a", "b", "c", "d"]
        let result = SessionOrderingPolicy.orderedIDs(
            ids,
            pinnedOrders: ["a": 1, "d": 0],
            lastActivity: [
                "a": now.addingTimeInterval(-10),
                "b": now,
                "c": now.addingTimeInterval(-20),
            ]
        )
        XCTAssertEqual(result, ["d", "a", "b", "c"])

        let orders = ["a": 0, "b": 1, "c": 2]
        let cases = [
            ("c", "a", ["c": 0, "a": 1, "b": 2]),
            ("a", "a", orders),
            ("a", "c", ["b": 0, "a": 1, "c": 2]),
        ]
        for (source, destination, expected) in cases {
            let moved = SessionOrderingPolicy.movePinned(
                ["a", "b", "c"],
                pinnedOrders: orders,
                sourceID: source,
                before: destination
            )
            XCTAssertEqual(moved, expected, "move \(source) before \(destination)")
        }
    }
}
