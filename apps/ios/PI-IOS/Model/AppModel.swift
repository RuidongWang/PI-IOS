import Foundation
import Combine
import Observation
import SwiftUI
import UIKit
import PIiOSCore
import PIiOSNet

/// 本机「默认模型」：哪条服务的哪个模型，以及它声明的默认思考档位。
///
/// host 级单选，来源是本机 provider 记录（见 `ProviderDefaultModelRecorder`）。
struct DefaultModelSelection: Equatable {
    let providerId: String
    let modelId: String
    let displayName: String
    let thinkingLevel: String?

    var label: String { displayName }
}

/// 应用状态：三个根页的导航状态、本机服务器记录、本机偏好、提示。
///
/// 本机记录 + 偏好 + 提示；隧道/RACP 的实时状态在 `connection`（`ConnectionModel`）里，
/// 界面只读它的真实值，不自行推断在线。
@MainActor
final class AppModel: ObservableObject {
    /// 四个一级入口（工作台 / Bots / 项目 / 设置）。
    enum Root: String, CaseIterable, Identifiable {
        case projects
        case conversation
        case workspace
        case settings

        var id: String { rawValue }

        var title: String {
            switch self {
            case .projects: return "项目"
            case .conversation: return "工作台"
            case .workspace: return "Bots"
            case .settings: return "设置"
            }
        }

        var icon: String {
            switch self {
            case .conversation: return "rectangle.stack"
            case .workspace: return "person.3"
            case .projects: return "folder"
            case .settings: return "gearshape"
            }
        }
    }

    @MainActor
    @Observable
    final class NavigationState {
        var root: Root = .settings
        var isShowingConversation = false
        var workspacePopToRootToken = 0
        var showingOnboarding = false
        var taskSheet: TaskSheet?
        var lastSessionId: String?
        var lastProjectId: String?
        var lastSessionByHost: [String: String] = [:]
        var lastProjectByHost: [String: String] = [:]
        var collapsedProjectGroups: [String] = []
        var projectBrowserPaths: [String: String] = [:]
        var resumedSessionUpdates = ForegroundSessionUpdateMarkers()
    }

    @Published var hosts: [HostRecord] = []
    var pendingHostCredentialCleanup: [UUID: String] = [:]
    @Published var offlineCacheLimit: Int = PersistedState.defaultOfflineCacheLimit
    /// 运行日志配置（设置 → 日志）。读取自本机状态文件，改动立即生效并持久化。
    @Published var logConfiguration: PILogConfiguration = .default
    /// 运行日志内核。默认即全局单例；测试可注入临时目录，避免污染真实 App 容器。
    let logStore: PILogger
    @Published var modelProviders: [StoredModelProvider] = []
    let bindings = CatalogBindings()
    var projectBindings: [StoredProjectBinding] {
        get { bindings.projects.values }
        set { bindings.projects.replace(with: newValue) }
    }
    var sessionBindings: [StoredSessionBinding] {
        get { bindings.sessions.values }
        set { bindings.sessions.replace(with: newValue) }
    }
    let navigation = NavigationState()
    var readingPositionsByHost: [String: [String: ConversationReadingPosition]] = [:]
    /// 本机状态文件读取异常时的说明；nil 表示正常。
    @Published var loadWarning: String?
    /// 最近一次写入本机文件失败的原因；nil 表示正常。
    @Published var saveError: String?
    /// 唯一待交付的设置域导航意图（契约 §2）。见 `AppModel+Hosts.swift` 的 `showSettings(_:)`。
    @Published var pendingSettingsIntent: SettingsNavigationIntent?

