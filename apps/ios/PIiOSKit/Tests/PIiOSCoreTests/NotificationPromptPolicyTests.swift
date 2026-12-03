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

    // MARK: - 何时该问

    func testPromptRequiresResumableWorkAndRespectsUserChoice() {
        XCTAssertEqual(NotificationPromptPolicy.decision(context(status: .notDetermined, hasResumableWork: false)),
                       .hidden, "首次启动还没有可继续的会话时不能弹解释，更不能弹系统授权")
        XCTAssertEqual(NotificationPromptPolicy.decision(context(status: .notDetermined)), .explain)
        XCTAssertEqual(NotificationPromptPolicy.decision(context(status: .notDetermined, explained: true)),
                       .hidden, "解释过一次（点了稍后）就不再打扰")
        for explained in [false, true] {
            XCTAssertEqual(NotificationPromptPolicy.decision(context(status: .notDetermined, userEnabled: true, explained: explained)),
                           .requestAuthorization, "用户明确启用，explained=\(explained)")
        }
        for status: LocalNotificationAuthorizationStatus in [.authorized, .denied, .provisional, .ephemeral] {
            XCTAssertEqual(
                NotificationPromptPolicy.decision(
                    context(status: status, userEnabled: false, explained: false)
                ),
                .hidden,
                "系统已有结论（\(status)）时不能重复询问"
            )
        }
    }

    // MARK: - 设置页动作

    func testSettingsAndDeliveryRespectExplicitOptOutAfterSystemAuthorization() {
        for status: LocalNotificationAuthorizationStatus in [.authorized, .provisional, .ephemeral] {
            XCTAssertTrue(NotificationPromptPolicy.settingsEnabled(preference: nil, status: status))
            XCTAssertFalse(NotificationPromptPolicy.settingsEnabled(preference: false, status: status))
            XCTAssertFalse(LocalNotificationAuthorizationPolicy.canDeliver(status: status, userEnabled: false))
            XCTAssertTrue(LocalNotificationAuthorizationPolicy.canDeliver(status: status, userEnabled: true))
        }
        for status: LocalNotificationAuthorizationStatus in [.notDetermined, .denied] {
            XCTAssertFalse(NotificationPromptPolicy.settingsEnabled(preference: nil, status: status))
            XCTAssertTrue(NotificationPromptPolicy.settingsEnabled(preference: true, status: status))
            XCTAssertFalse(LocalNotificationAuthorizationPolicy.canDeliver(status: status, userEnabled: true))
        }
    }

    // MARK: - 文案真实性

    /// quiet-v2：解释卡只剩一行标题。断言它说清「要不要开」、不承诺后台推送、
    /// 不把产品解释搬进 UI。
    func testExplanationIsOneLineWithoutBackgroundPushPromise() {
        let title = NotificationPromptPolicy.explanationTitle
        XCTAssertFalse(title.isEmpty)
        XCTAssertLessThanOrEqual(title.count, 20, "一行标题不超过 20 字")
        XCTAssertFalse(title.contains("\n"), "解释卡只有一行")
        XCTAssertFalse(title.contains("推送"), "不能把本地回前台提示说成推送")
    }

    func testDefaultsKeysAreStable() {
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
