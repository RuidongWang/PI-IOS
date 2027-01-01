import Foundation
import CryptoKit
import Observation
import PIiOSCore
import PIiOSNet

#if DEBUG
enum ConversationStabilityIdentity {
    static func digest(orderedItemIDs: [String]) -> String {
        SHA256.hash(data: Data(orderedItemIDs.joined(separator: "\n").utf8))
            .prefix(8).map { String(format: "%02x", $0) }.joined()
    }
}
#endif

@MainActor
final class ConversationTimeline: Equatable {
    let items: [RACPItem]
    private var cachedIndex: ConversationRowIndex?
    var index: ConversationRowIndex {
        if let cachedIndex { return cachedIndex }
        let built = ConversationRowIndex(items: items)
        cachedIndex = built
        return built
    }
#if DEBUG
    private(set) lazy var debugIdentity = ConversationStabilityIdentity.digest(orderedItemIDs: items.map(\.id))
#endif

    init(items: [RACPItem], previous: ConversationTimeline? = nil, tailOnlyMutated: Bool = false) {
        self.items = items
        if let previous, let cached = previous.cachedIndex, let last = items.last,
           previous.items.count == items.count, previous.items.last?.id == last.id,
           tailOnlyMutated || previous.items.dropLast().elementsEqual(items.dropLast()) {
            cachedIndex = cached.replacingLastReply(last)
        }
    }

    nonisolated static func == (left: ConversationTimeline, right: ConversationTimeline) -> Bool {
        left === right
    }
}

enum SessionModelAvailability: Equatable {
    case checking
    case available
    case unavailable(reason: String)
    case unknown(reason: String)

    var allowsSending: Bool { self == .available }

    var displayText: String? {
        switch self {
        case .checking:
            return "正在确认当前模型是否可用"
        case .available:
            return nil
        case .unavailable(let reason):
            return "当前模型不可用：\(reason)"
        case .unknown(let reason):
            return "无法确认当前模型是否可用：\(reason)"
        }
    }
}

struct LiveActivitySyncKey: Equatable, Sendable {
    let sessionID: String?
    let isRunning: Bool
    let approvalTool: String?
    let toolCount: Int
    let lastTurnStatus: String?

    static let empty = LiveActivitySyncKey(
        sessionID: nil,
        isRunning: false,
        approvalTool: nil,
        toolCount: 0,
        lastTurnStatus: nil
    )
}

struct LiveActivitySyncPayload: Equatable, Sendable {
    let key: LiveActivitySyncKey
    let summary: RACPSessionSummary?

    static let empty = LiveActivitySyncPayload(key: .empty, summary: nil)

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key == rhs.key
    }
}

/// Keystrokes should invalidate readers of the draft, not the whole timeline.
@MainActor @Observable
private final class ComposerDraftStore {
    var text = ""
}

/// 会话内的全部写操作（发送 / 中止 / 排队 / 审批 / 提问 / 配置）都经过这里。
///
/// 规则（与契约一致，不做例外处理）：
/// - 写操作一律要求隧道在线；离线时按钮禁用并给出原因，不产生静默失败（AC-15.2 / AC-G1）。
/// - 一次性动作（审批、提问、发送）都会带幂等键：发送的键**持久化**并在重试时复用（AC-14.4）。
/// - 提交审批用快照里该卡自己的 `revision`；卡片已不在快照里就不可提交（AC-14.5 / AC-14.6）。
@Observable @MainActor
final class SessionController {
    static let turnExecutionFailure = "消息已提交，但这轮未能完成。请检查模型服务后重试。"

    /// A message accepted by `turn/start` may be absent from the server
    /// snapshot until the reply arrives. Keep a local bubble and replace it
    /// once the authoritative user item appears.
    struct PendingUserEcho: Equatable, Sendable {
        let id: String
        let sessionID: String
        let turnID: String
        let text: String
        let baselineItemIDs: Set<String>
        /// Last item before this send; keeps the local bubble before any
        /// assistant item that streams into the snapshot later.
        let anchorItemID: String?