    /// 隧道与 RACP 的实时状态（服务器页测试连接、设置页状态、项目页列表都读它）。
    let connection: ConnectionModel
    let usesUITestFixture: Bool
    var tunnelObservation: AnyCancellable?
    var pendingMetadataHostID: UUID?
    var connectionErrorObservation: AnyCancellable?
    var hostSwitchGeneration = 0
    var openingTaskNotice = false
    var foregroundNotificationTransitionID: UUID?
    var deferredReadingPositionTask: Task<Void, Never>?
    var readingPositionsDirty = false
    var readingPositionMigrationPending = false
    var readingPositionWriteGeneration: UInt64 = 0
    var automaticStatePersistenceTask: Task<Void, Never>?
    var automaticStatePersistencePending = false
    var canPersistLoadedState = true
    let stateFileURL: URL?
    var persistenceGeneration: UInt64 = 0
    var pendingHostID: UUID?
    var providerConnectionGeneration = 0
    var providerIdentityGeneration = 0
    /// U15: monotonic per-host-record identity generation. Bumped whenever an
    /// install target's SSH identity or endpoint-port fields change, so an install
    /// that started before the edit can never commit its token to the new record.
    var installIdentityGenerations: [UUID: Int] = [:]
#if DEBUG
    /// Test-only persistence override; never set outside PI-IOSTests.
    var persistenceOverrideForTesting: (() -> Bool)?
    /// Test-only interleave point after the state-file barrier produced a result
    /// but before the flush applies it. Lets tests make a newer accepted write
    /// fail in that gap.
    var afterPersistBarrierHookForTesting: (() -> Void)?
#endif
    var foregroundResumeTracker = ForegroundResumeTracker()
    var root: Root { navigation.root }
    @Published var toast: PIToast?
    /// 离线草稿暂存（key = "<hostID>:<sessionID>"），联网附着后自动带入输入栏。
    @Published var offlineDrafts: [String: String] = [:]
    /// 上次打开的会话与项目（AC-18.6：切回 host / 重启后恢复上下文）。
    var lastSessionId: String? { navigation.lastSessionId }
    var lastProjectId: String? { navigation.lastProjectId }

