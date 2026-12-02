import XCTest

@testable import PIiOSCore

final class BackgroundNotificationPolicyTests: XCTestCase {
    private let hostA = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
    private let hostB = UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!

    func testRevisionAndApprovalChangesDetermineNotification() {
        let cases: [(name: String, before: BackgroundNotificationBaseline,
                     after: BackgroundNotificationSnapshot, expected: BackgroundNotificationDecision, count: Int)] = [
            ("unchanged revisions and approvals",
             baseline(host: hostA, revisions: ["ses_1": 3], approvals: ["apr_1"]),
             snapshot(host: hostA, revisions: ["ses_1": 3], approvals: ["apr_1"]),
             .noChanges, 0),
            ("one changed revision",
             baseline(host: hostA, revisions: ["ses_1": 3, "ses_2": 8], approvals: []),
             snapshot(host: hostA, revisions: ["ses_1": 4, "ses_2": 8], approvals: []),
             .notify(updatedSessionCount: 1, newApprovalCount: 0), 1),
            ("new session even at revision zero",
             baseline(host: hostA, revisions: ["ses_1": 3], approvals: []),
             snapshot(host: hostA, revisions: ["ses_1": 3, "ses_new": 0], approvals: []),
             .notify(updatedSessionCount: 1, newApprovalCount: 0), 1),
            ("only the new approval counts",
             baseline(host: hostA, revisions: ["ses_1": 3], approvals: ["apr_old"]),
             snapshot(host: hostA, revisions: ["ses_1": 3], approvals: ["apr_old", "apr_new"]),
             .notify(updatedSessionCount: 0, newApprovalCount: 1), 1),
            ("approval removal alone",
             baseline(host: hostA, revisions: ["ses_1": 3], approvals: ["apr_old"]),
             snapshot(host: hostA, revisions: ["ses_1": 3], approvals: []), .noChanges, 0),
        ]
        for entry in cases {
            let decision = BackgroundNotificationPolicy.evaluate(baseline: entry.before, current: entry.after)
            XCTAssertEqual(decision, entry.expected, entry.name)
            XCTAssertEqual(decision.notificationCount, entry.count, entry.name)
        }
    }

    func testChangedOrMissingHostSuppressesNotification() {
        XCTAssertEqual(
            BackgroundNotificationPolicy.evaluate(
                baseline: baseline(host: hostA, revisions: ["ses_1": 3], approvals: []),
                current: snapshot(host: hostB, revisions: ["ses_1": 4, "ses_b": 9], approvals: ["apr_b"])
            ),
            .ignore(.hostChanged)
        )
        XCTAssertEqual(
            BackgroundNotificationPolicy.evaluate(
                baseline: baseline(host: nil, revisions: ["ses_1": 3], approvals: []),
                current: snapshot(host: hostA, revisions: ["ses_1": 4], approvals: [])
            ),
            .ignore(.missingBaseline)
        )
    }

    func testTrackerAllowsOnlyOneDecisionPerForegroundTransition() {
        let transitionID = UUID()
        let baselineSnapshot = baseline(host: hostA, revisions: ["ses_1": 3], approvals: [])
        let current = snapshot(host: hostA, revisions: ["ses_1": 4], approvals: [])
        var tracker = ForegroundNotificationTracker()

        tracker.begin(transitionID: transitionID, baseline: baselineSnapshot)
        XCTAssertTrue(tracker.hasActiveTransition)
        XCTAssertEqual(
            tracker.resolve(transitionID: transitionID, current: current),
            .notify(updatedSessionCount: 1, newApprovalCount: 0)
        )
        XCTAssertFalse(tracker.hasActiveTransition)
        XCTAssertEqual(
            tracker.resolve(transitionID: transitionID, current: current),
            .alreadyHandled
        )
    }

