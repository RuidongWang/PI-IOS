import Foundation
import Observation
import PIiOSCore
import PIiOSNet

extension WorkspaceBoard {
    func hasPrivateTopic(_ id: String, for botID: String?) -> Bool {
        topics.contains { topic in
            topic.id == id && topic.isPrivate && topic.teamId.isEmpty && topic.botId == botID &&
                topic.members.count == 1 && topic.members.first?.id == botID
        }
    }

    /// A notification identifies the run. Resolve its message against the authorized board.
    func privateResult(for runID: String) -> (topicID: String, messageID: String)? {
        guard let run = runs.first(where: { $0.id == runID }), run.dispatch == "direct", !run.routineId.isEmpty,
              let topicID = run.resultTopicId, topicID == run.topicId,
              hasPrivateTopic(topicID, for: run.botId), let topic = topics.first(where: { $0.id == topicID }),
              let message = topic.messages.first(where: { $0.routineRunId == runID && $0.author == topic.botId }) else { return nil }
        return (topicID, message.id)
    }
}

/// Routes contain references, not copies of a mutable run or of any key material.
enum WorkspaceRoute: Hashable {
    case library, bot(String?), team(String?), templates, topic(String), newTopic(String?, String?)
    case share(String, String), task(String), compose(WorkspaceSeed), memories, memory(String?, String, String)
    case routines, delegation(String), editRoutine(String), reflection, taskBudgetDefaults, tokenActivity
}

struct WorkspaceSeed: Hashable {
    var runID: String?
    var teamID: String?
    var topicID: String?
    var goal = ""
    var routine = false
    var botID: String?
    var dispatch: String?
}

@MainActor
final class WorkspaceRefreshQueue {
    enum Scope: Equatable, Sendable { case board, boardAndModels }

    private let load: @MainActor (Scope) async -> Void
    private var pending: Scope?
    private var tail: Task<Void, Never>?

    init(load: @escaping @MainActor (Scope) async -> Void) {
        self.load = load
    }

    func enqueue(_ scope: Scope) -> Task<Void, Never> {
        if let tail, pending != nil {
            if scope == .boardAndModels { pending = scope }
            return tail
        }
        pending = scope
        let previous = tail
        let job = Task {
            await previous?.value
            guard let next = pending else { return }
            pending = nil
            await load(next)
            if pending == nil { tail = nil }
        }
        tail = job
        return job
    }
}

struct WorkspacePersistedDefaultModel: Codable, Equatable, Sendable {
    let providerID: String
    let modelID: String
}

struct WorkspacePersistedPendingAction: Codable, Equatable, Sendable {
    let command: WorkspaceCommand
    let expectedRevision: Int
    let summary: String
}

struct WorkspaceLiveActor: Equatable, Identifiable, Sendable {
    let stepId: String
    let projectId: String
    let runId: String
    let topicId: String
    let botId: String
    let kind: String
    let attempt: Int
    let taskRevision: Int
    let assignedTask: String?
    let modelId: String
    let providerId: String
    let startedAt: Int
    var text: String
    var tools: [WorkspaceBoard.ActiveActorTool]
    var isStreaming: Bool
    var id: String { stepId }
}

struct WorkspaceLiveRunPatch: Equatable, Sendable {
    let runId: String
    let status: String
    let stage: String
    let note: String
    let requests: Int
    let tokens: Int
    let elapsed: Int
    let repairs: Int
    let assignment: WorkspaceBoard.Assignment?
    let changedFiles: [String]?
    let deliveryDiff: String?
    let revision: Int
}

@Observable @MainActor
final class WorkspaceStore {
    private struct PendingOperation {
        let command: WorkspaceCommand
        let expectedRevision: Int
        let summary: String
        let snapshot: WorkspaceBoard?
    }

    private(set) var board: WorkspaceBoard?
    private(set) var providers: [RACPV2Provider] = []
    private(set) var saving = false
    private(set) var activeActors: [String: WorkspaceLiveActor] = [:]
    private(set) var pendingApprovals: [WorkspaceBoard.PendingApproval] = []
    private(set) var liveRunPatches: [String: WorkspaceLiveRunPatch] = [:]
    private(set) var completedLiveSteps: [String: [WorkspaceBoard.Step]] = [:]
    private(set) var approvingIDs: Set<String> = []
    // A read and an apply can overlap. Track only the IDs changed during each request.
    @ObservationIgnored private var approvalChanges: [UUID: Set<String>] = [:]
    var routes: [WorkspaceRoute] = []
    var focusedResultMessageID: String?
    private(set) var archivedResult: (run: WorkspaceBoard.Run, message: WorkspaceBoard.Message)?
    var error: String?
    private(set) var readError: String?
    private(set) var providerID = ""
    var modelID = ""
    let hostID: UUID
    let projectID: String
    var isLibrary: Bool { projectID == WorkspaceBoard.libraryProjectID }
    let generation: Int
    @ObservationIgnored private let connection: ConnectionModel
    @ObservationIgnored private let loadsModels: Bool
    @ObservationIgnored private let persistsLocalState: Bool
    @ObservationIgnored private var didSelectProvider = false
    @ObservationIgnored private lazy var refreshQueue = WorkspaceRefreshQueue { [weak self] scope in
        await self?.loadSnapshot(models: scope == .boardAndModels)
    }
    private var pending: PendingOperation?
    private var freeDiscussionIDs = Set<String>()

    init(
        connection: ConnectionModel,
        hostID: UUID,
        projectID: String,
        loadsModels: Bool = true,
        persistsLocalState: Bool = true
    ) {
        self.connection = connection
        self.hostID = hostID
        self.projectID = projectID
        self.loadsModels = loadsModels
        self.persistsLocalState = persistsLocalState
        generation = connection.hostConnectionGeneration
        if persistsLocalState, !isLibrary {
            freeDiscussionIDs = Set(UserDefaults.standard.stringArray(forKey: discussionDefaultsKey) ?? [])
        }
        if persistsLocalState, let saved = Self.loadPending(hostID: hostID, projectID: projectID) {
            pending = PendingOperation(
                command: saved.command,
                expectedRevision: saved.expectedRevision,
                summary: saved.summary,
                snapshot: nil
            )
        }
#if DEBUG
        if let initial = connection.fixtureState.workspace, initial.projectId == projectID {
            board = initial
            reconcileLiveState(with: initial)
            installProviders(connection.fixtureState.updatableProviders)
        }
#endif
    }

#if DEBUG
    convenience init(preview board: WorkspaceBoard, providers: [RACPV2Provider], persistsLocalState: Bool = false) {
        let cache = SessionCacheStore(offlineCacheLimit: 200, inMemory: .init())
        self.init(
            connection: ConnectionModel(cacheStoreOverride: cache),
            hostID: UUID(),
            projectID: board.projectId,
            persistsLocalState: persistsLocalState
        )
        self.board = board
        reconcileLiveState(with: board)
        installProviders(providers)
    }
    var previewConnection: ConnectionModel { connection }
#endif

    // MARK: - Persistence Keys & Helpers

    static func defaultModelDefaultsKey(hostID: UUID, projectID: String) -> String {
        "piios.workspace.defaultModel.\(hostID.uuidString).\(projectID)"
    }

    static func pendingActionDefaultsKey(hostID: UUID, projectID: String) -> String {
        "piios.workspace.pending.\(hostID.uuidString).\(projectID)"
    }

