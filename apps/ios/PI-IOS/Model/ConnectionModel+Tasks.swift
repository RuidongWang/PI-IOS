import Foundation
import Observation
import PIiOSCore
import PIiOSNet

@Observable @MainActor
final class TaskInbox {
    var binding: TaskBinding?
    var index: TaskIndex?
    var syncing = false
    var error: String?
    var usageError: String?
    var botsUsageError: String?
    var reminders: TaskNotificationPreference?
    var changingReminders = false
    var reminderError: String?
    var focusApprovalID: String?
    var focusedQueueTurn: RACPTurnRef?
    var continuation: RACPTurnRef?
    @ObservationIgnored var generation = UUID()
    @ObservationIgnored var syncJob: Task<Void, Never>?
    @ObservationIgnored var initialReminderRefresh: Task<Void, Never>?
    @ObservationIgnored var needsSync = false
    var botsUsageJob: Task<Void, Never>?
    @ObservationIgnored var botsUsagePending = false
    @ObservationIgnored var activityJobs: [Data: Task<Void, Never>] = [:]

    func persistentTurn(for session: SessionController) -> RACPTurnRef? {
        let displayedTurn = session.isTurnRunning ? session.view.activeTurn : session.view.lastTurn
        let linked = continuation
        let source = !session.isTurnRunning && linked?.sessionId == session.attachedSessionId ? linked ?? displayedTurn : displayedTurn
        guard var turn = source, turn.sessionId == session.attachedSessionId else { return nil }
        if let displayedTurn, displayedTurn.hasNewerPersistentRevision(than: turn) { turn = displayedTurn }
        if let indexed = index?.turn(turn.id), indexed.hasNewerPersistentRevision(than: turn) { turn = indexed }
        guard let state = turn.persistent,
              session.isTurnRunning || (state.canResume && index?.turns.contains(where: { $0.persistent?.previousTurnId == turn.id }) != true)
        else { return nil }
        return turn
    }

    func cancelSync() {
        generation = UUID()
        initialReminderRefresh?.cancel()
        initialReminderRefresh = nil
        syncJob?.cancel()
        botsUsageJob?.cancel()
        botsUsageJob = nil
        botsUsagePending = false
        for job in activityJobs.values { job.cancel() }
        activityJobs.removeAll()
        syncJob = nil
        needsSync = false
        syncing = false
        changingReminders = false
    }

    func publish(_ next: TaskIndex) {
        guard binding == next.binding, next.revision >= (index?.revision ?? 0) else { return }
        index = next
    }
}

extension ConnectionModel {
    var supportsTaskHistory: Bool { info?.supports(.taskHistory) == true }
    var supportsTokenUsage: Bool { info?.supports(.tokenUsage) == true }
    var supportsTaskReports: Bool { info?.supports(.taskReports) == true }
    var supportsTaskReminders: Bool { info?.supports(.taskNotifications) == true }

    var onlineTaskBinding: TaskBinding? {
        guard state.isOnline, let binding = tasks.binding, binding.hostID == currentHostID,
              binding.serverID == info?.hostId else { return nil }
        return binding
    }

    func selectTaskBinding(_ binding: TaskBinding?) {
        guard binding != tasks.binding else { return }
        tasks.cancelSync()
        tasks.binding = binding
        workspaceInbox.select(binding)
        tasks.index = nil
        tasks.error = nil
        tasks.usageError = nil
        tasks.botsUsageError = nil
        tasks.reminders = nil
        tasks.reminderError = nil
        tasks.focusApprovalID = nil
        tasks.focusedQueueTurn = nil
        tasks.continuation = nil
        guard let binding else { return }
        Task { [weak self] in
            guard let self, self.tasks.binding == binding else { return }
            do {
                let index = try await self.cacheStore.worker.taskIndex(binding)
                self.tasks.publish(index)
                if self.tasks.binding == binding { self.session.discardConfirmedDraft(keys: index.confirmedKeys) }
            } catch {
                if self.tasks.binding == binding { self.tasks.error = "无法读取加密任务记录，请解锁后重试。" }
            }
        }
    }

