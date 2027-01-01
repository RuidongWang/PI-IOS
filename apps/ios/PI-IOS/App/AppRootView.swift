import SwiftUI
import UIKit
import PIiOSCore

/// 单手底部原生导航（工作台 / Bot / 项目 / 设置）+ 根级全局浮层。
///
/// iOS 26+ 自动呈液态玻璃浮岛 TabView，iOS 17–25 呈现系统原生半透明标签栏；
/// 进入会话页或工作空间子页时自动隐藏底部标签栏，支持原生左边缘右滑返回。
struct AppRootView: View {
    @Environment(AppModel.self) private var model
    @Environment(ConnectionModel.self) private var connection
    @Environment(ModelsDevCatalogStore.self) private var catalogStore
    private let notificationCoordinator = LocalNotificationCoordinator.shared
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage(NotificationPromptPolicy.userEnabledDefaultsKey)
    private var notificationsEnabled: Bool?
    @AppStorage(NotificationPromptPolicy.explainedDefaultsKey)
    private var notificationsExplained = false
    @State private var notificationStatus: LocalNotificationAuthorizationStatus = .notDetermined
    @State private var showingNotificationPrompt = false
    @State private var workspaceTarget: LocalNotificationRoute?
    @State private var pendingWorkspaceNotice: LocalNotificationRoute?
    @State private var backgroundFlush: BackgroundFlushLease?

    private var selectedRoot: Binding<AppModel.Root> {
        Binding(
            get: { model.navigation.root },
            set: { newRoot in
                if model.navigation.root == newRoot {
                    // 再次点击当前标签回到顶层。
                    if newRoot == .conversation && model.navigation.isShowingConversation {
                        PIHaptics.selection()
                        model.closeConversation()
                    } else if newRoot == .workspace {
                        PIHaptics.selection()
                        model.navigation.workspacePopToRootToken &+= 1
                    }
                } else {
                    model.switchRoot(newRoot)
                }
            }
        )
    }

    private var pendingWorkspaceCount: Int {
        connection.workspaceInbox.visible?.snapshot.counts().pending ?? 0
    }