    static func loadDefaultModel(hostID: UUID, projectID: String) -> WorkspacePersistedDefaultModel? {
        guard let data = UserDefaults.standard.data(forKey: defaultModelDefaultsKey(hostID: hostID, projectID: projectID)) else {
            return nil
        }
        return try? JSONDecoder().decode(WorkspacePersistedDefaultModel.self, from: data)
    }

    static func saveDefaultModel(_ selection: WorkspacePersistedDefaultModel, hostID: UUID, projectID: String) {
        guard let data = try? JSONEncoder().encode(selection) else { return }
        UserDefaults.standard.set(data, forKey: defaultModelDefaultsKey(hostID: hostID, projectID: projectID))
    }

    static func loadPending(hostID: UUID, projectID: String) -> WorkspacePersistedPendingAction? {
        let key = pendingActionDefaultsKey(hostID: hostID, projectID: projectID)
        guard let stored = UserDefaults.standard.string(forKey: key),
              stored.hasPrefix("enc:v1:"),
              let json = OfflineCacheCipher.openOrNil(stored),
              let action = try? JSONDecoder().decode(WorkspacePersistedPendingAction.self, from: Data(json.utf8))
        else { return nil }
        return action
    }

    static func savePending(_ action: WorkspacePersistedPendingAction, hostID: UUID, projectID: String) {
        guard let data = try? JSONEncoder().encode(action),
              let sealed = try? OfflineCacheCipher.seal(String(decoding: data, as: UTF8.self))
        else { return }
        UserDefaults.standard.set(sealed, forKey: pendingActionDefaultsKey(hostID: hostID, projectID: projectID))
    }

    static func removePending(hostID: UUID, projectID: String) {
        UserDefaults.standard.removeObject(forKey: pendingActionDefaultsKey(hostID: hostID, projectID: projectID))
    }

    static func clearPersistedState(forHostID hostID: UUID) {
        let defaults = UserDefaults.standard
        let modelPrefix = "piios.workspace.defaultModel.\(hostID.uuidString)."
        let pendingPrefix = "piios.workspace.pending.\(hostID.uuidString)."
        let discussionPrefix = "piios.workspace.discussions.\(hostID.uuidString)."
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(modelPrefix) || key.hasPrefix(pendingPrefix) || key.hasPrefix(discussionPrefix) {
            defaults.removeObject(forKey: key)
        }
    }

    private func persistDefaultModelIfValid() {
        guard persistsLocalState, !isLibrary, !providerID.isEmpty, !modelID.isEmpty,
              provider?.models.contains(where: { $0.id == modelID }) == true
        else { return }
        Self.saveDefaultModel(
            WorkspacePersistedDefaultModel(providerID: providerID, modelID: modelID),
            hostID: hostID,
            projectID: projectID
        )
    }

    private func setPending(_ operation: PendingOperation) {
        pending = operation
        guard persistsLocalState else { return }
        Self.savePending(
            WorkspacePersistedPendingAction(
                command: operation.command,
                expectedRevision: operation.expectedRevision,
                summary: operation.summary
            ),
            hostID: hostID,
            projectID: projectID
        )
    }

    private func clearPending() {
        pending = nil
        guard persistsLocalState else { return }
        Self.removePending(hostID: hostID, projectID: projectID)
    }

    var current: Bool {
        connection.currentHostID == hostID && connection.state.isOnline && connection.info?.supports(.workspace) == true &&
            connection.hostConnectionGeneration == generation && connection.activeClient != nil
    }
    var supportsFreeDiscussion: Bool { connection.info?.supports(.workspaceFreeDiscussion) == true }
    var supportsStreaming: Bool { connection.info?.supports(.workspaceStreaming) == true }
    var supportsSoloRoutines: Bool { connection.info?.supports(.workspaceSoloRoutines) == true }
    var supportsRoutineEdit: Bool { connection.info?.supports(.workspaceRoutineEdit) == true }
    var supportsRoutineRunNow: Bool { connection.info?.supports(.workspaceRoutineRunNow) == true }
    var remoteRemindersEnabled: Bool { connection.tasks.reminders?.enabled == true }
    var supportsTools: Bool { connection.info?.supports(.workspaceTools) == true }
    var supportsFullAccess: Bool { supportsTools && connection.info?.supports(.workspaceFullAccess) == true }
    var availableToolPolicies: [WorkspaceToolPolicy] {
        WorkspaceToolPolicy.allCases.filter { $0 != .fullAccess || supportsFullAccess }
    }
    var usesLegacyWorkspace: Bool { connection.info?.supports(.workspace) == true && !supportsTools }
    var supportsHostShared: Bool { connection.info?.supports(.workspaceHostShared) == true }
    var supportsProjectFiles: Bool { supportsTools && connection.info?.supports(.projectFiles) == true }

    func readyForAcceptance(_ task: WorkspaceBoard.Run) -> Bool {
        guard !blocked, !task.digest.isEmpty,
              let snapshot = board?.runs.first(where: { $0.id == task.id }) else { return false }
        return snapshot.status == "approval" && snapshot.digest == task.digest &&
            (liveRunPatches[task.id]?.revision ?? 0) <= (board?.revision ?? 0)
    }
    private var activeClient: RACPClient? {
        current ? connection.activeClient : nil
    }
    var provider: RACPV2Provider? { providers.first { $0.id == providerID } }
    var canSend: Bool { provider?.models.contains { $0.id == modelID } == true && !saving && pending == nil }
    var blocked: Bool { saving || pending != nil }
    var awaitingReceipt: Bool { pending != nil }
    var pendingSummary: String? { pending?.summary }
    var pendingCommandKey: String? { pending?.command.key }
    var canRetryPending: Bool { pending != nil && (pending?.snapshot != nil || board != nil) }
    var busy: Bool {
        !activeActors.isEmpty ||
            board?.runs.contains { effectiveRun($0).active || $0.reflection?.status == "running" } == true ||
            board?.topics.contains { $0.pending != nil } == true || board?.botDesign?.status == "pending"
    }

    func select(_ providerID: String) {
        self.providerID = providerID
        modelID = provider?.models.first?.id ?? ""
        if !providerID.isEmpty { didSelectProvider = true }
        persistDefaultModelIfValid()
    }

    func selectModel(_ modelID: String) {
        self.modelID = modelID
        persistDefaultModelIfValid()
    }

    func installProviders(_ choices: [RACPV2Provider]) {
        guard providers != choices else { return }
        let previous = provider
        providers = choices
        if !didSelectProvider {
            if persistsLocalState, !isLibrary,
               let restored = Self.loadDefaultModel(hostID: hostID, projectID: projectID),
               let service = choices.first(where: { $0.id == restored.providerID }),
               service.models.contains(where: { $0.id == restored.modelID }) {
                providerID = service.id
                modelID = restored.modelID
                didSelectProvider = true
            } else {
                let defaultID = choices.first(where: \.isDefault)?.id ?? choices.first?.id ?? ""
                providerID = defaultID
                modelID = provider?.models.first?.id ?? ""
                if !defaultID.isEmpty { didSelectProvider = true }
            }
        } else if previous?.baseUrl != provider?.baseUrl || previous?.authKind != provider?.authKind ||
                    previous?.protocolName != provider?.protocolName {
            providerID = ""
            modelID = ""
        } else if provider?.models.contains(where: { $0.id == modelID }) != true {
            modelID = ""
        }
    }

