import SwiftUI
import PIiOSCore

enum WorkspaceDispatch: String, CaseIterable {
    case direct, chief, fixed

    init(_ value: String?) { self = value.flatMap(Self.init(rawValue:)) ?? .fixed }

    var title: String {
        switch self {
        case .direct: "单独指派"
        case .chief: "首席分工"
        case .fixed: "固定分工"
        }
    }
}

/// Resolve against the task's own copy of each bot. Never read a revised role when rendering a saved task.
struct WorkspaceTaskModel: Identifiable {
    let bot: WorkspaceBoard.Bot
    let binding: WorkspaceModelBinding
    var id: String { bot.id }

    init(_ bot: WorkspaceBoard.Bot, providerId: String, baseUrl: String, modelId: String) {
        self.bot = bot
        binding = bot.resolvedModel(providerId: providerId, baseUrl: baseUrl, modelId: modelId)
    }

    func issue(in providers: [RACPV2Provider]) -> String? {
        guard let service = providers.first(where: { $0.id == binding.providerId }),
              service.baseUrl == binding.baseUrl else {
            return "\(bot.name) 的模型服务已移除或地址已变更，请重新选择服务。"
        }
        guard let model = service.models.first(where: { $0.id == binding.modelId }) else {
            return "\(bot.name) 的模型 \(binding.modelId) 在\(service.name)中不可用。"
        }
        if bot.providerId?.isEmpty == false, !bot.thinking.isEmpty, bot.thinking != "off",
           !model.thinkingLevels.contains(bot.thinking) {
            return "\(bot.name) 的专用模型不支持思考档位 \(bot.thinking)，请调整助手设置。"
        }
        return nil
    }

    static func description(provider: String, model: String, thinking: String?) -> String {
        let detail = [provider, model].filter { !$0.isEmpty }.joined(separator: " · ")
        guard let thinking, !thinking.isEmpty else { return detail }
        return detail + (thinking == "off" ? " · 思考关闭" : " · 思考 \(thinking)")
    }

    func label(_ providers: [RACPV2Provider] = []) -> String {
        let service = providers.first { $0.id == binding.providerId && $0.baseUrl == binding.baseUrl }
        return Self.description(provider: service?.name ?? binding.providerId, model: binding.modelId, thinking: bot.thinking)
    }

    static func serviceSummary(_ models: [Self], providers: [RACPV2Provider]) -> String {
        var seen = Set<WorkspaceModelBinding>()
        return models.compactMap { model in
            let binding = model.binding
            guard seen.insert(binding).inserted else { return nil }
            let service = providers.first { $0.id == binding.providerId && $0.baseUrl == binding.baseUrl }
            return "\(service?.name ?? binding.providerId) · \(binding.modelId)\n\(binding.baseUrl)"
        }.joined(separator: "\n")
    }
}

struct WorkspaceTaskModelRows: View {
    let models: [WorkspaceTaskModel]
    let providers: [RACPV2Provider]
    var showsTrailingDivider: Bool = true
    var showsBaseURL: Bool = false

