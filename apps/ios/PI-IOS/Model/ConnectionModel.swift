import Foundation
import UIKit
import Combine
import Observation
import PIiOSCore
import PIiOSNet


struct WorkspaceRefreshEvent: Equatable, Sendable {
    let scope: WorkspaceRefreshQueue.Scope
    let projectID: String?
}

@Observable @MainActor
final class ConnectionModel {
    static let deviceRevokedMessage = "服务器已撤销该设备的访问权限"
    /// 请求已发出但连接在回执前中断：服务器可能已经撤销，不能当成「未撤销」或「离线」。
    static let deviceRevokeUnconfirmedMessage =
        "撤销结果未确认：连接在服务器确认前中断，本机凭证尚未改动。请重新连接后确认设备状态，再决定是否重试。"

    nonisolated static let defaultAdaptorInstallReleaseBaseURL = PIAdaptorRelease.defaultPatchedBaseURL

    var state: RACPTunnelState = .offline(reason: nil) {
        didSet {
            if state.isOnline && !oldValue.isOnline { onlineGeneration &+= 1 }
            notifyOnlineWaitersIfNeeded()
            onStateChange?(state)
        }
    }
    private(set) var onlineGeneration = 0
    var providerCatalogGeneration = 0
    @ObservationIgnored var onlineWaiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    var connectionStatus = ConnectionStatus() {
        didSet {
            if connectionStatus.phase == .failed, let hostID = cacheHostID,
               connectionStatus.directFailure?.category == .deviceRevoked || connectionStatus.sshFailure?.category == .deviceRevoked {
                resetTaskBinding(hostID)
            }
        }
    }
    let catalog = HostCatalog()
    let tasks = TaskInbox()
    let workspaceInbox = WorkspaceInbox()
    let workspaceChanges = PassthroughSubject<WorkspaceRefreshEvent, Never>()
    let workspaceStreamEvents = PassthroughSubject<WorkspaceStreamEvent, Never>()
    @ObservationIgnored var taskBindingProvider: ((UUID, String?) -> TaskBinding?)?
    @ObservationIgnored var onCatalogChange: (() -> Void)?
    @ObservationIgnored var onStateChange: ((RACPTunnelState) -> Void)?
    @ObservationIgnored var onLastErrorChange: ((String?) -> Void)?
    var projects: [RACPProjectSummary] {
        get { catalog.projects }
        set {
            catalog.projects = newValue
            onCatalogChange?()
        }
    }
    var sessions: [RACPSessionSummary] {
        get { catalog.sessions }
        set {
            catalog.replaceSessions(newValue)
            onCatalogChange?()
        }
    }
    var info: RACPServerInfo?
    var lastError: String? {
        didSet {
            if lastError != oldValue {
                onLastErrorChange?(lastError)
            }
        }
    }
    /// Invoked when the loopback PI-adaptor port is discovered over SSH so the owner
    /// (AppModel) can persist it onto the host record.
    @ObservationIgnored var onResolvedHostPort: ((UUID, Int) -> Void)?
    @ObservationIgnored var onDirectVerified: ((UUID, String, String) -> Bool)?
    @ObservationIgnored var onBootstrapPairingCommit: ((BootstrapPairingCommit) -> BootstrapPairingCommitResult)?
    @ObservationIgnored var onPrepareHostConnection: ((UUID) -> HostRecord?)?
    @ObservationIgnored var activeAdaptorInstalls: Set<UUID> = []
    @ObservationIgnored var directPreferenceRevisions: [UUID: Int] = [:]
    var hasLoadedCatalog = false
    var catalogLoadStage: RACPCatalogLoadStage?
    var catalogError: String?
    var isRefreshingCatalog: Bool { catalogLoadStage != nil }
    @ObservationIgnored var catalogRefreshTask: Task<Bool, Never>?
    @ObservationIgnored var catalogActivityDuringLoad: [Data: RACPSessionActivity] = [:]
    var legacySessionListActivity: LegacySessionListActivity? {
        get { catalog.legacyActivity }
        set { catalog.legacyActivity = newValue }
    }
    @ObservationIgnored var catalogSnapshotDuringRestore = false
    @ObservationIgnored var catalogRefreshedAt: ContinuousClock.Instant?
    var isTesting = false
    var hostKeyPrompt: HostKeyPrompt?