    func configure(_ command: inout WorkspaceCommand, for bot: WorkspaceBoard.Bot? = nil) {
        let route = bot.map { chatModel($0).binding }
        command.providerId = route?.providerId ?? providerID
        command.modelId = route?.modelId ?? modelID
        command.baseUrl = route?.baseUrl ?? provider?.baseUrl
    }
    func chatModel(_ bot: WorkspaceBoard.Bot) -> WorkspaceTaskModel {
        WorkspaceTaskModel(bot, providerId: providerID, baseUrl: provider?.baseUrl ?? "", modelId: modelID)
    }
    func chatModelLabels(_ bot: WorkspaceBoard.Bot) -> (short: String, full: String) {
        let route = chatModel(bot).binding
        guard let service = providers.first(where: { $0.id == route.providerId && $0.baseUrl == route.baseUrl }),
              let model = service.models.first(where: { $0.id == route.modelId }) else { return ("模型不可用", "模型不可用") }
        let title = WorkspaceBotModelDraft.modelTitle(model, in: service.models)
        return (title, service.name + " · " + title)
    }
    func chatModelLabel(_ bot: WorkspaceBoard.Bot) -> String { chatModelLabels(bot).full }
    func chatModelShortLabel(_ bot: WorkspaceBoard.Bot) -> String { chatModelLabels(bot).short }
    func canSend(to bot: WorkspaceBoard.Bot?) -> Bool {
        guard let bot else { return false }
        return !blocked && chatModel(bot).issue(in: providers) == nil
    }
    // A different owner's choice must never opt this device into sending to multiple models.
    private var discussionDefaultsKey: String { "piios.workspace.discussions.\(hostID.uuidString).\(projectID)" }

    func usesFreeDiscussion(_ topic: WorkspaceBoard.Topic) -> Bool {
        supportsFreeDiscussion && !topic.discussionMembers.isEmpty && freeDiscussionIDs.contains(topic.id)
    }

    func setFreeDiscussion(_ enabled: Bool, for topic: WorkspaceBoard.Topic) {
        guard supportsFreeDiscussion, !topic.discussionMembers.isEmpty else { return }
        if enabled { freeDiscussionIDs.insert(topic.id) } else { freeDiscussionIDs.remove(topic.id) }
        if persistsLocalState {
            UserDefaults.standard.set(freeDiscussionIDs.sorted(), forKey: discussionDefaultsKey)
        }
    }

    func discussionToolsAvailable(_ topic: WorkspaceBoard.Topic) -> Bool {
        supportsTools && (topic.readOnlyTools ?? board?.taskBudgetDefaults?.effectiveChatReadOnlyTools ?? true)
    }

    func discussionCommand(_ topic: WorkspaceBoard.Topic, text: String, tools: WorkspaceToolPolicy = .none) -> WorkspaceCommand? {
        let members = topic.discussionMembers
        let question = text.workspaceTrimmed
        guard supportsFreeDiscussion, !blocked, topic.pending == nil, !question.isEmpty, question.utf16.count <= 8192,
              tools != .fullAccess, tools == .none || discussionToolsAvailable(topic),
              let chair = members.first(where: { $0.id == topic.coordinator }), canSend(to: chair) else { return nil }
        var command = WorkspaceCommand(.discuss)
        command.topicId = topic.id
        command.text = question
        command.toolPolicy = tools
        // Prefer the group's default. All-pinned groups also work without a default selection.
        let needsDefault = members.contains { ($0.providerId ?? "").isEmpty }
        if needsDefault && !canSend { return nil }
        configure(&command, for: canSend ? nil : chair)
        return command
    }

    func botName(_ id: String) -> String { board?.bots.first { $0.id == id }?.name ?? "已移除成员" }
    func open(_ route: WorkspaceRoute) { routes.append(route) }
    func back(replacing route: WorkspaceRoute? = nil) {
        if !routes.isEmpty { routes.removeLast() }
        if let route { routes.append(route) }
    }
    func refresh(models: Bool = false) async {
        guard current, !Task.isCancelled else { return }
        await refreshQueue.enqueue(models ? .boardAndModels : .board).value
    }

    private func loadSnapshot(models: Bool) async {
        guard let client = activeClient, current, !Task.isCancelled else { return }
        do {
            _ = try await receiveSnapshot { try await client.workspace(projectID: projectID) }
            guard current, !Task.isCancelled else { return }
            if loadsModels && (models || providers.isEmpty) {
                let choices = try await connection.listAdaptorProviders().filter { !$0.models.isEmpty }
                guard current, !Task.isCancelled else { return }
                installProviders(choices)
            }
            if readError != nil { readError = nil }
        } catch {
            if current && !Task.isCancelled { readError = "未能刷新，当前显示上次读取的内容。请下拉重试。" }
        }
    }
    private static let maxLiveActorTextChars = 32_768
    private static let maxLiveActorTools = 24

    private func receiveSnapshot(_ operation: () async throws -> WorkspaceBoard) async throws -> WorkspaceBoard {
        let request = UUID()
        approvalChanges[request] = []
        defer { approvalChanges[request] = nil }
        let result = try await operation()
        if !Task.isCancelled { install(result, preserving: approvalChanges[request] ?? []) }
        return result
    }

    private func markApprovalChanged(_ id: String) {
        for request in approvalChanges.keys { approvalChanges[request]?.insert(id) }
    }

    private func install(_ result: WorkspaceBoard, preserving liveIDs: Set<String> = []) {
        guard current, result.projectId == projectID, result.shouldReplace(board) else { return }
        board = result
        if !freeDiscussionIDs.isEmpty {
            let retained = freeDiscussionIDs.intersection(result.topics.map(\.id))
            if retained != freeDiscussionIDs {
                freeDiscussionIDs = retained
                if persistsLocalState { UserDefaults.standard.set(retained.sorted(), forKey: discussionDefaultsKey) }
            }
        }
        if let saved = archivedResult, !result.hasPrivateTopic(saved.run.topicId, for: saved.run.botId) {
            if focusedResultMessageID == saved.message.id { focusedResultMessageID = nil }
            archivedResult = nil
        }
        reconcileLiveState(with: result, preserving: liveIDs)
        if !isLibrary {
            connection.workspaceInbox.recordGoals(from: result, binding: connection.onlineTaskBinding)
        }
    }

#if DEBUG
    func installSnapshotForTesting(_ result: WorkspaceBoard) {
        install(result)
    }
#endif