    var body: some View {
        ForEach(Array(models.enumerated()), id: \.element.id) { index, model in
            HStack(spacing: PISpacing.s12) {
                WorkspaceBotIcon(name: model.bot.name, prompt: model.bot.prompt, id: model.id, size: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.bot.name).piRowTitle()
                    Text(model.label(providers)).piCaption()
                    if showsBaseURL {
                        Text(model.binding.baseUrl).font(PIFont.metaMono).foregroundStyle(PIColor.text3)
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .piRowInsets()
            if showsTrailingDivider || index < models.count - 1 {
                PIRowDivider(leadingInset: 58)
            }
        }
    }
}

/// A separate value draft keeps unsaved requirements independent of live progress updates.
struct WorkspaceTaskDraft {
    var goal: String
    var criteria: String
    var path: String
    var teamID: String
    var botID: String
    var dispatch: WorkspaceDispatch
    var modelID: String
    var providerID: String
    var parallel: Bool
    var toolPolicy: WorkspaceToolPolicy
    var approvalMode: WorkspaceApprovalMode
    var deliveryMode: WorkspaceDeliveryMode
    var chatReadOnlyTools: Bool
    var soloRoutine: Bool { seed.routine && dispatch == .direct }
    // Keep finite entries separate from the wire value. Toggling a limit never discards the entry.
    var requests = 15
    var tokens = 64_000
    var seconds = 900
    var repairs = 2
    var unlimitedRequests = false
    var unlimitedTokens = false
    var unlimitedSeconds = false
    var unlimitedRepairs = false
    let supportsUnlimitedRepairs: Bool
    var requestLimit: Int { unlimitedRequests ? 0 : requests }
    var tokenLimit: Int { unlimitedTokens ? 0 : tokens }
    var secondsLimit: Int { unlimitedSeconds ? 0 : seconds }
    var budget: WorkspaceBoard.TaskBudget {
        .init(maxRequests: requestLimit, maxTokens: tokenLimit, maxSeconds: secondsLimit,
              maxRepairs: repairs, unlimitedRepairs: unlimitedRepairs)
    }
    var defaultsBudget: WorkspaceBoard.TaskBudget {
        .init(maxRequests: requestLimit, maxTokens: tokenLimit, maxSeconds: secondsLimit,
              maxRepairs: repairs, unlimitedRepairs: unlimitedRepairs,
              toolPolicy: toolPolicy, approvalMode: approvalMode,
              deliveryMode: deliveryMode, chatReadOnlyTools: chatReadOnlyTools)
    }
    var allUnlimited: Bool {
        get { unlimitedRequests && unlimitedTokens && unlimitedSeconds && (!supportsUnlimitedRepairs || unlimitedRepairs) }
        set {
            unlimitedRequests = newValue
            unlimitedTokens = newValue
            unlimitedSeconds = newValue
            if supportsUnlimitedRepairs { unlimitedRepairs = newValue }
        }
    }
    var refreshMembers = false
    let previous: WorkspaceBoard.Run?
    let editing: Bool
    let seed: WorkspaceSeed
    private let chiefID: String?
    private let originBotID: String?
    private let sourceTopicExists: Bool

    init(routine: WorkspaceBoard.Routine, board: WorkspaceBoard) {
        let plan = routine.plan
        self.init(seed: .init(teamID: plan.teamId, topicID: plan.topicId, goal: plan.goal, routine: true,
                              botID: plan.botId, dispatch: plan.dispatch), board: board, provider: nil, model: plan.modelId)
        criteria = plan.criteria.joined(separator: "\n")
        path = plan.path
        parallel = plan.parallel
        providerID = plan.providerId
        toolPolicy = plan.toolPolicy ?? .readOnly
        approvalMode = plan.approvalMode ?? .ask
        deliveryMode = plan.deliveryMode ?? .direct
        applyBudget(plan.routineBudget)
    }

    init(seed: WorkspaceSeed, board: WorkspaceBoard, provider: RACPV2Provider?, model: String) {
        let run = board.runs.first { $0.id == seed.runID }
        previous = run
        supportsUnlimitedRepairs = board.supportsUnlimitedRepairs == true
        self.seed = seed
        editing = seed.runID != nil && !seed.routine
        goal = run?.goal ?? seed.goal
        criteria = run?.criteria.joined(separator: "\n") ?? ""
        path = run?.path ?? ""
        let requested = WorkspaceDispatch(run?.dispatch ?? seed.dispatch)
        let mode = seed.routine && requested != .direct ? WorkspaceDispatch.fixed : requested
        dispatch = mode
        chiefID = board.chiefId
        let source = board.topics.first { $0.id == (run?.topicId ?? seed.topicID) }
        sourceTopicExists = source != nil
        let target = run?.botId ?? seed.botID
        originBotID = source?.botId ?? target ?? run?.coordinator
        botID = target ?? (mode == .direct ? run?.coordinator : nil) ?? ""
        let defaultTeam = mode == .fixed ? board.teams.first { $0.members.count >= 2 }?.id : nil
        teamID = seed.routine && mode == .direct ? "" : (run?.teamId ?? seed.teamID ?? defaultTeam ?? "")
        modelID = run?.modelId ?? model
        providerID = run?.providerId ?? provider?.id ?? ""
        parallel = mode == .direct ? false : (run?.parallel ?? false)
        if seed.routine && mode == .direct { path = "" }
        let defaults = board.taskBudgetDefaults
        toolPolicy = run?.effectiveToolPolicy ?? defaults?.effectiveToolPolicy ?? .readOnly
        approvalMode = run.map { $0.approvalMode ?? .ask } ?? defaults?.approvalMode ?? .ask
        deliveryMode = run?.effectiveDeliveryMode ?? defaults?.effectiveDeliveryMode ?? .direct
        chatReadOnlyTools = defaults?.effectiveChatReadOnlyTools ?? true
        // When a saved task was unlimited, switching back to a finite value starts with the user's default.
        if let defaults { applyBudget(defaults) }
        if let run { applyBudget(run.budget) }
    }

    mutating func applyBudget(_ budget: WorkspaceBoard.TaskBudget) {
        unlimitedRequests = budget.maxRequests == 0
        unlimitedTokens = budget.maxTokens == 0
        unlimitedSeconds = budget.maxSeconds == 0
        unlimitedRepairs = budget.unlimitedRepairs
        if !unlimitedRequests { requests = budget.maxRequests }
        if !unlimitedTokens { tokens = budget.maxTokens }
        if !unlimitedSeconds { seconds = budget.maxSeconds }
        repairs = budget.maxRepairs
    }

    mutating func applyDefaults(_ defaults: WorkspaceBoard.TaskBudget) {
        applyBudget(defaults)
        toolPolicy = defaults.effectiveToolPolicy
        approvalMode = defaults.approvalMode ?? .ask
        deliveryMode = defaults.effectiveDeliveryMode
        chatReadOnlyTools = defaults.effectiveChatReadOnlyTools
    }

    var sourceTopic: String? {
        guard !seed.routine || (soloRoutine && previous?.teamId.isEmpty != false),
              let id = previous?.topicId ?? seed.topicID, !id.isEmpty,
              (!editing || sourceTopicExists) else { return nil }
        return id
    }
    var sourceTeam: String? {
        guard sourceTopic != nil, let id = previous?.teamId ?? seed.teamID, !id.isEmpty else { return nil }
        return id
    }
    /// A private conversation can follow only its owner. Group work must stay in that exact group.
    var linkedTopic: String? {
        guard let sourceTopic else { return nil }
        if let sourceTeam { return sourceTeam == teamID ? sourceTopic : nil }
        guard teamID.isEmpty, dispatch != .fixed,
              let originBotID, originBotID == (dispatch == .chief ? chiefID : botID) else { return nil }
        return sourceTopic
    }

    func candidates(in board: WorkspaceBoard) -> [WorkspaceBoard.Bot] {
        if teamID.isEmpty {
            if dispatch == .fixed { return [] }
            if dispatch == .chief, let chief = board.bots.first(where: { $0.id == board.chiefId }) {
                return [chief] + board.bots.filter { $0.id != chief.id }
            }
            return board.bots
        }
        guard let team = board.teams.first(where: { $0.id == teamID }) else { return [] }
        let ids = [team.coordinator] + team.members.filter { $0 != team.coordinator }
        return ids.compactMap { id in board.bots.first { $0.id == id } }
    }

    func selectedMembers(in board: WorkspaceBoard) -> [WorkspaceBoard.Bot] {
        if editing && !changesConfiguration, let previous { return previous.members }
        let choices = candidates(in: board)
        return dispatch == .direct ? choices.filter { $0.id == botID } : choices
    }

    func participatingMembers(in board: WorkspaceBoard) -> [WorkspaceBoard.Bot] {
        participants(from: selectedMembers(in: board))
    }

    private func participants(from members: [WorkspaceBoard.Bot]) -> [WorkspaceBoard.Bot] {
        dispatch == .fixed && !parallel ? Array(members.prefix(3)) : members
    }

    func defaultBinding(in board: WorkspaceBoard, provider: RACPV2Provider?) -> WorkspaceModelBinding {
        if editing && !changesConfiguration, let previous {
            return .init(providerId: previous.providerId, baseUrl: previous.baseUrl, modelId: previous.modelId)
        }
        // An unused workspace default must not invalidate a task where everyone has a dedicated model.
        let members = participatingMembers(in: board)
        if members.allSatisfy({ !$0.modelId.isEmpty }),
           let example = members.first(where: { $0.providerId?.isEmpty != false }) ?? members.first {
            return example.resolvedModel(providerId: providerID, baseUrl: provider?.baseUrl ?? "", modelId: modelID)
        }
        return .init(providerId: providerID, baseUrl: provider?.baseUrl ?? "", modelId: modelID)
    }

    mutating func select(_ mode: WorkspaceDispatch, board: WorkspaceBoard) {
        guard dispatch != mode else { return }
        if seed.routine && mode == .chief { return }
        dispatch = mode
        if mode == .direct {
            parallel = false
            teamID = sourceTeam ?? ""
            if !candidates(in: board).contains(where: { $0.id == botID }) { botID = "" }
            if seed.routine { path = "" }
        } else if mode == .fixed && teamID.isEmpty {
            teamID = board.teams.first { $0.members.count >= 2 }?.id ?? ""
        }
    }

    var rules: [String] {
        criteria.split(whereSeparator: \.isNewline).map { String($0).workspaceTrimmed }.filter { !$0.isEmpty }
    }
    var changesConfiguration: Bool {
        guard let previous else { return false }
        return refreshMembers || dispatch != WorkspaceDispatch(previous.dispatch) ||
            (dispatch == .direct && botID != (previous.botId ?? previous.coordinator)) ||
            teamID != previous.teamId || modelID != previous.modelId || providerID != previous.providerId ||
            parallel != previous.parallel || path.workspaceTrimmed != previous.path
    }
    var changesRequirements: Bool {
        guard let previous else { return false }
        return changesConfiguration || goal.workspaceTrimmed != previous.goal || rules != previous.criteria
    }
    var budgetChanged: Bool {
        guard let previous else { return false }
        return budget != previous.budget
    }
    var policyChanged: Bool {
        guard let previous else { return false }
        return toolPolicy != previous.effectiveToolPolicy ||
            approvalMode != (previous.approvalMode ?? .ask) ||
            deliveryMode != previous.effectiveDeliveryMode
    }

    static func isValidDeliveryPath(_ raw: String) -> Bool {
        let trimmed = raw.workspaceTrimmed
        if trimmed.isEmpty { return true }
        if trimmed.hasPrefix("/") || trimmed.hasSuffix("/") ||
            trimmed.contains("\\") || trimmed.contains("\0") ||
            trimmed.utf8.count > 240 {
            return false
        }
        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        if segments.count > 16 { return false }
        for segment in segments {
            if segment.isEmpty || segment == "." || segment == ".." ||
                segment.hasPrefix(".") || segment.utf8.count > 200 {
                return false
            }
            if segment.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) {
                return false
            }
        }
        return true
    }
    func budgetIssue(board: WorkspaceBoard) -> String? {
        if unlimitedRepairs && board.supportsUnlimitedRepairs != true {
            return "当前主机不支持返工不限，请更新 PI-adaptor。"
        }
        if (unlimitedRequests || unlimitedSeconds) && board.supportsUnlimitedTaskBudget != true {
            return "当前主机不支持请求次数或执行时长不限，请更新 PI-adaptor。"
        }
        if unlimitedTokens && board.supportsUnlimitedTaskBudget != true && board.supportsUnlimitedTaskTokens != true {
            return "当前主机不支持任务 Token 不限，请更新 PI-adaptor。"
        }
        if !unlimitedRequests && !(1...100).contains(requests) { return "请将模型请求上限设为 1 至 100 次。" }
        if !unlimitedTokens && !(1_024...1_000_000).contains(tokens) { return "请将 Token 上限设为 1,024 至 1,000,000。" }
        if !unlimitedSeconds && !(10...86_400).contains(seconds) { return "请将执行时长设为 10 至 86,400 秒。" }
        if !(0...5).contains(repairs) { return "请将返工上限设为 0 至 5 次。" }
        return nil
    }
    func issue(board: WorkspaceBoard, provider: RACPV2Provider?, providers: [RACPV2Provider]? = nil, legacy: Bool = false) -> String? {
        if editing {
            guard let previous, let current = board.runs.first(where: { $0.id == previous.id }),
                  !current.terminal, current.taskRevision == previous.taskRevision,
                  current.budget == previous.budget,
                  current.effectiveToolPolicy == previous.effectiveToolPolicy,
                  current.approvalMode == previous.approvalMode,
                  current.effectiveDeliveryMode == previous.effectiveDeliveryMode else {
                return "任务已变化，请返回后重新编辑。"
            }
            if current.automatic && current.active {
                if budget.increases(current.budget) {
                    return "委托运行中只能降低预算。请先暂停，再调整上限并确认继续。"
                }
                if (toolPolicy == .fullAccess && current.effectiveToolPolicy != .fullAccess) ||
                    (toolPolicy.allowsCodeChanges && !current.effectiveToolPolicy.allowsCodeChanges) ||
                    (approvalMode == .auto && current.effectiveApprovalMode != .auto) ||
                    (deliveryMode == .direct && current.deliveryMode == .proposal && toolPolicy.allowsCodeChanges) {
                    return "委托运行中不能提升工具权限或改为自动审批。请先暂停后再调整。"
                }
            }
        }
        if !editing || changesConfiguration {
            if dispatch != .fixed && board.chiefId == nil { return "请先更新主机以支持这种指派方式。" }
            let choices = candidates(in: board)
            var members = choices
            if dispatch == .direct {
                members = members.filter { $0.id == botID }
                guard members.count == 1, !parallel else { return "请选择一位执行助手。" }
                if !teamID.isEmpty && linkedTopic == nil && !editing && previous?.sourceRunId == nil { return "请重新选择群聊或改为项目内单独指派。" }
            } else if legacy && members.count < 3 {
                return "当前主机要求至少三位助手。升级 PI-adaptor 后可使用双人团队。"
            } else if members.count < (parallel ? 4 : 2) {
                return parallel ? "并行起草至少需要四位成员。" : "至少需要两位助手，分别负责撰写和独立审查。"
            }
            if let linkedTopic {
                guard let topic = board.topics.first(where: { $0.id == linkedTopic }),
                      topic.teamId == teamID,
                      !soloRoutine || board.hasPrivateTopic(linkedTopic, for: botID),
                      (topic.isPrivate || (topic.coordinator == choices.first?.id && topic.members.count == choices.count)),
                      (soloRoutine || topic.members.allSatisfy({ known in
                          choices.contains { $0.id == known.id && $0.version == known.version }
                      })) else { return "话题或成员已变更，请从新话题发起任务。" }
            }
            let participants = participants(from: members)
            if participants.contains(where: { $0.modelId.isEmpty }) {
                guard let provider, provider.id == providerID, provider.models.contains(where: { $0.id == modelID }) else {
                    return "请选择可用的默认服务与模型。"
                }
            }
            let available = providers ?? (provider.map { [$0] } ?? [])
            for member in participants {
                let route = WorkspaceTaskModel(member, providerId: providerID, baseUrl: provider?.baseUrl ?? "", modelId: modelID)
                if let issue = route.issue(in: available) { return issue }
            }
        }
        return requirementsIssue(board: board, legacy: legacy)
    }

    func requirementsIssue(board: WorkspaceBoard, legacy: Bool = false) -> String? {
        if goal.workspaceTrimmed.isEmpty || goal.utf16.count > 8192 { return "填写目标，最多 8192 个字符。" }
        let criteria = rules
        if legacy && criteria.isEmpty { return "当前主机要求至少一条验收条件。" }
        if legacy && path.contains("/") { return "当前主机只支持项目根目录文件。" }
        if criteria.count > 10 || criteria.contains(where: { $0.utf16.count > 512 }) || Set(criteria).count != criteria.count {
            return "验收条件最多 10 条且不能重复，每条不超过 512 个字符。"
        }
        if !Self.isValidDeliveryPath(path) {
            return "只能选择项目内的非隐藏相对路径文件（支持子目录，最多 16 层、240 字节）。"
        }
        return budgetIssue(board: board)
    }
    func command(provider: RACPV2Provider?, board: WorkspaceBoard? = nil, legacy: Bool = false) -> WorkspaceCommand {
        var c = WorkspaceCommand(editing ? .edit : seed.routine ? .routine : .draft, id: editing ? previous?.id : nil)
        c.setBudget(budget)
        if !legacy && (!editing || policyChanged || changesConfiguration) {
            c.toolPolicy = toolPolicy
            c.approvalMode = approvalMode
            c.deliveryMode = deliveryMode
        }
        if !editing || changesRequirements {
            c.goal = goal.workspaceTrimmed
            c.criteria = rules
        }
        if !editing || changesConfiguration {
            let fallback = board.map { defaultBinding(in: $0, provider: provider) }
            c.providerId = fallback?.providerId ?? providerID
            c.modelId = fallback?.modelId ?? modelID
            c.baseUrl = fallback?.baseUrl ?? provider?.baseUrl
            c.path = path.workspaceTrimmed; c.parallel = parallel
            c.dispatch = dispatch == .fixed ? nil : dispatch.rawValue
            c.botId = dispatch == .direct ? botID : nil
            c.teamId = teamID.isEmpty ? nil : teamID
            c.topicId = board.map { current in
                linkedTopic.flatMap { id in current.topics.contains(where: { $0.id == id }) ? id : nil }
            } ?? linkedTopic
        }
        return c
    }
}

struct WorkspaceComposer: View {
    @Environment(WorkspaceStore.self) private var store
    @State private var draft: WorkspaceTaskDraft
    @State private var timing: WorkspaceRoutineDraft
    @State private var choosingTimeZone = false
    @State private var customInterval = false
    private static let intervalPresets = [15, 30, 60, 360, 1440, 10080]
    private enum LaunchMode {
        case startNow
        case draftOnly
        case planOnly
    }
    private enum PendingConfirmation: Identifiable {
        case routine(WorkspaceBoard)
        case editRequirements(WorkspaceBoard)

