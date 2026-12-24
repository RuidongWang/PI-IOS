import Foundation
import XCTest
@testable import PIiOSCore

final class NotificationPromptPolicyTests: XCTestCase {
    private func context(
        status: LocalNotificationAuthorizationStatus,
        userEnabled: Bool = false,
        explained: Bool = false,
        hasResumableWork: Bool = true
    ) -> NotificationPromptPolicy.Context {
        NotificationPromptPolicy.Context(
            status: status,
            userEnabled: userEnabled,
            explained: explained,
            hasResumableWork: hasResumableWork
        )
    }

    func testNotificationPromptAndDeliveryRespectAuthorizationOptOutAndResumableWork() {
        XCTAssertEqual(NotificationPromptPolicy.decision(context(status: .notDetermined, hasResumableWork: false)),
                       .hidden, "首次启动还没有可继续的会话时不能弹解释，更不能弹系统授权")
        XCTAssertEqual(NotificationPromptPolicy.decision(context(status: .notDetermined)), .explain)
        XCTAssertEqual(NotificationPromptPolicy.decision(context(status: .notDetermined, explained: true)),
                       .hidden, "解释过一次（点了稍后）就不再打扰")
        for explained in [false, true] {
            XCTAssertEqual(NotificationPromptPolicy.decision(context(status: .notDetermined, userEnabled: true, explained: explained)),
                           .requestAuthorization, "用户明确启用，explained=\(explained)")
        }
        let states: [(LocalNotificationAuthorizationStatus, Bool)] = [
            (.authorized, true), (.provisional, true), (.ephemeral, true),
            (.denied, false), (.notDetermined, false),
        ]
        for (status, allowed) in states {
            let label = "\(status)"
            if status != .notDetermined {
                XCTAssertEqual(NotificationPromptPolicy.decision(context(status: status)), .hidden, label)
            }
            XCTAssertEqual(LocalNotificationAuthorizationPolicy.shouldRequest(status: status, alreadyAttempted: false),
                           status == .notDetermined, label)
            XCTAssertFalse(LocalNotificationAuthorizationPolicy.shouldRequest(status: status, alreadyAttempted: true), label)
            XCTAssertEqual(NotificationPromptPolicy.settingsEnabled(preference: nil, status: status), allowed, label)
            XCTAssertEqual(NotificationPromptPolicy.settingsEnabled(preference: !allowed, status: status), !allowed, label)
            XCTAssertEqual(LocalNotificationAuthorizationPolicy.canDeliver(status: status), allowed, label)
            XCTAssertEqual(LocalNotificationAuthorizationPolicy.canDeliver(status: status, userEnabled: true), allowed, label)
            XCTAssertFalse(LocalNotificationAuthorizationPolicy.canDeliver(status: status, userEnabled: false), label)
        }
    }

    func testExplanationAndPreferenceKeysStayStable() {
        let title = NotificationPromptPolicy.explanationTitle
        XCTAssertFalse(title.isEmpty)
        XCTAssertLessThanOrEqual(title.count, 20, "一行标题不超过 20 字")
        XCTAssertFalse(title.contains("\n"), "解释卡只有一行")
        XCTAssertFalse(title.contains("推送"), "不能把本地回前台提示说成推送")

        // App 侧用 @AppStorage 固定这两个 key；改名等于丢失用户选择，测试锁住。
        XCTAssertEqual(
            NotificationPromptPolicy.userEnabledDefaultsKey,
            "piios.notifications.userEnabled"
        )
        XCTAssertEqual(
            NotificationPromptPolicy.explainedDefaultsKey,
            "piios.notifications.explained"
        )
    }
}