    private func reconcileLiveState(with result: WorkspaceBoard, preserving liveIDs: Set<String> = []) {
        let persistedStepIDs = Set(result.runs.flatMap { $0.steps.map(\.id) })
        let persistedMessageIDs = Set(result.topics.flatMap { $0.messages.map(\.id) })
        let existingRunIDs = Set(result.runs.map(\.id))
        let nonActiveRunIDs = Set(result.runs.filter { !effectiveRun($0).active }.map(\.id))
        let pendingTopicIDs = Set(result.topics.filter { $0.pending != nil }.map(\.id))

        for (stepId, actor) in activeActors {
            let persisted = persistedStepIDs.contains(stepId) || persistedMessageIDs.contains(stepId)
            let staleRun = !actor.runId.isEmpty && (!existingRunIDs.contains(actor.runId) || nonActiveRunIDs.contains(actor.runId))
            let staleChat = actor.runId.isEmpty && !pendingTopicIDs.contains(actor.topicId)
            if persisted || staleRun || staleChat {
                activeActors.removeValue(forKey: stepId)
            }
        }

        if let serverActors = result.activeActors {
            for serverActor in serverActors {
                guard serverActor.projectId == projectID,
                      !nonActiveRunIDs.contains(serverActor.runId),
                      completedLiveSteps[serverActor.runId]?.contains(where: { $0.id == serverActor.stepId }) != true,
                      !persistedStepIDs.contains(serverActor.stepId),
                      !persistedMessageIDs.contains(serverActor.stepId) else { continue }
                let mergedText: String
                let mergedTools: [WorkspaceBoard.ActiveActorTool]
                if let existing = activeActors[serverActor.stepId] {
                    if existing.text.count > serverActor.text.count && existing.text.hasPrefix(serverActor.text) {
                        mergedText = String(existing.text.prefix(Self.maxLiveActorTextChars))
                    } else {
                        mergedText = String(serverActor.text.prefix(Self.maxLiveActorTextChars))
                    }
                    var tools = Array(serverActor.tools.prefix(Self.maxLiveActorTools))
                    for localTool in existing.tools {
                        if let idx = tools.firstIndex(where: { $0.toolCallId == localTool.toolCallId }) {
                            if tools[idx].status == "running" && localTool.status != "running" {
                                tools[idx] = localTool
                            }
                        } else if tools.count < Self.maxLiveActorTools {
                            tools.append(localTool)
                        }
                    }
                    mergedTools = tools
                } else {
                    mergedText = String(serverActor.text.prefix(Self.maxLiveActorTextChars))
                    mergedTools = Array(serverActor.tools.prefix(Self.maxLiveActorTools))
                }
                activeActors[serverActor.stepId] = WorkspaceLiveActor(
                    stepId: serverActor.stepId,
                    projectId: serverActor.projectId,
                    runId: serverActor.runId,
                    topicId: serverActor.topicId,
                    botId: serverActor.botId,
                    kind: serverActor.kind,
                    attempt: serverActor.attempt,
                    taskRevision: serverActor.taskRevision,
                    assignedTask: serverActor.assignedTask,
                    modelId: serverActor.modelId,
                    providerId: serverActor.providerId,
                    startedAt: serverActor.startedAt,
                    text: mergedText,
                    tools: mergedTools,
                    isStreaming: true
                )
            }
        }

        if supportsTools || supportsStreaming || result.pendingApprovals != nil {
            let fromSnapshot = (result.pendingApprovals ?? []).filter { !liveIDs.contains($0.approvalId) }
            let fromStream = pendingApprovals.filter { liveIDs.contains($0.approvalId) }
            pendingApprovals = (fromSnapshot + fromStream).filter {
                $0.projectId == projectID && !nonActiveRunIDs.contains($0.runId) &&
                    (existingRunIDs.contains($0.runId) || liveIDs.contains($0.approvalId) ||
                        ($0.runId.isEmpty && pendingTopicIDs.contains($0.topicId)))
            }.sorted { $0.revision < $1.revision }
            approvingIDs.formIntersection(Set(pendingApprovals.map(\.approvalId)))
        }

        for (runID, patch) in liveRunPatches where !existingRunIDs.contains(runID) || result.revision >= patch.revision {
            liveRunPatches.removeValue(forKey: runID)
        }

        for (runID, steps) in completedLiveSteps {
            guard existingRunIDs.contains(runID), !nonActiveRunIDs.contains(runID) else {
                completedLiveSteps.removeValue(forKey: runID)
                continue
            }
            let remaining = steps.filter { !persistedStepIDs.contains($0.id) }
            if remaining.isEmpty {
                completedLiveSteps.removeValue(forKey: runID)
            } else {
                completedLiveSteps[runID] = remaining
            }
        }
    }

    private func isStepOrMessagePersisted(_ stepId: String) -> Bool {
        if board?.runs.contains(where: { $0.steps.contains(where: { $0.id == stepId }) }) == true {
            return true
        }
        if board?.topics.contains(where: { $0.messages.contains(where: { $0.id == stepId }) }) == true {
            return true
        }
        return false
    }

