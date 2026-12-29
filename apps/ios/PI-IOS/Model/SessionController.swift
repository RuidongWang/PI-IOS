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

    init(items: [RACPItem], previous: ConversationTimeline? = nil) {
        self.items = items
        if let previous, let cached = previous.cachedIndex, let last = items.last,
           previous.items.count == items.count, previous.items.last?.id == last.id,
           previous.items.dropLast().elementsEqual(items.dropLast()) {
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
@MainActor
final class SessionController: ObservableObject {
    private static let turnExecutionFailure = "消息已提交，但这轮未能完成。请检查模型服务后重试。"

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
    @Published var view: RACPSessionView = .empty {
        didSet {
            if oldValue.sessionId != view.sessionId || oldValue.items != view.items {
                timeline = ConversationTimeline(items: view.items, previous: oldValue.sessionId == view.sessionId ? timeline : nil)
            }
        }
    }
    @Published var attachedSessionId: String? {
        didSet {
            if attachedSessionId != oldValue {
                notice = nil
                lastError = nil
            }
        }
    }
    @Published var attachedSummary: RACPSessionSummary?
    /// Selected destination is separate from the transport's attached session.
    /// Retained after failure so the selected cache and retry remain visible.
    @Published var openingSessionID: String?
    @Published var isAttaching = false
    @Published var lastError: String?
    @Published var notice: String?
    @Published private(set) var submissionReview: SubmissionReview?

    struct SubmissionReview {
        let intent: SendIntent
        let attempt: SessionRequestAttempt
        let conflict: RACPSubmissionConflict
        var binding: TaskBinding? = nil
    }
    // Only composer/session mutations share this gate. Control operations have their own leases.
    @Published private(set) var isBusy = false
    @Published private(set) var isInterrupting = false
    @Published private(set) var cancellingTurnIDs: Set<String> = []
    @Published private(set) var configurationError: String?
    @Published private(set) var decidingApprovalIDs: Set<String> = []
    @Published var isLoadingEarlierHistory = false
    @Published var historyError: String?
    @Published var isOnline = false
    @Published var runningTurnId: String?
    @Published var nextTurnBudget: RACPTurnBudget?
    @Published var nextPersistent: RACPPersistentOptions? {
        didSet {
            if nextPersistent == nil, let budget = nextTurnBudget, budget.hasUnlimitedLimit {
                nextTurnBudget = budget.ordinaryLimits
            }
        }
    }
#if DEBUG
    static let observesUITestTurnOutcome = ProcessInfo.processInfo.environment["PI_IOS_UI_TEST_TURN_OUTCOME"] == "1"
    @Published var uiTestSubmittedTurnID: String?
#endif
    @Published var permissionMode: RACPPermissionMode = .ask
    @Published var sessionMode: RACPSessionMode = .agent
    @Published var thinkingLevel: RACPThinkingLevel?
    @Published var selectedProviderId: String?
    @Published var selectedModelId: String?
    @Published var thinkingSupport = ThinkingLevelSupport(declared: [])
    /// 档位回落说明（AC-07.6）：非 nil 时界面必须展示。
    @Published var thinkingFallbackNotice: String?
    @Published var modelAvailability: SessionModelAvailability = .unknown(reason: "尚未检查")
    @Published private(set) var pendingAttachments: [RACPV2Attachment] = []
    private let composerDraft = ComposerDraftStore()
    var draftText: String {
        get { composerDraft.text }
        set {
            composerDraft.text = newValue
            persistDraftIfNeeded()
        }
    }

    /// 由 `ConnectionModel` 注入：按 PI-adaptor/连接代次门控后写入离线缓存。
    var onDraftChanged: ((String, String, String?) -> Void)?
    var prepareSubmission: ((String, String, SessionRequestAttempt) async throws -> TaskBinding?)?
    var pendingSubmission: ((String, String) -> TaskIndex.Submission?)?
    var confirmedSubmission: ((String) -> Bool)?
    var recordReceipt: ((TaskBinding, SessionRequestAttempt, RACPTurnRef?) async throws -> Void)?
    var cachedDraft: ((String) -> OfflineSessionDraft?)?
    /// Flush the outgoing session's coalesced cache before changing `attachedSessionId`.
    var onSessionWillChange: (() async -> Void)?

    /// 由 `ConnectionModel` 注入：按 provider id 读取本机 Keychain 里的 API key。
    ///
    /// 密钥不落服务器（keyStorage=client），发送时按当前 `selectedProviderId` 取 key
    /// 并作为 `turn/start.apiKey` 一次性透传。这里只保存取 key 的闭包，绝不缓存 key、
    /// 不写日志；读取失败返回 nil，由服务端以 `PROVIDER_SECRET_MISSING` 明确拒绝。
    var providerCredential: ((String) -> KeychainStore.ProviderKeyRecord?)?

    var client: RACPClient?
    var bindGeneration = 0
    var attachedBindGeneration: Int?
    var sessionSelectionGeneration = 0
    var attachmentSelectionGeneration: Int { sessionSelectionGeneration }

    private func invalidateSelection() {
        sessionSelectionGeneration &+= 1
        isInterrupting = false
        cancellingTurnIDs.removeAll()
        decidingApprovalIDs.removeAll()
        configurationError = nil
    }
    private var configurationGeneration = 0
    private var attachTask: Task<Void, Never>?
    private var refreshTask: (id: UUID, bind: Int, selection: Int, task: Task<Void, Never>)?
    private var refreshRequested = false
    private var pendingUserEchoes: [PendingUserEcho] = []
    /// 最近一次仍在进行的打开请求目标；用于归档/删除时只取消自己的 pending attach。
    private var pendingAttachSessionId: String?
    var historyLoadID: UUID?
    private var busyTokens: Set<UUID> = []
    private var attachmentUploads: Set<UUID> = []
    private var draftSessionID: String?
    private var draftNeedsRestore = false
    private var isReplacingDraft = false
    var modelAvailabilityCheck: (date: Date, binding: String, bind: Int, selection: Int)?
#if DEBUG
    var beforeRefreshReadForTesting: (() async -> Void)?
#endif
    private let requestKeys: SessionRequestKeyStore
    private var attachedHostID: String?
    private var draftPreview: (text: String, key: String)?
    var fixtureState = SessionControllerFixtureState()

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

    private func prepareDraft(for sessionID: String) {
        guard draftSessionID?.utf8.elementsEqual(sessionID.utf8) != true else { return }
        nextTurnBudget = nil
        nextPersistent = nil
        isReplacingDraft = true
        draftText = ""
        draftPreview = nil
        draftSessionID = sessionID
        isReplacingDraft = false
        draftNeedsRestore = true
        restoreDraftIfNeeded()
    }

    func restoreDraftIfNeeded() {
        guard draftNeedsRestore, draftText.isEmpty, let sessionID = draftSessionID,
              attachedSessionId?.utf8.elementsEqual(sessionID.utf8) == true,
              let draft = cachedDraft?(sessionID), draft.sessionId.utf8.elementsEqual(sessionID.utf8) else { return }
        draftNeedsRestore = false
        isReplacingDraft = true
        draftText = draft.text
        draftPreview = (trimmedDraft, draft.idempotencyKey)
        isReplacingDraft = false
    }

    func restoreSubmission(_ submission: TaskIndex.Submission) -> Bool {
        guard isAttachedCurrent(to: submission.sessionID), !isBusy, attachmentUploads.isEmpty,
              draftText.isEmpty || draftPreview?.key == submission.id,
              pendingAttachments.isEmpty || pendingAttachments == submission.attachments,
              submission.attachments.allSatisfy({ $0.sessionId == submission.sessionID }) else { return false }
        isReplacingDraft = true
        draftNeedsRestore = false
        draftText = submission.draft
        pendingAttachments = submission.attachments
        nextTurnBudget = submission.attempt.budget
        nextPersistent = submission.persistent
        draftPreview = (trimmedDraft, submission.id)
        isReplacingDraft = false
        onDraftChanged?(submission.sessionID, draftText, submission.id)
        notice = "提交待确认。已恢复原指令、附件引用和预算，核对会话后再决定是否重试。"
        return true
    }

    func discardConfirmedDraft(keys: [String], submission: TaskIndex.Submission? = nil) {
        guard let preview = draftPreview, keys.contains(preview.key), preview.text.utf8.elementsEqual(trimmedDraft.utf8),
              draftSessionID == attachedSessionId, !isBusy, pendingAttachments.isEmpty || pendingAttachments == submission?.attachments else { return }
        if let submission, nextTurnBudget == submission.attempt.budget { nextTurnBudget = nil }
        if let submission, nextPersistent == submission.persistent { nextPersistent = nil }
        pendingAttachments = []
        draftPreview = nil
        draftText = ""
        notice = "已找回服务器回执，未重复发送。"
    }

    private func persistDraftIfNeeded() {
        if submissionReview != nil { submissionReview = nil }
        guard !isReplacingDraft,
              let sessionID = attachedSessionId,
              draftSessionID?.utf8.elementsEqual(sessionID.utf8) == true
        else { return }
        draftNeedsRestore = false
        let normalized = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            draftPreview = nil
            onDraftChanged?(sessionID, "", nil)
            return
        }
        if draftPreview?.text.utf8.elementsEqual(normalized.utf8) != true {
            draftPreview = (normalized, "draft_\(UUID().uuidString)")
        }
        onDraftChanged?(sessionID, draftText, draftPreview?.key)
    }

    // MARK: 生命周期

    /// 连接建立/断开时由 `ConnectionModel` 调用。
    func bind(client: RACPClient?, online: Bool, preserveView: Bool = false) {
        submissionReview = nil
        bindGeneration &+= 1
        invalidateSelection()
        pendingUserEchoes.removeAll()
        cancelRefresh()
        resetHistoryLoad()
        attachTask?.cancel()
        attachTask = nil
        pendingAttachSessionId = nil
        openingSessionID = nil
        isAttaching = false
        modelAvailabilityCheck = nil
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
        busyTokens.removeAll()
        attachmentUploads.removeAll()
        isBusy = false
        if client == nil, !preserveView {
            view = .empty
            attachedSessionId = nil
            attachedSummary = nil
            runningTurnId = nil
            selectedProviderId = nil
            selectedModelId = nil
            thinkingSupport = ThinkingLevelSupport(declared: [])
            thinkingLevel = nil
            modelAvailability = .unknown(reason: "尚未检查")
            pendingAttachments = []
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

    private func cancelRefresh() {
        refreshTask?.task.cancel()
        refreshTask = nil
        refreshRequested = false
    }

    private func applyRefreshedView(_ latest: RACPSessionView, hostID: String?) {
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
        next.items = Self.mergePendingUserEchoes(
            &pendingUserEchoes,
            into: latest.items,
            sessionID: latest.sessionId ?? attachedSessionId
        )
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
        // Compare the potentially large history once, then share its backing
        // buffer for the snapshot and timeline equality checks.
        if next.items == view.items {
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

    /// Synchronous feedback before navigation or the first cache/network await.
    func prepareToOpen(sessionId: String, showPreview: Bool = true) {
        if isAttaching && pendingAttachSessionId == sessionId {
            if showPreview && openingSessionID == nil {
                openingSessionID = sessionId
            }
            return
        }
        if alreadyAttached(to: sessionId) { return }
        cancelPendingAttach()
        resetHistoryLoad()
        pendingAttachSessionId = sessionId
        openingSessionID = showPreview ? sessionId : nil
        isAttaching = true
        lastError = nil
    }

    func isAttachedCurrent(to sessionID: String) -> Bool {
        alreadyAttached(to: sessionID)
    }

    /// 打开会话：`session/attach` 拉快照并订阅。
    func attach(sessionId: String, source: String = "caller") async {
        if alreadyAttached(to: sessionId) {
            PILog.debug("Session", "attach skipped source=\(source) reason=alreadyAttached session=\(sessionId.prefix(8))")
            return
        }
        if pendingAttachSessionId?.utf8.elementsEqual(sessionId.utf8) == true, let task = attachTask {
            PILog.debug("Session", "attach reused source=\(source) session=\(sessionId.prefix(8))")
            await task.value
            return
        }
        // 断线重连/回到前台恢复同一会话时，保持当前已展示的离线缓存或实时消息列表，
        // 避免切换到 openingThread 重新渲染一份缓存历史再跳回实时线程。
        let isReconnectRestore = source == "connectionRestore" || source == "foreground"
        let keepCurrentThreadVisible = isReconnectRestore && attachedSessionId?.utf8.elementsEqual(sessionId.utf8) != false
        prepareToOpen(sessionId: sessionId, showPreview: !keepCurrentThreadVisible)
        let selection = sessionSelectionGeneration
        let generation = bindGeneration
        // Register before the first await, including the outgoing cache barrier.
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performAttach(sessionId: sessionId, generation: generation, selection: selection, source: source)
        }
        attachTask = task
        await task.value
    }

    private func alreadyAttached(to sessionID: String) -> Bool {
        attachedBindGeneration == bindGeneration && openingSessionID == nil
            && attachedSessionId?.utf8.elementsEqual(sessionID.utf8) == true
            && view.sessionId?.utf8.elementsEqual(sessionID.utf8) == true && view.summary?.readOnlyReason == nil
    }

    private func performAttach(sessionId: String, generation: Int, selection: Int, source: String) async {
        guard !Task.isCancelled, bindGeneration == generation, sessionSelectionGeneration == selection else { return }
        defer {
            if sessionSelectionGeneration == selection, bindGeneration == generation {
                isAttaching = false
                pendingAttachSessionId = nil
                attachTask = nil
            }
        }
        let operation = PILogOperation("Session", "attach", fields: "source=\(source) session=\(sessionId.prefix(8)) bind=\(generation) selection=\(selection)")
        PILog.info("Session", "attach start source=\(source) session=\(sessionId.prefix(8)) op=\(operation.id)")
        var outcome = "superseded"
        defer {
            operation.finish(outcome: outcome, fields: "items=\(view.items.count)")
            PILog.info("Session", "attach end source=\(source) session=\(sessionId.prefix(8)) op=\(operation.id) outcome=\(outcome) items=\(view.items.count) elapsedMs=\(operation.elapsedMilliseconds)")
        }
        if let fixtureOutcome = await fixtureAttachOutcomeIfApplicable(
            sessionId: sessionId,
            selection: selection,
            generation: generation
        ) {
            outcome = fixtureOutcome
            return
        }
        guard client != nil else {
            lastError = "隧道未连接：无法打开会话"
            outcome = "failed"
            return
        }
        // Selection was invalidated synchronously before navigation.
        // A newer tap supersedes the in-flight attach immediately. Waiting for the
        // old attach's history assembly made switching sessions look unresponsive
        // for 10–30s on long histories; `RACPClient` invalidates the stale attach
        // by generation, so its late result cannot overwrite the new candidate.
        await onSessionWillChange?()
        guard self.bindGeneration == generation,
              self.sessionSelectionGeneration == selection,
              self.client != nil
        else { return }
        guard let client else { return }
        let busy = beginBusy()
        defer { endBusy(busy) }
        do {
            try await client.attach(sessionId: sessionId)
            guard isCurrent(client, generation: generation, selection: selection) else {
                outcome = Task.isCancelled ? "cancelled" : "superseded"
                return
            }
            if attachedSessionId != sessionId {
                pendingAttachments = []
                attachmentUploads.removeAll()
            }
            attachedSessionId = sessionId
            modelAvailability = .checking
            await refreshView(source: "attach")
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            prepareDraft(for: sessionId)
            openingSessionID = nil
            attachedBindGeneration = generation
            outcome = "success"
        } catch {
            let message = ConnectionErrorText.describe(error)
            outcome = Task.isCancelled ? "cancelled" : "failed"
            PILog.warn("Session", "attach failed op=\(operation.id) session=\(sessionId.prefix(8)) error=\(message)")
            guard isCurrent(client, generation: generation, selection: selection) else {
                outcome = Task.isCancelled ? "cancelled" : "superseded"
                return
            }
            lastError = message
        }
    }

    /// 只读历史加载独立于发送/配置的 busy 状态；失败不会断开隧道或覆盖连接错误。
    @discardableResult
    func loadEarlierHistory() async -> Bool {
        if let fixtureResult = await fixtureLoadEarlierHistoryIfApplicable() {
            return fixtureResult
        }
        guard isOnline, !isAttaching, openingSessionID == nil, !isLoadingEarlierHistory, view.hasMoreHistory,
              let sessionID = attachedSessionId, view.sessionId == sessionID,
              let client else { return false }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        let loadID = UUID()
        historyLoadID = loadID
        isLoadingEarlierHistory = true
        historyError = nil
        defer {
            if historyLoadID == loadID {
                historyLoadID = nil
                isLoadingEarlierHistory = false
            }
        }
        do {
            let inserted = try await client.loadEarlierHistory()
            guard isCurrent(client, generation: generation, selection: selection),
                  attachedSessionId == sessionID, historyLoadID == loadID else { return false }
            await refreshView()
            guard isCurrent(client, generation: generation, selection: selection),
                  attachedSessionId == sessionID, historyLoadID == loadID else { return false }
            return inserted > 0
        } catch is CancellationError {
            return false
        } catch {
            guard isCurrent(client, generation: generation, selection: selection),
                  attachedSessionId == sessionID, historyLoadID == loadID else { return false }
            historyError = ConnectionErrorText.describe(error)
            return false
        }
    }

    private func resetHistoryLoad() {
        historyLoadID = nil
        isLoadingEarlierHistory = false
        historyError = nil
    }

    /// 只取消仍在进行的打开请求，保留当前已附着会话；成功归档/删除时用于阻止迟到导航。
    /// Also matches a failed preview retained for retry.
    func cancelPendingAttach(for sessionID: String? = nil) {
        if let sessionID, pendingAttachSessionId != sessionID, openingSessionID != sessionID { return }
        submissionReview = nil
        invalidateSelection()
        cancelRefresh()
        attachTask?.cancel()
        attachTask = nil
        pendingAttachSessionId = nil
        openingSessionID = nil
        isAttaching = false
    }

    func detach() {
        // 日志：关闭会话（只记会话短 ID 与消息数）。
        PILog.info("Session", "detach session=\(attachedSessionId.map { String($0.prefix(8)) } ?? "-") items=\(view.items.count)")
        invalidateSelection()
        pendingUserEchoes.removeAll()
        cancelRefresh()
        resetHistoryLoad()
        attachTask?.cancel()
        attachTask = nil
        pendingAttachSessionId = nil
        openingSessionID = nil
        isAttaching = false
        modelAvailabilityCheck = nil
        busyTokens.removeAll()
        attachmentUploads.removeAll()
        isBusy = false
        attachedSessionId = nil
        attachedSummary = nil
        draftSessionID = nil
        nextTurnBudget = nil
        nextPersistent = nil
        draftNeedsRestore = false
        draftPreview = nil
        draftText = ""
        view = .empty
        runningTurnId = nil
        selectedProviderId = nil
        selectedModelId = nil
        thinkingSupport = ThinkingLevelSupport(declared: [])
        thinkingLevel = nil
        modelAvailability = .unknown(reason: "尚未打开会话")
        pendingAttachments = []
    }

    // MARK: 发送（AC-08 / AC-13.1）

    /// 上传一张图片。返回 false 表示没有进入待发送附件（无会话、超限或上传失败），
    /// 调用方必须把它计入失败集合，不能假定附件已就绪。
    struct ImageDestination: Equatable {
        let clientID: ObjectIdentifier
        let sessionID: Data
        let generation: Int
        let selection: Int
    }

    var imageDestination: ImageDestination? {
        guard let client, let sessionID = attachedSessionId, sendAdmission.isAllowed, !isAttaching else { return nil }
        return ImageDestination(clientID: ObjectIdentifier(client), sessionID: Data(sessionID.utf8),
                                generation: bindGeneration, selection: sessionSelectionGeneration)
    }

    @discardableResult
    func addImage(data: Data, mimeType: String, fileName: String, to destination: ImageDestination) async -> Bool {
        guard !Task.isCancelled, destination == imageDestination,
              let sessionId = attachedSessionId, let client else { return false }
        guard pendingAttachments.count + attachmentUploads.count < 10 else {
            lastError = "每条消息最多 10 张图片"
            return false
        }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        let uploadID = UUID()
        attachmentUploads.insert(uploadID)
        defer { attachmentUploads.remove(uploadID) }
        let busy = beginBusy()
        defer { endBusy(busy) }
        do {
            let attachment = try await client.uploadImage(
                sessionId: sessionId,
                data: data,
                mimeType: mimeType,
                fileName: fileName
            )
            guard !Task.isCancelled, destination == imageDestination else { return false }
            pendingAttachments.append(attachment)
            lastError = nil
            return true
        } catch {
            guard isCurrent(client, generation: generation, selection: selection),
                  attachedSessionId == sessionId else { return false }
            lastError = ConnectionErrorText.describe(error)
            return false
        }
    }

    func removeAttachment(id: String) {
        pendingAttachments.removeAll { $0.id == id }
    }

    /// 点击发送时冻结的当前发送意图（U11）。必须在模型可用性检查之前调用，
    /// 之后把返回值原样传给 `send(expected:)`；发送任务只认这份冻结值。
    func makeSendIntent() -> SendIntent? {
        guard let sessionID = attachedSessionId else { return nil }
        return SendIntent(
            hostID: attachedHostID ?? "",
            sessionID: sessionID,
            bindingKey: selectedBindingKey,
            draftText: trimmedDraft,
            attachmentIDs: pendingAttachments.map(\.id),
            selectionGeneration: sessionSelectionGeneration,
            budget: nextTurnBudget, persistent: nextPersistent
        )
    }

    /// 发送一条消息。
    ///
    /// `expected` 非空时，入口与 `refreshView()` 之后都会核对当前会话/服务器/模型绑定/
    /// 草稿/附件是否仍属于点击时冻结的意图；不匹配就取消本次发送并保留草稿，
    /// 绝不把另一会话的内容当成这次点击发出去（U11）。成功后也只有当前状态仍属于
    /// 原意图时才清草稿，提交期间的新编辑不会被旧任务清掉。
    func send(expected intent: SendIntent? = nil) async {
        guard intentIsCurrent(intent) else {
            notice = "会话、模型或草稿已变化：本次发送已取消，草稿已保留"
            return
        }
        guard let sessionId = attachedSessionId else {
            lastError = "还没有打开会话"
            return
        }
        guard !isBusy else {
            lastError = "上一条写入请求仍在处理中，请稍后重试"
            return
        }
        let text = trimmedDraft
        guard !text.isEmpty || !pendingAttachments.isEmpty else { return }
        if let options = nextPersistent, options.resumeTurnId == nil, text.isEmpty || text.utf16.count > 16_384 {
            lastError = text.isEmpty ? "请用文字说明持续任务的目标。" : "持续任务的目标过长，请缩短到 16384 个字符以内。"
            return
        }
        guard sendAdmission.isAllowed else {
            lastError = sendAdmission == .blockedReadOnly
                ? RACPErrorCode.sessionReadOnly.userMessage
                : "隧道未连接：现在发送会失败，已阻止"
            return
        }
        guard modelAvailability.allowsSending else {
            lastError = modelAvailability.displayText ?? "当前模型不可用，请重新选择模型"
            return
        }
        if await fixtureSendFailureIfApplicable(generation: bindGeneration, selection: sessionSelectionGeneration) {
            return
        }
        if let key = draftPreview?.key, confirmedSubmission?(key) == true {
            lastError = "已找到原提交的回执，未重复发送。请先核对任务中心，修改草稿后再提交。"
            return
        }
        if let key = draftPreview?.key, let pending = pendingSubmission?(sessionId, key),
           pending.attachments.map(\.id) != pendingAttachments.map(\.id) {
            lastError = "原提交尚未确认，附件已变化。请在任务中心核对原提交后再发送。"
            return
        }
        guard let client else {
            lastError = "隧道未连接"
            return
        }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        let busy = beginBusy()
        defer { endBusy(busy) }
        lastError = nil
        await refreshView()
        guard isCurrent(client, generation: generation, selection: selection),
              trimmedDraft.utf8.elementsEqual(text.utf8),
              sendAdmission.isAllowed,
              let hostID = currentRequestHostID()
        else { return }
        guard intentIsCurrent(intent) else {
            notice = "会话、模型或草稿已变化：本次发送已取消，草稿已保留"
            return
        }
        guard let frozen = makeSendIntent() else { return }
        let credential = selectedProviderId.flatMap { providerCredential?($0) }
        let providerBinding: RACPProviderKeyBinding?
        if let credential, let providerID = selectedProviderId {
            guard let baseURL = credential.baseURL, !baseURL.isEmpty else {
                lastError = "本机密钥没有绑定服务地址，请在模型服务设置中重新保存 API Key"
                return
            }
            providerBinding = RACPProviderKeyBinding(providerId: providerID, baseUrl: baseURL)
        } else {
            providerBinding = nil
        }
        var submitted: SessionRequestAttempt?
        var binding: TaskBinding?
        do {
            let attachmentIDs = pendingAttachments.map(\.id)
            let action: SessionRequestAction = attachmentIDs.isEmpty
                ? .turn(text: text)
                : .turnAttachments(text: text, attachmentIds: attachmentIDs)
            let (attempt, isRetry) = try await requestKeys.prepareAsync(
                SessionRequestIdentity(hostID: hostID, sessionID: sessionId, action: action),
                admission: sendAdmission.turnAdmission, budget: frozen.budget, persistent: frozen.persistent
            )
            guard !Task.isCancelled, isCurrent(client, generation: generation, selection: selection),
                  makeSendIntent() == frozen, sendAdmission.isAllowed, modelAvailability.allowsSending else { return }
            if let key = draftPreview?.key, confirmedSubmission?(key) == true || (key != attempt.idempotencyKey && pendingSubmission?(sessionId, key) != nil) {
                lastError = "原提交状态已变化，请在任务中心核对回执。"
                return
            }
            if isRetry, attempt.persistentDigest != (try frozen.persistent?.digest()) {
                let original = pendingSubmission?(sessionId, attempt.idempotencyKey)?.persistent
                guard attempt.persistentDigest == (try original?.digest()) else {
                    lastError = "无法还原上次的持续设置，请先在任务中心核对回执。"
                    return
                }
                nextPersistent = original
                nextTurnBudget = attempt.budget
                lastError = "上次提交尚未确认，已恢复当时的持续设置和预算。请核对后重试。"
                return
            }
            if isRetry, attempt.budget != frozen.budget {
                nextTurnBudget = attempt.budget
                lastError = "上次提交还没有确认，已恢复当时的预算。请核对后再点发送以重试。"
                return
            }
            submitted = attempt
            draftPreview = (text, attempt.idempotencyKey)
            onDraftChanged?(sessionId, draftText, attempt.idempotencyKey)
            binding = try await prepareSubmission?(hostID, sessionId, attempt)
            guard !Task.isCancelled, isCurrent(client, generation: generation, selection: selection),
                  makeSendIntent() == frozen, sendAdmission.isAllowed, modelAvailability.allowsSending else {
                if !isRetry, let binding { try? await recordReceipt?(binding, attempt, nil) }
                return
            }
            // 密钥只从本机 Keychain 取一次并随这次请求透传；不缓存、不写日志。
            // 排查「key 是否同步」时只记录有无（present/absent），绝不记录明文。
            let apiKey = credential?.value
            PILog.info(
                "Session",
                "turn/start session=\(sessionId.prefix(8)) retry=\(isRetry)"
                    + " apiKey=\(apiKey == nil ? "absent" : "present")"
            )
            let baselineItems = view.items
            let result = try await client.startTurn(
                sessionId: sessionId,
                text: text,
                attachments: attachmentIDs,
                admission: attempt.admission,
                idempotencyKey: attempt.idempotencyKey,
                budget: attempt.budget,
                persistent: frozen.persistent,
                apiKey: apiKey,
                providerBinding: providerBinding,
                isRetry: isRetry
            )
            if let binding {
                try await recordReceipt?(binding, attempt, result.accepted ? result.turn : nil)
            }
            try await requestKeys.acknowledgeAsync(attempt)
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            guard result.accepted else {
                PILog.warn("Session", "turn/start rejected session=\(sessionId.prefix(8))")
                lastError = "服务器未接收这条消息。草稿已保留，请重试。"
                return
            }
            PILog.info("Session", "turn/start accepted turn=\(result.turn.id.prefix(8))")
#if DEBUG
            if Self.observesUITestTurnOutcome { uiTestSubmittedTurnID = result.turn.id }
#endif
            let status = result.turn.status?.lowercased()
            let queued = status == "queued" || (status == nil && attempt.admission == .queue)
            if Self.shouldEchoSend(status: status, queued: queued, isRetry: isRetry) {
                let echo = PendingUserEcho(
                    id: "local-user-\(result.turn.id)",
                    sessionID: sessionId,
                    turnID: result.turn.id,
                    text: text.isEmpty ? "已发送 \(attachmentIDs.count) 个附件" : text,
                    baselineItemIDs: Set(baselineItems.map(\.id)),
                    anchorItemID: baselineItems.last?.id
                )
                pendingUserEchoes.removeAll { $0.id == echo.id }
                pendingUserEchoes.append(echo)
                var optimistic = view
                optimistic.items = Self.mergePendingUserEchoes(
                    &pendingUserEchoes,
                    into: view.items,
                    sessionID: sessionId
                )
                if optimistic != view { view = optimistic }
                PILog.debug("Session", "local echo added turn=\(echo.turnID.prefix(8)) items=\(view.items.count)")
            }
            let currentView = await client.sessionView()
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            runningTurnId = currentView.runningTurnId
            if intentIsCurrent(intent),
               trimmedDraft.utf8.elementsEqual(text.utf8),
               draftPreview?.key == attempt.idempotencyKey {
                if status == "uncertain" {
                    let previewKey = "draft_\(UUID().uuidString)"
                    draftPreview = (text, previewKey)
                    onDraftChanged?(sessionId, draftText, previewKey)
                } else {
                    draftPreview = nil
                    draftText = ""
                    pendingAttachments = []
                }
            }
            if status == "uncertain" {
                notice = "服务器无法确认上一轮执行结果。草稿已保留，请核对会话后再决定是否重新发送。"
            } else {
                let confirmedQueued = queued && currentView.queuedTurns.contains {
                    $0.id.utf8.elementsEqual(result.turn.id.utf8)
                }
                notice = confirmedQueued ? "已加入队列" : nil
            }
            if status != "uncertain", nextTurnBudget == frozen.budget { nextTurnBudget = nil }
            if status != "uncertain", nextPersistent == frozen.persistent { nextPersistent = nil }
            if status == "failed", result.turn.persistent?.phase != "needs_input", lastError == nil {
                lastError = Self.failureMessage(result.turn.settledReason)
            }
            await refreshView()
        } catch let conflict as RACPSubmissionConflict {
            guard let submitted, isCurrent(client, generation: generation, selection: selection),
                  makeSendIntent() == frozen else { return }
            submissionReview = SubmissionReview(intent: frozen, attempt: submitted, conflict: conflict, binding: binding)
            lastError = conflict.localizedDescription
        } catch {
            // 保留草稿与幂等键：重试必须复用同一个键，否则服务器会当成第二条指令。
            if let binding, let submitted, let code = Self.serverCode(from: error),
               [.invalidArgument, .agentBusy, .sessionReadOnly, .capabilityUnavailable, .forbidden, .unauthorized, .notFound, .agentUnavailable,
                .providerSecretMissing, .providerNotConfigured, .queueFull, .sessionBusy].contains(code) {
                try? await recordReceipt?(binding, submitted, nil)
            }
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            let message = ConnectionErrorText.describe(error)
            let category = ConnectionFailureClassifier.classify(message: message).rawValue
            PILog.warn("Session", "turn/start error session=\(sessionId.prefix(8)) category=\(category)")
            if let submitted, confirmedSubmission?(submitted.idempotencyKey) == true {
                notice = "服务器已接收这条指令，请在任务中心查看进度。"
            } else if let submitted, pendingSubmission?(sessionId, submitted.idempotencyKey) != nil {
                lastError = "提交待确认，草稿已保留。请在任务中心核对回执。"
            } else { lastError = message }
            modelAvailabilityCheck = nil
        }
    }

    func confirmReviewedSubmission(_ review: SubmissionReview) async {
        guard !isBusy, sendAdmission.isAllowed, makeSendIntent() == review.intent,
              submissionReview?.attempt == review.attempt else { return }
        let token = beginBusy()
        defer { endBusy(token) }
        do {
            if let binding = review.binding { try await recordReceipt?(binding, review.attempt, nil) }
            try await requestKeys.acknowledgeAsync(review.attempt)
            guard submissionReview?.attempt == review.attempt, makeSendIntent() == review.intent else { return }
            submissionReview = nil
            lastError = nil
            notice = "已保留草稿。再次点发送将作为新指令提交。"
        } catch {
            if submissionReview?.attempt == review.attempt { lastError = "未能更新本机回执，草稿已保留。" }
        }
    }

    static func shouldEchoSend(status: String?, queued: Bool, isRetry: Bool = false) -> Bool {
        // A retry can refer to a user item already in history without a turn ID.
        !isRetry && !queued && !["canceled", "cancelled", "failed", "interrupted", "uncertain"].contains(status ?? "")
    }

    /// `intent == nil` 表示调用方不冻结意图（内部兼容路径）；否则逐项核对。
    private func intentIsCurrent(_ intent: SendIntent?) -> Bool {
        guard let intent else { return true }
        guard let state = makeSendIntent() else { return false }
        return intent.matches(
            hostID: state.hostID,
            sessionID: state.sessionID,
            bindingKey: state.bindingKey,
            draftText: state.draftText,
            attachmentIDs: state.attachmentIDs,
            selectionGeneration: state.selectionGeneration,
            budget: state.budget, persistent: state.persistent
        )
    }

    // MARK: 引导 / 草稿增强

    static let composerActionMaxBytes = 16 * 1024

    var canSteerDraft: Bool {
        isOnline && openingSessionID == nil && !isBusy && runningTurnId != nil
            && view.activeTurn?.compact != true
            && view.activeTurn?.isFinished != true
            && view.summary?.readOnlyReason == nil && pendingAttachments.isEmpty
            && !trimmedDraft.isEmpty && trimmedDraft.utf8.count <= Self.composerActionMaxBytes
    }

    /// 主动向服务器核对当前附着会话的运行中 turn 状态，及时清理已结束但残留的运行态/引导提示。
    func reconcileTurnStatusWithServer(source: String = "reconcile") async {
        guard isOnline, openingSessionID == nil, let client, let sessionId = attachedSessionId else { return }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        _ = try? await client.getSession(id: sessionId)
        guard isCurrent(client, generation: generation, selection: selection),
              attachedSessionId == sessionId else { return }
        await refreshView(source: source)
    }

    func updatePersistent(_ target: RACPTurnRef, changes: [String: JSONValue]) async throws -> RACPTurnRef {
        guard !isBusy, openingSessionID == nil, view.summary?.readOnlyReason == nil,
              let sessionID = attachedSessionId, target.sessionId?.utf8.elementsEqual(sessionID.utf8) == true,
              let state = target.persistent, let client, let hostID = currentRequestHostID() else {
            throw RACPClientError.notConnected
        }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        let busy = beginBusy()
        defer { endBusy(busy) }
        let revision = state.revision ?? 0
        let (attempt, _) = try await requestKeys.prepareAsync(SessionRequestIdentity(
            hostID: hostID, sessionID: sessionID, itemID: target.id,
            action: .updatePersistent(revision: revision, changes: changes)
        ))
        guard isCurrent(client, generation: generation, selection: selection) else { throw RACPClientError.notConnected }
        do {
            let turn = try await client.updatePersistent(sessionID: sessionID, turnID: target.id, revision: revision,
                                                         changes: changes, idempotencyKey: attempt.idempotencyKey)
            try? await requestKeys.acknowledgeAsync(attempt)
            guard isCurrent(client, generation: generation, selection: selection) else { throw RACPClientError.notConnected }
            await refreshView(source: "persistentEdit")
            guard isCurrent(client, generation: generation, selection: selection) else { throw RACPClientError.notConnected }
            notice = turn.persistent?.canResume == true ? "检查点已更新，恢复时生效" : "持续任务已更新"
            return turn
        } catch {
            if let code = Self.serverCode(from: error), [.conflict, .notFound, .invalidArgument].contains(code) {
                try? await requestKeys.acknowledgeAsync(attempt)
                if code != .invalidArgument, isCurrent(client, generation: generation, selection: selection) {
                    await reconcileTurnStatusWithServer(source: "persistentEditConflict")
                }
            }
            throw error
        }
    }

    func steerDraft(expected intent: SendIntent, turnID: String) async {
        guard canSteerDraft, intentIsCurrent(intent),
              runningTurnId?.utf8.elementsEqual(turnID.utf8) == true,
              let client, let hostID = currentRequestHostID() else { return }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        let original = draftText
        let busy = beginBusy()
        defer { endBusy(busy) }
        lastError = nil
        do {
            let (attempt, _) = try await requestKeys.prepareAsync(SessionRequestIdentity(
                hostID: hostID, sessionID: intent.sessionID, itemID: turnID,
                action: .steer(text: intent.draftText)
            ))
            guard isCurrent(client, generation: generation, selection: selection),
                  intentIsCurrent(intent), runningTurnId == turnID, draftText.utf8.elementsEqual(original.utf8) else { return }
            try await client.steerTurn(sessionId: intent.sessionID, turnId: turnID,
                                       text: intent.draftText, idempotencyKey: attempt.idempotencyKey)
            // The Host has accepted it even if retiring the local retry key fails.
            try? await requestKeys.acknowledgeAsync(attempt)
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            if intentIsCurrent(intent), draftText.utf8.elementsEqual(original.utf8) {
                draftText = ""
            }
            notice = "引导已提交给当前任务"
        } catch {
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            if Self.serverCode(from: error) == .conflict || Self.serverCode(from: error) == .notFound {
                lastError = "当前任务已结束或尚未准备好接收引导。草稿已保留。"
                await reconcileTurnStatusWithServer(source: "steerConflict")
            } else {
                lastError = "引导未确认，草稿已保留。\(ConnectionErrorText.describe(error))"
            }
        }
    }

    func matchesComposerDraft(_ intent: SendIntent, original: String) -> Bool {
        isOnline && openingSessionID == nil && intentIsCurrent(intent) && draftText.utf8.elementsEqual(original.utf8)
    }

    static func failureMessage(_ reason: String?) -> String {
        switch reason {
        case "persistent_needs_input": return "任务正在等待补充信息。"
        case "persistent_paused": return "持续任务已暂停。"
        case "persistent_planning_failed": return "规划失败，请检查规划模型配置。"
        case "persistent_review_failed", "persistent_unverified": return "未能完成验收，已保存任务进度。"
        case "persistent_no_progress": return "连续多次未取得进展，已保存任务进度。"
        case "budget_native_deadline": return "已达到原生持续推理的时间上限，进度已保存。"
        case "persistent_native_history_changed": return "原生推理上下文已变化，请核对任务进度。"
        case "persistent_blocked": return "任务遇到阻碍，请查看下一步提示。"
        case "budget_requests": return "已达到本轮模型请求次数上限，任务已停止。"
        case "budget_tokens": return "已达到本轮 Token 上限，任务已停止。"
        case "budget_time": return "已达到本轮执行时间上限，任务已停止。"
        case "budget_usage_unavailable": return "模型没有返回用量，无法核对 Token 预算，任务已停止。"
        case "turn_start_failed": return "任务未能启动，请检查会话和模型配置。"
        case "queue_start_failed": return "排队任务未能启动，请检查会话和模型配置。"
        case "nothing_to_compact": return "当前上下文较短或刚完成压缩，暂时无需压缩。"
        case "compaction_failed": return "未能压缩上下文，请检查模型服务后重试。"
        default: return turnExecutionFailure
        }
    }

    var canCompact: Bool {
        isOnline && !isTurnRunning && !isBusy && !isAttaching && openingSessionID == nil
            && queuedTurns.isEmpty && pendingApprovals.isEmpty && view.summary?.readOnlyReason == nil
            && !view.items.isEmpty && selectedProviderId != nil && selectedModelId != nil && modelAvailability.allowsSending
    }

    func compact(expected intent: SendIntent) async {
        guard canCompact, intentIsCurrent(intent), let client, let hostID = currentRequestHostID(),
              let providerID = selectedProviderId, let modelID = selectedModelId else { return }
        let credential = providerCredential?(providerID)
        let binding = credential?.baseURL.flatMap { $0.isEmpty ? nil : RACPProviderKeyBinding(providerId: providerID, baseUrl: $0) }
        guard credential == nil || binding != nil else {
            lastError = "本机密钥没有绑定服务地址，请重新保存 API Key"
            return
        }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        let busy = beginBusy()
        defer { endBusy(busy) }
        lastError = nil
        notice = nil
        do {
            let (attempt, retry) = try await requestKeys.prepareAsync(SessionRequestIdentity(
                hostID: hostID, sessionID: intent.sessionID, action: .compact(providerID: providerID, modelID: modelID)
            ))
            guard isCurrent(client, generation: generation, selection: selection), intentIsCurrent(intent),
                  !isTurnRunning, openingSessionID == nil, !Task.isCancelled else { return }
            let result = try await client.compactSession(sessionID: intent.sessionID, providerID: providerID, modelID: modelID,
                apiKey: credential?.value, providerBinding: binding, idempotencyKey: attempt.idempotencyKey, isRetry: retry)
            try await requestKeys.acknowledgeAsync(attempt)
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            if result.turn.status == "failed" { lastError = Self.failureMessage(result.turn.settledReason) }
            if result.turn.status == "uncertain" { notice = "压缩结果不确定，请先核对会话历史。" }
            await refreshView()
        } catch {
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            lastError = ConnectionErrorText.describe(error)
        }
    }

    func branch(from entryID: String, expected intent: SendIntent) async -> RACPSessionSummary? {
        guard !isBusy, !isAttaching, openingSessionID == nil, intentIsCurrent(intent),
              view.summary?.readOnlyReason == nil, let client, let hostID = currentRequestHostID() else { return nil }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        let busy = beginBusy()
        defer { endBusy(busy) }
        lastError = nil
        do {
            let (attempt, _) = try await requestKeys.prepareAsync(SessionRequestIdentity(
                hostID: hostID, sessionID: intent.sessionID, itemID: entryID, action: .branch
            ))
            guard isCurrent(client, generation: generation, selection: selection), intentIsCurrent(intent),
                  openingSessionID == nil, !Task.isCancelled else { return nil }
            let child = try await client.branchSession(sessionID: intent.sessionID, entryID: entryID, idempotencyKey: attempt.idempotencyKey)
            try await requestKeys.acknowledgeAsync(attempt)
            guard isCurrent(client, generation: generation, selection: selection), openingSessionID == nil,
                  intentIsCurrent(intent), !Task.isCancelled else { return nil }
            return child
        } catch {
            guard isCurrent(client, generation: generation, selection: selection) else { return nil }
            lastError = ConnectionErrorText.describe(error)
            return nil
        }
    }

    func enhanceDraft(expected intent: SendIntent, original: String) async throws -> String? {
        guard matchesComposerDraft(intent, original: original), !intent.draftText.isEmpty,
              intent.draftText.utf8.count <= Self.composerActionMaxBytes,
              let providerID = selectedProviderId, let modelID = selectedModelId
        else { return nil }
        if let result = try await fixturePromptEnhancementIfApplicable(intent.draftText) {
            return matchesComposerDraft(intent, original: original) ? result : nil
        }
        guard let client else { throw RACPClientError.notConnected }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        let credential = providerCredential?(providerID)
        let binding: RACPProviderKeyBinding?
        if let credential {
            guard let baseURL = credential.baseURL, !baseURL.isEmpty else {
                throw RACPClientError.server(code: .unknown("PROVIDER_SECRET_MISSING"), message: nil)
            }
            binding = RACPProviderKeyBinding(providerId: providerID, baseUrl: baseURL)
        } else {
            binding = nil
        }
        let text = try await client.enhancePrompt(RACPPromptEnhanceParams(
            sessionId: intent.sessionID, providerId: providerID, modelId: modelID,
            draft: intent.draftText, apiKey: credential?.value, providerBinding: binding
        ))
        guard !Task.isCancelled, isCurrent(client, generation: generation, selection: selection),
              matchesComposerDraft(intent, original: original) else { return nil }
        return text
    }

    // MARK: 中止 / 取消排队（AC-09.1 / AC-13.2）

    func interrupt(pausing expectedTurnID: String? = nil) async {
        guard isOnline else {
            lastError = "隧道未连接：无法中止当前 turn"
            return
        }
        guard !isInterrupting, !isAttaching, openingSessionID == nil else { return }
        let selection = sessionSelectionGeneration
        let target = expectedTurnID ?? runningTurnId
        isInterrupting = true
        defer { if sessionSelectionGeneration == selection { isInterrupting = false } }
        if await fixtureInterruptIfApplicable() {
            return
        }
        guard let client, let sessionId = attachedSessionId else {
            lastError = "没有正在运行的 turn"
            return
        }
        let generation = bindGeneration
        do {
            var turnId = runningTurnId
            do {
                // A queued turn promoted by the PI-adaptor has no local start response.
                // Resolve the authoritative active id immediately before interrupting.
                _ = try await client.getSession(id: sessionId)
                guard isCurrent(client, generation: generation, selection: selection),
                      attachedSessionId == sessionId
                else { return }
                turnId = await client.sessionView().runningTurnId
                guard isCurrent(client, generation: generation, selection: selection) else { return }
                runningTurnId = turnId
            } catch {
                // Preserve the last known id only when it exists; the interrupt
                // request will still surface the underlying transport error.
                guard turnId != nil else { throw error }
            }
            guard isCurrent(client, generation: generation, selection: selection),
                  attachedSessionId == sessionId
            else { return }
            guard let turnId else {
                lastError = "没有正在运行的 turn"
                return
            }
            if let target, target != turnId {
                notice = "任务已变化，本次操作已取消。"
                return
            }
            try await client.interruptTurn(turnId: turnId, pause: expectedTurnID != nil)
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            if runningTurnId == turnId {
                runningTurnId = nil
                view.activeTurn = nil
                view.activeItems = []
            }
            notice = expectedTurnID == nil ? "已中止" : "持续任务已暂停"
            lastError = nil
            await refreshView(source: "interrupt")
        } catch {
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            lastError = ConnectionErrorText.describe(error)
        }
    }

    func cancelQueued(turnId: String) async {
        guard isOnline else {
            lastError = "隧道未连接：无法取消排队项"
            return
        }
        guard let client else {
            lastError = "隧道未连接"
            return
        }
        guard TurnQueuePolicy.canCancel(queued: queuedTurns, id: turnId) else {
            lastError = "该排队项已不在队列里"
            return
        }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        guard !isAttaching, openingSessionID == nil, cancellingTurnIDs.insert(turnId).inserted else { return }
        defer { if sessionSelectionGeneration == selection { cancellingTurnIDs.remove(turnId) } }
        do {
            try await client.cancelTurn(turnId: turnId)
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            pendingUserEchoes.removeAll { $0.turnID == turnId }
            notice = "已取消排队项"
            await refreshView()
        } catch {
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            lastError = ConnectionErrorText.describe(error)
        }
    }

    // MARK: 审批 / 提问（AC-10 / AC-11 / AC-12）

    func availability(for approvalId: String) -> DecisionAvailability {
        DecisionPolicy.approvalAvailability(
            id: approvalId,
            pending: pendingApprovals,
            expiredIds: view.expiredApprovalIds
        )
    }

    /// 判断这张卡是工具审批还是 Plan/Goal 契约（按卡片 `kind` 读，读不到按工具审批处理）。
    static func isContract(_ card: RACPApprovalRequest) -> Bool {
        let kind = card.payload.value(at: ["kind"])?.stringValue?.lowercased() ?? ""
        return kind.contains("plan") || kind.contains("goal") || kind.contains("contract")
    }

    func loadApprovalInput(_ card: RACPApprovalRequest) async throws -> (text: String, digest: String) {
        guard isOnline, let client, let sessionId = attachedSessionId,
              let revision = card.revision, let byteLength = card.inputByteLength,
              (1...16 * 1024 * 1024).contains(byteLength)
        else { throw RACPClientError.protocolMismatch("审批参数当前不可读取") }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        var body = Data()
        while body.count < byteLength {
            try Task.checkCancellation()
            let params = RACPApprovalReadParams(sessionId: sessionId, approvalId: card.id, revision: revision, offset: body.count)
            let chunk: RACPSessionHistoryResult.TextChunk = try await client.request(.approvalRead, params: params)
            guard isCurrent(client, generation: generation, selection: selection),
                  chunk.totalBytes == byteLength, let bytes = Data(base64Encoded: chunk.dataBase64),
                  !bytes.isEmpty, bytes.count <= min(64 * 1024, byteLength - body.count)
            else { throw RACPClientError.protocolMismatch("审批参数分段与请求不一致") }
            body.append(bytes)
        }
        guard let text = String(data: body, encoding: .utf8) else {
            throw RACPClientError.protocolMismatch("审批参数不是有效的 UTF-8")
        }
        let digest = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        return (text, digest)
    }

    func decide(approvalId: String, decision: RACPApprovalDecision, reviewedInputDigest: String? = nil, displayed: RACPApprovalRequest? = nil) async {
        if let displayed, !pendingApprovals.contains(displayed) { lastError = "审批已变化或失效，请重新核对。"; return }
        await respondApproval(approvalId: approvalId, reviewedInputDigest: reviewedInputDigest) { _ in
            .approval(decision: decision, permissionMode: decision == .allowSession ? self.permissionMode : nil)
        }
    }

    func decideContract(approvalId: String, decision: RACPContractDecision, displayed: RACPApprovalRequest? = nil) async {
        if let displayed, !pendingApprovals.contains(displayed) { lastError = "审批已变化或失效，请重新核对。"; return }
        await respondApproval(approvalId: approvalId) { card in
            try DecisionPolicy.contractAction(for: card, decision: decision, currentMode: self.permissionMode)
        }
    }

    private func respondApproval(
        approvalId: String,
        reviewedInputDigest: String? = nil,
        action makeAction: (RACPApprovalRequest) throws -> SessionRequestAction
    ) async {
        guard isOnline, let client else {
            lastError = "隧道未连接：审批现在提交会失败，已阻止"
            return
        }
        guard openingSessionID == nil, let sessionId = attachedSessionId,
              let displayed = pendingApprovals.first(where: { $0.id == approvalId }) else {
            lastError = "审批已变化或失效，请重新核对。"
            return
        }
        // A pending send, queue edit or another tool's decision must not block this approval.
        guard decidingApprovalIDs.insert(approvalId).inserted else { return }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        defer { if sessionSelectionGeneration == selection { decidingApprovalIDs.remove(approvalId) } }
        await refreshView()
        guard isCurrent(client, generation: generation, selection: selection),
              openingSessionID == nil, attachedSessionId == sessionId, view.sessionId == sessionId,
              let hostID = currentRequestHostID() else { return }
        let availability = availability(for: approvalId)
        guard case let .actionable(cardRevision) = availability, let revision = cardRevision else {
            lastError = availability.statusText ?? "未取得审批版本：请刷新后重试"
            return
        }
        do {
            guard let card = pendingApprovals.first(where: { $0.id == approvalId }), card == displayed else {
                lastError = "审批内容已变化，请重新核对。"
                return
            }
            let action = try makeAction(card)
            let (attempt, _) = try await requestKeys.prepareAsync(
                SessionRequestIdentity(hostID: hostID, sessionID: sessionId, itemID: approvalId, action: action)
            )
            guard isCurrent(client, generation: generation, selection: selection),
                  attachedSessionId == sessionId, pendingApprovals.contains(card),
                  self.availability(for: approvalId).isActionable else { return }
            var params = try RACPApprovalRespondParams(
                approvalId: approvalId, action: action,
                context: RACPContext(requestId: "req_\(UUID().uuidString)", idempotencyKey: attempt.idempotencyKey, expectedRevision: revision)
            )
            params.inputDigest = reviewedInputDigest
            let alreadyResolved = try await client.respondToApproval(params, sessionID: sessionId, displayed: card)
            try? await requestKeys.acknowledgeAsync(attempt)
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            notice = alreadyResolved ? "该审批已被处理过，未重复执行" : "已提交审批结果"
            lastError = nil
            await refreshView()
        } catch {
            guard isCurrent(client, generation: generation, selection: selection) else { return }
            if let code = Self.serverCode(from: error), DecisionPolicy.marksCardStale(after: code) {
                await client.markApprovalExpired(id: approvalId)
                await refreshView()
                lastError = "该审批已失效：\(code.userMessage)"
            } else {
                lastError = ConnectionErrorText.describe(error)
            }
            await refreshView()
        }
    }

    // MARK: 配置（AC-07）

    private func setConfigurationError(_ message: String?) {
        configurationError = message
        lastError = message
    }

    /// 切换会话模式/权限模式/档位；运行中的 turn 不允许改模型（AC-07.2）。
    func configure(
        mode: RACPSessionMode? = nil,
        permissionMode: RACPPermissionMode? = nil,
        providerId: String? = nil,
        modelId: String? = nil,
        thinkingLevel requested: RACPThinkingLevel? = nil,
        thinkingSupport support: ThinkingLevelSupport? = nil
    ) async {
        guard isOnline else {
            setConfigurationError("隧道未连接：配置未提交")
            return
        }
        guard let sessionId = attachedSessionId else {
            setConfigurationError("还没有打开会话")
            return
        }
        guard !isBusy else {
            setConfigurationError("上一项操作仍在进行：请稍候再提交配置")
            return
        }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        guard !TurnQueuePolicy.isRunning(activeItemCount: view.activeItems.count, runningTurnId: runningTurnId) else {
            setConfigurationError("当前轮次仍在运行：等它结束再切换模型或档位")
            return
        }
        let changesModel = providerId != nil || modelId != nil
        let nextSupport = support ?? thinkingSupport
        let currentThinkingLevel = thinkingLevel
        let resolution: ThinkingLevelResolution
        if changesModel || (requested != nil && !nextSupport.declared.isEmpty) {
            resolution = ThinkingLevelPolicy.resolve(current: requested ?? currentThinkingLevel, support: nextSupport)
        } else if let requested {
            // 仅切换思考档位且本地尚未水合 thinkingSupport 时，保留用户显式请求的档位交由服务端校验，
            // 避免因 thinkingSupport 为空被静默清成 nil 导致切换无效。
            resolution = ThinkingLevelResolution(
                level: requested,
                didFallback: false,
                fallbackSource: nil
            )
        } else {
            resolution = ThinkingLevelResolution(
                level: thinkingLevel,
                didFallback: false,
                fallbackSource: nil
            )
        }
        if fixtureConfigureIfApplicable(
            sessionId: sessionId,
            mode: mode,
            permissionMode: permissionMode,
            providerId: providerId,
            modelId: modelId,
            resolution: resolution,
            nextSupport: support != nil ? nextSupport : nil,
            currentThinkingLevel: currentThinkingLevel
        ) {
            return
        }
        guard let client else {
            setConfigurationError("还没有打开会话")
            return
        }
        configurationGeneration &+= 1
        let configGeneration = configurationGeneration
        let busy = beginBusy()
        defer { endBusy(busy) }
        do {
            let summary = try await client.configureSession(
                sessionId: sessionId,
                mode: mode,
                permissionMode: permissionMode,
                providerId: providerId,
                modelId: modelId,
                thinkingLevel: resolution.level
            )
            guard configGeneration == configurationGeneration,
                  isCurrent(client, generation: generation, selection: selection)
            else { return }
            attachedSummary = summary
            if let newMode = summary.mode { sessionMode = newMode }
            if let newPermission = summary.permissionMode { self.permissionMode = newPermission }
            if (permissionMode != nil && permissionMode != summary.permissionMode) || (mode != nil && mode != summary.mode) {
                setConfigurationError("服务器未应用所选模式，请检查当前会话配置。")
                notice = nil
                return
            }
            applyConfiguredBinding(providerId: providerId, modelId: modelId, thinkingLevel: summary.thinkingLevel)
            if support != nil { thinkingSupport = nextSupport }
            thinkingFallbackNotice = resolution.didFallback
                ? ThinkingLevelPolicy.fallbackExplanation(
                    from: currentThinkingLevel,
                    to: thinkingLevel,
                    fallbackSource: resolution.fallbackSource
                )
                : nil
            notice = "会话配置已更新"
            setConfigurationError(nil)
        } catch {
            guard configGeneration == configurationGeneration,
                  isCurrent(client, generation: generation, selection: selection)
            else { return }
            setConfigurationError(ConnectionErrorText.describe(error))
        }
    }

    func applyConfiguredBinding(providerId: String?, modelId: String?, thinkingLevel: String?) {
        let previousBinding = selectedBindingKey
        self.thinkingLevel = thinkingLevel.flatMap(RACPThinkingLevel.init(rawValue:))
        if let providerId { selectedProviderId = providerId }
        if let modelId { selectedModelId = modelId }
        if !selectedBindingKey.utf8.elementsEqual(previousBinding.utf8) {
            modelAvailability = .checking
        }
    }

    // MARK: 错误分类

    static func serverCode(from error: Error) -> RACPErrorCode? {
        if case let RACPClientError.server(code, _) = error { return code }
        return nil
    }

    private func currentRequestHostID() -> String? {
        guard isOnline, let hostID = attachedHostID, !hostID.isEmpty else {
            lastError = "未确认在线 PI-adaptor 身份：请重新连接后重试"
            return nil
        }
        return hostID
    }

    private func isCurrent(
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

    func copyableHistoryText(for item: RACPItem) async -> String? {
        guard let byteLength = item.historyTextByteLength else { return item.text ?? "" }
        if let text = fixtureHistoryTextIfApplicable(itemID: item.id) { return text }
        guard let client, let sessionID = attachedSessionId, isOnline, openingSessionID == nil,
              view.sessionId?.utf8.elementsEqual(sessionID.utf8) == true else {
            lastError = "连接服务器并打开这条消息所属的会话后，可以读取完整原文。"
            return nil
        }
        guard byteLength > 0, byteLength <= 16 * 1024 * 1024 else {
            lastError = "原文超过 16 MiB，请在 Host 上查看"
            return nil
        }
        let generation = bindGeneration
        let selection = sessionSelectionGeneration
        do {
            let body = try await client.readHistoryText(sessionId: sessionID, itemId: item.historyItemID, byteLength: byteLength)
            guard !Task.isCancelled, isCurrent(client, generation: generation, selection: selection) else { return nil }
            return body
        } catch {
            if !Task.isCancelled, isCurrent(client, generation: generation, selection: selection) {
                lastError = ConnectionErrorText.describe(error)
            }
            return nil
        }
    }

    func applyModelAvailability(_ status: ProviderBindingStatus) {
        if let providerId = status.pinnedProviderId {
            selectedProviderId = providerId
        }
        if let modelId = status.pinnedModelId {
            selectedModelId = modelId
        }
        if !status.unknownInputs.contains("session.get") {
            thinkingLevel = status.pinnedThinkingLevel.flatMap(RACPThinkingLevel.init(rawValue:))
        }
        if status.available == true {
            modelAvailabilityCheck = (Date(), selectedBindingKey, bindGeneration, sessionSelectionGeneration)
            modelAvailability = .available
            return
        }
        let reason = Self.availabilityReason(status.unavailableReason)
        if status.available == false {
            modelAvailability = .unavailable(reason: reason)
        } else {
            modelAvailability = .unknown(reason: reason)
        }
    }

    func hasRecentModelAvailability(now: Date = Date()) -> Bool {
        guard modelAvailability == .available, openingSessionID == nil,
              let check = modelAvailabilityCheck,
              check.binding.utf8.elementsEqual(selectedBindingKey.utf8),
              check.bind == bindGeneration,
              check.selection == sessionSelectionGeneration else { return false }
        let age = now.timeIntervalSince(check.date)
        return age >= 0 && age < 30
    }

    func markModelAvailabilityUnknown(_ reason: String) {
        modelAvailability = .unknown(reason: reason)
    }

    /// Mark the current model as known-unavailable with a reason the caller
    /// derived (e.g. the provider exists only in the legacy store), so the UI
    /// can show why sending is blocked and how to fix it.
    func markModelUnavailable(_ reason: String) {
        modelAvailability = .unavailable(reason: reason)
    }

    func markModelAvailabilityChecking() {
        modelAvailability = .checking
    }

    private static func availabilityReason(_ value: String?) -> String {
        switch value {
        case "provider_missing": return "模型服务不存在"
        case "provider_disabled": return "模型服务已禁用"
        case "models_empty": return "模型服务没有模型"
        case "model_removed": return "所选模型已被移除"
        case "secret_missing": return "模型服务缺少密钥"
        case "oauth_unsupported": return "不支持订阅账号型模型服务"
        case "no_candidate": return "没有可用的模型服务"
        default: return "请重新检查或选择其他模型"
        }
    }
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