    func resetTaskBinding(_ hostID: UUID) {
        workspaceInbox.clear(hostID)
        if tasks.binding?.hostID == hostID { selectTaskBinding(nil) }
        cacheStore.worker.clearTasks(hostID: hostID)
    }

    func activateTasks() {
        guard supportsTaskHistory, let hostID = currentHostID, let serverID = info?.hostId else { return }
        guard let binding = taskBindingProvider?(hostID, serverID) else {
            selectTaskBinding(nil)
            tasks.error = "无法核对服务器或设备身份，请检查配对。"
            return
        }
        selectTaskBinding(binding)
        if supportsTaskReminders {
            tasks.initialReminderRefresh = Task { [weak self] in
                guard !Task.isCancelled, let self, self.onlineTaskBinding == binding else { return }
                await self.updateTaskReminders()
            }
        } else {
            tasks.initialReminderRefresh = nil
            tasks.reminders = nil
        }
        workspaceInbox.refresh(self)
        scheduleBotsUsageSync()
        scheduleTaskSync()
    }

    func updateTaskReminders(enabled: Bool? = nil) async {
        guard supportsTaskReminders, let binding = onlineTaskBinding, let client, !tasks.changingReminders else { return }
        let generation = tasks.generation
        tasks.changingReminders = true
        tasks.reminderError = nil
        defer { if generation == tasks.generation { tasks.changingReminders = false } }
        do {
            let preference = try await client.taskReminders(enabled: enabled)
            guard binding == onlineTaskBinding, generation == tasks.generation, self.client === client else { return }
            tasks.reminders = preference
        } catch {
            if generation == tasks.generation { tasks.reminderError = "未能确认通知状态，请检查服务器上的 Bark 配置后重试。" }
        }
    }

    func recordSubmission(serverID: String, sessionID: String, attempt: SessionRequestAttempt) async throws -> TaskBinding? {
        guard supportsTaskHistory else { return nil }
        guard let binding = onlineTaskBinding, binding.serverID == serverID else { throw ConnectionLifecycleError.connectionChanged }
        flushPendingDraftWrite()
        let generation = tasks.generation
        let draft = session.draftText
        let attachments = session.pendingAttachments
        let persistent = session.nextPersistent
        let source = persistent?.resumeTurnId ?? (tasks.continuation?.sessionId == sessionID ? tasks.continuation?.id : nil)
        let updated = try await cacheStore.worker.taskIndex(binding) { index in
            guard !index.confirmedKeys.contains(attempt.idempotencyKey) else { throw RACPClientError.protocolMismatch("原提交已有回执，请在任务中心核对。") }
            guard !index.submissions.contains(where: { $0.id == attempt.idempotencyKey }) else { return }
            guard !index.submissions.contains(where: { $0.attempt.fingerprint == attempt.fingerprint }) else { throw RACPClientError.protocolMismatch("原提交仍待确认，请在任务中心核对。") }
            guard index.submissions.count < 32 else { throw RACPClientError.protocolMismatch("待确认提交过多，请先到任务中心核对。") }
            index.submissions.append(.init(sessionID: sessionID, attempt: attempt, created: Date(), draft: draft,
                                          attachments: attachments, sourceTurnID: source, persistent: persistent))
        }
        guard binding == onlineTaskBinding, generation == tasks.generation else { throw ConnectionLifecycleError.connectionChanged }
        tasks.publish(updated)
        return binding
    }