    func applyStreamEvent(_ event: WorkspaceStreamEvent) {
        guard event.projectId == projectID else { return }
        switch event {
        case .actorStarted(let info):
            guard !isStepOrMessagePersisted(info.stepId),
                  completedLiveSteps[info.runId]?.contains(where: { $0.id == info.stepId }) != true else { return }
            let existing = activeActors[info.stepId]
            activeActors[info.stepId] = WorkspaceLiveActor(
                stepId: info.stepId,
                projectId: info.projectId,
                runId: info.runId,
                topicId: info.topicId,
                botId: info.botId,
                kind: info.kind,
                attempt: info.attempt,
                taskRevision: info.taskRevision,
                assignedTask: info.assignedTask,
                modelId: info.modelId,
                providerId: info.providerId,
                startedAt: info.startedAt ?? existing?.startedAt ?? Int(Date.now.timeIntervalSince1970 * 1_000),
                text: existing?.text ?? "",
                tools: existing?.tools ?? [],
                isStreaming: true
            )

        case .actorDelta(let delta):
            guard !delta.delta.isEmpty else { return }
            if var actor = activeActors[delta.stepId] {
                if actor.text.count < Self.maxLiveActorTextChars {
                    let remaining = Self.maxLiveActorTextChars - actor.text.count
                    actor.text.append(contentsOf: delta.delta.prefix(remaining))
                }
                actor.isStreaming = true
                activeActors[delta.stepId] = actor
            } else {
                guard !isStepOrMessagePersisted(delta.stepId),
                      completedLiveSteps[delta.runId]?.contains(where: { $0.id == delta.stepId }) != true
                else { return }
                activeActors[delta.stepId] = WorkspaceLiveActor(
                    stepId: delta.stepId,
                    projectId: delta.projectId,
                    runId: delta.runId,
                    topicId: delta.topicId,
                    botId: delta.botId,
                    kind: delta.runId.isEmpty ? "chat" : "write",
                    attempt: 0,
                    taskRevision: 0,
                    assignedTask: nil,
                    modelId: "",
                    providerId: "",
                    startedAt: Int(Date.now.timeIntervalSince1970 * 1_000),
                    text: String(delta.delta.prefix(Self.maxLiveActorTextChars)),
                    tools: [],
                    isStreaming: true
                )
            }

        case .actorTool(let tool):
            var actor: WorkspaceLiveActor
            if let existing = activeActors[tool.stepId] {
                actor = existing
            } else {
                guard !isStepOrMessagePersisted(tool.stepId),
                      completedLiveSteps[tool.runId]?.contains(where: { $0.id == tool.stepId }) != true
                else { return }
                actor = WorkspaceLiveActor(
                    stepId: tool.stepId,
                    projectId: tool.projectId,
                    runId: tool.runId,
                    topicId: tool.topicId,
                    botId: tool.botId,
                    kind: tool.runId.isEmpty ? "chat" : "write",
                    attempt: 0,
                    taskRevision: 0,
                    assignedTask: nil,
                    modelId: "",
                    providerId: "",
                    startedAt: Int(Date.now.timeIntervalSince1970 * 1_000),
                    text: "",
                    tools: [],
                    isStreaming: true
                )
            }
            if let idx = actor.tools.firstIndex(where: { $0.toolCallId == tool.toolCallId }) {
                let prev = actor.tools[idx]
                actor.tools[idx] = WorkspaceBoard.ActiveActorTool(
                    toolCallId: tool.toolCallId,
                    toolName: tool.toolName,
                    status: tool.status,
                    inputSummary: tool.inputSummary ?? prev.inputSummary,
                    outputPreview: tool.outputPreview ?? prev.outputPreview,
                    durationMs: tool.durationMs ?? prev.durationMs
                )
            } else if actor.tools.count < Self.maxLiveActorTools {
                actor.tools.append(WorkspaceBoard.ActiveActorTool(
                    toolCallId: tool.toolCallId,
                    toolName: tool.toolName,
                    status: tool.status,
                    inputSummary: tool.inputSummary,
                    outputPreview: tool.outputPreview,
                    durationMs: tool.durationMs
                ))
            }
            activeActors[tool.stepId] = actor

        case .actorCompleted(let done):
            let finished = activeActors.removeValue(forKey: done.stepId)
            if !done.runId.isEmpty {
                let alreadyPersisted = board?.runs.first(where: { $0.id == done.runId })?.steps.contains(where: { $0.id == done.stepId }) == true
                if !alreadyPersisted {
                    let run = board?.runs.first(where: { $0.id == done.runId })
                    let bodyText: String
                    if !done.text.isEmpty {
                        bodyText = done.text
                    } else if !done.summary.isEmpty {
                        bodyText = done.summary
                    } else {
                        bodyText = finished?.text ?? ""
                    }
                    let fallbackTools: [WorkspaceBoard.Step.ToolTrace]? = finished.flatMap { actor in
                        guard !actor.tools.isEmpty else { return nil }
                        return actor.tools.map {
                            WorkspaceBoard.Step.ToolTrace(
                                id: $0.toolCallId,
                                name: $0.toolName,
                                status: $0.status == "failed" ? "failed" : "completed",
                                inputSummary: $0.inputSummary,
                                outputPreview: $0.outputPreview,
                                durationMs: $0.durationMs
                            )
                        }
                    }
                    let synthesized = WorkspaceBoard.Step(
                        id: done.stepId,
                        kind: done.kind,
                        author: done.botId,
                        digest: "",
                        text: bodyText,
                        taskRevision: finished?.taskRevision ?? run?.taskRevision ?? 0,
                        attempt: finished?.attempt ?? run?.attempt ?? 0,
                        at: finished?.startedAt ?? Int(Date.now.timeIntervalSince1970 * 1_000),
                        tokens: done.tokens,
                        passed: done.passed ?? true,
                        evidence: done.evidence ?? [],
                        providerId: finished?.providerId.isEmpty == false ? finished?.providerId : nil,
                        modelId: finished?.modelId.isEmpty == false ? finished?.modelId : nil,
                        thinking: nil,
                        tools: done.tools ?? fallbackTools
                    )
                    var steps = completedLiveSteps[done.runId] ?? []
                    if let idx = steps.firstIndex(where: { $0.id == done.stepId }) {
                        steps[idx] = synthesized
                    } else {
                        steps.append(synthesized)
                    }
                    completedLiveSteps[done.runId] = steps
                }
            } else if done.kind == "chat", current {
                Task { [weak self] in
                    await self?.refresh()
                }
            }

        case .approvalRequested(let req):
            guard req.approval.projectId == projectID && req.approval.runId == req.runId else { return }
            markApprovalChanged(req.approval.approvalId)
            if let idx = pendingApprovals.firstIndex(where: { $0.approvalId == req.approval.approvalId }) {
                pendingApprovals[idx] = req.approval
            } else {
                pendingApprovals.append(req.approval)
            }
            pendingApprovals.sort { $0.revision < $1.revision }

        case .approvalResolved(let res):
            markApprovalChanged(res.approvalId)
            pendingApprovals.removeAll { $0.approvalId == res.approvalId }
            approvingIDs.remove(res.approvalId)

        case .runUpdated(let upd):
            let boardRevision = board?.revision ?? 0
            guard upd.revision >= boardRevision else { return }
            let existingRun = board?.runs.first(where: { $0.id == upd.runId })
            let previousPatch = liveRunPatches[upd.runId]
            if let previousPatch, upd.revision < previousPatch.revision { return }
            let hadAssignment = (previousPatch?.assignment ?? existingRun?.assignment) != nil
            let hadDeliveryDiff = (previousPatch?.deliveryDiff ?? existingRun?.deliveryDiff) != nil
            liveRunPatches[upd.runId] = WorkspaceLiveRunPatch(
                runId: upd.runId,
                status: upd.status,
                stage: upd.stage,
                note: upd.note,
                requests: upd.requests,
                tokens: upd.tokens,
                elapsed: upd.elapsed,
                repairs: upd.repairs,
                assignment: upd.assignment ?? previousPatch?.assignment,
                changedFiles: upd.changedFiles ?? previousPatch?.changedFiles,
                deliveryDiff: upd.deliveryDiff ?? previousPatch?.deliveryDiff,
                revision: upd.revision
            )
            let isNonActive = !["running", "planning"].contains(upd.status)
            if isNonActive {
                for item in pendingApprovals where item.runId == upd.runId { markApprovalChanged(item.approvalId) }
                pendingApprovals.removeAll { $0.runId == upd.runId }
                for (stepId, actor) in activeActors where actor.runId == upd.runId {
                    activeActors.removeValue(forKey: stepId)
                }
            }
            let newlyHasAssignment = !hadAssignment && upd.assignment != nil
            let newlyHasDeliveryDiff = !hadDeliveryDiff && upd.deliveryDiff != nil
            if (isNonActive || newlyHasAssignment || newlyHasDeliveryDiff) && upd.revision > boardRevision && current {
                Task { [weak self] in
                    await self?.refresh()
                }
            }
        }
    }

    func respondToApproval(_ approval: WorkspaceBoard.PendingApproval, decision: WorkspaceApprovalDecision) async {
        guard let client = activeClient, current else { return }
        guard !approvingIDs.contains(approval.approvalId), !approval.runId.isEmpty || decision != .allowTask else { return }
        approvingIDs.insert(approval.approvalId)
        defer { approvingIDs.remove(approval.approvalId) }
        do {
            let response = try await client.approveWorkspaceTool(
                projectID: projectID,
                approvalID: approval.approvalId,
                decision: decision,
                expectedRevision: approval.revision
            )
            guard current else { return }
            if response.resolved || response.alreadyResolved {
                markApprovalChanged(approval.approvalId)
                pendingApprovals.removeAll { $0.approvalId == approval.approvalId }
            }
        } catch RACPClientError.server(let code, _) {
            guard current else { return }
            if code == .approvalStale || code == .approvalExpired || code == .notFound {
                markApprovalChanged(approval.approvalId)
                pendingApprovals.removeAll { $0.approvalId == approval.approvalId }
                await refresh()
            } else {
                error = code.userMessage
            }
        } catch {
            guard current else { return }
            self.error = "审批请求未收到确认，请核对当前状态后重试。"
            await refresh()
        }
    }

    func searchProjectFiles(query: String) async throws -> RACPProjectFiles {
        guard !isLibrary,
              connection.currentHostID == hostID,
              connection.hostConnectionGeneration == generation,
              connection.state.isOnline else {
            throw RACPClientError.notConnected
        }
        return try await connection.projectFiles(projectID: projectID, query: query)
    }

    func effectiveRun(_ run: WorkspaceBoard.Run) -> WorkspaceBoard.Run {
        let boardRevision = board?.revision ?? 0
        let patch = liveRunPatches[run.id].flatMap { $0.revision >= boardRevision ? $0 : nil }
        let existingStepIDs = Set(run.steps.map(\.id))
        let unsyncedSteps = (completedLiveSteps[run.id] ?? []).filter { !existingStepIDs.contains($0.id) }
        let mergedSteps = unsyncedSteps.isEmpty ? nil : (run.steps + unsyncedSteps)
        guard patch != nil || mergedSteps != nil else { return run }
        return run.withLivePatch(
            status: patch?.status,
            stage: patch?.stage,
            note: patch?.note,
            requests: patch?.requests,
            tokens: patch?.tokens,
            elapsed: patch?.elapsed,
            repairs: patch?.repairs,
            assignment: patch?.assignment,
            steps: mergedSteps,
            changedFiles: patch?.changedFiles,
            deliveryDiff: patch?.deliveryDiff
        )
    }