        var id: String {
            switch self {
            case .routine: "routine"
            case .editRequirements: "editRequirements"
            }
        }
    }

    @State private var pendingConfirmation: PendingConfirmation?
    @State private var missingKeyWarning: String?
    @State private var showingFilePicker = false
    @State private var budgetExpanded = false

    init(seed: WorkspaceSeed, board: WorkspaceBoard, provider: RACPV2Provider?, model: String) {
        let value = WorkspaceTaskDraft(seed: seed, board: board, provider: provider, model: model)
        _draft = State(initialValue: value)
        var schedule = WorkspaceRoutineDraft(goal: value.goal)
        if seed.routine && !value.soloRoutine { schedule.schedule = .interval }
        _timing = State(initialValue: schedule)
    }

    init(routine: WorkspaceBoard.Routine, board: WorkspaceBoard) {
        _draft = State(initialValue: WorkspaceTaskDraft(routine: routine, board: board))
        _timing = State(initialValue: WorkspaceRoutineDraft(routine: routine))
        _customInterval = State(initialValue: !Self.intervalPresets.contains(routine.intervalMinutes))
    }

    private var originalRoutine: WorkspaceBoard.Routine? { timing.original }
    private var hasCalendar: Bool { draft.soloRoutine || store.supportsRoutineEdit }
    private var provider: RACPV2Provider? { store.providers.first { $0.id == draft.providerID } }
    private var team: WorkspaceBoard.Team? { store.board?.teams.first { $0.id == draft.teamID } }
    private var title: String {
        if originalRoutine != nil { return "编辑例行任务" }
        return draft.editing ? "编辑任务" : draft.seed.routine ? "新建例行任务" : "新建任务"
    }

    private func checkedModels(_ board: WorkspaceBoard) -> [WorkspaceTaskModel] {
        if let routine = originalRoutine {
            return routine.enabled && routine.plan.isSolo ? routine.plan.taskModels : []
        }
        return draft.participatingMembers(in: board).map { taskModel(for: $0) }
    }

    private var keyCheckSignature: String {
        let memberBindings = store.board.map { board in
            checkedModels(board).map { model -> String in
                let binding = model.binding
                return "\(model.bot.id):\(model.bot.name):\(binding.providerId):\(binding.baseUrl):\(binding.modelId)"
            }.joined(separator: "|")
        } ?? ""
        let providerMeta = store.providers
            .map { "\($0.id):\($0.baseUrl):\($0.authKind):\($0.name)" }
            .joined(separator: "|")
        return "\(store.hostID.uuidString)#\(KeychainStore.changes.providers)#\(memberBindings)#\(providerMeta)"
    }

