import Foundation
import Combine
import PIiOSCore
import UserNotifications

/// 可交互本地通知动作路由（点击通知或通知按钮后由 AppRootView 消费）。
struct LocalNotificationRoute: Identifiable, Equatable {
    enum Kind: Equatable {
        case openWorkstation
        case workspace(host: UUID, scope: String, project: String, task: String)
        case openApproval(sessionID: String?)
        case openSession(sessionID: String)
    }

    let id = UUID()
    let kind: Kind
}

/// 本地通知协调器：管理权限状态、可交互通知分类与前台路由。
@MainActor
final class LocalNotificationCoordinator: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = LocalNotificationCoordinator()

    enum CategoryID {
        static let approval = "PI_TASK_APPROVAL"
        static let update = "PI_TASK_UPDATE"
    }

    enum ActionID {
        static let openApproval = "PI_ACTION_OPEN_APPROVAL"
        static let openWorkstation = "PI_ACTION_OPEN_WORKSTATION"
        static let dismiss = "PI_ACTION_DISMISS"
    }

    @Published var pendingRoute: LocalNotificationRoute?

    private var didBootstrap = false
    private var didAttemptAuthorization = false
    private var foregroundTracker = ForegroundNotificationTracker()

    private nonisolated static var updatesPreference: Bool? {
        UserDefaults.standard.object(forKey: NotificationPromptPolicy.userEnabledDefaultsKey) as? Bool
    }

    func bootstrap() {
        guard !didBootstrap else { return }
        didBootstrap = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self

        let openApproval = UNNotificationAction(
            identifier: ActionID.openApproval,
            title: "立即处理审批",
            options: [.foreground]
        )
        let later = UNNotificationAction(
            identifier: ActionID.dismiss,
            title: "稍后",
            options: []
        )
        let approvalCategory = UNNotificationCategory(
            identifier: CategoryID.approval,
            actions: [openApproval, later],
            intentIdentifiers: [],
            options: []
        )

        let openWorkstation = UNNotificationAction(
            identifier: ActionID.openWorkstation,
            title: "查看进度",
            options: [.foreground]
        )
        let updateCategory = UNNotificationCategory(
            identifier: CategoryID.update,
            actions: [openWorkstation],
            intentIdentifiers: [],
            options: []
        )

        center.setNotificationCategories([approvalCategory, updateCategory])
    }

    /// 当前系统通知权限（只读）：不触发任何系统弹层。
    func authorizationStatus() async -> LocalNotificationAuthorizationStatus {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return Self.authorizationStatus(settings.authorizationStatus)
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        let status = await authorizationStatus()
        guard Self.updatesPreference == true,
              LocalNotificationAuthorizationPolicy.shouldRequest(
                status: status,
                alreadyAttempted: didAttemptAuthorization
              ) else {
            return false
        }
        didAttemptAuthorization = true
        return (try? await UNUserNotificationCenter.current().requestAuthorization(
            options: [.alert, .sound, .badge]
        )) ?? false
    }

    func cancelPendingUpdates() {
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
    }

    func consumePendingRoute(id: UUID) {
        if pendingRoute?.id == id {
            pendingRoute = nil
        }
    }

    func notifyWorkspace(_ item: WorkspaceInboxSnapshot.Item, binding: TaskBinding) async {
        guard Self.updatesPreference == true else { return }
        bootstrap()
        let status = await authorizationStatus()
        guard !Task.isCancelled, Self.updatesPreference == true,
              LocalNotificationAuthorizationPolicy.canDeliver(status: status, userEnabled: true) else { return }
        let content = UNMutableNotificationContent()
        content.title = "团队任务更新"
        content.body = switch item.status {
        case "completed", "accepted": "交付已确认，点按查看报告。"
        case "approval": "有一份交付物等待你验收。"
        case "failed": "团队任务未通过，点按查看原因。"
        case "draft": "例行任务已到期，等待你确认开始。"
        default: "有一项团队任务需要你处理。"
        }
        content.userInfo = ["kind": "workspace", "host": binding.hostID.uuidString, "scope": binding.usageScope,
                            "project": item.projectId, "task": item.id]
        content.categoryIdentifier = CategoryID.update
        let id = "workspace-\(binding.hostID)-\(item.id)"
        let center = UNUserNotificationCenter.current()
        try? await center.add(UNNotificationRequest(identifier: id, content: content,
                                                   trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)))
        if Task.isCancelled || Self.updatesPreference != true { center.removePendingNotificationRequests(withIdentifiers: [id]) }
    }

    func notifyUpdates(count: Int) async {
        guard !foregroundTracker.hasActiveTransition else { return }
        await deliver(
            updatedCount: count,
            approvalCount: 0,
            sessionID: nil,
            identifier: "foreground-update-\(UUID().uuidString)"
        )
    }

    func beginForegroundTransition(
        id: UUID,
        baseline: BackgroundNotificationBaseline
    ) {
        foregroundTracker.begin(transitionID: id, baseline: baseline)
    }

    func completeForegroundTransition(
        id: UUID,
        current: BackgroundNotificationSnapshot,
        suppressAlert: Bool = false
    ) async {
        let decision = foregroundTracker.resolve(transitionID: id, current: current)
        guard !suppressAlert, case let .notify(updatedSessionCount, newApprovalCount) = decision else {
            return
        }
        await deliver(
            updatedCount: updatedSessionCount,
            approvalCount: newApprovalCount,
            sessionID: nil,
            identifier: "foreground-update-\(id.uuidString)"
        )
    }

    /// 在收到新的工具审批请求且 App 不在活跃前台时推送可交互本地通知。
    func notifyApprovalIfNeeded(
        approvalID: String,
        sessionID: String,
        sessionTitle: String,
        toolName: String?
    ) async {
        bootstrap()
        let status = await authorizationStatus()
        guard LocalNotificationAuthorizationPolicy.canDeliver(
            status: status,
            userEnabled: Self.updatesPreference
        ) else { return }

        let content = UNMutableNotificationContent()
        content.title = "需要工具审批"
        let toolLabel = toolName.map { "请求执行 \($0)" } ?? "等待确认操作"
        content.body = "\(sessionTitle) · \(toolLabel)"
        content.sound = .default
        content.categoryIdentifier = CategoryID.approval
        content.userInfo = [
            "kind": "approval",
            "sessionID": sessionID,
            "approvalID": approvalID,
        ]
        let identifier = "approval-\(approvalID)"
        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 0.5, repeats: false)
        )
        try? await UNUserNotificationCenter.current().add(request)
    }

    private func deliver(
        updatedCount: Int,
        approvalCount: Int,
        sessionID: String?,
        identifier: String
    ) async {
        let total = max(updatedCount, approvalCount > 0 ? 1 : 0)
        guard total > 0 else { return }
        bootstrap()
        let status = await authorizationStatus()
        guard LocalNotificationAuthorizationPolicy.canDeliver(
            status: status,
            userEnabled: Self.updatesPreference
        ) else { return }

        let content = UNMutableNotificationContent()
        if approvalCount > 0 {
            content.title = "有 \(approvalCount) 项待审批"
            content.body = updatedCount > 0
                ? "另有 \(updatedCount) 个会话有新进展"
                : "点击立即处理工具审批"
            content.categoryIdentifier = CategoryID.approval
            content.userInfo = ["kind": "approval", "sessionID": sessionID ?? ""]
        } else {
            content.title = "PI-IOS 任务更新"
            content.body = total == 1 ? "1 个会话有新进展" : "\(total) 个会话有新进展"
            content.categoryIdentifier = CategoryID.update
            content.userInfo = ["kind": "update", "sessionID": sessionID ?? ""]
        }
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        )
        let center = UNUserNotificationCenter.current()
        try? await center.add(request)
        if Self.updatesPreference == false {
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
        }
    }

    private static func authorizationStatus(
        _ status: UNAuthorizationStatus
    ) -> LocalNotificationAuthorizationStatus {
        switch status {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .authorized: return .authorized
        case .provisional: return .provisional
        case .ephemeral: return .ephemeral
        @unknown default: return .denied
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler(Self.updatesPreference == false ? [] : [.banner, .sound, .list])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let actionID = response.actionIdentifier
        let userInfo = response.notification.request.content.userInfo
        let kind = userInfo["kind"] as? String
        let host = (userInfo["host"] as? String).flatMap(UUID.init(uuidString:))
        let scope = userInfo["scope"] as? String, project = userInfo["project"] as? String, task = userInfo["task"] as? String
        let sessionID = (userInfo["sessionID"] as? String).flatMap { $0.isEmpty ? nil : $0 }

        Task { @MainActor in
            defer { completionHandler() }
            if actionID == ActionID.dismiss { return }
            if kind == "workspace", let host, let scope, let project, let task {
                self.pendingRoute = LocalNotificationRoute(kind: .workspace(host: host, scope: scope, project: project, task: task))
            } else if actionID == ActionID.openApproval || kind == "approval" {
                self.pendingRoute = LocalNotificationRoute(kind: .openApproval(sessionID: sessionID))
            } else if let sessionID {
                self.pendingRoute = LocalNotificationRoute(kind: .openSession(sessionID: sessionID))
            } else {
                self.pendingRoute = LocalNotificationRoute(kind: .openWorkstation)
            }
        }
    }
}