        var item: RACPItem {
            RACPItem(id: id, payload: .object([
                "id": .string(id),
                "itemType": .string("message"),
                "role": .string("user"),
                "text": .string(text),
                "turnId": .string(turnID),
                "localEcho": .bool(true),
            ]))
        }

        func isEchoed(in items: [RACPItem]) -> Bool {
            items.contains { item in
                guard item.id != id, item.role == "user" else { return false }
                if let existingTurnID = item.turnId {
                    return existingTurnID.utf8.elementsEqual(turnID.utf8)
                }
                // A server reply may omit turnId. Only then compare text, and
                // never match an item that existed before this send.
                guard !baselineItemIDs.contains(item.id) else { return false }
                return (item.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).utf8
                    .elementsEqual(text.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
            }
        }

        func inserted(into items: [RACPItem]) -> [RACPItem] {
            guard let anchorItemID,
                  let index = items.firstIndex(where: { $0.id == anchorItemID })
            else { return items + [item] }
            var result = items
            result.insert(item, at: index + 1)
            return result
        }
    }

    private(set) var timeline = ConversationTimeline(items: [])
    private(set) var liveActivityState: LiveActivitySyncPayload = .empty
    var view: RACPSessionView = .empty {
        didSet {
            updateLiveActivityState()
            let sameSession = oldValue.sessionId == view.sessionId
            if sameSession,
               let oldSource = oldValue.itemsSourceID,
               oldSource == view.itemsSourceID,
               oldValue.items.count == view.items.count {
                if oldValue.itemsRevision == view.itemsRevision {
                    return
                }
                if oldValue.itemsPrefixRevision == view.itemsPrefixRevision,
                   view.tailOnlyMutated,
                   let changedID = view.lastChangedItemID,
                   oldValue.items.last?.id == changedID {
                    timeline = ConversationTimeline(items: view.items, previous: timeline, tailOnlyMutated: true)
                    return
                }
            }
            if !sameSession || oldValue.items != view.items {
                timeline = ConversationTimeline(items: view.items, previous: sameSession ? timeline : nil)
            }
        }
    }
    var attachedSessionId: String? {
        didSet {
            if attachedSessionId != oldValue {
                notice = nil
                lastError = nil
                onAttachedSessionIdChanged?(attachedSessionId)
                updateLiveActivityState()
            }
        }
    }
    var attachedSummary: RACPSessionSummary?
    /// Selected destination is separate from the transport's attached session.
    /// Retained after failure so the selected cache and retry remain visible.
    var openingSessionID: String?
    var isAttaching = false
    var lastError: String?
    var notice: String?
    var submissionReview: SubmissionReview?

    struct SubmissionReview {
        let intent: SendIntent
        let attempt: SessionRequestAttempt
        let conflict: RACPSubmissionConflict
        var binding: TaskBinding? = nil
    }
    // Only composer/session mutations share this gate. Control operations have their own leases.
    var isBusy = false
    var isInterrupting = false
    var cancellingTurnIDs: Set<String> = []
    var configurationError: String?
    var decidingApprovalIDs: Set<String> = []
    var isLoadingEarlierHistory = false
    var historyError: String?
    var isOnline = false
    var runningTurnId: String? {
        didSet {
            if runningTurnId != oldValue {
                updateLiveActivityState()
            }
        }
    }
    var nextTurnBudget: RACPTurnBudget?
    var nextPersistent: RACPPersistentOptions? {
        didSet {
            if nextPersistent == nil, let budget = nextTurnBudget, budget.hasUnlimitedLimit {
                nextTurnBudget = budget.ordinaryLimits
            }
        }
    }
#if DEBUG
    static let observesUITestTurnOutcome = ProcessInfo.processInfo.environment["PI_IOS_UI_TEST_TURN_OUTCOME"] == "1"
    var uiTestSubmittedTurnID: String?
#endif
    var permissionMode: RACPPermissionMode = .ask
    var sessionMode: RACPSessionMode = .agent
    var thinkingLevel: RACPThinkingLevel?
    var selectedProviderId: String?
    var selectedModelId: String?
    var thinkingSupport = ThinkingLevelSupport(declared: [])
    /// 档位回落说明（AC-07.6）：非 nil 时界面必须展示。
    var thinkingFallbackNotice: String?
    var modelAvailability: SessionModelAvailability = .unknown(reason: "尚未检查")
    var pendingAttachments: [RACPV2Attachment] = []
    private let composerDraft = ComposerDraftStore()
    var draftText: String {
        get { composerDraft.text }
        set {
            composerDraft.text = newValue
            persistDraftIfNeeded()
        }
    }