    var body: some View {
        WorkspacePage {
            if draft.seed.routine {
                if let routine = originalRoutine {
                    routineHeader(routine)
                } else if let board = store.board, store.supportsSoloRoutines {
                    PISegmentedControl(items: [
                        PISegmentedItem(value: WorkspaceDispatch.direct, title: "单个助手"),
                        PISegmentedItem(value: WorkspaceDispatch.fixed, title: "固定团队")
                    ], selection: Binding(get: { draft.dispatch }, set: { draft.select($0, board: board) }))
                    PIGroup { recipients(board) }
                }
                taskContentGroup
                scheduleGroup
            } else {
                if let board = store.board, board.chiefId != nil {
                    dispatchGroup(board)
                }
                taskContentGroup
            }

            settingsGroup

            if let routine = originalRoutine {
                PIGroup("原计划助手") {
                    WorkspaceTaskModelRows(models: routine.plan.taskModels, providers: store.providers, showsTrailingDivider: !routine.plan.path.isEmpty)
                    if !routine.plan.path.isEmpty {
                        WorkspaceKeyValueRow(title: "交付文件", value: routine.plan.path, isMonospaced: true, showsDivider: false)
                    }
                }
            } else {
                modelGroup
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let board = store.board {
                submitBar(board)
            }
        }
        .navigationTitle(title)
        .piKeyboardDoneToolbar()
        .onChange(of: store.board?.routines.first(where: { $0.id == originalRoutine?.id })?.nextAt) { _, next in
            timing.followNextFire(next)
        }
        .sheet(isPresented: $choosingTimeZone) {
            WorkspaceTimeZonePicker(selection: timing.timeZoneID) { timing.changeTimeZone(to: $0) }
        }
        .sheet(isPresented: $showingFilePicker) {
            WorkspaceProjectFilePickerSheet(selectedPath: draft.path.workspaceTrimmed) { picked in
                draft.path = picked
            }
        }
        .sheet(item: $pendingConfirmation) { target in
            PIConfirmationSheet(
                model: confirmationModel(for: target),
                onCancel: { pendingConfirmation = nil },
                onConfirm: {
                    let chosen = target
                    pendingConfirmation = nil
                    switch chosen {
                    case .routine(let snapshot), .editRequirements(let snapshot):
                        save(snapshot, launch: .draftOnly)
                    }
                }
            )
        }
        .task(id: keyCheckSignature) {
            guard let board = store.board else {
                missingKeyWarning = nil
                return
            }
            let warning = await store.missingKeyWarning(for: checkedModels(board))
            guard !Task.isCancelled else { return }
            missingKeyWarning = warning
        }
    }

    private var taskContentGroup: some View {
        let criteriaCount = draft.rules.count
        return PIGroup {
            if draft.seed.routine {
                PIFormRow(verticalPadding: PISpacing.s8, minHeight: PIMetrics.listRowMinHeight) {
                    HStack(alignment: .firstTextBaseline, spacing: PISpacing.s12) {
                        Text("名称").piCaptionStrong(PIColor.text2)
                            .fixedSize(horizontal: true, vertical: false)
                        TextField("给计划取个名字", text: $timing.name)
                            .font(PIFont.body)
                            .foregroundStyle(PIColor.text)
                            .accessibilityLabel("任务名称")
                            .accessibilityIdentifier("workspace.routine.name")
                    }
                }
            }
            PIFormRow(showsDivider: true) {
                PIFormField(label: "目标", isPill: false) {
                    TextField("要交付什么？", text: $draft.goal, axis: .vertical)
                        .font(PIFont.body)
                        .foregroundStyle(PIColor.text)
                        .lineLimit(3...10)
                        .accessibilityLabel("目标")
                        .accessibilityIdentifier("workspace.goal")
                }
            }
            PIFormRow(showsDivider: false) {
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    HStack(spacing: PISpacing.s8) {
                        Text(store.usesLegacyWorkspace ? "验收条件" : "验收条件（可选）").piCaptionStrong()
                        if criteriaCount > 0 {
                            Text("\(criteriaCount)/10")
                                .font(PIFont.metaSmall)
                                .monospacedDigit()
                                .foregroundStyle(criteriaCount > 10 ? PIColor.danger : PIColor.text3)
                        }
                        Spacer(minLength: 0)
                        Menu {
                            Button("包含关键词（contains:）") { insertSyntax("contains:") }
                            Button("排除词（excludes:）") { insertSyntax("excludes:") }
                            Button("必须有标题（heading:）") { insertSyntax("heading:") }
                            Button("包含 JSON 字段（jsonKey:）") { insertSyntax("jsonKey:") }
                        } label: {
                            Text("+ 规则")
                                .font(PIFont.captionStrong)
                                .foregroundStyle(PIColor.accent)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, PISpacing.s8)
                                .frame(minHeight: 36)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("插入验收规则前缀")
                    }
                    TextField(store.usesLegacyWorkspace ? "每行一条，最多 10 条" : "每行一条，留空时按目标验收", text: $draft.criteria, axis: .vertical)
                        .font(PIFont.body)
                        .foregroundStyle(PIColor.text)
                        .lineLimit(2...8)
                        .accessibilityLabel("验收条件")
                        .accessibilityIdentifier("workspace.criteria")
                }
            }
        }
    }

    private func insertSyntax(_ prefix: String) {
        PIHaptics.selection()
        if draft.criteria.isEmpty {
            draft.criteria = prefix
        } else if draft.criteria.hasSuffix("\n") {
            draft.criteria += prefix
        } else {
            draft.criteria += "\n" + prefix
        }
    }

    private func confirmationModel(for target: PendingConfirmation) -> PIConfirmationSheetModel {
        switch target {
        case .editRequirements:
            return PIConfirmationSheetModel(
                id: "editRequirements",
                title: "更改要求会停止旧尝试",
                subtitle: "已用预算和历史记录保留",
                facts: [
                    PIConfirmationFact(label: "旧审批与结论", value: "失效，需重新核对", pillTone: .warning),
                    PIConfirmationFact(label: "单次预算", value: compactBudgetValue, isMonospaced: true),
                ],
                confirmTitle: "保存并重新确认",
                confirmIdentifier: "workspace.composer.confirmEdit"
            )
        case .routine:
            let bot = originalRoutine?.plan.members.first?.name ?? store.botName(draft.botID)
            let isFullAccess = draft.toolPolicy == .fullAccess && draft.deliveryMode == .direct
            let policyTitle = WorkspacePolicyLabel.toolPolicy(draft.toolPolicy).title
            let policyTone: PIPillTone? = isFullAccess ? .danger : nil
            let permissionHint = WorkspacePolicyLabel.routinePermission(draft.toolPolicy, approval: draft.approvalMode, delivery: draft.deliveryMode)
            let scheduleLine = timing.summary

            if let routine = originalRoutine {
                let statusEffect: String = {
                    if !routine.enabled { return "保存后仍暂停，重新启用后生效" }
                    if !routine.plan.isSolo { return "按新计划生成待办（需重新委托）" }
                    return "下次触发起生效，在途任务沿用原配置"
                }()
                var facts = [
                    PIConfirmationFact(label: "定时计划", value: scheduleLine),
                    PIConfirmationFact(label: "生效方式", value: statusEffect),
                    PIConfirmationFact(label: "工具权限", value: policyTitle, pillTone: policyTone),
                ]
                if draft.budget != routine.plan.routineBudget {
                    facts.append(PIConfirmationFact(label: "单次预算", value: compactBudgetValue, isMonospaced: true))
                }
                return PIConfirmationSheetModel(
                    id: "editRoutine",
                    title: "保存例行任务变更",
                    subtitle: timing.name.workspaceTrimmed.isEmpty ? routine.name : timing.name.workspaceTrimmed,
                    facts: facts,
                    warning: isFullAccess || (draft.toolPolicy == .coding && draft.deliveryMode == .direct) ? permissionHint : nil,
                    warningKind: isFullAccess ? .danger : .warning,
                    footnote: routine.enabled && routine.plan.isSolo ? "由本机授权「\(bot)」自动执行，离线时也可能产生费用。" : nil,
                    confirmTitle: "确认保存",
                    confirmIdentifier: "workspace.routine.confirmSave"
                )
            } else {
                let facts = [
                    PIConfirmationFact(label: "定时计划", value: scheduleLine),
                    PIConfirmationFact(label: "结果去向", value: "\(bot) · 私聊"),
                    PIConfirmationFact(label: "工具权限", value: policyTitle, pillTone: policyTone),
                    PIConfirmationFact(label: "单次预算", value: compactBudgetValue, isMonospaced: true),
                ]
                return PIConfirmationSheetModel(
                    id: "createRoutine",
                    title: "启用自动执行",
                    subtitle: timing.name.workspaceTrimmed,
                    facts: facts,
                    warning: isFullAccess || (draft.toolPolicy == .coding && draft.deliveryMode == .direct) ? permissionHint : nil,
                    warningKind: isFullAccess ? .danger : .warning,
                    footnote: "手机离线时也会按计划执行并可能产生费用；模型密钥仅保留在主机内存中，重启后需重新授权。",
                    confirmTitle: "确认并启用",
                    confirmIdentifier: "workspace.routine.confirmCreate"
                )
            }
        }
    }