    func liveActors(forRun runID: String) -> [WorkspaceLiveActor] {
        let stepIDs: Set<String>
        if let run = board?.runs.first(where: { $0.id == runID }) {
            stepIDs = Set(effectiveRun(run).steps.map(\.id))
        } else {
            stepIDs = Set((completedLiveSteps[runID] ?? []).map(\.id))
        }
        return activeActors.values
            .filter { $0.runId == runID && !stepIDs.contains($0.stepId) }
            .sorted { ($0.startedAt, $0.stepId) < ($1.startedAt, $1.stepId) }
    }

    func liveChatActors(forTopic topicID: String) -> [WorkspaceLiveActor] {
        let messageIDs = Set(board?.topics.first(where: { $0.id == topicID })?.messages.map(\.id) ?? [])
        return activeActors.values
            .filter { $0.runId.isEmpty && $0.topicId == topicID && !messageIDs.contains($0.stepId) }
            .sorted { ($0.startedAt, $0.stepId) < ($1.startedAt, $1.stepId) }
    }

    func approvals(forTopic topicID: String) -> [WorkspaceBoard.PendingApproval] {
        pendingApprovals.filter { $0.topicId == topicID }
    }

    func approvals(forRun runID: String) -> [WorkspaceBoard.PendingApproval] {
        pendingApprovals.filter { $0.runId == runID }
    }

    // MARK: - Provider Key Verification & Action Summary

    private struct MissingKeyIssue {
        let botName: String?
        let providerName: String
        let urlMismatch: Bool
    }

    private static func formatMissingKeyWarning(_ issues: [MissingKeyIssue]) -> String? {
        guard !issues.isEmpty else { return nil }
        struct GroupKey: Hashable {
            let providerName: String
            let urlMismatch: Bool
        }
        var order: [GroupKey] = []
        var botsByGroup: [GroupKey: [String]] = [:]
        for issue in issues {
            let key = GroupKey(providerName: issue.providerName, urlMismatch: issue.urlMismatch)
            if botsByGroup[key] == nil {
                order.append(key)
                botsByGroup[key] = []
            }
            if let name = issue.botName, !name.isEmpty, !(botsByGroup[key]?.contains(name) ?? false) {
                botsByGroup[key]?.append(name)
            }
        }
        let segments = order.map { key -> String in
            let names = botsByGroup[key] ?? []
            let reason = key.urlMismatch ? "本机密钥与当前服务地址不匹配" : "缺少本机密钥"
            if names.isEmpty {
                return "\(key.providerName) \(reason)"
            }
            let botsText = names.map { "「\($0)」" }.joined(separator: "、")
            return "\(botsText)使用的 \(key.providerName) \(reason)"
        }
        return segments.joined(separator: "；") + "，请前往「设置 → 模型服务」核对密钥。"
    }

    private func requestedModelActors(for command: WorkspaceCommand, board: WorkspaceBoard) -> [(botName: String?, binding: WorkspaceModelBinding)] {
        func resolve(_ members: [WorkspaceBoard.Bot], _ provider: String, _ base: String, _ model: String) -> [(botName: String?, binding: WorkspaceModelBinding)] {
            members.map { ($0.name, $0.resolvedModel(providerId: provider, baseUrl: base, modelId: model)) }
        }
        switch command.action {
        case .send, .discuss, .designBot, .idleReview:
            guard let id = command.providerId, let base = command.baseUrl, let model = command.modelId else { return [] }
            let fallback = WorkspaceModelBinding(providerId: id, baseUrl: base, modelId: model)
            if command.action == .idleReview { return command.enabled == true ? [(nil, fallback)] : [] }
            guard let topic = board.topics.first(where: { $0.id == command.topicId }) else { return [] }
            if command.action == .discuss {
                return resolve(topic.discussionMembers, id, base, model)
            }
            let actorID = command.action == .designBot ? board.chiefId : (command.botId ?? topic.coordinator)
            guard let bot = topic.members.first(where: { $0.id == actorID }) else { return [] }
            return resolve([bot], id, base, model)
        case .plan, .start, .resume:
            guard let run = board.runs.first(where: { $0.id == command.id }) else { return [] }
            let planning = command.action == .plan || (command.action == .resume && run.planOnly)
            return resolve(run.modelMembers(planningOnly: planning), run.providerId, run.baseUrl, run.modelId)
        case .routine, .routineSettings, .editRoutine:
            let name = command.action == .routine
                ? board.bots.first(where: { $0.id == command.botId })?.name
                : board.routines.first(where: { $0.id == command.id })?.plan.members.first?.name
            return board.requestedModels(for: command).map { (name, $0) }
        case .delegate, .runRoutineNow:
            guard let plan = board.routines.first(where: { $0.id == command.id })?.plan else { return [] }
            return resolve(plan.modelMembers, plan.providerId, plan.baseUrl, plan.modelId)
        default:
            return []
        }
    }

    func missingKeyWarning(for models: [WorkspaceTaskModel]) async -> String? {
        let entries = models.map { (botName: Optional($0.bot.name), binding: $0.binding) }
        var checked: [String: (ok: Bool, urlMismatch: Bool)] = [:]
        var issues: [MissingKeyIssue] = []
        for entry in entries {
            guard let provider = providers.first(where: { $0.id == entry.binding.providerId && $0.baseUrl == entry.binding.baseUrl }),
                  provider.models.contains(where: { $0.id == entry.binding.modelId }) else {
                continue
            }
            if provider.authKind == "none" { continue }
            let status: (ok: Bool, urlMismatch: Bool)
            if let cached = checked[provider.id] {
                status = cached
            } else if provider.authKind == "api_key" {
                let record = await connection.providerCredentials.credential(hostID: hostID, providerId: provider.id)
                let hasValue = !(record?.value.isEmpty ?? true)
                let matchesURL = !provider.baseUrl.isEmpty && record?.baseURL == provider.baseUrl
                status = (hasValue && matchesURL, hasValue && !matchesURL)
                checked[provider.id] = status
            } else {
                status = (false, false)
                checked[provider.id] = status
            }
            if !status.ok {
                issues.append(MissingKeyIssue(botName: entry.botName, providerName: provider.name, urlMismatch: status.urlMismatch))
            }
        }
        return Self.formatMissingKeyWarning(issues)
    }

    func authorizationForTesting(_ command: WorkspaceCommand, board: WorkspaceBoard) async throws -> [WorkspaceProviderKey] {
        try await authorization(command, board: board)
    }