    /// `seed` is a test-only injection of persisted state; the app always uses the
    /// default (load from the state file).
    init(
        seed: PersistedState? = nil,
        stateFileURL: URL? = nil,
        connectionOverride: ConnectionModel? = nil,
        logStore: PILogger = PILog.shared
    ) {
        self.stateFileURL = stateFileURL
        let loadStartedAt = Date()
        let fixture = seed == nil ? UITestFixture.current : nil
        self.logStore = fixture?.makeLogStore() ?? logStore
        usesUITestFixture = fixture != nil
        connection = connectionOverride ?? ConnectionModel(fixture: fixture)
        let outcome: StateFile.LoadOutcome
        if let seed {
            outcome = StateFile.LoadOutcome(state: seed, warning: nil)
        } else if let fixture {
            outcome = StateFile.LoadOutcome(state: fixture.state, warning: nil)
        } else if let stateFileURL {
            outcome = StateFile.load(from: stateFileURL)
        } else {
            outcome = StateFile.load()
        }
        hosts = outcome.state.hosts
        pendingHostCredentialCleanup = outcome.state.pendingHostCredentialCleanup ?? [:]
        offlineCacheLimit = outcome.state.offlineCacheLimit
        modelProviders = outcome.state.modelProviders
        navigation.lastSessionId = outcome.state.lastSessionId
        navigation.lastProjectId = outcome.state.lastProjectId
        projectBindings = outcome.state.projectBindings
        sessionBindings = outcome.state.sessionBindings
        navigation.lastSessionByHost = outcome.state.lastSessionByHost
        navigation.lastProjectByHost = outcome.state.lastProjectByHost
        navigation.collapsedProjectGroups = outcome.state.collapsedProjectGroups
        navigation.projectBrowserPaths = outcome.state.projectBrowserPaths
        if usesUITestFixture {
            readingPositionsByHost = outcome.state.readingPositionsByHost
        } else if let storedPositions = ReadingPositionStore.load(from: readingPositionsFileURL) {
            readingPositionsByHost = storedPositions
        } else {
            readingPositionsByHost = outcome.state.readingPositionsByHost
            if !readingPositionsByHost.isEmpty {
                let saved = ReadingPositionStore.save(readingPositionsByHost, to: readingPositionsFileURL)
                readingPositionMigrationPending = !saved
                readingPositionsDirty = !saved
            }
        }
        if let host = hosts.first(where: { $0.isCurrent }) ?? hosts.first {
            if navigation.lastProjectByHost[host.id.uuidString] == nil {
                navigation.lastProjectByHost[host.id.uuidString] = outcome.state.lastProjectId
            }
            if navigation.lastSessionByHost[host.id.uuidString] == nil {
                navigation.lastSessionByHost[host.id.uuidString] = outcome.state.lastSessionId
            }
        }
        loadWarning = outcome.warning
        canPersistLoadedState = outcome.canSave
        logConfiguration = outcome.state.logConfiguration
        if !usesUITestFixture { restoreOfflineDrafts() }
        applyLogConfiguration()
        installProviderAPIKeyResolver()
        if let warning = outcome.warning {
            self.logStore.log(level: .warn, category: "StateFile", message: warning)
        }
        if seed == nil, !usesUITestFixture {
            retryHostCredentialCleanup()
            migrateLegacyDeviceTokens()
            recoverPromotedInstallReceipts()
        }
        let resumable = currentHost.map { host in
            guard let sessionID = lastSessionID(for: host.id), let binding = sessionBinding(hostID: host.id, sessionID: sessionID),
                  !binding.isDeleted, !binding.isArchived else { return false }
            guard let projectID = binding.projectID else { return true }
            return !isProjectArchived(hostID: host.id, projectID: projectID) && !isProjectDeleted(hostID: host.id, projectID: projectID)
        } ?? false
        navigation.root = LandingRule.initialRoot(hosts: hosts, resumableSession: resumable)
        connection.updateOfflineCacheLimit(offlineCacheLimit)
        connection.workspaceInbox.filterForDisplay = { [weak self] summary in
            guard let self else { return nil }
            let hostID = summary.binding.hostID
            let connection = self.connection
            let hasCatalog = connection.currentCatalogHostID == hostID && connection.state.isOnline &&
                connection.hasLoadedCatalog && connection.catalogError == nil
            let projects = hasCatalog ? connection.catalog.activeProjectIDs : nil
            return summary.visible(to: connection.tasks.binding, on: self.currentHost?.id, projects: projects) { projectID in
                self.isProjectHidden(hostID: hostID, projectID: projectID)
            }
        }
        connection.taskBindingProvider = { [weak self] hostID, verifiedID in
            guard let self, !self.usesUITestFixture, let index = self.hosts.firstIndex(where: { $0.id == hostID }),
                  self.hosts[index].pairedAt != nil, let deviceID = KeychainStore.loadDeviceId(hostID: hostID),
                  !deviceID.isEmpty else { return nil }
            if self.hosts[index].adaptorHostId == nil, let verifiedID, !verifiedID.isEmpty {
                self.hosts[index].adaptorHostId = verifiedID
                self.scheduleAutomaticPersist()
            }
            guard let serverID = self.hosts[index].adaptorHostId, !serverID.isEmpty,
                  verifiedID == nil || verifiedID == serverID else { return nil }
            return TaskBinding(hostID: hostID, serverID: serverID, deviceID: deviceID)
        }
        connection.setCacheHostID(hosts.first(where: { $0.isCurrent })?.id ?? hosts.first?.id)
        connection.onResolvedHostPort = { [weak self] hostID, port in
            self?.applyDiscoveredHostPort(hostID: hostID, port: port)
        }
        connection.onDirectVerified = { [weak self] hostID, endpoint, adaptorHostId in
            self?.markDirectVerified(
                id: hostID,
                endpoint: endpoint,
                adaptorHostId: adaptorHostId
            ) ?? false
        }
        connection.onBootstrapPairingCommit = { [weak self] commit in
            guard let self else { return .staleTarget }
            return self.completeAdaptorInstallation(commit)
        }
        connection.onPrepareHostConnection = { [weak self] hostID in
            self?.prepareHostConnection(id: hostID)
        }
        observeTunnelState()
        observeRemoteMetadata()
        observeConnectionErrors()
        if !usesUITestFixture {
            let loadMilliseconds = Int((Date().timeIntervalSince(loadStartedAt) * 1000).rounded())
            self.logStore.log(
                level: .info,
                category: "App",
                message: "启动 \(Self.appVersionText) system=\(UIDevice.current.systemVersion) "
                    + "device=\(UIDevice.current.model) 状态读取 \(loadMilliseconds)ms hosts=\(hosts.count) "
                    + "日志=\(logConfiguration.isEnabled ? "on" : "off")/\(logConfiguration.level.label) binary=\(PIBuildIdentity.current)"
            )
        }
#if DEBUG
        if usesUITestFixture {
            // 夹具默认落在工作台（.conversation 根页），空夹具无主机时保持 .settings 或工作台空态。
            if !hosts.isEmpty {
                let requestedRoot = ProcessInfo.processInfo.environment["PI_IOS_UI_FIXTURE_ROOT"]
                    .flatMap(Root.init(rawValue:))
                navigation.root = requestedRoot ?? .conversation
                navigation.isShowingConversation = false
            }
            return
        }
#endif
        Task { [weak self] in
            await self?.connectCurrentHostIfPaired()
        }
    }

