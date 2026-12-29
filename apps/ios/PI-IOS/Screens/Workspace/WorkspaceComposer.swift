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

    var body: some View {
        ForEach(models) { model in
            HStack(spacing: PISpacing.s12) {
                WorkspaceBotIcon(name: model.bot.name, prompt: model.bot.prompt, id: model.id, size: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.bot.name).font(PIFont.listTitle).foregroundStyle(PIColor.text)
                    Text(model.label(providers)).font(PIFont.captionStrong).foregroundStyle(PIColor.text2)
                    Text(model.binding.baseUrl).font(PIFont.metaMono).foregroundStyle(PIColor.text3)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, PISpacing.s16)
            .padding(.vertical, PISpacing.s12)
            PIRowDivider(leadingInset: 58)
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
    // Keep finite entries separate from the wire value. Toggling a limit never discards the entry.
    var requests = 15
    var tokens = 64_000
    var seconds = 900
    var repairs = 2
    var unlimitedRequests = false
    var unlimitedTokens = false
    var unlimitedSeconds = false
    var requestLimit: Int { unlimitedRequests ? 0 : requests }
    var tokenLimit: Int { unlimitedTokens ? 0 : tokens }
    var secondsLimit: Int { unlimitedSeconds ? 0 : seconds }
    var allUnlimited: Bool {
        get { unlimitedRequests && unlimitedTokens && unlimitedSeconds }
        set {
            unlimitedRequests = newValue
            unlimitedTokens = newValue
            unlimitedSeconds = newValue
        }
    }
    var refreshMembers = false
    let previous: WorkspaceBoard.Run?
    let editing: Bool
    let seed: WorkspaceSeed
    private let chiefID: String?
    private let originBotID: String?

    init(seed: WorkspaceSeed, board: WorkspaceBoard, provider: RACPV2Provider?, model: String) {
        let run = board.runs.first { $0.id == seed.runID }
        previous = run
        self.seed = seed
        editing = seed.runID != nil && !seed.routine
        goal = run?.goal ?? seed.goal
        criteria = run?.criteria.joined(separator: "\n") ?? ""
        path = run?.path ?? ""
        let mode = seed.routine ? WorkspaceDispatch.fixed : WorkspaceDispatch(run?.dispatch ?? seed.dispatch)
        dispatch = mode
        chiefID = board.chiefId
        let source = board.topics.first { $0.id == (run?.topicId ?? seed.topicID) }
        let target = run?.botId ?? seed.botID
        originBotID = source?.botId ?? target ?? run?.coordinator
        botID = target ?? (mode == .direct ? run?.coordinator : nil) ?? ""
        let defaultTeam = mode == .fixed ? board.teams.first { $0.members.count >= 3 }?.id : nil
        teamID = run?.teamId ?? seed.teamID ?? defaultTeam ?? ""
        modelID = run?.modelId ?? model
        providerID = run?.providerId ?? provider?.id ?? ""
        parallel = run?.parallel ?? false
        // When a saved task was unlimited, switching back to a finite value starts with the user's default.
        if let defaults = board.taskBudgetDefaults { applyBudget(defaults) }
        if let run {
            applyBudget(requests: run.maxRequests, tokens: run.maxTokens, seconds: run.maxSeconds, repairs: run.maxRepairs)
        }
    }

    mutating func applyBudget(_ budget: WorkspaceBoard.TaskBudget) {
        applyBudget(requests: budget.maxRequests, tokens: budget.maxTokens, seconds: budget.maxSeconds, repairs: budget.maxRepairs)
    }

    private mutating func applyBudget(requests: Int, tokens: Int, seconds: Int, repairs: Int) {
        unlimitedRequests = requests == 0
        unlimitedTokens = tokens == 0
        unlimitedSeconds = seconds == 0
        if !unlimitedRequests { self.requests = requests }
        if !unlimitedTokens { self.tokens = tokens }
        if !unlimitedSeconds { self.seconds = seconds }
        self.repairs = repairs
    }

    var sourceTopic: String? {
        guard !seed.routine, let id = previous?.topicId ?? seed.topicID, !id.isEmpty else { return nil }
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
        let members = selectedMembers(in: board)
        return dispatch == .fixed && !parallel ? Array(members.prefix(3)) : members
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
        dispatch = mode
        if mode == .direct {
            parallel = false
            teamID = sourceTeam ?? ""
            if !candidates(in: board).contains(where: { $0.id == botID }) { botID = "" }
        } else if mode == .fixed && teamID.isEmpty {
            teamID = board.teams.first { $0.members.count >= 3 }?.id ?? ""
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
        return requestLimit != previous.maxRequests || tokenLimit != previous.maxTokens ||
            secondsLimit != previous.maxSeconds || repairs != previous.maxRepairs
    }
    func budgetIssue(board: WorkspaceBoard) -> String? {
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
    func issue(board: WorkspaceBoard, provider: RACPV2Provider?, providers: [RACPV2Provider]? = nil) -> String? {
        if editing {
            guard let previous, let current = board.runs.first(where: { $0.id == previous.id }),
                  !current.terminal, current.taskRevision == previous.taskRevision,
                  current.maxRequests == previous.maxRequests, current.maxTokens == previous.maxTokens,
                  current.maxSeconds == previous.maxSeconds, current.maxRepairs == previous.maxRepairs else {
                return "任务已变化，请返回后重新编辑。"
            }
            func raises(_ old: Int, _ new: Int) -> Bool { old > 0 && (new == 0 || new > old) }
            if current.automatic && current.active &&
                (raises(current.maxRequests, requestLimit) || raises(current.maxTokens, tokenLimit) ||
                 raises(current.maxSeconds, secondsLimit) || repairs > current.maxRepairs) {
                return "委托运行中只能降低预算。请先暂停，再调整上限并确认继续。"
            }
        }
        if !editing || changesConfiguration {
            if dispatch != .fixed && board.chiefId == nil { return "请先更新主机以支持这种指派方式。" }
            let choices = candidates(in: board)
            var members = choices
            if dispatch == .direct {
                members = members.filter { $0.id == botID }
                guard members.count == 1, !parallel else { return "请选择一位执行助手。" }
                if !teamID.isEmpty && linkedTopic == nil && previous?.sourceRunId == nil { return "请重新选择群聊或改为项目内单独指派。" }
            } else if members.count < (parallel ? 4 : 3) {
                return parallel ? "并行起草至少需要四位成员。" : "至少需要三位助手，分别负责撰写、验证和审查。"
            }
            if let linkedTopic {
                guard let topic = board.topics.first(where: { $0.id == linkedTopic }),
                      topic.teamId == teamID,
                      (topic.isPrivate || (topic.coordinator == choices.first?.id && topic.members.count == choices.count)),
                      topic.members.allSatisfy({ known in
                          choices.contains { $0.id == known.id && $0.version == known.version }
                      }) else { return "话题或成员已变更，请从新话题发起任务。" }
            }
            let participants = participatingMembers(in: board)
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
        if goal.workspaceTrimmed.isEmpty || goal.utf16.count > 8192 { return "填写目标，最多 8192 个字符。" }
        if rules.isEmpty || rules.count > 10 || rules.contains(where: { $0.utf16.count > 512 }) || Set(rules).count != rules.count {
            return "填写 1 至 10 条不重复的验收条件，每条不超过 512 个字符。"
        }
        if path.hasPrefix(".") || path.contains("/") || path.contains("\\") || path.utf8.count > 180 || path.utf16.count > 160 {
            return "只能选择项目根目录内的非隐藏文件。"
        }
        return budgetIssue(board: board)
    }
    func command(provider: RACPV2Provider?, board: WorkspaceBoard? = nil) -> WorkspaceCommand {
        var c = WorkspaceCommand(editing ? .edit : seed.routine ? .routine : .draft, id: editing ? previous?.id : nil)
        c.maxRequests = requestLimit; c.maxSeconds = secondsLimit; c.maxTokens = tokenLimit; c.maxRepairs = repairs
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
            c.topicId = linkedTopic
        }
        return c
    }
}

struct WorkspaceComposer: View {
    @EnvironmentObject private var store: WorkspaceStore
    @State private var draft: WorkspaceTaskDraft
    @State private var routineName = ""
    @State private var fire = Date.now.addingTimeInterval(3600)
    @State private var interval = 1440
    @State private var confirming = false
    @State private var confirmingBoard: WorkspaceBoard?

    init(seed: WorkspaceSeed, board: WorkspaceBoard, provider: RACPV2Provider?, model: String) {
        _draft = State(initialValue: WorkspaceTaskDraft(seed: seed, board: board, provider: provider, model: model))
    }

    private var provider: RACPV2Provider? { store.providers.first { $0.id == draft.providerID } }
    private var team: WorkspaceBoard.Team? { store.board?.teams.first { $0.id == draft.teamID } }
    private var title: String { draft.editing ? "编辑任务" : draft.seed.routine ? "新建例行任务" : "新建任务" }

    var body: some View {
        WorkspacePage(spacing: PISpacing.s24) {
            if draft.seed.routine {
                scheduleGroup
            } else if let board = store.board, board.chiefId != nil {
                dispatchGroup(board)
            }

            VStack(alignment: .leading, spacing: PISpacing.s8) {
                PIGroup("目标") {
                    TextField("要交付什么？", text: $draft.goal, axis: .vertical)
                        .font(PIFont.body)
                        .foregroundStyle(PIColor.text)
                        .lineLimit(3...10)
                        .padding(.horizontal, PISpacing.s16)
                        .padding(.vertical, 14)
                        .accessibilityIdentifier("workspace.goal")
                }
                if draft.seed.topicID != nil || !draft.seed.goal.isEmpty {
                    WorkspaceFieldNote(text: "只带入框内文字，不转发其他消息。")
                }
            }

            VStack(alignment: .leading, spacing: PISpacing.s8) {
                PIGroup("验收条件") {
                    TextField("每行一条，支持自动核对前缀或自然语言要求", text: $draft.criteria, axis: .vertical)
                        .font(PIFont.body)
                        .foregroundStyle(PIColor.text)
                        .lineLimit(3...10)
                        .padding(.horizontal, PISpacing.s16)
                        .padding(.vertical, 14)
                        .accessibilityIdentifier("workspace.criteria")
                    PIRowDivider()
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: PISpacing.s8) {
                            syntaxChip("contains:", label: "包含关键词")
                            syntaxChip("excludes:", label: "禁用词")
                            syntaxChip("heading:", label: "标题")
                            syntaxChip("jsonKey:", label: "JSON 字段")
                        }
                        .padding(.horizontal, PISpacing.s16)
                        .padding(.vertical, 10)
                    }
                }
                WorkspaceFieldNote(text: "带前缀的条件由主机自动核对，普通文字需要你最终验收。")
            }

            modelGroup

            VStack(alignment: .leading, spacing: PISpacing.s8) {
                PIGroup("交付文件（可选）") {
                    TextField("留空只生成文稿，例如：guide.md", text: $draft.path)
                        .font(PIFont.metaMono)
                        .foregroundStyle(PIColor.text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(.horizontal, PISpacing.s16)
                        .padding(.vertical, 14)
                }
                WorkspaceFieldNote(text: "仅支持根目录单个文本文件；若文件已存在，确认后另存为 .proposal，不覆盖原件。")
            }

            WorkspaceTaskBudgetFields(draft: $draft, supportsUnlimited: store.board?.supportsUnlimitedTaskTokens == true,
                                      supportsUnlimitedTaskBudget: store.board?.supportsUnlimitedTaskBudget == true,
                                      supportsRevision: store.board?.chiefId != nil,
                                      defaults: draft.previous == nil ? store.board?.taskBudgetDefaults : nil)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let board = store.board {
                submitBar(board)
            }
        }
        .navigationTitle(title)
        .confirmationDialog("更改要求会停止旧尝试", isPresented: $confirming, titleVisibility: .visible) {
            Button("保存更改并重新确认") {
                if let confirmingBoard { save(confirmingBoard) }
            }
        } message: {
            Text("旧审批和结论将失效，已用预算和历史记录保留。")
        }
    }

    private func syntaxChip(_ prefix: String, label: String) -> some View {
        Button {
            PIHaptics.selection()
            if draft.criteria.isEmpty {
                draft.criteria = prefix
            } else if draft.criteria.hasSuffix("\n") {
                draft.criteria += prefix
            } else {
                draft.criteria += "\n" + prefix
            }
        } label: {
            HStack(spacing: 4) {
                Text("+")
                    .font(PIFont.metaSmall.weight(.bold))
                    .foregroundStyle(PIColor.accent)
                Text(prefix)
                    .font(PIFont.metaMono)
                    .foregroundStyle(PIColor.text)
                Text(label)
                    .font(PIFont.metaSmall)
                    .foregroundStyle(PIColor.text3)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .piGlassCapsule(
                isInteractive: true,
                fallback: AnyShapeStyle(PIColor.surface),
                hairline: PIColor.separator
            )
        }
        .buttonStyle(PIPressableButtonStyle())
    }

    private var scheduleGroup: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PIGroup("定时规则 · \(TimeZone.current.identifier)") {
                TextField("例行任务名称", text: $routineName)
                    .font(PIFont.body)
                    .foregroundStyle(PIColor.text)
                    .padding(.horizontal, PISpacing.s16)
                    .padding(.vertical, 14)
                PIRowDivider()
                VStack(spacing: 0) {
                    DatePicker("首次触发", selection: $fire, in: Date.now...Date.now.addingTimeInterval(365 * 86400))
                        .font(PIFont.listTitle)
                        .foregroundStyle(PIColor.text)
                        .padding(.horizontal, PISpacing.s16)
                        .padding(.vertical, 10)
                        .frame(minHeight: PIMetrics.listRowMinHeight)
                    PIRowDivider()
                }
                WorkspacePickerRow(title: "固定间隔", selection: $interval, showsDivider: false) {
                    Text("15 分钟").tag(15)
                    Text("1 小时").tag(60)
                    Text("24 小时").tag(1440)
                    Text("7 天").tag(10080)
                }
            }
            WorkspaceFieldNote(text: "按固定间隔触发，默认只创建待办。有未完成的同一任务时不会重复创建。")
        }
    }

    private func dispatchGroup(_ board: WorkspaceBoard) -> some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PISegmentedControl(
                items: WorkspaceDispatch.allCases.map { PISegmentedItem(value: $0, title: $0.title) },
                selection: Binding(get: { draft.dispatch }, set: { draft.select($0, board: board) })
            )
            PIGroup { recipients(board) }
            switch draft.dispatch {
            case .direct:
                WorkspaceFieldNote(text: "仅由选定助手执行。主机自动核对文本规则，其余条件由你验收。")
            case .chief:
                WorkspaceFieldNote(text: "首席从所选范围安排撰写、独立验证和审查。可先点「只规划」查看分工。")
            case .fixed:
                WorkspaceFieldNote(text: "按团队顺序分工，协调人负责规划和撰写。")
            }
            if draft.sourceTopic != nil && draft.linkedTopic == nil {
                PIInlineMessage(kind: .warning, text: "指派对象已变更。任务将脱离原话题，不读取话题记忆，也不在原话题更新进度。")
            } else if let topic = board.topics.first(where: { $0.id == draft.linkedTopic }) {
                PIStatusPill(text: topic.name, icon: topic.isPrivate ? "person.fill" : "person.3.fill", tone: .neutral)
            }
        }
    }

    @ViewBuilder
    private func recipients(_ board: WorkspaceBoard) -> some View {
        let members = draft.selectedMembers(in: board)
        if draft.dispatch == .direct {
            let choices = draft.candidates(in: board)
            WorkspacePickerRow(title: draft.sourceTeam == nil ? "执行助手" : "群内助手", selection: $draft.botID, showsDivider: !members.isEmpty) {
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
            WorkspacePickerRow(title: draft.dispatch == .chief ? "分工范围" : "团队", selection: $draft.teamID) {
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
                    .padding(.horizontal, PISpacing.s16)
                    .padding(.vertical, PISpacing.s12)
                }
            } else {
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    ForEach(Array(members.enumerated()), id: \.element.id) { index, bot in
                        let kind = WorkspaceRoleKind.forIndex(index)
                        let active = index < 3 || draft.parallel
                        memberRow(bot, title: active ? kind.title : "未参与", tone: kind.tone, active: active)
                    }
                }
                .padding(.horizontal, PISpacing.s16)
                .padding(.vertical, PISpacing.s12)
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
                    Text(bot.name).font(PIFont.captionStrong).foregroundStyle(PIColor.text)
                    Spacer(minLength: PISpacing.s8)
                    PIStatusPill(text: title, tone: active ? tone : .neutral)
                }
                if active {
                    Text(taskModel(for: bot).label(store.providers))
                        .font(PIFont.caption).foregroundStyle(PIColor.text2)
                }
            }
        }
    }

    private var modelGroup: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PIGroup("执行配置") {
                if let board = store.board, draft.seed.routine || board.chiefId == nil {
                    recipients(board)
                    PIRowDivider()
                }
                let members = store.board.map { draft.participatingMembers(in: $0) } ?? []
                let usesService = members.isEmpty || members.contains { $0.providerId?.isEmpty != false }
                let usesModel = members.isEmpty || members.contains { $0.modelId.isEmpty }
                if draft.editing, store.board?.supportsBotModels == true {
                    WorkspaceToggleRow(title: "采用最新成员配置", subtitle: "重新读取助手设置，旧审批将失效。",
                                       isOn: $draft.refreshMembers, showsDivider: true)
                }
                if usesService {
                    WorkspacePickerRow(title: "默认服务", selection: $draft.providerID, showsDivider: usesModel) {
                        if provider == nil { Text("未配置").tag(draft.providerID) }
                        ForEach(store.providers) { Text($0.name).tag($0.id) }
                    }
                    .onChange(of: draft.providerID) { _, _ in
                        draft.modelID = provider?.models.first?.id ?? ""
                    }
                    if usesModel {
                        WorkspacePickerRow(title: "默认模型", selection: $draft.modelID, showsDivider: false) {
                            if provider?.models.contains(where: { $0.id == draft.modelID }) != true {
                                Text("未配置").tag(draft.modelID)
                            }
                            ForEach(provider?.models ?? [], id: \.id) { Text($0.displayName).tag($0.id) }
                        }
                    }
                } else if let lead = members.first {
                    WorkspaceKeyValueRow(title: draft.dispatch == .direct ? "服务地址" : "模型来源",
                                         value: draft.dispatch == .direct ? taskModel(for: lead).binding.baseUrl : "各助手的专用模型",
                                         showsDivider: false)
                }
            }
            if draft.editing {
                WorkspaceFieldNote(text: "只改目标、验收条件或预算会保留原成员及模型。更换执行配置后，将使用最新的助手设置。")
            } else if store.board?.supportsBotModels == true {
                WorkspaceFieldNote(text: "专用模型优先。保存后，成员和模型会随任务一起保留。")
            }
        }
    }

    private func submitBar(_ board: WorkspaceBoard) -> some View {
        let issue = draft.issue(board: board, provider: provider, providers: store.providers)
        let invalidSchedule = draft.seed.routine && (routineName.workspaceTrimmed.isEmpty || routineName.utf16.count > 64 || fire <= .now)
        let canSubmit = issue == nil && !store.blocked && !invalidSchedule && (!draft.editing || draft.changesRequirements || draft.budgetChanged)
        let buttonTitle = draft.editing ? "保存变更" : draft.seed.routine ? "创建定时待办" : "保存草稿，核对后执行"

        return PIBottomActionBar {
            if let issue {
                PIInlineMessage(kind: .warning, text: issue)
            }
            PIPrimaryButton(title: buttonTitle, isEnabled: canSubmit) {
                PIHaptics.medium()
                if draft.editing && draft.changesRequirements {
                    confirmingBoard = board
                    confirming = true
                } else {
                    save(board)
                }
            }
        }
    }

    private func save(_ board: WorkspaceBoard) {
        guard let current = store.board, current.revision == board.revision,
              draft.issue(board: current, provider: provider, providers: store.providers) == nil else {
            store.error = "确认期间任务已变化，请核对后再保存。"
            return
        }
        var c = draft.command(provider: provider, board: current)
        if draft.seed.routine {
            c.name = routineName.workspaceTrimmed
            c.intervalMinutes = interval
            c.nextAt = Int(fire.timeIntervalSince1970 * 1000)
            c.timeZone = TimeZone.current.identifier
        }
        Task {
            guard let result = await store.apply(c, snapshot: board) else { return }
            if draft.editing || draft.seed.routine { store.back() }
            else if let run = result.runs.first { store.back(replacing: .task(run.id)) }
        }
    }
}

