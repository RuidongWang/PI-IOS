import Foundation
#if canImport(ActivityKit)
import ActivityKit
#endif
import PIiOSCore

/// 本地灵动岛与锁屏 Live Activity 生命周期管理器（不依赖服务端改动或 APNs）。
@MainActor
final class LiveActivityManager {
    static let shared = LiveActivityManager()

    private init() {}

#if canImport(ActivityKit)
    private var currentActivity: Activity<PITaskActivityAttributes>?
    private var activeSessionID: String?
    private var activeStartedAt: Date?
    private var lastPublishedState: PITaskActivityAttributes.ContentState?

    func sync(
        isRunning: Bool,
        pendingApprovalTool: String?,
        toolCount: Int,
        lastTurnStatus: String?,
        sessionID: String?,
        sessionTitle: String,
        hostName: String,
        projectName: String?,
        isUITestFixture: Bool
    ) {
        guard !isUITestFixture else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        guard let sessionID, !sessionID.isEmpty else {
            endAll(immediate: true)
            return
        }

        if isRunning || pendingApprovalTool != nil {
            let phase: PITaskActivityAttributes.Phase = pendingApprovalTool != nil ? .awaitingApproval : .running
            let label = pendingApprovalTool.map { "待审批 · \($0)" }
                ?? (toolCount > 0 ? "执行中 · \(toolCount) 步" : "执行中")
            let contentState = PITaskActivityAttributes.ContentState(
                phase: phase,
                statusLabel: label,
                toolCount: toolCount,
                approvalToolName: pendingApprovalTool,
                updatedAt: Date()
            )

            if activeSessionID == sessionID, let activity = currentActivity, activity.activityState == .active {
                guard shouldUpdate(from: lastPublishedState, to: contentState) else { return }
                lastPublishedState = contentState
                Task {
                    await activity.update(ActivityContent(state: contentState, staleDate: Date().addingTimeInterval(1800)))
                }
            } else {
                startNew(
                    sessionID: sessionID,
                    sessionTitle: sessionTitle,
                    hostName: hostName,
                    projectName: projectName,
                    state: contentState
                )
            }
            return
        }

        // 任务结束：若之前有对应会话的 Live Activity，展示终态后由系统自动收起。
        if activeSessionID == sessionID, let activity = currentActivity, activity.activityState == .active {
            let failed = lastTurnStatus == "failed" || lastTurnStatus == "interrupted" || lastTurnStatus == "cancelled"
            let finalState = PITaskActivityAttributes.ContentState(
                phase: failed ? .failed : .completed,
                statusLabel: failed ? "任务已结束" : "已完成",
                toolCount: toolCount,
                approvalToolName: nil,
                updatedAt: Date()
            )
            lastPublishedState = nil
            currentActivity = nil
            activeSessionID = nil
            activeStartedAt = nil
            Task {
                await activity.end(
                    ActivityContent(state: finalState, staleDate: nil),
                    dismissalPolicy: .after(Date().addingTimeInterval(20))
                )
            }
        }
    }

    func endAll(immediate: Bool = false) {
        let existing = currentActivity
        currentActivity = nil
        activeSessionID = nil
        activeStartedAt = nil
        lastPublishedState = nil
        Task {
            if let existing {
                await existing.end(nil, dismissalPolicy: immediate ? .immediate : .default)
            }
            for activity in Activity<PITaskActivityAttributes>.activities {
                await activity.end(nil, dismissalPolicy: immediate ? .immediate : .default)
            }
        }
    }

    private func startNew(
        sessionID: String,
        sessionTitle: String,
        hostName: String,
        projectName: String?,
        state: PITaskActivityAttributes.ContentState
    ) {
        if let previous = currentActivity {
            Task { await previous.end(nil, dismissalPolicy: .immediate) }
        }
        let startedAt = Date()
        let attributes = PITaskActivityAttributes(
            sessionID: sessionID,
            sessionTitle: sessionTitle,
            hostName: hostName,
            projectName: projectName,
            startedAt: startedAt
        )
        do {
            let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(1800))
            currentActivity = try Activity.request(attributes: attributes, content: content, pushType: nil)
            activeSessionID = sessionID
            activeStartedAt = startedAt
            lastPublishedState = state
        } catch {
            PILog.warn("LiveActivity", "start failed: \(error.localizedDescription)")
        }
    }

    private func shouldUpdate(
        from previous: PITaskActivityAttributes.ContentState?,
        to next: PITaskActivityAttributes.ContentState
    ) -> Bool {
        guard let previous else { return true }
        return previous.phase != next.phase
            || previous.statusLabel != next.statusLabel
            || previous.toolCount != next.toolCount
            || previous.approvalToolName != next.approvalToolName
    }
#else
    func sync(
        isRunning: Bool,
        pendingApprovalTool: String?,
        toolCount: Int,
        lastTurnStatus: String?,
        sessionID: String?,
        sessionTitle: String,
        hostName: String,
        projectName: String?,
        isUITestFixture: Bool
    ) {}

    func endAll(immediate: Bool = false) {}
#endif
}
