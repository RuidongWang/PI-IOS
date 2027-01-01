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
    /// `ActivityKit.Activity` is thread-safe for `update`/`end` but not marked `Sendable`
    /// in the iOS SDK; box it cleanly so `@MainActor` calls don't trigger region-isolation warnings.
    private struct SendableActivity: @unchecked Sendable {
        let activity: Activity<PITaskActivityAttributes>
    }

    private var currentActivity: Activity<PITaskActivityAttributes>?
    private var activeSessionID: String?
    private var activeStartedAt: Date?
    private var lastPublishedState: PITaskActivityAttributes.ContentState?
#endif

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
#if canImport(ActivityKit)
        guard !isUITestFixture else { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }

        guard let sessionID, !sessionID.isEmpty else {
            endAll(immediate: true)
            return
        }

        if isRunning || pendingApprovalTool != nil {
            let phase: PITaskActivityAttributes.Phase = pendingApprovalTool != nil ? .awaitingApproval : .running
            let clampedTool = pendingApprovalTool.map { Self.clamped($0, limit: 48) }
            let label = clampedTool.map { "待审批 · \($0)" }
                ?? (toolCount > 0 ? "执行中 · \(toolCount) 步" : "执行中")
            let contentState = PITaskActivityAttributes.ContentState(
                phase: phase,
                statusLabel: label,
                toolCount: toolCount,
                approvalToolName: clampedTool,
                updatedAt: Date()
            )

            if activeSessionID == sessionID, let activity = currentActivity, activity.activityState == .active {
                guard shouldUpdate(from: lastPublishedState, to: contentState) else { return }
                lastPublishedState = contentState
                let boxed = SendableActivity(activity: activity)
                Task {
                    await boxed.activity.update(ActivityContent(state: contentState, staleDate: Date().addingTimeInterval(1800)))
                }
            } else {
                startNew(
                    sessionID: sessionID,
                    sessionTitle: Self.clamped(sessionTitle, limit: 80),
                    hostName: Self.clamped(hostName, limit: 48),
                    projectName: projectName.map { Self.clamped($0, limit: 48) },
                    state: contentState
                )
            }
            return
        }

        // 任务结束：同会话展示终态后自动收起；若已切到另一条空闲会话，则立刻清理旧会话的活动避免泄漏。
        if let activity = currentActivity, activity.activityState == .active {
            if activeSessionID == sessionID {
                let failed = lastTurnStatus == "failed" || lastTurnStatus == "interrupted" || lastTurnStatus == "cancelled" || lastTurnStatus == "canceled"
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
                let boxed = SendableActivity(activity: activity)
                Task {
                    await boxed.activity.end(
                        ActivityContent(state: finalState, staleDate: nil),
                        dismissalPolicy: .after(Date().addingTimeInterval(20))
                    )
                }
            } else {
                endAll(immediate: true)
            }
        }
#endif
    }

    func endAll(immediate: Bool = false) {
#if canImport(ActivityKit)
        let boxedExisting = currentActivity.map(SendableActivity.init)
        currentActivity = nil
        activeSessionID = nil
        activeStartedAt = nil
        lastPublishedState = nil
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let keepID: @MainActor () -> String? = { [weak self] in self?.currentActivity?.id }
        Task { @MainActor in
            if let boxedExisting {
                await boxedExisting.activity.end(nil, dismissalPolicy: immediate ? .immediate : .default)
            }
            let activities = Activity<PITaskActivityAttributes>.activities.map(SendableActivity.init)
            for boxed in activities {
                if let currentID = keepID(), boxed.activity.id == currentID { continue }
                await boxed.activity.end(nil, dismissalPolicy: immediate ? .immediate : .default)
            }
        }
#endif
    }

#if canImport(ActivityKit)
    private static func clamped(_ text: String, limit: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > limit else { return trimmed }
        return String(trimmed.prefix(limit)) + "…"
    }

    private func startNew(
        sessionID: String,
        sessionTitle: String,
        hostName: String,
        projectName: String?,
        state: PITaskActivityAttributes.ContentState
    ) {
        if let previous = currentActivity {
            let boxed = SendableActivity(activity: previous)
            Task { await boxed.activity.end(nil, dismissalPolicy: .immediate) }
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
#endif
}