    /// 由 `ConnectionModel` 注入：按 PI-adaptor/连接代次门控后写入离线缓存。
    @ObservationIgnored var onDraftChanged: ((String, String, String?) -> Void)?
    @ObservationIgnored var onAttachedSessionIdChanged: ((String?) -> Void)?
    @ObservationIgnored var prepareSubmission: ((String, String, SessionRequestAttempt) async throws -> TaskBinding?)?
    @ObservationIgnored var pendingSubmission: ((String, String) -> TaskIndex.Submission?)?
    @ObservationIgnored var confirmedSubmission: ((String) -> Bool)?
    @ObservationIgnored var recordReceipt: ((TaskBinding, SessionRequestAttempt, RACPTurnRef?) async throws -> Void)?
    @ObservationIgnored var cachedDraft: ((String) -> OfflineSessionDraft?)?
    /// Flush the outgoing session's coalesced cache before changing `attachedSessionId`.
    @ObservationIgnored var onSessionWillChange: (() async -> Void)?

    /// 由 `ConnectionModel` 注入：按 provider id 异步读取本机 Keychain 里的 API key。
    ///
    /// 密钥不落服务器（keyStorage=client），发送时按当前 `selectedProviderId` 取 key
    /// 并作为 `turn/start.apiKey` 一次性透传。这里只保存取 key 的闭包，绝不缓存 key、
    /// 不写日志；读取失败返回 nil，由服务端以 `PROVIDER_SECRET_MISSING` 明确拒绝。
    @ObservationIgnored var providerCredential: ((String) async -> KeychainStore.ProviderKeyRecord?)?

    @ObservationIgnored var client: RACPClient?
    @ObservationIgnored var bindGeneration = 0
    @ObservationIgnored var attachedBindGeneration: Int?
    var sessionSelectionGeneration = 0
    var attachmentSelectionGeneration: Int { sessionSelectionGeneration }

    func invalidateSelection() {
        sessionSelectionGeneration &+= 1
        isInterrupting = false
        cancellingTurnIDs.removeAll()
        decidingApprovalIDs.removeAll()
        configurationError = nil
    }
    @ObservationIgnored var configurationGeneration = 0
    @ObservationIgnored var attachTask: Task<Void, Never>?
    @ObservationIgnored var refreshTask: (id: UUID, bind: Int, selection: Int, task: Task<Void, Never>)?
    @ObservationIgnored var refreshRequested = false
    @ObservationIgnored var pendingUserEchoes: [PendingUserEcho] = []
    /// 最近一次仍在进行的打开请求目标；用于归档/删除时只取消自己的 pending attach。
    @ObservationIgnored var pendingAttachSessionId: String?
    @ObservationIgnored var historyLoadID: UUID?
    @ObservationIgnored var busyTokens: Set<UUID> = []
    @ObservationIgnored var attachmentUploads: Set<UUID> = []
    @ObservationIgnored var draftSessionID: String?
    @ObservationIgnored var draftNeedsRestore = false
    @ObservationIgnored var isReplacingDraft = false
    @ObservationIgnored var modelAvailabilityCheck: (date: Date, binding: String, bind: Int, selection: Int)?
#if DEBUG
    @ObservationIgnored var beforeRefreshReadForTesting: (() async -> Void)?
#endif
    let requestKeys: SessionRequestKeyStore
    @ObservationIgnored var attachedHostID: String?
    @ObservationIgnored var draftPreview: (text: String, key: String)?
    @ObservationIgnored var fixtureState = SessionControllerFixtureState()