    var body: some View {
        TabView(selection: selectedRoot) {
            WorkstationScreen(session: connection.session)
                .tabItem {
                    Label(AppModel.Root.conversation.title, systemImage: AppModel.Root.conversation.icon)
                }
                .badge(model.pendingTaskCount)
                .tag(AppModel.Root.conversation)

            WorkspaceRootScreen()
                .tabItem {
                    Label(AppModel.Root.workspace.title, systemImage: AppModel.Root.workspace.icon)
                }
                .badge(pendingWorkspaceCount)
                .tag(AppModel.Root.workspace)

            ProjectsScreen()
                .tabItem {
                    Label(AppModel.Root.projects.title, systemImage: AppModel.Root.projects.icon)
                }
                .tag(AppModel.Root.projects)

            SettingsScreen()
                .tabItem {
                    Label(AppModel.Root.settings.title, systemImage: AppModel.Root.settings.icon)
                }
                .tag(AppModel.Root.settings)
        }
        .tint(PIColor.accent)
        .modifier(TaskNoticeHandler())
        .overlay(alignment: .top) {
            VStack(spacing: PISpacing.s8) {
                toastLayer
                notificationPromptBanner
            }
        }
#if DEBUG
        .overlay(alignment: .bottomLeading) {
            if ProcessInfo.processInfo.environment["PI_IOS_UI_CLIPBOARD_PROBE"] == "1" {
                UIClipboardProbe()
            }
        }
#endif
        .sheet(item: Binding(
            get: { model.navigation.showingOnboarding ? nil : connection.hostKeyPrompt },
            set: { if !model.navigation.showingOnboarding { connection.hostKeyPrompt = $0 } }
        )) { prompt in
            HostKeyConfirmSheet(prompt: prompt) { confirmation in
                connection.respondHostKey(confirmation, operationID: prompt.operationID)
            }
        }
        .sheet(isPresented: Binding(
            get: { model.navigation.showingOnboarding },
            set: { model.navigation.showingOnboarding = $0 }
        )) {
            ServerOnboardingWizard()
        }
        .sheet(item: Binding(get: { model.navigation.taskSheet }, set: { model.navigation.taskSheet = $0 })) { target in
            NavigationStack {
                Group {
                    if let binding = target.binding, let turnID = target.turnID {
                        TaskReportScreen(binding: binding, turnID: turnID)
                    } else {
                        ActiveTasksSection(hostID: target.hostID)
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { model.navigation.taskSheet = nil }
                    }
                }
            }
        }
        .sheet(item: $workspaceTarget) { _ in
            NavigationStack {
                PIPage {
                    PIEmptyState(title: "无法打开此任务", detail: "请连接通知对应的主机并核对设备身份。", icon: "lock")
                }
                .piDetailNavBar("团队任务")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { workspaceTarget = nil }
                    }
                }
            }
        }
        .onChange(of: model.currentHost?.id) { _, _ in
            workspaceTarget = nil
            model.navigation.taskSheet = nil
            LiveActivityManager.shared.endAll(immediate: true)
        }
        .onChange(of: notificationCoordinator.pendingRoute, initial: true) { _, route in
            guard let route else { return }
            handleLocalNotificationRoute(route)
        }
        .task(id: scenePhase == .active ? pendingWorkspaceNotice?.id : nil) {
            guard scenePhase == .active, let route = pendingWorkspaceNotice,
                  case let .workspace(host, scope, project, task) = route.kind else { return }
            // A local notification can cold-launch the app before the credential binding is restored.
            for _ in 0..<150 {
                if let selected = model.currentHost?.id, selected != host { break }
                if let binding = connection.onlineTaskBinding {
                    guard binding.hostID == host, binding.usageScope == scope,
                          connection.info?.supports(.workspace) == true, !model.isProjectHidden(hostID: host, projectID: project) else { break }
                    if model.workspaceProjects(hostID: host).contains(where: { $0.id == project }) {
                        guard !Task.isCancelled, pendingWorkspaceNotice?.id == route.id else { return }
                        pendingWorkspaceNotice = nil
                        workspaceTarget = nil
                        model.closeConversation()
                        model.openWorkspace(projectID: project, runID: task)
                        return
                    }
                }
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            }
            guard !Task.isCancelled, pendingWorkspaceNotice?.id == route.id else { return }
            pendingWorkspaceNotice = nil
            workspaceTarget = route
        }
        .background {
            LiveActivitySyncBridge(session: connection.session)
        }
        .piMessageAlert(title: "本机设置读取异常", message: Binding(
            get: { model.loadWarning },
            set: { if $0 == nil { model.dismissLoadWarning() } }
        ))
        .piMessageAlert(title: "本机记录未能写入", message: Binding(
            get: { model.saveError },
            set: { if $0 == nil { model.dismissSaveError() } }
        ))
        .task(id: model.toast?.id) {
            guard model.toast != nil else { return }
            do {
                try await Task.sleep(nanoseconds: 2_600_000_000)
            } catch {
                return
            }
            model.dismissToast()
        }
        .task(id: scenePhase) {
            guard scenePhase == .active, !model.usesUITestFixture else { return }
            LocalNotificationCoordinator.shared.bootstrap()
            await refreshNotificationStatus()
        }
        .task {
            await catalogStore.loadIfNeeded()
        }
        .onChange(of: model.lastSessionId) { _, _ in
            evaluateNotificationPrompt()
        }
        .onChange(of: notificationsEnabled) { _, _ in evaluateNotificationPrompt() }
        .onChange(of: notificationsExplained) { _, _ in evaluateNotificationPrompt() }
        .onChange(of: scenePhase) { _, phase in
            model.updateLogSceneActive(phase == .active)
            switch phase {
            case .active:
                PILog.info("App", "回到前台")
            case .background:
                PILog.info("App", "进入后台")
            case .inactive:
                break
            @unknown default:
                break
            }
            if phase == .background {
                model.captureBackgroundBaseline()
                backgroundFlush?.cancelAndFinish()
                let lease = BackgroundFlushLease(name: "PI-IOS persistence")
                backgroundFlush = lease
                lease.start(
                    work: {
                        await model.flushForBackground()
                        await model.flushLogsForBackground()
                    },
                    completion: {
                        guard self.backgroundFlush?.version == lease.version else { return }
                        self.backgroundFlush = nil
                    }
                )
            }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                await model.resumeFromBackground()
                guard model.hasPendingForegroundResume else { return }
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    return
                }
            }
        }
    }

    // MARK: - 本地通知动作路由

    private func handleLocalNotificationRoute(_ route: LocalNotificationRoute) {
        notificationCoordinator.consumePendingRoute(id: route.id)
        pendingWorkspaceNotice = nil
        switch route.kind {
        case .workspace:
            pendingWorkspaceNotice = route
        case .openWorkstation:
            model.closeConversation()
            model.switchRoot(.conversation)
        case .openApproval(let sessionID):
            if let sessionID,
               connection.state.isOnline,
               let summary = connection.catalog.session(for: sessionID) {
                model.openCatalogSession(summary, source: "localNotification")
            } else {
                model.closeConversation()
                model.switchRoot(.conversation)
            }
        case .openSession(let sessionID):
            if connection.state.isOnline,
               let summary = connection.catalog.session(for: sessionID) {
                model.openCatalogSession(summary, source: "localNotification")
            } else {
                model.closeConversation()
                model.switchRoot(.conversation)
            }
        }
    }

    @ViewBuilder
    private var toastLayer: some View {
        if let toast = model.toast {
            PIToastView(toast: toast)
                .padding(.top, PISpacing.s8)
                .transition(.opacity)
                .onTapGesture { model.dismissToast() }
        }
    }

    // MARK: - 通知授权说明

    @ViewBuilder
    private var notificationPromptBanner: some View {
        if showingNotificationPrompt {
            VStack(alignment: .leading, spacing: PISpacing.s12) {
                Text(NotificationPromptPolicy.explanationTitle).piCaptionStrong(PIColor.text)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: PISpacing.s8) {
                    PISecondaryButton(title: "稍后") {
                        deferNotificationPrompt()
                    }
                    .accessibilityIdentifier("notifications.later")
                    PIPrimaryButton(title: "启用提醒") {
                        enableNotifications()
                    }
                    .accessibilityIdentifier("notifications.enable")
                }
            }
            .padding(PISpacing.s16)
            .piGlassSurface(cornerRadius: PIRadius.card)
            .shadow(color: PIColor.floatingShadow, radius: 14, y: 5)
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.top, PISpacing.s8)
            .accessibilityIdentifier("notifications.prompt")
        }
    }

    private func refreshNotificationStatus() async {
        let status = await LocalNotificationCoordinator.shared.authorizationStatus()
        guard !Task.isCancelled else { return }
        notificationStatus = status
        evaluateNotificationPrompt()
    }

    private func evaluateNotificationPrompt() {
        guard !model.usesUITestFixture else {
            showingNotificationPrompt = false
            return
        }
        let decision = NotificationPromptPolicy.decision(
            NotificationPromptPolicy.Context(
                status: notificationStatus,
                userEnabled: notificationsEnabled == true,
                explained: notificationsExplained,
                hasResumableWork: model.lastSessionId != nil
            )
        )
        showingNotificationPrompt = decision == .explain
    }

    private func enableNotifications() {
        notificationsEnabled = true
        notificationsExplained = true
        showingNotificationPrompt = false
        Task {
            await LocalNotificationCoordinator.shared.requestAuthorization()
            await refreshNotificationStatus()
        }
    }

    private func deferNotificationPrompt() {
        notificationsExplained = true
        showingNotificationPrompt = false
    }
}