    /// Migrate endpoint-scoped device tokens from pre-UUID builds without ever
    /// letting a second PI-adaptor inherit the first PI-adaptor's token.
    func migrateLegacyDeviceTokens() {
        var changed = false
        let groups = Dictionary(grouping: hosts) { host in
            KeychainStore.account(username: host.username, host: host.host, port: host.port)
        }
        for (legacyAccount, group) in groups {
            let unscoped = group.filter { !KeychainStore.hasScopedDeviceToken(hostID: $0.id) }
            if group.count == 1,
               let host = group.first,
               host.pairedAt != nil,
               host.hostPort != nil {
                if KeychainStore.migrateLegacyDeviceToken(
                    hostID: host.id,
                    legacyAccount: legacyAccount
                ) {
                    KeychainStore.deleteLegacyDeviceToken(account: legacyAccount)
                    continue
                }
            }

            // A legacy token cannot prove which pi-host port issued it. Fail
            // closed and require each ambiguous PI-adaptor to pair again.
            for host in unscoped {
                guard let index = hosts.firstIndex(where: { $0.id == host.id }),
                      hosts[index].pairedAt != nil
                else { continue }
                hosts[index].pairedAt = nil
                hosts[index].tunnelUpAt = nil
                changed = true
            }
            // The ambiguous legacy value must not survive until deleting a PI-adaptor
            // later makes the group look attributable again.
            KeychainStore.deleteLegacyDeviceToken(account: legacyAccount)
        }
        if changed {
            persist()
            if loadWarning == nil {
                loadWarning = "旧版本的部分设备令牌无法唯一归属到 PI-adaptor，已要求重新配对。"
            }
        }
    }

    /// 记住当前项目（切换 host 后用于恢复）。
    func rememberProject(_ projectId: String?) {
        let hostKey = currentHost?.id.uuidString
        guard lastProjectId != projectId || hostKey.flatMap({ navigation.lastProjectByHost[$0] }) != projectId else { return }
        navigation.lastProjectId = projectId
        if let hostKey { navigation.lastProjectByHost[hostKey] = projectId }
        scheduleAutomaticPersist()
    }