    func recordReceipt(binding: TaskBinding, attempt: SessionRequestAttempt, turn: RACPTurnRef?, resync: Bool = true) async throws {
        guard binding == tasks.binding else { throw ConnectionLifecycleError.connectionChanged }
        let updated = try await cacheStore.worker.taskIndex(binding) { index in
            if let turn, let entry = index.submissions.first(where: { $0.id == attempt.idempotencyKey }),
               !turn.matches(sessionID: entry.sessionID, turnID: turn.id) { throw ConnectionLifecycleError.connectionChanged }
            index.finishSubmission(attempt.idempotencyKey, turn: turn)
        }
        if let turn, let source = updated.sources[Data(turn.id.utf8)], source == tasks.continuation?.id, binding == tasks.binding {
            tasks.continuation = nil
        }
        tasks.publish(updated)
        if resync { scheduleTaskSync() }
    }

    /// 终态先记账，随后任务目录即使已移除该轮，也不会丢掉已收到的消耗。
    func recordTerminalUsage(_ event: RACPEvent) async {
        guard let binding = onlineTaskBinding,
              let raw = event.payload.value(at: ["payload", "turn"]),
              let turn = try? RACPTurnRef.decoded(from: raw), turn.isFinished,
              let sessionID = turn.sessionId, !sessionID.isEmpty,
              event.sessionId?.utf8.elementsEqual(sessionID.utf8) != false,
              event.payload.value(at: ["turnId"])?.stringValue?.utf8.elementsEqual(turn.id.utf8) != false,
              event.kind == "turn." + (turn.status ?? "") else { return }
        let generation = tasks.generation
        do {
            let updated = try await cacheStore.worker.taskIndex(binding) { $0.recordUsage(turn) }
            guard generation == tasks.generation else { return }
            tasks.publish(updated)
        } catch {
            if generation == tasks.generation { tasks.usageError = "用量保存失败，请解锁后刷新。" }
        }
    }