struct WorkspaceTaskBudgetFields: View {
    @Binding var draft: WorkspaceTaskDraft
    let supportsUnlimited: Bool
    var supportsUnlimitedTaskBudget = false
    var supportsRevision = true
    var isDefaults = false
    var defaults: WorkspaceBoard.TaskBudget? = nil

    private var sectionTitle: String {
        if isDefaults { return "默认任务预算" }
        return draft.seed.routine ? "每次运行的预算" : "任务总预算"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            HStack(spacing: PISpacing.s8) {
                PISectionHeader(text: sectionTitle)
                Spacer(minLength: 0)
                if supportsUnlimitedTaskBudget {
                    Button {
                        PIHaptics.selection()
                        draft.allUnlimited.toggle()
                    } label: {
                        Label(draft.allUnlimited ? "恢复上限" : "全部不限",
                              systemImage: draft.allUnlimited ? "arrow.uturn.backward" : "infinity")
                            .font(PIFont.captionStrong)
                            .foregroundStyle(PIColor.accent)
                            .padding(.horizontal, PISpacing.s12)
                            .padding(.vertical, 7)
                            .background(PIColor.accentSoft, in: Capsule())
                            .frame(minHeight: PIMetrics.minHitTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PIPressableButtonStyle())
                    .accessibilityHint("同时调整请求次数、累计 Token 和执行时长，保留返工上限。")
                    .accessibilityIdentifier("workspace.task.toggleAll")
                }
            }
            PIGroup {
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
                VStack(spacing: 0) {
                    Stepper(value: $draft.repairs, in: 0...5) {
                        HStack(spacing: PISpacing.s8) {
                            Text("返工上限")
                                .font(PIFont.listTitle)
                                .foregroundStyle(PIColor.text)
                            Text("\(draft.repairs) 次")
                                .font(PIFont.captionStrong)
                                .monospacedDigit()
                                .foregroundStyle(PIColor.accent)
                        }
                    }
                    .padding(.horizontal, PISpacing.s16)
                    .padding(.vertical, 10)
                    .frame(minHeight: PIMetrics.listRowMinHeight)
                }
            }
            if draft.unlimitedRequests || draft.unlimitedTokens || draft.unlimitedSeconds {
                PIInlineMessage(kind: .warning, text: draft.allUnlimited
                    ? "请求次数、累计 Token 和执行时长均不限，可能持续产生模型费用。返工上限和模型自身限制仍有效。"
                    : "取消部分上限可能增加模型费用。其他预算和模型自身限制仍有效。")
            }
            if let defaults, !isDefaults {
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
            if isDefaults {
                WorkspaceFieldNote(text: "用于新建任务和例行计划。已有任务和计划保留各自的预算。")
            } else {
                WorkspaceFieldNote(text: supportsRevision
                    ? "预算包含规划、撰写、复验和失败尝试。自动返工和手动退回共用返工次数。"
                    : "预算包含规划、撰写、复验和失败尝试。")
            }
        }
    }

    @Environment(\.dynamicTypeSize) private var typeSize

    private func limitRow(_ title: String, unit: String?, value: Binding<Int>, unlimited: Binding<Bool>, key: String) -> some View {
        let stacked = typeSize >= .xxLarge
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PISpacing.s8))
            : AnyLayout(HStackLayout(spacing: PISpacing.s8))
        return VStack(spacing: 0) {
            layout {
                Text(title)
                    .font(PIFont.listTitle)
                    .foregroundStyle(PIColor.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                HStack(spacing: PISpacing.s8) {
                    Spacer(minLength: 0)
                    if !unlimited.wrappedValue {
                        // Empty or malformed text stays invalid instead of accidentally encoding unlimited.
                        TextField(title, text: Binding(
                            get: { value.wrappedValue < 0 ? "" : String(value.wrappedValue) },
                            set: { value.wrappedValue = Int($0) ?? -1 }
                        ))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .font(PIFont.body.monospacedDigit())
                        .foregroundStyle(PIColor.text)
                        .frame(minWidth: 65, maxWidth: stacked ? .infinity : 94, minHeight: 32)
                        .padding(.horizontal, PISpacing.s8)
                        .piGlassInputSurface(
                            cornerRadius: PIRadius.control,
                            fallback: AnyShapeStyle(PIColor.surface2)
                        )
                        .accessibilityLabel(title + "上限" + (unit ?? ""))
                        .accessibilityIdentifier("workspace.task." + (key == "Tokens" ? "tokenLimit" : key.lowercased() + "Limit"))
                        if let unit { Text(unit).font(PIFont.caption).foregroundStyle(PIColor.text2) }
                    }
                    Toggle("不限", isOn: unlimited)
                        .fixedSize()
                        .font(PIFont.captionStrong)
                        .foregroundStyle(unlimited.wrappedValue ? PIColor.accent : PIColor.text2)
                        .tint(PIColor.accent)
                        .accessibilityLabel(title + "不限")
                        .accessibilityIdentifier("workspace.task.unlimited" + key)
                }
            }
            .padding(.horizontal, PISpacing.s16)
            .padding(.vertical, PISpacing.s12)
            .frame(minHeight: PIMetrics.listRowMinHeight)
            PIRowDivider()
        }
    }
}