    private func routineHeader(_ routine: WorkspaceBoard.Routine) -> some View {
        let plan = routine.plan
        let ownerName = plan.isSolo ? (plan.members.first?.name ?? "助手") : (store.board?.teams.first { $0.id == plan.teamId }?.name ?? "固定团队")
        let statusText = routine.enabled ? "已启用" : "已暂停"
        let destText = plan.isSolo ? "发到私聊" : "固定团队"
        return VStack(alignment: .leading, spacing: PISpacing.s8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(routine.enabled ? PIColor.success : PIColor.text3)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text("\(ownerName) · \(statusText) · \(destText)")
                    .piCaption(PIColor.text2)
            }
            .padding(.horizontal, PISpacing.s4)

            if routine.enabled && store.board?.delegations.contains(where: { $0.id == routine.id }) == true {
                PIInlineMessage(kind: .warning, text: "保存后需重新授权后续委托，在途任务沿用原配置。")
            }
        }
    }

    private var settingsGroup: some View {
        let showsPolicy = !store.usesLegacyWorkspace
        let showsApproval = showsPolicy && draft.toolPolicy == .coding && draft.deliveryMode == .direct
        let showsDelivery = showsPolicy && (!draft.path.workspaceTrimmed.isEmpty || draft.toolPolicy.allowsCodeChanges)
        let showsFile = originalRoutine == nil && !draft.soloRoutine
        let isFullAccess = showsPolicy && draft.toolPolicy == .fullAccess && draft.deliveryMode == .direct
        let riskWarning: String? = {
            guard showsPolicy else { return nil }
            if isFullAccess {
                return WorkspacePolicyLabel.toolPolicy(.fullAccess).hint
            }
            if draft.soloRoutine && draft.toolPolicy == .coding && draft.deliveryMode == .direct {
                return WorkspacePolicyLabel.routinePermission(draft.toolPolicy, approval: draft.approvalMode, delivery: draft.deliveryMode)
            }
            if showsApproval && draft.approvalMode == .auto {
                return WorkspacePolicyLabel.approvalMode(.auto).hint
            }
            return nil
        }()

        return VStack(alignment: .leading, spacing: PISpacing.s8) {
            PIGroup("设置") {
                if showsPolicy {
                    PIPickerRow(
                        title: "工具权限",
                        selection: $draft.toolPolicy,
                        displayValue: WorkspacePolicyLabel.toolPolicy(draft.toolPolicy).title,
                        showsDivider: true,
                        identifier: "workspace.composer.toolPolicy"
                    ) {
                        ForEach(store.availableToolPolicies, id: \.self) { policy in
                            Text(WorkspacePolicyLabel.toolPolicy(policy).title).tag(policy)
                        }
                    }
                    if showsApproval {
                        PIPickerRow(
                            title: "操作审批",
                            selection: $draft.approvalMode,
                            displayValue: WorkspacePolicyLabel.approvalMode(draft.approvalMode).title,
                            showsDivider: true,
                            identifier: "workspace.composer.approvalMode"
                        ) {
                            ForEach(WorkspaceApprovalMode.allCases, id: \.self) { mode in
                                Text(WorkspacePolicyLabel.approvalMode(mode).title).tag(mode)
                            }
                        }
                    }
                    if showsDelivery {
                        let deliveryDisplay = draft.soloRoutine
                            ? (draft.deliveryMode == .direct ? "允许直接修改" : "仅读取项目")
                            : WorkspacePolicyLabel.deliveryMode(draft.deliveryMode).shortTitle
                        PIPickerRow(
                            title: draft.soloRoutine ? "项目操作" : "交付方式",
                            selection: $draft.deliveryMode,
                            displayValue: deliveryDisplay,
                            showsDivider: true,
                            identifier: "workspace.composer.deliveryMode"
                        ) {
                            ForEach(WorkspaceDeliveryMode.allCases, id: \.self) { mode in
                                if draft.soloRoutine {
                                    Text(mode == .direct ? "允许直接修改" : "仅读取项目").tag(mode)
                                } else {
                                    Text(WorkspacePolicyLabel.deliveryMode(mode).shortTitle).tag(mode)
                                }
                            }
                        }
                    }
                }

                DisclosureGroup(isExpanded: $budgetExpanded) {
                    WorkspaceTaskBudgetFields(
                        draft: $draft,
                        supportsUnlimited: store.board?.supportsUnlimitedTaskTokens == true,
                        supportsUnlimitedTaskBudget: store.board?.supportsUnlimitedTaskBudget == true,
                        supportsRevision: store.board?.chiefId != nil,
                        embedded: true,
                        defaults: draft.previous == nil ? store.board?.taskBudgetDefaults : nil
                    )
                    .padding(.top, PISpacing.s12)
                } label: {
                    HStack(spacing: PISpacing.s8) {
                        Text(draft.seed.routine ? "单次预算" : "预算")
                            .piRowTitle()
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: PISpacing.s8)
                        Text(compactBudgetValue)
                            .font(PIFont.caption)
                            .monospacedDigit()
                            .foregroundStyle(PIColor.text2)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .frame(minHeight: PIMetrics.minHitTarget)
                }
                .piRowInsets(vertical: PISpacing.s8)
                .accessibilityIdentifier("workspace.composer.budgetDisclosure")

                if showsFile {
                    PIRowDivider()
                    PIFormRow(showsDivider: false, verticalPadding: PISpacing.s8, minHeight: PIMetrics.listRowMinHeight) {
                        HStack(spacing: PISpacing.s8) {
                            Text("交付文件").piRowTitle()
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            TextField(store.usesLegacyWorkspace ? "根目录文件名" : "可选，如 src/app.ts", text: $draft.path)
                                .font(PIFont.metaMono)
                                .foregroundStyle(PIColor.text)
                                .multilineTextAlignment(.trailing)
                                .piLiteralInput()
                                .accessibilityLabel("交付文件")
                                .accessibilityIdentifier("workspace.composer.path")
                            if store.supportsProjectFiles {
                                Button {
                                    PIHaptics.selection()
                                    showingFilePicker = true
                                } label: {
                                    Image(systemName: "folder")
                                        .font(.body)
                                        .foregroundStyle(PIColor.accent)
                                        .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(PIPressableButtonStyle())
                                .padding(.trailing, -8)
                                .accessibilityLabel("浏览文件")
                                .accessibilityIdentifier("workspace.composer.browseFiles")
                            }
                        }
                    }
                }
            }
            if let riskWarning {
                PIInlineMessage(kind: .warning, text: riskWarning)
                    .piOptionalIdentifier(isFullAccess ? "workspace.composer.fullAccessWarning" : nil)
            }
        }
    }

    private var compactBudgetValue: String {
        if draft.allUnlimited { return "全部不限" }
        let reqText = draft.unlimitedRequests ? "请求不限" : "\(draft.requests)次"
        let tokText = draft.unlimitedTokens ? "Token不限" : PIFormat.compactTokens(draft.tokens)
        let timeText: String = {
            if draft.unlimitedSeconds { return "时长不限" }
            if draft.seconds >= 60 && draft.seconds % 60 == 0 { return "\(draft.seconds / 60)m" }
            return "\(draft.seconds)s"
        }()
        return "\(reqText) · \(tokText) · \(timeText)"
    }

    @ViewBuilder
    private var scheduleGroup: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PIGroup("定时") {
                PIFormRow(showsDivider: true, verticalPadding: 10, minHeight: PIMetrics.listRowMinHeight) {
                    let now = Date.now
                    let earliest = min(timing.fire, now)
                    let latest = max(timing.fire, now.addingTimeInterval(365 * 86400))
                    DatePicker(originalRoutine == nil ? "首次触发" : "下次执行", selection: $timing.fire, in: earliest...latest)
                        .font(PIFont.listTitle)
                        .foregroundStyle(PIColor.text)
                        .environment(\.timeZone, timing.zone)
                        .accessibilityIdentifier("workspace.routine.nextAt")
                }
                if hasCalendar {
                    PIPickerRow(
                        title: "重复",
                        selection: $timing.schedule,
                        displayValue: timing.schedule.shortTitle,
                        showsDivider: true,
                        identifier: "workspace.routine.schedule"
                    ) {
                        ForEach([WorkspaceSchedule.daily, .weekdays, .weekly, .interval], id: \.self) {
                            Text($0.shortTitle).tag($0)
                        }
                    }
                }
                if !hasCalendar || timing.schedule == .interval {
                    let intervalDisplay: String = {
                        if customInterval { return "自定义" }
                        switch timing.interval {
                        case 15: return "15 分钟"
                        case 30: return "30 分钟"
                        case 60: return "1 小时"
                        case 360: return "6 小时"
                        case 1440: return "24 小时"
                        case 10080: return "7 天"
                        default: return "自定义"
                        }
                    }()
                    PIPickerRow(
                        title: "间隔",
                        selection: Binding(get: { customInterval ? 0 : timing.interval }, set: { selected in
                            customInterval = selected == 0
                            timing.interval = selected
                        }),
                        displayValue: intervalDisplay,
                        showsDivider: true,
                        identifier: "workspace.routine.interval"
                    ) {
                        Text("15 分钟").tag(15)
                        Text("30 分钟").tag(30)
                        Text("1 小时").tag(60)
                        Text("6 小时").tag(360)
                        Text("24 小时").tag(1440)
                        Text("7 天").tag(10080)
                        Text("自定义").tag(0)
                    }
                    if customInterval {
                        PIControlRow(title: "间隔（至少 15 分钟）", showsDivider: true) {
                            HStack(spacing: 6) {
                                TextField("输入数值", text: Binding(get: { timing.interval == 0 ? "" : String(timing.interval) }, set: { text in
                                    timing.interval = Int(text.filter(\.isNumber).prefix(8)) ?? 0
                                }))
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .font(PIFont.body.monospacedDigit())
                                .frame(width: 88, height: PIMetrics.minHitTarget)
                                .padding(.horizontal, PISpacing.s8)
                                .piGlassInputSurface(inset: true)
                                .accessibilityLabel("自定义间隔分钟数")
                                .accessibilityIdentifier("workspace.routine.customMinutes")
                                Text("分钟").piCaption()
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                    }
                }
                PIListRow(
                    title: "时区",
                    value: timing.timeZoneID,
                    showsChevron: true,
                    showsDivider: draft.soloRoutine
                ) {
                    choosingTimeZone = true
                }
                .accessibilityIdentifier("workspace.routine.timeZone")

                if draft.soloRoutine {
                    WorkspaceToggleRow(
                        title: "结果通知",
                        isOn: $timing.notifyOnResult,
                        showsDivider: false
                    )
                    .accessibilityIdentifier("workspace.routine.notify")
                }
            }
            if originalRoutine?.enabled == false && timing.fire <= .now && !timing.timeChanged {
                Text("原计划时间已过，重新启用后将从下一次计划时间开始。").piCaption()
                    .padding(.horizontal, PISpacing.s4)
            }
        }
    }

    private func dispatchGroup(_ board: WorkspaceBoard) -> some View {
        let selectedTeamName = team?.name
        let selectedBotName = draft.selectedMembers(in: board).first?.name
        return VStack(alignment: .leading, spacing: PISpacing.s8) {
            PISegmentedControl(
                items: WorkspaceDispatch.allCases.map { PISegmentedItem(value: $0, title: $0.title) },
                selection: Binding(get: { draft.dispatch }, set: { draft.select($0, board: board) })
            )
            PIGroup { recipients(board) }
            if draft.sourceTopic != nil && draft.linkedTopic == nil {
                PIInlineMessage(kind: .warning, text: "指派对象已变更，任务将脱离原话题。")
            } else if let topic = board.topics.first(where: { $0.id == draft.linkedTopic }),
                      topic.name != selectedTeamName && topic.name != selectedBotName {
                PIStatusPill(text: "关联话题 · \(topic.name)", icon: topic.isPrivate ? "person.fill" : "person.3.fill", tone: .neutral)
            }
        }
    }

    @ViewBuilder
    private func recipients(_ board: WorkspaceBoard) -> some View {
        let members = draft.selectedMembers(in: board)
        if draft.dispatch == .direct {
            let choices = draft.candidates(in: board)
            PIPickerRow(
                title: draft.sourceTeam == nil ? "执行助手" : "群内助手",
                selection: $draft.botID,
                displayValue: members.first?.name ?? "请选择",
                showsDivider: !members.isEmpty
            ) {
                if !choices.contains(where: { $0.id == draft.botID }) {
                    Text(members.first?.name ?? "请选择").tag(draft.botID)
                }
                ForEach(choices) { bot in
                    Label(bot.name, systemImage: WorkspaceBotGlyph.resolve(name: bot.name, prompt: bot.prompt, id: bot.id).symbol).tag(bot.id)
                }
            }
            if let selected = members.first {
                let model = taskModel(for: selected)
                WorkspaceKeyValueRow(title: selected.modelId.isEmpty ? "使用模型" : "专用模型", value: model.label(store.providers), showsDivider: false)
            }
        } else {
            let teamDisplay = team?.name ?? (draft.dispatch == .chief && draft.teamID.isEmpty ? "当前项目的全部助手" : "请选择")
            PIPickerRow(
                title: draft.dispatch == .chief ? "分工范围" : "团队",
                selection: $draft.teamID,
                displayValue: teamDisplay,
                showsDivider: !members.isEmpty
            ) {
                if draft.dispatch == .chief { Text("当前项目的全部助手").tag("") }
                if team == nil && (!draft.teamID.isEmpty || draft.dispatch == .fixed) { Text("请选择").tag(draft.teamID) }
                ForEach(board.teams) { Text($0.name).tag($0.id) }
            }
            let canParallel = members.count >= 4 || draft.parallel
            if draft.dispatch == .chief {
                let chief = members.first
                if let chief {
                    DisclosureGroup {
                        ForEach(members.filter { $0.id != chief.id }) { bot in
                            memberRow(bot, title: "候选成员", tone: .neutral)
                        }
                        .padding(.top, PISpacing.s8)
                    } label: {
                        memberRow(chief, title: "首席 · 共 \(members.count) 人", tone: .accent)
                    }
                    .piRowInsets()
                }
            } else if !members.isEmpty {
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: PISpacing.s8) {
                        ForEach(Array(members.enumerated()), id: \.element.id) { index, bot in
                            let kind = WorkspaceRoleKind.forIndex(index, memberCount: members.count)
                            let active = index < 3 || draft.parallel
                            memberRow(bot, title: active ? kind.title : "未参与", tone: kind.tone, active: active)
                        }
                    }
                    .padding(.top, PISpacing.s8)
                } label: {
                    HStack(spacing: PISpacing.s8) {
                        Text("成员").piRowTitle()
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: PISpacing.s8)
                        Text(members.map(\.name).joined(separator: "、"))
                            .font(PIFont.caption)
                            .foregroundStyle(PIColor.text2)
                            .lineLimit(1)
                    }
                    .frame(minHeight: PIMetrics.minHitTarget)
                }
                .piRowInsets(vertical: PISpacing.s8)
            }
            if canParallel {
                PIRowDivider()
                WorkspaceToggleRow(
                    title: "并行起草",
                    subtitle: "多位助手分别起草，合并后再验证和审查",
                    isOn: $draft.parallel,
                    showsDivider: false
                )
            }
        }
    }

    private func taskModel(for bot: WorkspaceBoard.Bot) -> WorkspaceTaskModel {
        let pinned = draft.editing && !draft.changesConfiguration ? draft.previous?.baseUrl : nil
        return WorkspaceTaskModel(bot, providerId: draft.providerID, baseUrl: pinned ?? provider?.baseUrl ?? "", modelId: draft.modelID)
    }

    private func memberRow(_ bot: WorkspaceBoard.Bot, title: String, tone: PIPillTone, active: Bool = true) -> some View {
        HStack(spacing: PISpacing.s8) {
            WorkspaceBotIcon(name: bot.name, prompt: bot.prompt, id: bot.id, overrideTone: tone, size: 26)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: PISpacing.s8) {
                    Text(bot.name).piCaptionStrong(PIColor.text)
                    Spacer(minLength: PISpacing.s8)
                    PIStatusPill(text: title, tone: active ? tone : .neutral)
                }
                if active {
                    Text(taskModel(for: bot).label(store.providers)).piCaption()
                }
            }
        }
    }

    @ViewBuilder
    private var modelGroup: some View {
        let needsRecipients = store.board.map { draft.seed.routine ? !store.supportsSoloRoutines : $0.chiefId == nil } ?? false
        let members = store.board.map { draft.participatingMembers(in: $0) } ?? []
        let usesService = members.isEmpty || members.contains { $0.providerId?.isEmpty != false }
        let usesModel = members.isEmpty || members.contains { $0.modelId.isEmpty }
        let showsRefresh = draft.editing && store.board?.supportsBotModels == true

        if needsRecipients || usesService || showsRefresh {
            PIGroup("模型配置") {
                if let board = store.board, needsRecipients {
                    recipients(board)
                    if usesService || showsRefresh { PIRowDivider() }
                }
                if showsRefresh {
                    WorkspaceToggleRow(title: "采用最新成员配置", subtitle: "重新读取助手设置，旧审批将失效",
                                       isOn: $draft.refreshMembers, showsDivider: usesService)
                }
                if usesService {
                    let providerDisplay = provider?.name ?? "未配置"
                    let modelDisplay = provider?.models.first(where: { $0.id == draft.modelID })?.displayName ?? "未配置"
                    PIPickerRow(
                        title: "默认服务",
                        selection: $draft.providerID,
                        displayValue: providerDisplay,
                        showsDivider: usesModel
                    ) {
                        if provider == nil { Text("未配置").tag(draft.providerID) }
                        ForEach(store.providers) { Text($0.name).tag($0.id) }
                    }
                    .onChange(of: draft.providerID) { _, _ in
                        draft.modelID = provider?.models.first?.id ?? ""
                    }
                    if usesModel {
                        PIPickerRow(
                            title: "默认模型",
                            selection: $draft.modelID,
                            displayValue: modelDisplay,
                            truncationMode: .middle,
                            showsDivider: false
                        ) {
                            if provider?.models.contains(where: { $0.id == draft.modelID }) != true {
                                Text("未配置").tag(draft.modelID)
                            }
                            ForEach(provider?.models ?? [], id: \.id) { Text($0.displayName).tag($0.id) }
                        }
                    }
                }
            }
        }
    }

    private func validationIssue(in board: WorkspaceBoard) -> String? {
        if draft.seed.routine, let issue = timing.issue(board: board) { return issue }
        if let routine = originalRoutine {
            guard store.supportsRoutineEdit else { return "请先更新主机以支持编辑例行任务。" }
            if routine.enabled && routine.plan.isSolo {
                guard board.hasPrivateTopic(routine.plan.topicId, for: routine.plan.botId) else { return "原私聊已移除。" }
                if let issue = routine.plan.taskModels.compactMap({ $0.issue(in: store.providers) }).first { return issue }
            }
            return draft.requirementsIssue(board: board)
        }
        return draft.issue(board: board, provider: provider, providers: store.providers, legacy: store.usesLegacyWorkspace)
    }

    private func visibleBottomIssue(in board: WorkspaceBoard, issue: String?) -> String? {
        guard let issue else { return nil }
        // 新建页未填写目标或名称前，由禁用的主按钮自然提示，避免底部常驻黄条。
        if !draft.editing && originalRoutine == nil {
            if draft.goal.workspaceTrimmed.isEmpty && issue.contains("填写目标") { return nil }
            if draft.seed.routine && timing.name.workspaceTrimmed.isEmpty && issue.contains("填写任务名称") { return nil }
        }
        return issue
    }

    private func submitBar(_ board: WorkspaceBoard) -> some View {
        let issue = validationIssue(in: board)
        let shownIssue = visibleBottomIssue(in: board, issue: issue)
        let hasEditChanges = draft.changesRequirements || draft.budgetChanged || draft.policyChanged
        let canSubmit = issue == nil && !store.blocked && (originalRoutine == nil || timing.editCommand(for: draft) != nil) && (!draft.editing || hasEditChanges) &&
            (!draft.soloRoutine || (store.supportsSoloRoutines && missingKeyWarning == nil))

        return PIBottomActionBar {
            if let missingKeyWarning {
                PIInlineMessage(kind: .warning, text: missingKeyWarning)
                    .accessibilityIdentifier("workspace.composer.missingKeyWarning")
            }
            if let shownIssue {
                PIInlineMessage(kind: .warning, text: shownIssue)
            }
            if draft.editing || draft.seed.routine {
                PIPrimaryButton(
                    title: draft.editing || originalRoutine != nil ? "保存变更" : draft.soloRoutine ? "创建并自动执行" : "创建定时待办",
                    isEnabled: canSubmit, identifier: originalRoutine == nil ? nil : "workspace.routine.save"
                ) {
                    PIHaptics.medium()
                    if draft.soloRoutine || originalRoutine != nil {
                        pendingConfirmation = .routine(board)
                    } else if draft.editing && draft.changesRequirements {
                        pendingConfirmation = .editRequirements(board)
                    } else {
                        save(board, launch: .draftOnly)
                    }
                }
            } else {
                HStack(spacing: PISpacing.s12) {
                    Menu {
                        Button("只生成计划", systemImage: "list.bullet.clipboard") {
                            PIHaptics.light()
                            save(board, launch: .planOnly)
                        }
                        .accessibilityIdentifier("workspace.composer.planOnly")

                        Button("存为草稿", systemImage: "doc.text") {
                            PIHaptics.light()
                            save(board, launch: .draftOnly)
                        }
                        .accessibilityIdentifier("workspace.composer.saveDraft")
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(canSubmit ? PIColor.text : PIColor.text3)
                            .frame(width: 48, height: 48)
                            .piGlassInputSurface(isInteractive: canSubmit, inset: true)
                    }
                    .disabled(!canSubmit)
                    .accessibilityLabel("更多启动方式")
                    .accessibilityIdentifier("workspace.composer.moreActions")

                    PIPrimaryButton(
                        title: "立即开始",
                        isEnabled: canSubmit,
                        identifier: "workspace.composer.startNow"
                    ) {
                        PIHaptics.medium()
                        save(board, launch: .startNow)
                    }
                }
            }
        }
    }

    private func save(_ board: WorkspaceBoard, launch: LaunchMode) {
        guard let current = store.board else {
            store.error = "确认期间任务已变化，请核对后再保存。"
            return
        }
        if draft.editing {
            guard let originalRun = board.runs.first(where: { $0.id == draft.previous?.id }),
                  let latestRun = current.runs.first(where: { $0.id == originalRun.id }),
                  latestRun.taskRevision == originalRun.taskRevision,
                  latestRun.status == originalRun.status,
                  latestRun.digest == originalRun.digest,
                  latestRun.budget == originalRun.budget,
                  latestRun.effectiveToolPolicy == originalRun.effectiveToolPolicy,
                  latestRun.approvalMode == originalRun.approvalMode,
                  latestRun.effectiveDeliveryMode == originalRun.effectiveDeliveryMode else {
                store.error = "确认期间任务已变化，请核对后再保存。"
                return
            }
        }
        if let issue = validationIssue(in: current) {
            store.error = issue
            return
        }
        if let routine = originalRoutine {
            guard let edit = timing.editCommand(for: draft) else { return }
            Task {
                guard let result = await store.apply(edit, snapshot: current),
                      result.routines.contains(where: { $0.id == routine.id }), store.routes.last == .editRoutine(routine.id) else { return }
                store.back()
            }
            return
        }
        var c = draft.command(provider: provider, board: current, legacy: store.usesLegacyWorkspace)
        if draft.seed.routine {
            if draft.soloRoutine && draft.selectedMembers(in: board) != draft.selectedMembers(in: current) {
                store.error = "确认期间助手设置已更改，请重新核对执行助手和模型。"
                return
            }
            c.name = timing.name.workspaceTrimmed
            if hasCalendar { c.schedule = timing.schedule }
            if draft.soloRoutine { c.notifyOnResult = timing.notifyOnResult }
            c.intervalMinutes = hasCalendar ? timing.effectiveInterval : timing.interval
            c.nextAt = Int((timing.fire.timeIntervalSince1970 * 1000).rounded())
            c.timeZone = timing.timeZoneID
        }
        let linkedTopic = draft.linkedTopic
        Task {
            guard let result = await store.apply(c, snapshot: current) else { return }
            if draft.soloRoutine, let routine = result.routines.first {
                store.back(replacing: .delegation(routine.id))
                return
            }
            if draft.editing || draft.seed.routine {
                store.back()
                return
            }
            guard let run = result.runs.first else {
                store.back()
                return
            }
            switch launch {
            case .draftOnly:
                store.back(replacing: .task(run.id))
            case .planOnly:
                let planned = await store.apply(WorkspaceCommand(.plan, id: run.id), snapshot: result)
                if planned != nil && linkedTopic != nil {
                    store.back()
                } else {
                    store.back(replacing: .task(run.id))
                }
            case .startNow:
                let started = await store.apply(WorkspaceCommand(.start, id: run.id), snapshot: result)
                if started != nil && linkedTopic != nil {
                    store.back()
                } else {
                    store.back(replacing: .task(run.id))
                }
            }
        }
    }
}