    func scheduleTaskSync() {
        guard supportsTaskHistory, let binding = onlineTaskBinding, let client else { return }
        guard tasks.syncJob == nil else { tasks.needsSync = true; return }
        for job in tasks.activityJobs.values { job.cancel() }
        tasks.activityJobs.removeAll()
        let generation = tasks.generation
        tasks.syncing = true
        tasks.syncJob = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.tasks.generation == generation {
                    self.tasks.syncJob = nil
                    self.tasks.syncing = false
                }
            }
            repeat {
                do {
                    try await Task.sleep(for: .milliseconds(250))
                    self.tasks.needsSync = false
                    try await self.syncTasks(binding, client: client, generation: generation)
                } catch {
                    guard self.tasks.generation == generation, !Task.isCancelled else { return }
                    if let code = SessionController.serverCode(from: error), [.unauthorized, .forbidden].contains(code) {
                        self.resetTaskBinding(binding.hostID)
                        self.tasks.error = "无权读取任务，请核对配对。"
                    } else { self.tasks.error = "任务未同步，保留上次记录。" }
                }
            } while self.tasks.needsSync && self.tasks.generation == generation
        }
    }

    func refreshTaskActivity(_ change: RACPHostChange) {
        guard supportsTaskHistory, let binding = onlineTaskBinding, let client else { return }
        guard let sessionID = change.sessionId, tasks.syncJob == nil, tasks.index?.lastSync != nil,
              let turnID = change.payload.value(at: ["payload", "activeTurnId"])?.stringValue,
              !turnID.isEmpty, tasks.index?.turn(turnID)?.isFinished != true else {
            scheduleTaskSync()
            return
        }
        let key = Data(turnID.utf8)
        tasks.activityJobs[key]?.cancel()
        let generation = tasks.generation
        tasks.activityJobs[key] = Task { [weak self] in
            guard let self else { return }
            defer { if !Task.isCancelled { self.tasks.activityJobs[key] = nil } }
            do {
                try await Task.sleep(for: .milliseconds(200))
                let current = try await client.taskStatus(sessionID: sessionID, turnID: turnID)
                guard !Task.isCancelled, generation == self.tasks.generation, self.onlineTaskBinding == binding else { return }
                let updated = try await self.cacheStore.worker.taskIndex(binding) { $0.merge(current) }
                if !Task.isCancelled, generation == self.tasks.generation { self.tasks.publish(updated) }
            } catch {
                if !Task.isCancelled, generation == self.tasks.generation { self.scheduleTaskSync() }
            }
        }
    }

    private func syncTasks(_ binding: TaskBinding, client: RACPClient, generation: UUID) async throws {
        func check() throws {
            guard !Task.isCancelled, generation == tasks.generation, self.client === client,
                  onlineTaskBinding == binding else { throw CancellationError() }
        }
        let saved = try await cacheStore.worker.taskIndex(binding)
        try check()
        tasks.publish(saved)
        for entry in saved.submissions {
            let receipt: RACPTurnRef?
            do { receipt = try await client.lookupSubmission(sessionID: entry.sessionID, key: entry.id) }
            catch RACPClientError.server(.notFound, _) { continue }
            try check()
            guard let receipt else { continue }
            try await recordReceipt(binding: binding, attempt: entry.attempt, turn: receipt, resync: false)
            try check()
            if receipt.status != "uncertain" { session.discardConfirmedDraft(keys: [entry.id], submission: entry) }
            try await requestKeys.acknowledgeAsync(entry.attempt)
            try check()
        }
        let page = try await client.taskHistory()
        try check()
        guard !tasks.needsSync else { return }
        let titles = Dictionary(sessions.compactMap { summary in
            summary.title.map { (Data(summary.id.utf8), String($0.prefix(160))) }
        }, uniquingKeysWith: { first, _ in first })
        let updated = try await cacheStore.worker.taskIndex(binding) { index in
            index.titles.merge(titles) { _, new in new }
            index.reconcile(page.turns, retention: page.retention)
        }
        try check()
        tasks.publish(updated)
        tasks.error = nil
        guard supportsTokenUsage else {
            tasks.usageError = nil
            return
        }
        do {
            try await syncTokenUsage(updated, source: .session, client: client, check: check)
            tasks.usageError = nil
        } catch {
            try check()
            if let code = SessionController.serverCode(from: error), [.unauthorized, .forbidden].contains(code) { throw error }
            tasks.usageError = "历史用量同步未完成，下拉可重试。"
        }
    }

    /// Bots 更新只拉取该设备的增量用量，不重新分页加载会话和任务目录。
    func scheduleBotsUsageSync() {
        guard info?.supports(.botsTokenUsage) == true, let binding = onlineTaskBinding, let client else { return }
        tasks.botsUsagePending = true
        guard tasks.botsUsageJob == nil else { return }
        let generation = tasks.generation
        tasks.botsUsageJob = Task { [weak self] in
            guard let self else { return }
            defer { if self.tasks.generation == generation { self.tasks.botsUsageJob = nil } }
            @MainActor func check() throws {
                guard !Task.isCancelled, self.tasks.generation == generation, self.client === client,
                      self.onlineTaskBinding == binding else { throw CancellationError() }
            }
            while self.tasks.botsUsagePending {
                do {
                    try await Task.sleep(for: .milliseconds(500))
                    try check()
                    self.tasks.botsUsagePending = false
                    let index: TaskIndex
                    if let current = self.tasks.index, current.binding == binding { index = current }
                    else { index = try await self.cacheStore.worker.taskIndex(binding) }
                    try check()
                    try await self.syncTokenUsage(index, source: .bots, client: client, check: check)
                    try check()
                    self.tasks.botsUsageError = nil
                } catch {
                    guard (try? check()) != nil else { return }
                    if let code = SessionController.serverCode(from: error), [.unauthorized, .forbidden].contains(code) {
                        self.resetTaskBinding(binding.hostID)
                        self.tasks.error = "无权读取任务，请核对配对。"
                        return
                    }
                    self.tasks.botsUsageError = "Bots 用量未同步，下拉可重试。"
                }
            }
        }
    }

    private func syncTokenUsage(_ index: TaskIndex, source: TokenUsageSource, client: RACPClient, check: () throws -> Void) async throws {
        var cursor = source == .bots ? index.botsUsageCursor : index.usageCursor
        var latest: TaskIndex?
        // 中途失败时仍发布已提交的页，让下次重试接着拉取。空增量无需触发界面刷新。
        defer {
            if let latest, (try? check()) != nil { tasks.publish(latest) }
        }
        var firstPage = true
        // 每页提交后才推进游标。中途切换服务器或断网时，从上次成功提交的位置继续。
        while true {
            let page = try await client.tokenUsage(after: cursor, source: source)
            try check()
            guard firstPage || (page.epoch == cursor?.epoch && page.after == cursor?.after) else {
                throw RACPClientError.protocolMismatch("Token 用量同步期间账本已变化")
            }
            if !page.entries.isEmpty || page.cursor != cursor {
                latest = try await cacheStore.worker.taskIndex(index.binding) { $0.applyUsage(page, source: source) }
                try check()
            }
            if !page.hasMore || (source == .session && tasks.needsSync) { return }
            cursor = page.cursor
            firstPage = false
        }
    }

    func retireReviewedSubmission(_ entry: TaskIndex.Submission, binding: TaskBinding) async throws {
        guard binding == onlineTaskBinding, tasks.index?.submissions.contains(where: { $0.id == entry.id }) == true,
              let client, !session.isBusy else { throw ConnectionLifecycleError.connectionChanged }
        let generation = tasks.generation
        let receipt = try await client.lookupSubmission(sessionID: entry.sessionID, key: entry.id)
        guard generation == tasks.generation, binding == onlineTaskBinding, !session.isBusy else { throw ConnectionLifecycleError.connectionChanged }
        try await recordReceipt(binding: binding, attempt: entry.attempt, turn: receipt)
        try await requestKeys.acknowledgeAsync(entry.attempt)
        if receipt != nil, receipt?.status != "uncertain", binding == onlineTaskBinding {
            session.discardConfirmedDraft(keys: [entry.id], submission: entry)
        }
    }

    func fetchTaskReport(binding: TaskBinding, turn: RACPTurnRef) async throws -> TurnReport {
        guard onlineTaskBinding == binding, let client, let sessionID = turn.sessionId else { throw ConnectionLifecycleError.connectionChanged }
        let generation = tasks.generation
        let report = try await client.taskReport(sessionID: sessionID, turnID: turn.id)
        guard onlineTaskBinding == binding, self.client === client, tasks.generation == generation,
              tasks.index?.turn(turn.id)?.sessionId == sessionID else { throw ConnectionLifecycleError.connectionChanged }
        if report.state == .ready {
            let updated = try await cacheStore.worker.taskIndex(binding) { $0.cache(report) }
            guard onlineTaskBinding == binding, tasks.generation == generation else { throw ConnectionLifecycleError.connectionChanged }
            tasks.publish(updated)
        }
        return report
    }

    func setAccepted(_ accepted: Bool, turn: RACPTurnRef, binding: TaskBinding) async throws {
        guard onlineTaskBinding == binding, let client, turn.canAccept, let sessionID = turn.sessionId else {
            throw ConnectionLifecycleError.connectionChanged
        }
        let generation = tasks.generation
        let status = try await client.taskStatus(sessionID: sessionID, turnID: turn.id)
        guard onlineTaskBinding == binding, tasks.generation == generation, self.client === client, status.canAccept else {
            throw ConnectionLifecycleError.connectionChanged
        }
        let updated = try await cacheStore.worker.taskIndex(binding) { index in
            guard let saved = index.turn(turn.id), saved.sessionId == sessionID, saved.canAccept else { throw ConnectionLifecycleError.connectionChanged }
            let key = Data(turn.id.utf8)
            if accepted { index.accepted.insert(key) } else { index.accepted.remove(key) }
        }
        tasks.publish(updated)
    }
}