    /// 记住当前会话（切换 host 后用于恢复）。
    func rememberSession(_ sessionId: String?) {
        defer { scheduleAutomaticPersist() }
        navigation.lastSessionId = sessionId
        guard let hostID = currentHost?.id else { return }
        if let sessionId {
            foregroundResumeTracker.open(hostID: hostID, sessionID: sessionId)
            navigation.resumedSessionUpdates.open(hostID: hostID, sessionID: sessionId)
            navigation.lastSessionByHost[hostID.uuidString] = sessionId
            if let index = bindings.sessions.index(hostID: hostID, id: sessionId) {
                var binding = bindings.sessions[index]
                let now = Date()
                binding.lastOpenedAt = now
                binding.isUnread = false
                binding.updatedAt = now
                bindings.sessions[index] = binding
            }
        } else {
            navigation.lastSessionByHost.removeValue(forKey: hostID.uuidString)
        }
    }

    /// 离线缓存行被显式点选时，把它记在该 PI-adaptor 名下。
    ///
    /// 不能靠“缓存列表第一条”猜会话；同一进程切换 PI-adaptor 或重启后都要按 PI-adaptor 恢复用户的选择。
    func selectCachedSession(hostID: UUID, sessionID: String) {
        guard hosts.contains(where: { $0.id == hostID }) else { return }
        foregroundResumeTracker.open(hostID: hostID, sessionID: sessionID)
        navigation.resumedSessionUpdates.open(hostID: hostID, sessionID: sessionID)
        if let index = bindings.sessions.index(hostID: hostID, id: sessionID), bindings.sessions[index].isUnread {
            bindings.sessions[index].isUnread = false
        }
        navigation.lastSessionId = sessionID
        navigation.lastSessionByHost[hostID.uuidString] = sessionID
        scheduleAutomaticPersist()
    }

    func cachedSessionSelectionID(for hostID: UUID) -> String? {
        navigation.lastSessionByHost[hostID.uuidString]
    }

    private static let offlineDraftsDefaultsKey = "piios.offlineDrafts.v2"
    private static let legacyDraftsKey = "piios.offlineDrafts.v1"

    private func restoreOfflineDrafts() {
        let defaults = UserDefaults.standard
        var sealed = defaults.dictionary(forKey: Self.offlineDraftsDefaultsKey) as? [String: String] ?? [:]
        offlineDrafts = sealed.compactMapValues { OfflineCacheCipher.openOrNil($0) }
        guard var legacy = defaults.dictionary(forKey: Self.legacyDraftsKey) as? [String: String] else { return }
        for (key, value) in legacy where sealed[key] == nil {
            offlineDrafts[key] = value
            if let encrypted = try? OfflineCacheCipher.seal(value), OfflineCacheCipher.openOrNil(encrypted) == value {
                sealed[key] = encrypted
            }
        }
        defaults.set(sealed, forKey: Self.offlineDraftsDefaultsKey)
        legacy = legacy.filter { sealed[$0.key] == nil }
        defaults.set(legacy.isEmpty ? nil : legacy, forKey: Self.legacyDraftsKey)
    }

    private func offlineDraftKey(hostID: UUID, sessionID: String) -> String {
        "\(hostID.uuidString):\(sessionID)"
    }

    func offlineDraft(hostID: UUID, sessionID: String) -> String {
        offlineDrafts[offlineDraftKey(hostID: hostID, sessionID: sessionID)] ?? ""
    }