    private func authorization(_ command: WorkspaceCommand, board: WorkspaceBoard) async throws -> [WorkspaceProviderKey] {
        let actors = requestedModelActors(for: command, board: board)
        var result: [WorkspaceProviderKey] = []
        var checked: [String: (apiKey: String?, urlMismatch: Bool)] = [:]
        var missingIssues: [MissingKeyIssue] = []

        let discussion = command.action == .discuss ? board.topics.first(where: { $0.id == command.topicId }) : nil
        for (index, actor) in actors.enumerated() {
            let optional = discussion.map { $0.members[index].id != $0.coordinator } ?? false
            let binding = actor.binding
            guard let provider = providers.first(where: { $0.id == binding.providerId && $0.baseUrl == binding.baseUrl }),
                  provider.models.contains(where: { $0.id == binding.modelId }) else {
                if optional { continue }
                throw RACPClientError.server(code: .providerNotConfigured, message: nil)
            }
            if provider.authKind == "none" { continue }
            let check: (apiKey: String?, urlMismatch: Bool)
            if let cached = checked[provider.id] {
                check = cached
            } else if provider.authKind == "api_key" {
                let record = await connection.providerCredentials.credential(hostID: hostID, providerId: provider.id)
                let hasValue = !(record?.value.isEmpty ?? true)
                let matchesURL = !provider.baseUrl.isEmpty && record?.baseURL == provider.baseUrl
                if hasValue && matchesURL, let key = record?.value {
                    check = (key, false)
                } else {
                    check = (nil, hasValue && !matchesURL)
                }
                checked[provider.id] = check
            } else {
                check = (nil, false)
                checked[provider.id] = check
            }

            if let apiKey = check.apiKey {
                if !result.contains(where: { $0.providerId == provider.id }) {
                    result.append(.init(providerId: provider.id, baseUrl: provider.baseUrl, apiKey: apiKey))
                }
            } else if !optional {
                missingIssues.append(MissingKeyIssue(botName: actor.botName, providerName: provider.name, urlMismatch: check.urlMismatch))
            }
        }
        if let warning = Self.formatMissingKeyWarning(missingIssues) {
            throw RACPClientError.server(code: .providerSecretMissing, message: warning)
        }
        return result
    }

    static func describe(_ command: WorkspaceCommand, board: WorkspaceBoard) -> String {
        func snippet(_ raw: String?, maxLength: Int = 18) -> String? {
            guard let raw else { return nil }
            let singleLine = raw
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !singleLine.isEmpty else { return nil }
            if singleLine.count <= maxLength { return singleLine }
            return String(singleLine.prefix(maxLength)) + "…"
        }
        let run = command.id.flatMap { id in board.runs.first(where: { $0.id == id }) }
        switch command.action {
        case .discuss:
            return snippet(command.text).map { "自由讨论「\($0)」" } ?? "自由讨论"
        case .stopDiscussion:
            return "停止本轮讨论"
        case .send:
            return snippet(command.text).map { "发送消息「\($0)」" } ?? "发送消息"
        case .revise:
            return snippet(command.text).map { "退回修改「\($0)」" } ?? "退回修改"
        case .accept:
            if run?.hasAppliedEdits == true { return "验收代码改动" }
            if let run, !run.path.isEmpty { return "验收并写入「\(run.destination)」" }
            return snippet(run?.goal).map { "验收文稿「\($0)」" } ?? "验收并写入"
        case .bot:
            return snippet(command.name).map { "保存助手「\($0)」" } ?? "保存助手"
        case .team:
            return snippet(command.name).map { "保存团队「\($0)」" } ?? "保存团队"
        case .topic:
            return snippet(command.name).map { "新建讨论「\($0)」" } ?? "新建讨论"
        case .topicSettings:
            return "更新讨论工具设置"
        case .memory:
            return snippet(command.text).map { "保存记忆「\($0)」" } ?? "保存记忆"
        case .import:
            return "导入模板"
        case .remove:
            switch command.target {
            case "bot":
                let name = command.id.flatMap { id in board.bots.first(where: { $0.id == id })?.name }
                return snippet(name).map { "删除助手「\($0)」" } ?? "删除助手"
            case "team":
                let name = command.id.flatMap { id in board.teams.first(where: { $0.id == id })?.name }
                return snippet(name).map { "删除团队「\($0)」" } ?? "删除团队"
            case "topic":
                let name = command.id.flatMap { id in board.topics.first(where: { $0.id == id })?.name }
                return snippet(name).map { "删除讨论「\($0)」" } ?? "删除讨论"
            case "run":
                return "删除任务记录"
            case "memory":
                return "删除记忆"
            case "routine":
                return "删除例行任务"
            default:
                return "删除记录"
            }
        case .draft:
            return snippet(command.goal).map { "保存任务草稿「\($0)」" } ?? "保存任务草稿"
        case .edit:
            return snippet(command.goal ?? run?.goal).map { "更新任务「\($0)」" } ?? "更新任务"
        case .plan:
            return snippet(run?.goal).map { "生成计划「\($0)」" } ?? "生成任务计划"
        case .start:
            return snippet(run?.goal).map { "开始执行「\($0)」" } ?? "开始执行任务"
        case .resume:
            return snippet(run?.goal).map { "继续执行「\($0)」" } ?? "继续执行任务"
        case .pause:
            return "暂停任务"
        case .cancel:
            return "取消任务"
        case .routine:
            return snippet(command.name).map { "创建例行任务「\($0)」" } ?? "创建例行任务"
        case .editRoutine:
            let name = command.name ?? board.routines.first { $0.id == command.id }?.name
            return snippet(name).map { "编辑例行任务「\($0)」" } ?? "编辑例行任务"
        case .runRoutineNow:
            let name = board.routines.first { $0.id == command.id }?.name
            return snippet(name).map { "立即执行一次「\($0)」" } ?? "立即执行一次例行任务"
        case .routineSettings:
            return command.enabled.map { $0 ? "启用自动执行" : "暂停自动执行" } ?? "修改结果通知"
        case .delegate:
            return "授权限时委托"
        case .revoke:
            return "撤销限时委托"
        case .toggle:
            return "切换例行任务状态"
        case .idleReview:
            return command.enabled == true ? "授权闲时复盘" : "撤销闲时复盘授权"
        case .reviewSetting:
            return "更新复盘设置"
        case .improve:
            return "创建改进草稿"
        case .designBot:
            return "生成助手草案"
        case .createDesignedBot:
            return snippet(command.name).map { "创建助手「\($0)」" } ?? "创建助手"
        case .discardBotDesign:
            return "放弃助手草案"
        case .taskBudgetDefaults:
            return "保存任务默认预算"
        }
    }