    func testTrackerUsesNewBaselineForNextForegroundTransition() {
        let firstTransition = UUID()
        let secondTransition = UUID()
        var tracker = ForegroundNotificationTracker()

        tracker.begin(
            transitionID: firstTransition,
            baseline: baseline(host: hostA, revisions: ["ses_1": 3], approvals: [])
        )
        _ = tracker.resolve(
            transitionID: firstTransition,
            current: snapshot(host: hostA, revisions: ["ses_1": 3], approvals: [])
        )

        tracker.begin(
            transitionID: secondTransition,
            baseline: baseline(host: hostA, revisions: ["ses_1": 3], approvals: [])
        )
        XCTAssertEqual(
            tracker.resolve(
                transitionID: secondTransition,
                current: snapshot(host: hostA, revisions: ["ses_1": 4], approvals: [])
            ),
            .notify(updatedSessionCount: 1, newApprovalCount: 0)
        )
    }

    func testPreviouslyHandledIDCannotConsumeAnotherActiveTransition() {
        let handled = UUID()
        let intervening = UUID()
        let pending = UUID()
        let old = baseline(host: hostA, revisions: ["ses_1": 3], approvals: [])
        let current = snapshot(host: hostA, revisions: ["ses_1": 4], approvals: [])
        let notify = BackgroundNotificationDecision.notify(updatedSessionCount: 1, newApprovalCount: 0)
        var tracker = ForegroundNotificationTracker()
        for id in [handled, intervening] {
            tracker.begin(transitionID: id, baseline: old)
            XCTAssertEqual(tracker.resolve(transitionID: id, current: current), notify)
        }
        tracker.begin(transitionID: pending, baseline: old)
        tracker.begin(transitionID: handled, baseline: old)
        XCTAssertEqual(tracker.resolve(transitionID: handled, current: current), .alreadyHandled)
        XCTAssertEqual(tracker.resolve(transitionID: pending, current: current), notify)
        XCTAssertFalse(tracker.hasActiveTransition)
    }

    func testAuthorizationRequestPolicyDoesNotRepeatDeniedOrFailedAttempts() {
        XCTAssertTrue(
            LocalNotificationAuthorizationPolicy.shouldRequest(
                status: .notDetermined,
                alreadyAttempted: false
            )
        )
        XCTAssertFalse(
            LocalNotificationAuthorizationPolicy.shouldRequest(
                status: .notDetermined,
                alreadyAttempted: true
            )
        )
        XCTAssertFalse(
            LocalNotificationAuthorizationPolicy.shouldRequest(
                status: .denied,
                alreadyAttempted: false
            )
        )
        XCTAssertFalse(
            LocalNotificationAuthorizationPolicy.shouldRequest(
                status: .authorized,
                alreadyAttempted: false
            )
        )
    }

    func testOnlyAuthorizedStatusesCanDeliver() {
        XCTAssertTrue(LocalNotificationAuthorizationPolicy.canDeliver(status: .authorized))
        XCTAssertTrue(LocalNotificationAuthorizationPolicy.canDeliver(status: .provisional))
        XCTAssertTrue(LocalNotificationAuthorizationPolicy.canDeliver(status: .ephemeral))
        XCTAssertFalse(LocalNotificationAuthorizationPolicy.canDeliver(status: .denied))
        XCTAssertFalse(LocalNotificationAuthorizationPolicy.canDeliver(status: .notDetermined))
    }

    private func baseline(
        host: UUID?,
        revisions: [String: Int],
        approvals: Set<String>
    ) -> BackgroundNotificationBaseline {
        BackgroundNotificationBaseline(
            hostID: host,
            sessionRevisions: revisions,
            pendingApprovalIDs: approvals
        )
    }

    private func snapshot(
        host: UUID?,
        revisions: [String: Int],
        approvals: Set<String>
    ) -> BackgroundNotificationSnapshot {
        BackgroundNotificationSnapshot(
            hostID: host,
            sessionRevisions: revisions,
            pendingApprovalIDs: approvals
        )
    }
}