    func setOfflineDraft(_ text: String, hostID: UUID, sessionID: String) {
        let key = offlineDraftKey(hostID: hostID, sessionID: sessionID)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            offlineDrafts.removeValue(forKey: key)
        } else {
            offlineDrafts[key] = text
        }
        guard !usesUITestFixture else { return }
        var stored = (UserDefaults.standard.dictionary(forKey: Self.offlineDraftsDefaultsKey) as? [String: String]) ?? [:]
        if trimmed.isEmpty {
            stored.removeValue(forKey: key)
        } else {
            guard let encrypted = try? OfflineCacheCipher.seal(text) else {
                loadWarning = "无法加密草稿，本次修改仅保留在内存中。"
                return
            }
            stored[key] = encrypted
        }
        UserDefaults.standard.set(stored, forKey: Self.offlineDraftsDefaultsKey)
        if var legacy = UserDefaults.standard.dictionary(forKey: Self.legacyDraftsKey), legacy.removeValue(forKey: key) != nil {
            UserDefaults.standard.set(legacy.isEmpty ? nil : legacy, forKey: Self.legacyDraftsKey)
        }
    }

    @discardableResult
    func takeOfflineDraftIfNeeded(hostID: UUID, sessionID: String) -> String? {
        let existing = offlineDraft(hostID: hostID, sessionID: sessionID)
        guard !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        setOfflineDraft("", hostID: hostID, sessionID: sessionID)
        return existing
    }

    func captureBackgroundBaseline() {
        let snapshot = foregroundSnapshot()
        foregroundResumeTracker.capture(snapshot)
        guard let snapshot else {
            foregroundNotificationTransitionID = nil
            return
        }
        let transitionID = UUID()
        foregroundNotificationTransitionID = transitionID
        LocalNotificationCoordinator.shared.beginForegroundTransition(
            id: transitionID,
            baseline: notificationBaseline(from: snapshot)
        )
    }

    var hasPendingForegroundResume: Bool { foregroundResumeTracker.hasPendingResume }

    func resumeFromBackground() async {
        guard !Task.isCancelled, let ticket = foregroundResumeTracker.beginResume() else { return }
        defer { foregroundResumeTracker.retry(ticket) }
        let resumeStartedAt = ContinuousClock.now
        let deadline = Date().addingTimeInterval(30)
        let hostID = ticket.baseline.hostID
        guard let host = currentHost, host.id == hostID else {
            foregroundResumeTracker.capture(nil)
            return
        }
        guard host.pairedAt != nil else {
            foregroundResumeTracker.capture(nil)
            foregroundNotificationTransitionID = nil
            return
        }
        let onlineAndAlive: Bool
        if connection.state.isOnline {
            onlineAndAlive = await connection.verifyConnectionLiveness()
        } else {
            onlineAndAlive = false
        }
        if !onlineAndAlive {
            // 离线，或界面仍显示在线但挂起期间 socket 已被回收/网络已切换：
            // 主动重建连接，不能继续等 10s 心跳 + 5s 超时 ×2 才暴露断开。
            let generation = hostSwitchGeneration &+ 1
            await setCurrentHost(id: hostID, waitForOnline: false)
            guard hostSwitchGeneration == generation else { return }
        }
        let generation = hostSwitchGeneration
        let onlineBudget = max(0.1, deadline.timeIntervalSinceNow)
        guard !Task.isCancelled,
              await connection.waitUntilOnline(timeout: onlineBudget),
              !Task.isCancelled, hostSwitchGeneration == generation, currentHost?.id == hostID,
              connection.currentCatalogHostID == hostID
        else { return }
        let connectionGeneration = connection.currentConnectionGeneration
        connection.scheduleTaskSync()
        let catalogBudget = max(0.1, deadline.timeIntervalSinceNow)
        async let catalogReady = connection.refreshRemote(
            timeout: catalogBudget,
            freshSince: resumeStartedAt
        )
        if connection.session.openingSessionID == nil,
           let sessionID = connection.session.attachedSessionId ?? lastSessionID(for: hostID) {
            if connection.session.isAttachedCurrent(to: sessionID) {
                if connection.session.isTurnRunning {
                    await connection.session.reconcileTurnStatusWithServer(source: "foreground")
                } else {
                    await connection.session.refreshView(source: "foreground")
                }
            } else {
                await connection.session.attach(sessionId: sessionID, source: "foreground")
                if !Task.isCancelled, hostSwitchGeneration == generation, currentHost?.id == hostID,
                   connection.currentConnectionGeneration == connectionGeneration,
                   connection.session.isAttachedCurrent(to: sessionID), connection.session.trimmedDraft.isEmpty,
                   let offline = takeOfflineDraftIfNeeded(hostID: hostID, sessionID: sessionID) {
                    connection.session.draftText = offline
                }
            }
        }

        guard await catalogReady, !Task.isCancelled,
              hostSwitchGeneration == generation, currentHost?.id == hostID,
              connection.currentConnectionGeneration == connectionGeneration,
              connection.hasCurrentCatalog(since: resumeStartedAt)
        else { return }
        pendingMetadataHostID = nil
        mergeRemoteMetadata(
            hostID: hostID,
            projects: connection.projects,
            sessions: connection.sessions
        )
        guard let snapshot = foregroundSnapshot() else { return }
        let updates = foregroundResumeTracker.complete(ticket, current: snapshot)
        navigation.resumedSessionUpdates.record(updates)
        if let transitionID = foregroundNotificationTransitionID {
            foregroundNotificationTransitionID = nil
            await LocalNotificationCoordinator.shared.completeForegroundTransition(
                id: transitionID,
                current: notificationSnapshot(from: snapshot),
                suppressAlert: connection.tasks.reminders?.enabled == true
            )
        } else if !updates.isEmpty, connection.tasks.reminders?.enabled != true {
            await LocalNotificationCoordinator.shared.notifyUpdates(count: updates.count)
        }
    }

    func notificationBaseline(
        from snapshot: ForegroundResumeSnapshot
    ) -> BackgroundNotificationBaseline {
        BackgroundNotificationBaseline(
            hostID: snapshot.hostID,
            sessionRevisions: snapshot.sessions.compactMapValues(\.revision),
            pendingApprovalIDs: Set(
                snapshot.sessions.values.compactMap(\.pendingApprovalIDs).flatMap { $0 }
            )
        )
    }

    func notificationSnapshot(
        from snapshot: ForegroundResumeSnapshot
    ) -> BackgroundNotificationSnapshot {
        BackgroundNotificationSnapshot(
            hostID: snapshot.hostID,
            sessionRevisions: snapshot.sessions.compactMapValues(\.revision),
            pendingApprovalIDs: Set(
                snapshot.sessions.values.compactMap(\.pendingApprovalIDs).flatMap { $0 }
            )
        )
    }

    func foregroundSnapshot() -> ForegroundResumeSnapshot? {
        guard let hostID = currentHost?.id else { return nil }
        var sessions: [String: ForegroundSessionState] = [:]
        if !connection.hasLoadedCatalog {
            for binding in sessionBindings where binding.hostID == hostID && !binding.isDeleted {
                sessions[binding.sessionID] = ForegroundSessionState(revision: binding.lastKnownRevision)
            }
        }
        for session in connection.sessions where sessionBinding(hostID: hostID, sessionID: session.id)?.isDeleted != true {
            sessions[session.id] = ForegroundSessionState(revision: session.revision, status: session.status)
        }
        let view = connection.session.view
        if let sessionID = connection.session.attachedSessionId, view.sessionId == sessionID,
           sessionBinding(hostID: hostID, sessionID: sessionID)?.isDeleted != true {
            var state = sessions[sessionID] ?? ForegroundSessionState(revision: view.revision)
            state.revision = max(state.revision ?? view.revision, view.revision)
            state.pendingApprovalIDs = Set(view.pendingApprovals.map(\.id))
            sessions[sessionID] = state
        }
        return ForegroundResumeSnapshot(hostID: hostID, sessions: sessions)
    }

    func hasSessionUpdate(hostID: UUID, sessionID: String) -> Bool {
        navigation.resumedSessionUpdates.contains(HostSessionReference(hostID: hostID, sessionID: sessionID))
            || sessionBinding(hostID: hostID, sessionID: sessionID)?.isUnread == true
    }

    func lastProjectID(for hostID: UUID) -> String? {
        navigation.lastProjectByHost[hostID.uuidString]
    }

    func lastSessionID(for hostID: UUID) -> String? {
        navigation.lastSessionByHost[hostID.uuidString]
    }

}