struct WorkspaceTaskBudgetFields: View {
    @Binding var draft: WorkspaceTaskDraft
    let supportsUnlimited: Bool
    var supportsUnlimitedTaskBudget = false
    var supportsRevision = true
    var isDefaults = false
    var embedded = false
    var defaults: WorkspaceBoard.TaskBudget? = nil

    private var sectionTitle: String {
        if isDefaults { return "当前主机 · 所有项目" }
        return draft.seed.routine ? "单次运行预算" : "任务总预算"
    }

    private var costWarning: String? {
        if draft.unlimitedRepairs {
            return draft.allUnlimited
                ? "四项预算均不限，未通过时可能持续返工并产生费用。"
                : "返工不限，仍受其他预算限制，请留意模型费用。"
        }
        if draft.unlimitedRequests || draft.unlimitedTokens || draft.unlimitedSeconds {
            return "取消上限可能增加模型费用。"
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            if !embedded || supportsUnlimitedTaskBudget {
                HStack(spacing: PISpacing.s8) {
                    if !embedded {
                        PISectionHeader(text: sectionTitle)
                    } else if let defaults, !isDefaults {
                        Button("恢复默认", systemImage: "arrow.counterclockwise") {
                            PIHaptics.selection()
                            draft.applyBudget(defaults)
                        }
                        .font(PIFont.captionStrong)
                        .foregroundStyle(PIColor.accent)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minHeight: 38)
                        .accessibilityIdentifier("workspace.task.useDefaults")
                    }
                    Spacer(minLength: 0)
                    if supportsUnlimitedTaskBudget {
                        Button {
                            PIHaptics.selection()
                            draft.allUnlimited.toggle()
                        } label: {
                            Label(draft.allUnlimited ? "恢复上限" : draft.supportsUnlimitedRepairs ? "全部不限" : "三项不限",
                                  systemImage: draft.allUnlimited ? "arrow.uturn.backward" : "infinity")
                                .font(PIFont.metaSmall.weight(.semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .foregroundStyle(PIColor.accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(PIColor.accentSoft, in: Capsule())
                                .frame(minHeight: 38)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PIPressableButtonStyle())
                        .accessibilityIdentifier("workspace.task.toggleAll")
                    }
                }
            }

            if embedded {
                VStack(spacing: 0) {
                    PIRowDivider(leadingInset: 0)
                    budgetRows
                }
            } else {
                PIGroup { budgetRows }
            }

            if let costWarning { PIInlineMessage(kind: .warning, text: costWarning) }
            if supportsUnlimitedTaskBudget && !draft.supportsUnlimitedRepairs {
                PIInlineMessage(kind: .info, text: "更新 PI-adaptor 后可将返工次数设为不限。")
            }
            if !embedded, let defaults, !isDefaults {
                Button("使用默认预算", systemImage: "arrow.counterclockwise") {
                    PIHaptics.selection()
                    draft.applyBudget(defaults)
                }
                .font(PIFont.captionStrong)
                .foregroundStyle(PIColor.accent)
                .frame(minHeight: PIMetrics.minHitTarget)
                .padding(.horizontal, PISpacing.s8)
                .accessibilityIdentifier("workspace.task.useDefaults")
            }
        }
    }

    @ViewBuilder
    private var budgetRows: some View {
        if supportsUnlimitedTaskBudget {
            limitRow("模型请求", unit: "次", value: $draft.requests, unlimited: $draft.unlimitedRequests, key: "Requests")
            limitRow("累计 Token", unit: nil, value: $draft.tokens, unlimited: $draft.unlimitedTokens, key: "Tokens")
            limitRow("执行时长", unit: "秒", value: $draft.seconds, unlimited: $draft.unlimitedSeconds, key: "Seconds")
        } else {
            WorkspaceNumberRow(title: "模型请求上限", unit: "次", value: $draft.requests)
            if supportsUnlimited {
                WorkspaceToggleRow(title: "Token 不限", isOn: $draft.unlimitedTokens)
                    .accessibilityIdentifier("workspace.task.unlimitedTokens")
            }
            if !draft.unlimitedTokens {
                WorkspaceNumberRow(title: "Token 上限", value: $draft.tokens)
                    .accessibilityIdentifier("workspace.task.tokenLimit")
            }
            WorkspaceNumberRow(title: "执行时长", unit: "秒", value: $draft.seconds)
        }
        budgetRow("返工次数", unlimited: $draft.unlimitedRepairs, key: "Repairs",
                  supportsUnlimited: draft.supportsUnlimitedRepairs, showsDivider: false) {
            Text(draft.repairs == 0 ? "关闭" : "\(draft.repairs)次")
                .font(PIFont.captionStrong)
                .monospacedDigit()
                .foregroundStyle(PIColor.accent)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityHidden(true)
            Stepper("返工次数上限", value: $draft.repairs, in: 0...5)
                .labelsHidden()
                .fixedSize()
                .accessibilityValue(draft.repairs == 0 ? "关闭" : "\(draft.repairs) 次")
                .accessibilityIdentifier("workspace.task.repairsLimit")
        }
    }

    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.displayScale) private var displayScale

    private func limitRow(_ title: String, unit: String?, value: Binding<Int>, unlimited: Binding<Bool>, key: String) -> some View {
        budgetRow(title, unlimited: unlimited, key: key) {
            WorkspaceBudgetNumberField(
                title: title,
                unit: unit,
                value: value,
                identifier: "workspace.task." + (key == "Tokens" ? "tokenLimit" : key.lowercased() + "Limit")
            )
        }
    }

    private func budgetRow<Control: View>(_ title: String, unlimited: Binding<Bool>, key: String,
                                          supportsUnlimited: Bool = true, showsDivider: Bool = true,
                                          @ViewBuilder control: @escaping () -> Control) -> some View {
        let stacked = typeSize >= .xLarge
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PISpacing.s8))
            : AnyLayout(HStackLayout(spacing: PISpacing.s8))
        let rowContent = layout {
            Text(title).piRowTitle()
                .lineLimit(stacked ? 2 : 1)
                .fixedSize(horizontal: !stacked, vertical: true)
                .layoutPriority(1)
            HStack(spacing: PISpacing.s8) {
                if !stacked { Spacer(minLength: 0) }
                if !unlimited.wrappedValue { control() }
                if stacked { Spacer(minLength: 0) }
                if supportsUnlimited {
                    Button {
                        PIHaptics.selection()
                        unlimited.wrappedValue.toggle()
                    } label: {
                        Text("不限")
                            .font(PIFont.metaSmall.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(unlimited.wrappedValue ? PIColor.accent : PIColor.text2)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(unlimited.wrappedValue ? PIColor.accentSoft : PIColor.surface2, in: Capsule())
                            .overlay(
                                Capsule().strokeBorder(
                                    unlimited.wrappedValue ? PIColor.accent : PIColor.separator,
                                    lineWidth: 1 / max(displayScale, 1)
                                )
                            )
                            .frame(minHeight: 38)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PIPressableButtonStyle())
                    .accessibilityLabel(title + "不限")
                    .accessibilityValue(unlimited.wrappedValue ? "开" : "关")
                    .accessibilityAddTraits(unlimited.wrappedValue ? .isSelected : [])
                    .accessibilityIdentifier("workspace.task.unlimited" + key)
                }
            }
        }
        return VStack(spacing: 0) {
            rowContent
                .padding(.horizontal, embedded ? 0 : PISpacing.s16)
                .padding(.vertical, PISpacing.s8)
                .frame(minHeight: PIMetrics.listRowMinHeight)
            if showsDivider {
                PIRowDivider(leadingInset: embedded ? 0 : PISpacing.s16, trailingInset: embedded ? 0 : PISpacing.s16)
            }
        }
    }
}