/// 零布局叶视图：仅通过 `@Observable` 监听 `SessionController` 去重后的
/// 5 字段 `liveActivityState`，既不在根 `TabView` 触发重绘，也不会在 25 Hz
/// 流式文本增量期间重新计算 `body`。
private struct LiveActivitySyncBridge: View {
    @Environment(AppModel.self) private var model
    @Environment(ConnectionModel.self) private var connection
    let session: SessionController

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: session.liveActivityState, initial: true) { _, payload in
                sync(payload: payload)
            }
    }

    private func sync(payload: LiveActivitySyncPayload) {
        let key = payload.key
        let sessionID = key.sessionID
        let summary = payload.summary ?? session.attachedSummary
        let hostName = model.currentHost?.name ?? "PI-adaptor"
        let hostID = model.currentHost?.id
        let sessionTitle: String = {
            guard let sessionID, let hostID else { return "会话" }
            let fallback = connection.catalog.title(for: sessionID)
                ?? summary?.title
                ?? "会话"
            return model.sessionDisplayTitle(hostID: hostID, sessionID: sessionID, fallback: fallback)
        }()
        let projectName: String? = {
            guard let sessionID, let hostID,
                  let pid = summary?.projectId ?? model.sessionBinding(hostID: hostID, sessionID: sessionID)?.projectID
            else { return nil }
            return model.projectDisplayName(hostID: hostID, projectID: pid, fallback: pid)
        }()

        LiveActivityManager.shared.sync(
            isRunning: key.isRunning,
            pendingApprovalTool: key.approvalTool,
            toolCount: key.toolCount,
            lastTurnStatus: key.lastTurnStatus,
            sessionID: sessionID,
            sessionTitle: sessionTitle,
            hostName: hostName,
            projectName: projectName,
            isUITestFixture: model.usesUITestFixture
        )
    }
}