    init(requestKeys: SessionRequestKeyStore = SessionRequestKeyStore(fileURL: SessionCacheStore.defaultRequestKeyURL())) {
        self.requestKeys = requestKeys
    }

    var queuedTurns: [QueuedTurn] { view.queuedTurns }
    var pendingApprovals: [RACPApprovalRequest] { view.pendingApprovals }
    var activeItems: [RACPItem] { view.activeItems }

    /// 发送准入：离线禁用；有 turn 在跑则排队（AC-13.1）。
    var sendAdmission: SendAdmission {
        if view.summary?.readOnlyReason != nil { return .blockedReadOnly }
        return TurnQueuePolicy.admission(
            online: isOnline && openingSessionID == nil,
            activeItemCount: view.activeItems.count,
            runningTurnId: runningTurnId
        )
    }

    var canSend: Bool {
        sendAdmission.isAllowed
            && (!trimmedDraft.isEmpty || !pendingAttachments.isEmpty)
            && modelAvailability.allowsSending
    }

    var canInterrupt: Bool {
        !isInterrupting && !isAttaching && TurnQueuePolicy.canInterrupt(
            online: isOnline && openingSessionID == nil,
            activeItemCount: view.activeItems.count,
            runningTurnId: runningTurnId
        )
    }

    var isTurnRunning: Bool {
        TurnQueuePolicy.isRunning(
            activeItemCount: view.activeItems.count,
            runningTurnId: runningTurnId
        )
    }

    var selectedBindingKey: String {
        [
            selectedProviderId ?? "",
            selectedModelId ?? "",
            thinkingLevel?.rawValue ?? "",
        ].map { "\($0.utf8.count):\($0)" }.joined()
    }

    var trimmedDraft: String { draftText.trimmingCharacters(in: .whitespacesAndNewlines) }

    func updateLiveActivityState() {
        let approvalTool = view.pendingApprovals.first(where: { card in
            DecisionPolicy.approvalAvailability(
                id: card.id,
                pending: view.pendingApprovals,
                expiredIds: view.expiredApprovalIds
            ).isActionable
        })?.toolName
        let isRunning = TurnQueuePolicy.isRunning(
            activeItemCount: view.activeItems.count,
            runningTurnId: runningTurnId
        )
        let toolCount = view.activeItems.filter(\.isToolItem).count
        let key = LiveActivitySyncKey(
            sessionID: attachedSessionId,
            isRunning: isRunning,
            approvalTool: approvalTool,
            toolCount: toolCount,
            lastTurnStatus: view.lastTurn?.status
        )
        guard key != liveActivityState.key else { return }
        liveActivityState = LiveActivitySyncPayload(key: key, summary: view.summary)
    }

    // MARK: 生命周期

    /// 连接建立/断开时由 `ConnectionModel` 调用。
    func bind(client: RACPClient?, online: Bool, preserveView: Bool = false) {
        submissionReview = nil
        bindGeneration &+= 1
        resetSessionWork()
        self.client = client
        if !preserveView {
            attachedHostID = nil
            nextTurnBudget = nil
            nextPersistent = nil
            draftSessionID = nil
            draftPreview = nil
            draftNeedsRestore = false
            draftText = ""
        }
        isOnline = online
        resetBusyState()
        if client == nil, !preserveView {
            view = .empty
            attachedSessionId = nil
            attachedSummary = nil
            resetTurnState(reason: "尚未检查")
        }
    }