    var client: RACPClient? { didSet { updateCacheContext() } }
    var offlineCacheReady = false
    var offlineCacheLoadError: String?
    @ObservationIgnored var cacheStatusRevision: UInt64 = 0
    var activeClient: RACPClient? { client }
    /// 会话归档/恢复/删除的全局互斥：视图关闭不会重置或允许重复提交。
    var sessionActionInFlight = false

    func beginSessionAction() -> Bool {
        guard !sessionActionInFlight else { return false }
        sessionActionInFlight = true
        return true
    }

    func endSessionAction() {
        sessionActionInFlight = false
    }
    @ObservationIgnored var updateTask: Task<Void, Never>?
    @ObservationIgnored var statusTask: Task<Void, Never>?
    @ObservationIgnored var candidateClient: RACPClient?
    @ObservationIgnored var candidateTask: Task<Void, Never>?
    @ObservationIgnored var hostCatalogRefreshTask: Task<Void, Never>?
    @ObservationIgnored var hostCatalogRefreshToken: UUID?
    @ObservationIgnored var hostCatalogRefreshPending = false
    @ObservationIgnored var brokers: [UUID: HostKeyPromptBroker] = [:]
    @ObservationIgnored var connectionBrokerID: UUID?
    var connectionGeneration = 0 {
        didSet {
            updateCacheContext()
            tasks.cancelSync()
            invalidateCatalogLoads()
            cancelHostCatalogRefresh()
            legacySessionListActivity = nil
        }
    }
    /// Incremented on disconnect, host switch, or fresh connect. Same-host
    /// SSH→Direct route promotion leaves this unchanged so UI state such as
    /// `WorkspaceStore` routes and drafts survive transparent upgrades.
    private(set) var hostConnectionGeneration = 0
    /// Incremented on same-host SSH→Direct route promotion.
    @ObservationIgnored private(set) var transportPromotionGeneration = 0
    /// 连接代次只读快照。异步回调用它在完成时确认「发起时的连接仍是当前连接」，
    /// 生产代码不得修改代次；测试用访问器见 `#if DEBUG` 的 `connectionGenerationForTesting`。
    var currentConnectionGeneration: Int { connectionGeneration }

    func advanceHostConnectionGeneration() {
        connectionGeneration &+= 1
        hostConnectionGeneration &+= 1
    }

