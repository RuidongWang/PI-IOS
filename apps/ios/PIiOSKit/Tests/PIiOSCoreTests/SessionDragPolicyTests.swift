import CoreGraphics
import XCTest
@testable import PIiOSCore

final class SessionDragPolicyTests: XCTestCase {
    func testDragActivationAndDropRespectGesturePinAndProjectBoundaries() {
        XCTAssertEqual(SessionDragPolicy.longPressDuration, 0.5)
        XCTAssertEqual(SessionDragPolicy.scrollCancellationDistance, 8)

        let start = CGPoint(x: 20, y: 30)

        let cases: [(CGFloat, CGFloat, Bool)] = [
            (26, 34, false), (28, 30, false), (28.01, 30, true), (26, 36, true),
        ]
        for (x, y, cancels) in cases {
            let end = CGPoint(x: x, y: y)
            XCTAssertEqual(SessionDragPolicy.movementCancelsActivation(from: start, to: end), cancels, "\(end)")
        }

        checkReorderScopeContainsOnlyPinnedSessionsInSameProject()
        checkDropResolutionSelectsBeforeAndAfterEdgesInsideProject()
        checkRemovingPinOrderRestoresRecentActivityOrder()
    }

    private func checkReorderScopeContainsOnlyPinnedSessionsInSameProject() {
        let candidates = [
            SessionDragCandidate(sessionID: "a", projectID: "alpha", isPinned: true),
            SessionDragCandidate(sessionID: "b", projectID: "alpha", isPinned: false),
            SessionDragCandidate(sessionID: "c", projectID: "beta", isPinned: true),
            SessionDragCandidate(sessionID: "d", projectID: "alpha", isPinned: true),
        ]

        XCTAssertEqual(
            SessionDragPolicy.reorderableSessionIDs(from: candidates, projectID: "alpha"),
            ["a", "d"]
        )
        for (id, allowed) in [("a", true), ("b", false), ("c", false)] {
            XCTAssertEqual(
                SessionDragPolicy.canStartDrag(sessionID: id, candidates: candidates, projectID: "alpha"),
                allowed, id
            )
        }
    }

    private func checkDropResolutionSelectsBeforeAndAfterEdgesInsideProject() {
        let candidates = [
            SessionDragCandidate(sessionID: "a", projectID: "alpha", isPinned: true),
            SessionDragCandidate(sessionID: "b", projectID: "alpha", isPinned: true),
            SessionDragCandidate(sessionID: "c", projectID: "beta", isPinned: true),
        ]
        let sourceFrame = CGRect(x: 0, y: 0, width: 300, height: 60)
        let frames = [
            "a": sourceFrame,
            "b": CGRect(x: 0, y: 60, width: 300, height: 60),
            "c": CGRect(x: 0, y: 120, width: 300, height: 60),
        ]

        let cases: [(CGFloat, SessionDropResolution?)] = [
            (70, .init(targetID: "b", edge: .before)),
            (90, .init(targetID: "b", edge: .after)),
            (130, nil), // Other project.
        ]
        for (y, expected) in cases {
            let drop = SessionDragPolicy.resolveDrop(
                at: CGPoint(x: 100, y: y), sourceID: "a", projectID: "alpha",
                candidates: candidates, frames: frames
            )
            XCTAssertEqual(drop, expected, "y=\(y)")
        }
        XCTAssertNil(SessionDragPolicy.resolveDrop(
            at: CGPoint(x: 100, y: 30), sourceID: "a", projectID: "alpha",
            candidates: [candidates[0]], frames: ["a": sourceFrame]
        ), "The dragged session cannot target itself")
    }

    private func checkRemovingPinOrderRestoresRecentActivityOrder() {
        let now = Date()
        let ids = ["older", "newer"]

        let activity = ["older": now.addingTimeInterval(-60), "newer": now]
        XCTAssertEqual(SessionOrderingPolicy.orderedIDs(ids, pinnedOrders: ["older": 0], lastActivity: activity), ids)
        XCTAssertEqual(SessionOrderingPolicy.orderedIDs(ids, pinnedOrders: [:], lastActivity: activity), ["newer", "older"])
    }
}