/// 预算数值输入控件：持有本地文本缓冲，退格清空数字时不写入 `-1` 也不闪出错误提示。
private struct WorkspaceBudgetNumberField: View {
    let title: String
    let unit: String?
    @Binding var value: Int
    let identifier: String
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var text: String
    @FocusState private var isFocused: Bool

    init(title: String, unit: String?, value: Binding<Int>, identifier: String) {
        self.title = title
        self.unit = unit
        self._value = value
        self.identifier = identifier
        self._text = State(initialValue: value.wrappedValue < 0 ? "" : String(value.wrappedValue))
    }

    var body: some View {
        HStack(spacing: 4) {
            TextField(title, text: $text)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .font(PIFont.body.monospacedDigit())
                .foregroundStyle(PIColor.text)
                .frame(minWidth: 72, maxWidth: typeSize >= .xLarge ? .infinity : 104, minHeight: 36)
                .padding(.horizontal, PISpacing.s8)
                .piGlassInputSurface(inset: true)
                .focused($isFocused)
                .accessibilityLabel(title + "上限" + (unit ?? ""))
                .accessibilityIdentifier(identifier)
                .onChange(of: text) { _, next in
                    let digits = String(next.filter(\.isNumber).prefix(9))
                    if digits != next {
                        text = digits
                    }
                    if let parsed = Int(digits) {
                        if value != parsed { value = parsed }
                    }
                }
                .onChange(of: isFocused) { _, focused in
                    if !focused, text.isEmpty, value >= 0 {
                        text = String(value)
                    }
                }
                .onChange(of: value) { _, external in
                    let expected = external < 0 ? "" : String(external)
                    if Int(text) != external {
                        text = expected
                    }
                }
            if let unit {
                Text(unit)
                    .piCaption(PIColor.text3)
                    .frame(width: 14, alignment: .leading)
            }
        }
    }
}