#if DEBUG
/// Read-only, in-process clipboard evidence for UI tests. The one-pixel view is
/// non-interactive and exists only when the explicit launch environment opts in.
private struct UIClipboardProbe: View {
    @State private var text = "<empty>"

    var body: some View {
        Text(text)
            .accessibilityIdentifier("uitest.clipboard.contents")
            .frame(width: 1, height: 1)
            .opacity(0.01)
            .allowsHitTesting(false)
            .task {
                while !Task.isCancelled {
                    let raw = UIPasteboard.general.string ?? ""
                    let current = raw.isEmpty ? "<empty>" : raw
                    if current != text { text = current }
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
    }
}
#endif

/// Owns one UIKit background-task assertion and ends it exactly once, whether
/// the ordered flushes finish or the system invokes the expiration handler.
/// The assertion is acquired in `init`, before the persistence `Task` starts.
@MainActor
final class BackgroundFlushLease {
    private static var nextVersion: UInt64 = 0
    let version: UInt64
    private var identifier: UIBackgroundTaskIdentifier = .invalid
    private var task: Task<Void, Never>?
    private var ended = false
    private let endAssertion: (UIBackgroundTaskIdentifier) -> Void

    init(name: String,
         begin: ((_ expiration: @escaping @Sendable () -> Void) -> UIBackgroundTaskIdentifier)? = nil,
         end: ((UIBackgroundTaskIdentifier) -> Void)? = nil) {
        BackgroundFlushLease.nextVersion &+= 1
        version = BackgroundFlushLease.nextVersion
        endAssertion = end ?? { UIApplication.shared.endBackgroundTask($0) }
        let expiration: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.expire() }
        }
        identifier = begin?(expiration)
            ?? UIApplication.shared.beginBackgroundTask(withName: name, expirationHandler: expiration)
    }

    var isActive: Bool { !ended && !Task.isCancelled }

    func start(
        work: @escaping @MainActor () async -> Void,
        completion: @escaping @MainActor () -> Void = {}
    ) {
        guard !ended, task == nil else { return }
        task = Task { @MainActor [self] in
            defer { finish() }
            guard isActive else { return }
            await work()
            guard isActive else { return }
            completion()
        }
    }

    func cancelAndFinish() {
        task?.cancel()
        finish()
    }

    private func expire() {
        task?.cancel()
        finish()
    }

    private func finish() {
        guard !ended else { return }
        ended = true
        task = nil
        let identifier = self.identifier
        self.identifier = .invalid
        guard identifier != .invalid else { return }
        endAssertion(identifier)
    }
}