    func setOnline(_ online: Bool) {
        isOnline = online
        if !online {
            resetHistoryLoad()
            modelAvailabilityCheck = nil
        }
    }

    /// Share event bursts, but drain a follow-up read requested during a read.
    /// Write-admission callers await the complete shared task, including that read.
    func refreshView(source: String = "caller") async {
        guard let client else { return }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        if let current = refreshTask, current.bind == generation, current.selection == selection {
            refreshRequested = true
            await current.task.value
            return
        }
        cancelRefresh()
        let id = UUID()
        refreshRequested = true
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let operation = PILogOperation("Session", "refresh", fields: "source=\(source) bind=\(generation) selection=\(selection)")
            var outcome = "superseded"
            defer {
                operation.finish(outcome: outcome, fields: "items=\(self.view.items.count)")
                if self.refreshTask?.id == id { self.refreshTask = nil; self.refreshRequested = false }
            }
            while self.refreshRequested && self.isCurrent(client, generation: generation, selection: selection) {
                self.refreshRequested = false
#if DEBUG
                await self.beforeRefreshReadForTesting?()
#endif
                guard self.isCurrent(client, generation: generation, selection: selection) else { return }
                let (latest, hostID) = await client.sessionProjection()
                guard self.isCurrent(client, generation: generation, selection: selection) else {
                    outcome = Task.isCancelled ? "cancelled" : "superseded"
                    return
                }
                self.applyRefreshedView(latest, hostID: hostID)
                outcome = "success"
            }
        }
        refreshTask = (id, generation, selection, task)
        await task.value
    }

    func cancelRefresh() {
        refreshTask?.task.cancel()
        refreshTask = nil
        refreshRequested = false
    }

    func applyRefreshedView(_ latest: RACPSessionView, hostID: String?) {
        if attachedHostID != hostID {
            if attachedHostID != nil {
                invalidateSelection()
                resetHistoryLoad()
            }
            attachedHostID = hostID
            draftSessionID = nil
            if let sessionID = attachedSessionId { prepareDraft(for: sessionID) }
        }
        var next = latest
        if !pendingUserEchoes.isEmpty {
            let targetSessionID = latest.sessionId ?? attachedSessionId
            let merged = Self.mergePendingUserEchoes(
                &pendingUserEchoes,
                into: latest.items,
                sessionID: targetSessionID
            )
            let injectedLocalEcho = targetSessionID.map { sid in
                pendingUserEchoes.contains { $0.sessionID == sid }
            } ?? false
            if injectedLocalEcho {
                next.items = merged
                next.itemsSourceID = nil
                next.tailOnlyMutated = false
            }
        }
        if let failure = next.lastTurnFailure, failure != view.lastTurnFailure {
            switch failure {
            case .queuedStart(let turnID):
                lastError = "排队消息未能启动，请检查模型服务后重新发送"
                PILog.warn("Session", "turn failed turn=\(turnID.prefix(8)) reason=queue_start_failed")
            case .execution(let turnID):
                lastError = Self.turnExecutionFailure
                PILog.warn("Session", "turn failed turn=\(turnID.prefix(8)) reason=execution_failed")
            case .controlled(_, let reason):
                // A checkpoint question has its own actionable status, not a transport error.
                if next.lastTurn?.persistent?.phase != "needs_input" { lastError = Self.failureMessage(reason) }
            }
        }
        // Detect unchanged or mutated items in O(1) via monotonic reducer revision;
        // fall back to deep comparison only when local echoes or test fixtures omit lineage.
        if let nextSource = next.itemsSourceID,
           nextSource == view.itemsSourceID,
           next.sessionId == view.sessionId {
            if next.itemsRevision == view.itemsRevision && next.items.count == view.items.count {
                next.items = view.items
                if next != view { view = next }
            } else {
                view = next
            }
        } else if next.items == view.items {
            next.items = view.items
            if next != view { view = next }
        } else {
            view = next
        }
        if runningTurnId != latest.runningTurnId { runningTurnId = latest.runningTurnId }
        if let summary = latest.summary {
            if attachedSummary != summary { attachedSummary = summary }
            if let mode = summary.mode, sessionMode != mode { sessionMode = mode }
            if let permission = summary.permissionMode, permissionMode != permission { permissionMode = permission }
            if let providerId = summary.providerId, selectedProviderId != providerId { selectedProviderId = providerId }
            if let modelId = summary.modelId, selectedModelId != modelId { selectedModelId = modelId }
            if let level = summary.thinkingLevel.flatMap(RACPThinkingLevel.init(rawValue:)), thinkingLevel != level {
                thinkingLevel = level
            }
        }
    }