    /// Retry transport ambiguity only with the original key AND the original expected revision.
    @discardableResult
    func apply(_ command: WorkspaceCommand, snapshot: WorkspaceBoard? = nil) async -> WorkspaceBoard? {
        guard activeClient != nil, current, let original = snapshot ?? board, original.projectId == projectID, !saving,
              pending == nil || pending?.command.key == command.key else { return nil }
        saving = true
        defer { saving = false }
        let keys: [WorkspaceProviderKey]
        do {
            keys = try await authorization(command, board: original)
        } catch RACPClientError.server(let code, let detail) {
            guard current else { return nil }
            clearPending()
            switch code {
            case .providerSecretMissing:
                error = (detail?.isEmpty == false ? detail! : "本机缺少与服务地址匹配的密钥。请前往「设置 → 模型服务」核对密钥。")
            case .providerNotConfigured:
                error = "当前模型或服务地址已变化，请刷新并重新选择。"
            default:
                error = code.userMessage
            }
            await refresh(models: true)
            return nil
        } catch {
            guard current else { return nil }
            self.error = "核对本机密钥时发生异常，请重试。"
            return nil
        }

        do {
            guard let client = activeClient, current else { return nil }
            let result = try await receiveSnapshot {
                try await client.applyWorkspace(command, to: original, providerKeys: keys)
            }
            guard current else { return nil }
            clearPending()
            return result
        } catch RACPClientError.server(let code, _) {
            guard current else { return nil }
            clearPending()
            error = switch code {
            case .conflict where command.action == .stopDiscussion:
                "这轮讨论已经结束。"
            case .conflict where command.action == .discuss:
                "讨论或模型设置已更新，请核对后重新发送。"
            case .capabilityUnavailable where command.action == .discuss || command.action == .stopDiscussion:
                "请更新 PI-adaptor 后再使用自由讨论。"
            case .conflict where command.action == .taskBudgetDefaults:
                "主机上的设置已变化。已保留你的修改，请核对最新预算后再保存。"
            case .sessionBusy where command.action == .runRoutineNow:
                "此计划正在执行，请等本次结束后再试。"
            case .conflict where command.action == .runRoutineNow:
                "计划或工作空间已更新，本次未启动。请核对最新设置后再执行。"
            case .notFound where command.action == .runRoutineNow:
                "例行任务已移除，本次未启动。"
            case .conflict where command.action == .editRoutine:
                "主机上的计划或模型配置已变更。已保留你的修改，请核对最新状态。"
            case .invalidArgument where command.action == .editRoutine:
                "请检查下次执行时间、重复规则、验收条件和预算。"
            case .notFound where command.action == .editRoutine:
                "例行任务已移除，未保存修改。"
            case .invalidArgument where command.action == .taskBudgetDefaults:
                "请检查请求次数、累计 Token、执行时长和返工上限。"
            case .conflict where command.action == .reviewSetting: "授权或开关状态已变化，已重新读取设置。请核对后重试。"
            case .conflict where command.action == .designBot || command.action == .createDesignedBot:
                "对话或助手信息已更新，请核对名称和最新消息后再生成。"
            case .conflict where command.action == .remove && command.target == "bot":
                "请先从团队中移除这位助手，并删除各项目中关联的单人例行任务，再核对最新状态。"
            case .conflict where command.action == .remove && command.target == "topic":
                "此讨论正在回复中，或仍关联着单人例行任务，请核对最新状态后再删除。"
            case .conflict: "数据或文件已变化，或该成员仍属于团队。请核对最新状态再操作。"
            case .providerSecretMissing: "本机缺少与服务地址匹配的密钥。请前往「设置 → 模型服务」核对密钥。"
            case .providerNotConfigured: "当前模型或服务地址已变化，请刷新并重新选择。"
            case .invalidArgument: "请检查名称、文本长度、成员顺序和文件名。"
            default: code.userMessage
            }
            await refresh(models: true)
        } catch {
            guard current else { return nil }
            let summary = Self.describe(command, board: original)
            setPending(PendingOperation(
                command: command,
                expectedRevision: original.revision,
                summary: summary,
                snapshot: original
            ))
            self.error = "「\(summary)」未收到确认。请先核对当前状态；重试会使用同一回执，不会重复执行。"
            await refresh()
        }
        return nil
    }
    func retry() async {
        guard let pending else { return }
        let baseSnapshot: WorkspaceBoard?
        if let snapshot = pending.snapshot {
            baseSnapshot = snapshot
        } else if let latest = board {
            baseSnapshot = latest.withRevision(pending.expectedRevision)
        } else {
            baseSnapshot = nil
        }
        guard let baseSnapshot else { return }
        await apply(pending.command, snapshot: baseSnapshot)
    }
    func acknowledgeUnknown() { clearPending() }
    func runRoutineNow(_ id: String, snapshot: WorkspaceBoard) async {
        guard supportsRoutineRunNow, !blocked, let routine = snapshot.routines.first(where: { $0.id == id }) else { return }
        let previous = Set(snapshot.runs.map(\.id))
        guard let result = await apply(.init(.runRoutineNow, id: id), snapshot: snapshot),
              current, !Task.isCancelled, routes.last == .delegation(id) else { return }
        guard let run = result.runs.first(where: { $0.routineId == id && $0.manualRoutine == true && !previous.contains($0.id) }) else {
            error = "未能定位本次执行，请在任务记录中核对。"
            return
        }
        if routine.plan.isSolo, run.topicId == routine.plan.topicId, result.hasPrivateTopic(run.topicId, for: run.botId) {
            open(.topic(run.topicId))
        } else {
            open(.task(run.id))
        }
    }

    func remove(_ id: String, from kind: String) async -> Bool {
        var command = WorkspaceCommand(.remove, id: id)
        command.target = kind
        return await apply(command) != nil
    }
    func earlierResults(topic: WorkspaceBoard.Topic, before: Int) async -> [WorkspaceBoard.Message]? {
        guard let client = activeClient, topic.isPrivate, before > 0 else { return nil }
        do {
            let messages = try await client.earlierRoutineResults(projectID: projectID, topicID: topic.id, before: before)
            guard current, !Task.isCancelled, messages.allSatisfy({ $0.author == topic.botId }),
                  board?.topics.first(where: { $0.id == topic.id })?.archivedResultCount == topic.archivedResultCount else { return nil }
            return messages
        } catch {
            if current && !Task.isCancelled { self.error = "无法加载历史结果，请刷新后重试。" }
            return nil
        }
    }
    @discardableResult
    func loadArchivedResult(_ runID: String) async -> Bool {
        guard current, !Task.isCancelled, supportsSoloRoutines, let client = activeClient else { return false }
        if archivedResult?.run.id == runID { return true }
        guard let (run, message) = try? await client.archivedRoutineResult(projectID: projectID, runID: runID),
              current, !Task.isCancelled, board?.hasPrivateTopic(run.topicId, for: run.botId) == true else { return false }
        archivedResult = (run, message)
        return true
    }

    func openNoticeTarget(_ runID: String) async {
        if board?.runs.contains(where: { $0.id == runID && $0.terminal }) != true { await refresh() }
        guard current, !Task.isCancelled else { return }
        if let result = board?.privateResult(for: runID) {
            focusedResultMessageID = result.messageID
            routes = [.topic(result.topicID)]
        } else if board?.runs.contains(where: { $0.id == runID }) == true {
            routes = [.task(runID)]
        } else if await loadArchivedResult(runID), let saved = archivedResult {
            focusedResultMessageID = saved.message.id
            routes = [.topic(saved.run.topicId)]
        } else if current && !Task.isCancelled {
            error = "任务或私聊已移除，请刷新后核对。"
        }
    }

    func earlierSteps(for run: WorkspaceBoard.Run, before: Int) async -> [WorkspaceBoard.Step]? {
        guard let client = activeClient, current, before > 0, before <= (run.archivedStepCount ?? 0) else { return nil }
        do {
            let steps = try await client.earlierWorkspaceSteps(projectID: projectID, runID: run.id, before: before)
            guard current, !Task.isCancelled, let latest = board?.runs.first(where: { $0.id == run.id }) ?? archivedResult?.run,
                  latest.id == run.id,
                  latest.archivedStepCount == run.archivedStepCount else { return nil }
            return steps
        } catch {
            if current && !Task.isCancelled { self.error = "未能加载较早的返工步骤，请刷新后重试。" }
            return nil
        }
    }
    func preview(_ data: Data, language: String) async throws -> WorkspaceTemplate {
        guard let client = activeClient, current else { throw CancellationError() }
        let result = try await client.previewWorkspaceTemplate(projectID: projectID, archive: data, language: language)
        guard current else { throw CancellationError() }
        return result
    }
    func export(_ id: String) async throws -> Data {
        guard let client = activeClient, current else { throw CancellationError() }
        let result = try await client.exportWorkspaceTemplate(projectID: projectID, teamID: id)
        guard current else { throw CancellationError() }
        return result
    }
}