    func advanceTransportPromotionGeneration() {
        connectionGeneration &+= 1
        transportPromotionGeneration &+= 1
    }
    @ObservationIgnored var connectionIntentGeneration = 0
    @ObservationIgnored var catalogGeneration = 0
    /// 仅用于日志连接耗时的起点：connect 开始计时、online/offline 或断开时清空。不参与业务分支。
    @ObservationIgnored var connectLogStartedAt: Date?
    var cacheHostID: UUID? { didSet { updateCacheContext() } }
    @ObservationIgnored var offlineCacheLimit = PersistedState.defaultOfflineCacheLimit
    @ObservationIgnored var cacheStore: SessionCacheStore
    /// 每次真实 RACP client 建立时更新；缓存迟到写入据此拒绝旧连接结果。
    @ObservationIgnored var cacheClientID = UUID() { didSet { updateCacheContext() } }
    struct PendingDraftWrite {
        let lease: OfflineSessionCacheWriteLease
        let sessionID: String
        let text: String
        let idempotencyKey: String?
    }
    @ObservationIgnored var pendingDraftWrite: PendingDraftWrite?
    @ObservationIgnored var draftWriteDebounce = CacheWriteDebounce()
    @ObservationIgnored var draftWriteTask: Task<Void, Never>?
    @ObservationIgnored var sessionCacheWriteTask: Task<Void, Never>?
    @ObservationIgnored var sessionCacheWritePending = false
    @ObservationIgnored var sessionCacheWriteIsStreamingDebounce = false
    @ObservationIgnored var sessionCacheImmediateOnNextSave = false
    @ObservationIgnored var cacheFlushTask: Task<CacheFlushReport?, Never>?
    @ObservationIgnored var cacheFlushGeneration = 0
#if DEBUG
    /// Test-only interleave point between the flush barrier and applying its
    /// result, used to publish a real newer revision from the real save path.
    @ObservationIgnored var afterCacheFlushBarrierHookForTesting: (() async -> Void)?
    @ObservationIgnored var beforeCacheFlushHookForTesting: (() -> Void)?
    @ObservationIgnored var bootstrapRevocationHandlerForTesting: ((Int, String, String, String?) async -> BootstrapStagingRevokeResult)?
#endif
    var currentCatalogHostID: UUID? { cacheHostID }
    /// 当前选中的 HostRecord id（由 AppModel 的 setCacheHostID 保持同步）。
    /// Provider key lookup 用它定位本机 Keychain 中的 (host, provider) 密钥。
    var currentHostID: UUID? { cacheHostID }
    /// 会话内的读写（发送、审批、排队、配置）全部走它。
    let session: SessionController
    /// Unified async Keychain resolver shared by `SessionController` and `WorkspaceStore`.
    let providerCredentials: ProviderCredentialService
#if DEBUG
    var uiTestTerminalTurn: RACPTurnRef?
#endif
    let requestKeys: SessionRequestKeyStore
    @ObservationIgnored var fixtureState = ConnectionFixtureState()
    /// 安装时解析最新稳定版；UI 测试夹具不访问网络。
    let releaseCatalog: any AdaptorReleaseResolving
    @ObservationIgnored var installOutcomes: [UUID: AdaptorInstallRunOutcome] = [:]
    @ObservationIgnored var pendingBootstrapTransports: [UUID: (
        attemptId: String,
        transport: SSHTransport?,
        trust: BootstrapDirectTrust?
    )] = [:]

    func installOutcome(hostID: UUID, attemptId: String) -> AdaptorInstallRunOutcome? {
        guard let outcome = installOutcomes[hostID], outcome.attemptId == attemptId else { return nil }
        return outcome
    }

#if DEBUG
    @ObservationIgnored var retryBootstrapDirectHandlerForTesting: (
        (HostRecord, BootstrapDirectTrust?, String) async -> (verified: Bool, error: String?)
    )?
    @ObservationIgnored var installAdaptorCallCountForTesting = 0
    @ObservationIgnored var clearDirectTrustExecutorForTesting: ((String) async -> Void)?
    @ObservationIgnored var transportCloseExecutorForTesting: (() async -> Void)?
    @ObservationIgnored var bootstrapDirectValidationHandlerForTesting: (() async -> (verified: Bool, error: String?))?

#endif

#if DEBUG
    @ObservationIgnored var disconnectFlushDelayForTesting: TimeInterval = 0
    @ObservationIgnored var candidatePostPromotionDelayForTesting: TimeInterval = 0
    @ObservationIgnored var beforeOldStatusCheckForTesting: (() async -> Void)?
    @ObservationIgnored var skipCandidateRestoreForTesting = false
    var connectionGenerationForTesting: Int { connectionGeneration }
    var candidateClientForTesting: RACPClient? { candidateClient }

#endif