    func resetSessionWork() {
        invalidateSelection()
        pendingUserEchoes.removeAll()
        cancelRefresh()
        resetHistoryLoad()
        clearAttach()
        modelAvailabilityCheck = nil
    }

    func resetBusyState() {
        busyTokens.removeAll()
        attachmentUploads.removeAll()
        isBusy = false
    }

    func resetTurnState(reason: String) {
        runningTurnId = nil
        selectedProviderId = nil
        selectedModelId = nil
        thinkingSupport = ThinkingLevelSupport(declared: [])
        thinkingLevel = nil
        modelAvailability = .unknown(reason: reason)
        pendingAttachments = []
    }

    // MARK: 错误分类与门控

    static func serverCode(from error: Error) -> RACPErrorCode? {
        if case let RACPClientError.server(code, _) = error { return code }
        return nil
    }

    func currentRequestHostID() -> String? {
        guard isOnline, let hostID = attachedHostID, !hostID.isEmpty else {
            lastError = "未确认在线 PI-adaptor 身份：请重新连接后重试"
            return nil
        }
        return hostID
    }

    func isCurrent(
        _ client: RACPClient,
        generation: Int,
        selection: Int
    ) -> Bool {
        self.client === client
            && bindGeneration == generation
            && sessionSelectionGeneration == selection
    }

    func beginBusy() -> UUID {
        let token = UUID()
        busyTokens.insert(token)
        isBusy = true
        return token
    }

    func endBusy(_ token: UUID) {
        busyTokens.remove(token)
        isBusy = !busyTokens.isEmpty
    }

    func clearError() { lastError = nil }
    func clearNotice() { notice = nil }

    /// Merge optimistic user items into a server snapshot. The snapshot stays
    /// authoritative: once it carries the same user message, the local copy is
    /// removed rather than shown twice.
    static func mergePendingUserEchoes(
        _ pending: inout [PendingUserEcho],
        into items: [RACPItem],
        sessionID: String?
    ) -> [RACPItem] {
        guard let sessionID, !pending.isEmpty else { return items }
        let matched = pending.filter { $0.sessionID == sessionID && $0.isEchoed(in: items) }
        if !matched.isEmpty {
            pending.removeAll { echo in matched.contains(echo) }
            for echo in matched {
                PILog.debug("Session", "local echo matched turn=\(echo.turnID.prefix(8))")
            }
        }
        guard pending.contains(where: { $0.sessionID == sessionID }) else { return items }
        var merged = items
        var ids = Set(items.map(\.id))
        for echo in pending where echo.sessionID == sessionID && !ids.contains(echo.id) {
            merged = echo.inserted(into: merged)
            ids.insert(echo.id)
        }
        return merged
    }

#if DEBUG
    func installViewForTesting(
        _ view: RACPSessionView,
        sessionId: String,
        summary: RACPSessionSummary? = nil
    ) {
        self.view = view
        self.attachedSessionId = sessionId
        self.attachedSummary = summary ?? view.summary
        self.attachedBindGeneration = bindGeneration
        self.openingSessionID = nil
        prepareDraft(for: sessionId)
    }
#endif
}