    init(fixture: UITestFixture? = nil, releaseCatalog: (any AdaptorReleaseResolving)? = nil,
         cacheStoreOverride: SessionCacheStore? = nil,
         providerCredentials: ProviderCredentialService? = nil) {
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? PIAdaptorRelease.clientReleaseVersion
        self.releaseCatalog = releaseCatalog
            ?? Self.fixtureReleaseCatalog(for: fixture)
            ?? AdaptorReleaseCatalog(clientVersion: appVersion, compatibilityDefaults: .standard)
        self.providerCredentials = providerCredentials ?? ProviderCredentialService()
        requestKeys = SessionRequestKeyStore(fileURL: fixture == nil ? SessionCacheStore.defaultRequestKeyURL() : nil)
        if let fixture {
            cacheStore = cacheStoreOverride ?? Self.makeFixtureCacheStore(fixture: fixture)
            session = SessionController(requestKeys: requestKeys)
            applyInitialUITestFixture(fixture)
        } else {
            cacheStore = cacheStoreOverride ?? SessionCacheStore(offlineCacheLimit: PersistedState.defaultOfflineCacheLimit)
            session = SessionController(requestKeys: requestKeys)
        }
        offlineCacheReady = cacheStore.status.ready
        offlineCacheLoadError = cacheStore.status.error
        cacheStore.observe { [weak self] status in
            Task { @MainActor [weak self] in
                self?.applyCacheStatus(status)
            }
        }
        session.onAttachedSessionIdChanged = { [weak self] sessionID in
            guard let self else { return }
            self.cacheStore.updateContext(clientID: self.cacheClientID, generation: self.connectionGeneration,
                                          hostID: self.cacheHostID, sessionID: sessionID, active: self.client != nil)
        }
        updateCacheContext()
        session.prepareSubmission = { [weak self] serverID, sessionID, attempt in
            guard let self else { throw CancellationError() }
            return try await self.recordSubmission(serverID: serverID, sessionID: sessionID, attempt: attempt)
        }
        session.pendingSubmission = { [weak self] sessionID, key in
            self?.tasks.index?.submissions.first { $0.sessionID == sessionID && $0.id == key }
        }
        session.confirmedSubmission = { [weak self] key in self?.tasks.index?.confirmedKeys.contains(key) == true }
        session.recordReceipt = { [weak self] binding, attempt, turn in
            guard let self else { throw CancellationError() }
            try await self.recordReceipt(binding: binding, attempt: attempt, turn: turn)
        }
        session.cachedDraft = { [weak self] sessionID in
            guard let self, self.cacheStore.status.ready else { return nil }
            guard let draft = self.cacheStore.cachedDraft(hostID: self.cacheHostID, sessionID: sessionID),
                  self.tasks.index?.confirmedKeys.contains(draft.idempotencyKey) != true else { return nil }
            return draft
        }
        session.onDraftChanged = { [weak self] sessionID, text, idempotencyKey in
            self?.scheduleDraftCache(
                sessionID: sessionID,
                text: text,
                idempotencyKey: idempotencyKey
            )
        }
        session.onSessionWillChange = { [weak self] in
            guard let self, self.hasPendingCacheMutations else { return }
            await self.flushPendingCacheWrites()
        }
        // Key 不落服务器：send 前按当前 host 经由统一的 `ProviderCredentialService`
        // 异步读取本机 Keychain，仅随请求透传；不缓存 key、不写日志，且统一执行
        // pendingHostCredentialCleanup 与旧记录 baseURL 回退。
        session.providerCredential = { [weak self] providerId in
            guard let self, let hostID = self.currentHostID else { return nil }
            return await self.providerCredentials.credential(hostID: hostID, providerId: providerId)
        }
        configureSessionUITestFixture(fixture)
    }

    /// 设置里的「离线缓存上限」变化时同步给缓存层（AC-15.1）。
    func updateOfflineCacheLimit(_ limit: Int) {
        offlineCacheLimit = limit
        cacheStore = cacheStore.withOfflineCacheLimit(limit)
    }

    func setCacheHostID(_ hostID: UUID?, resolveTaskBinding: Bool = true) {
        cacheHostID = hostID
        if resolveTaskBinding {
            selectTaskBinding(hostID.flatMap { taskBindingProvider?($0, nil) })
        }
        applyFixtureHostSelection(hostID)
    }

    func selectTaskBindingIfNeeded(for hostID: UUID?) {
        guard cacheHostID == hostID, tasks.binding?.hostID != hostID else { return }
        selectTaskBinding(hostID.flatMap { taskBindingProvider?($0, nil) })
    }

    /// Provider API keys live only in the local Keychain, scoped by (host, provider).
    /// The session send path resolves the key through here; the value must never be
    /// logged, persisted to the state file, or sent anywhere except `turn/start`.
    func providerKeyForCurrentHost(_ providerId: String) -> String? {
        guard let hostID = cacheHostID else { return nil }
        return KeychainStore.loadProviderKey(hostID: hostID, providerId: providerId)
    }

    var cacheTurnLimit: Int { cacheStore.turnLimit }
    /// Compatibility alias; the configured unit is a complete turn.
    var cacheItemLimit: Int { cacheTurnLimit }

}
