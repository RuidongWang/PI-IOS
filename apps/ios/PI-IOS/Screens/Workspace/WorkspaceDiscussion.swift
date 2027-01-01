import SwiftUI
import PIiOSCore

struct WorkspaceNewTopic: View {
    @Environment(WorkspaceStore.self) private var store
    @State private var title = ""
    @State private var selection: String
    @State private var freeDiscussion = false
    let group: Bool

    init(bot: String?, team: String?) {
        group = team != nil
        _selection = State(initialValue: team ?? bot ?? "")
    }

    private var canCreate: Bool {
        !selection.isEmpty && title.utf16.count <= 80 && !store.blocked
    }

    private func createTopic() {
        let name = group ? store.board?.teams.first { $0.id == selection }?.name : store.botName(selection)
        var c = WorkspaceCommand(.topic)
        c.name = title.workspaceTrimmed.isEmpty ? name : title.workspaceTrimmed
        if group { c.teamId = selection } else { c.botId = selection }
        Task {
            guard let topic = await store.apply(c)?.topics.first else { return }
            if group && freeDiscussion { store.setFreeDiscussion(true, for: topic) }
            store.back(replacing: .topic(topic.id))
        }
    }

    var body: some View {
        let teams = store.board?.teams ?? []
        let bots = store.board?.bots ?? []
        let leader = store.board?.chiefId == nil ? "协调人" : "群首席"
        WorkspacePage {
            PIFormField(label: "话题名称") {
                TextField(group ? "可选，默认使用团队名称" : "可选，默认使用助手名称", text: $title)
                    .accessibilityLabel("话题名称")
            }

            VStack(alignment: .leading, spacing: PISpacing.s8) {
                PIGroup(group ? "选择团队" : "选择助手") {
                    if group {
                        if teams.isEmpty {
                            PIListRow(title: "还没有团队", subtitle: "先在角色与团队中组建团队", isReadOnly: true, showsDivider: false)
                        } else {
                            ForEach(Array(teams.enumerated()), id: \.element.id) { index, team in
                                selectionRow(
                                    team.id,
                                    name: team.name,
                                    detail: "\(leader) \(store.botName(team.coordinator)) · \(team.members.count) 人",
                                    avatar: .team,
                                    showsDivider: index < teams.count - 1
                                )
                            }
                        }
                    } else {
                        if bots.isEmpty {
                            PIListRow(title: "还没有助手", subtitle: "先在角色与团队中创建助手", isReadOnly: true, showsDivider: false)
                        } else {
                            ForEach(Array(bots.enumerated()), id: \.element.id) { index, bot in
                                selectionRow(
                                    bot.id,
                                    name: bot.name,
                                    detail: bot.prompt,
                                    avatar: .bot(name: bot.name, prompt: bot.prompt, id: bot.id),
                                    showsDivider: index < bots.count - 1
                                )
                            }
                        }
                    }
                }
            }

            PIGroup {
                if group && store.supportsFreeDiscussion && !teams.isEmpty {
                    PIPickerRow(
                        title: "回复方式",
                        selection: $freeDiscussion,
                        displayValue: freeDiscussion ? "自由讨论" : "群首席回复",
                        identifier: "workspace.newTopic.replyMode"
                    ) {
                        Text("群首席回复").tag(false)
                        Text("自由讨论").tag(true)
                    }
                }
                PIListRow(
                    title: "管理角色与团队",
                    icon: "person.3",
                    iconTint: PIColor.accent,
                    showsChevron: true,
                    showsDivider: false
                ) {
                    store.open(.library)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            PIBottomActionBar {
                PIPrimaryButton(title: group ? "开始群聊" : "开始私聊", isEnabled: canCreate) {
                    PIHaptics.light()
                    createTopic()
                }
            }
        }
        .navigationTitle(group ? "新建群聊" : "新建私聊")
    }

    private func selectionRow(
        _ id: String,
        name: String,
        detail: String,
        avatar: WorkspaceAvatar.Style,
        showsDivider: Bool
    ) -> some View {
        let isSelected = selection == id
        return VStack(spacing: 0) {
            Button {
                PIHaptics.selection()
                selection = id
            } label: {
                HStack(alignment: .center, spacing: PISpacing.s12) {
                    WorkspaceAvatar(style: avatar, size: 36)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(name).piRowTitle()
                            .lineLimit(1)
                        Text(detail).piCaption()
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: PISpacing.s8)
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(PIColor.accent)
                            .accessibilityHidden(true)
                    }
                }
                .piRowInsets()
                .frame(minHeight: 58)
                .contentShape(Rectangle())
            }
            .buttonStyle(PIPressableButtonStyle())
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            if showsDivider {
                PIRowDivider(leadingInset: 64)
            }
        }
    }
}

extension WorkspaceBoard.Topic {
    /// Carry only the user's question and the explicitly selected idea into an editable draft.
    func discussionTaskSeed(idea: WorkspaceBoard.Message) -> WorkspaceSeed? {
        guard !isPrivate, idea.author != "user", let round = idea.discussionId,
              messages.contains(idea),
              let question = messages.last(where: { $0.id == round && $0.author == "user" && $0.discussionId == round }) else { return nil }
        return taskSeed(goal: question.text + "\n\n选中的观点（供参考）\n" + idea.text, dispatch: "chief")
    }

    var chairName: String { members.first { $0.id == coordinator }?.name ?? "群首席" }

    var discussionActivity: String {
        guard let activity = discussion, activity.mode != "chair",
              let selected = members.first(where: { $0.id == activity.botId }) else {
            return "群首席 \(chairName) 正在判断…"
        }
        if activity.mode == "opinion" { return "群首席正在征询意见…" }
        let action = activity.mode == "operate" ? "处理" : "查证"
        return selected.id == coordinator ? "群首席 \(chairName) 正在\(action)…" : "群首席请\(selected.name)\(action)"
    }

    func replyTarget(for message: WorkspaceBoard.Message) -> String? {
        guard let id = message.replyTo, let reply = messages.last(where: { $0.id == id }),
              reply.author != "user", reply.discussionId == message.discussionId else { return nil }
        return members.first(where: { $0.id == reply.author })?.name
    }

    /// 旧版私聊转团队仅复制选中的文字。新模式保留原话题，用于展示进度。
    func taskSeed(goal: String, dispatch: String? = nil, botID: String? = nil) -> WorkspaceSeed {
        WorkspaceSeed(
            teamID: isPrivate ? nil : teamId,
            topicID: isPrivate && dispatch == nil ? nil : id,
            goal: goal.workspaceTrimmed,
            botID: dispatch == nil ? nil : (isPrivate ? botId : botID),
            dispatch: dispatch
        )
    }
}

/// Adjacent steps share their task's header and actions. Chat messages and other
/// tasks split the stream without copying any tool output into model chat history.
struct DiscussionRunSegment: Identifiable {
    let id: String
    let run: WorkspaceBoard.Run
    let includesHeader: Bool
    let previousStep: WorkspaceBoard.Step?
    var steps: [WorkspaceBoard.Step] = []
    var actors: [WorkspaceLiveActor] = []
    var includesFooter = false
}

enum DiscussionEntry: Identifiable {
    case message(WorkspaceBoard.Message)
    case chat(WorkspaceLiveActor)
    case task(DiscussionRunSegment)

    var id: String {
        switch self {
        case .message(let message): "message-" + message.id
        case .chat(let actor): "message-" + actor.stepId
        case .task(let segment): "run-" + segment.id
        }
    }

    static func timeline(messages: [WorkspaceBoard.Message], runs: [WorkspaceBoard.Run],
                         actors: [WorkspaceLiveActor]) -> [DiscussionEntry] {
        enum Item {
            case message(WorkspaceBoard.Message)
            case chat(WorkspaceLiveActor)
            case run(WorkspaceBoard.Run, step: WorkspaceBoard.Step?, actor: WorkspaceLiveActor?)
        }
        var items = messages.map { (time: $0.at, item: Item.message($0)) }
        let live = Dictionary(grouping: actors, by: \.runId)
        for actor in live[""] ?? [] { items.append((actor.startedAt, .chat(actor))) }
        for run in runs {
            items.append((run.createdAt, .run(run, step: nil, actor: nil)))
            for step in run.steps { items.append((max(run.createdAt, step.at), .run(run, step: step, actor: nil))) }
            for actor in live[run.id] ?? [] { items.append((max(run.createdAt, actor.startedAt), .run(run, step: nil, actor: actor))) }
        }
        items.sort { $0.time < $1.time }
        var entries: [DiscussionEntry] = []
        var previous: [String: WorkspaceBoard.Step] = [:]
        var lastIndex: [String: Int] = [:]
        var segment: DiscussionRunSegment?
        func flush() {
            guard let pending = segment else { return }
            lastIndex[pending.run.id] = entries.count
            entries.append(.task(pending))
            segment = nil
        }
        for (_, item) in items {
            switch item {
            case .message(let message):
                flush()
                entries.append(.message(message))
            case .chat(let actor):
                flush()
                entries.append(.chat(actor))
            case .run(let run, let step, let actor):
                if segment?.run.id != run.id {
                    flush()
                    let first = step?.id ?? actor?.stepId
                    segment = DiscussionRunSegment(id: first.map { run.id + "-" + $0 } ?? run.id,
                                                   run: run, includesHeader: first == nil, previousStep: previous[run.id])
                }
                if let step {
                    segment?.steps.append(step)
                    previous[run.id] = step
                }
                if let actor { segment?.actors.append(actor) }
            }
        }
        flush()
        for index in lastIndex.values {
            if case .task(var last) = entries[index] {
                last.includesFooter = true
                entries[index] = .task(last)
            }
        }
        return entries
    }
}

private struct OptimisticUserMessage: Identifiable, Equatable {
    enum Phase: Equatable {
        case sending
        case waiting
    }

    let id: String
    let text: String
    let sentAt: Date
    var phase: Phase = .sending
}

/// 非观察草稿桥：工具栏菜单与任务派发按需读取当前输入和收起键盘，
/// 避免打字时触发 `WorkspaceDiscussion` 和消息列表重绘。
@MainActor
private final class WorkspaceDiscussionDraftHolder {
    var text = ""
    var dismissKeyboard: (() -> Void)?
}

private struct DiscussionRunTarget: Identifiable {
    let snapshot: WorkspaceBoard
    let run: WorkspaceBoard.Run
    var id: String { "\(run.id)-\(run.digest)-\(run.taskRevision)" }
}

/// Follow growing replies only while the reader stays near the end of the conversation.
private struct DiscussionScrollTracking: ViewModifier {
    @Binding var followsLatest: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { _, phase, context in
                if phase == .interacting || phase == .decelerating { followsLatest = false }
                if phase == .idle {
                    let geometry = context.geometry
                    followsLatest = geometry.contentSize.height - geometry.visibleRect.maxY < 48
                }
            }
        } else {
            content
        }
    }
}

struct WorkspaceDiscussion: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(\.displayScale) private var displayScale
    let id: String
    @State private var mention = ""
    @State private var hasUnsentText = false
    @State private var draftHolder = WorkspaceDiscussionDraftHolder()
    @State private var optimisticMessage: OptimisticUserMessage?
    @State private var showingModels = false
    @State private var editingBotID: String?
    @State private var pendingDelete: PIDestructiveRequest?
    @State private var diffTarget: WorkspaceBoard.Run?
    @State private var acceptTarget: DiscussionRunTarget?
    @State private var revisionTarget: DiscussionRunTarget?
    @State private var revisionNote = ""
    @State private var followsLatest = true
    @State private var earlierResults: [WorkspaceBoard.Message] = []
    @State private var loadingResults = false

    private var supportsDispatch: Bool { store.board?.chiefId != nil }
    private var leader: String { supportsDispatch ? "群首席" : "协调人" }

    var body: some View {
        if let board = store.board, let topic = board.topics.first(where: { $0.id == id }) {
            let runs = board.runs.filter { $0.topicId == id }.map { store.effectiveRun($0) }
            let actors = runs.flatMap { store.liveActors(forRun: $0.id) } + store.liveChatActors(forTopic: topic.id)
            // A settled solo routine already has a real chat reply. Keep the run in
            // task history without displaying its draft/steps a second time.
            let messages = visibleMessages(topic)
            let delivered = Set(messages.compactMap(\.routineRunId))
            let entries = DiscussionEntry.timeline(messages: messages, runs: runs.filter { !delivered.contains($0.id) }, actors: actors)
            let orderedRuns = runs.sorted { $0.createdAt < $1.createdAt }
            let stickyRun = orderedRuns.last(where: \.active) ?? orderedRuns.last(where: { $0.status == "approval" })
            let topicApprovals = store.approvals(forTopic: topic.id)
            VStack(spacing: 0) {
                if let stickyRun {
                    WorkspaceStickyRelayBar(
                        run: stickyRun,
                        liveActors: store.liveActors(forRun: stickyRun.id),
                        isBlocked: store.blocked,
                        onPause: {
                            Task { await store.apply(.init(.pause, id: stickyRun.id)) }
                        },
                        onOpenDetail: {
                            store.open(.task(stickyRun.id))
                        }
                    )
                }
                messageList(board: board, topic: topic, entries: entries, approvals: topicApprovals)
                if !topicApprovals.isEmpty {
                    approvalBar(topicApprovals, board: board, topic: topic)
                }
                WorkspaceDiscussionComposer(
                    id: id,
                    topic: topic,
                    supportsDispatch: supportsDispatch,
                    leader: leader,
                    mention: $mention,
                    showingModels: $showingModels,
                    optimisticMessage: $optimisticMessage,
                    draftHolder: draftHolder,
                    onHasUnsentTextChanged: { next in
                        if hasUnsentText != next { hasUnsentText = next }
                    },
                    onCompose: compose
                )
            }
            .piPageBackground()
            .navigationTitle(topic.name)
            .onChange(of: topic.archivedResultCount) { _, _ in earlierResults = [] }
            .toolbar { discussionToolbar(board, topic: topic, runs: runs) }
            .onChange(of: store.awaitingReceipt) { _, awaiting in
                if !awaiting, optimisticMessage?.phase == .waiting {
                    optimisticMessage = nil
                }
            }
            .onChange(of: topic.messages.count) { _, _ in
                if let optimistic = optimisticMessage,
                   topic.messages.last(where: { $0.author == "user" })?.text == optimistic.text {
                    optimisticMessage = nil
                }
            }
            .sheet(isPresented: $showingModels, onDismiss: {
                guard let editingBotID else { return }
                self.editingBotID = nil
                if store.board?.bots.contains(where: { $0.id == editingBotID }) == true {
                    store.open(.bot(editingBotID))
                }
            }) {
                discussionSettingsSheet(topic)
            }
            .sheet(item: $diffTarget) { run in
                WorkspaceDiffSheet(
                    changedFiles: run.changedFiles ?? [],
                    diff: run.deliveryDiff ?? ""
                )
            }
            .sheet(item: $revisionTarget) { target in
                WorkspaceRevisionSheet(task: target.run, revisionNote: $revisionNote) {
                    revisionTarget = nil
                }
            }
            .confirmationDialog(
                "核对验收操作",
                isPresented: Binding(get: { acceptTarget != nil }, set: { if !$0 { acceptTarget = nil } }),
                titleVisibility: .visible,
                presenting: acceptTarget
            ) { target in
                ForEach(WorkspaceAcceptCopy.choices(for: target.run, legacy: store.usesLegacyWorkspace), id: \.title) { choice in
                    Button(choice.title) {
                        var command = WorkspaceCommand(.accept, id: target.run.id)
                        command.digest = target.run.digest
                        command.applyMode = choice.applyMode
                        Task { await store.apply(command, snapshot: target.snapshot) }
                    }
                }
            } message: { target in
                Text(WorkspaceAcceptCopy.message(for: target.run, legacy: store.usesLegacyWorkspace))
            }
        } else {
            WorkspacePage {
                PIEmptyState(title: "讨论已移除", icon: "bubble.left")
                    .padding(.top, PISpacing.s32)
            }
        }
    }

    private func approvalBar(
        _ approvals: [WorkspaceBoard.PendingApproval],
        board: WorkspaceBoard,
        topic: WorkspaceBoard.Topic
    ) -> some View {
        let membersByID = Dictionary((topic.members + board.bots).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return Group {
            if approvals.count == 1, let approval = approvals.first {
                WorkspaceToolApprovalCard(
                    approval: approval,
                    bot: membersByID[approval.botId],
                    isSubmitting: store.approvingIDs.contains(approval.approvalId)
                ) { decision in
                    Task { await store.respondToApproval(approval, decision: decision) }
                }
                .padding(.horizontal, PIMetrics.pageMargin)
                .padding(.top, PISpacing.s8)
            } else {
                ScrollView {
                    VStack(spacing: PISpacing.s8) {
                        ForEach(approvals) { approval in
                            WorkspaceToolApprovalCard(
                                approval: approval,
                                bot: membersByID[approval.botId],
                                isSubmitting: store.approvingIDs.contains(approval.approvalId)
                            ) { decision in
                                Task { await store.respondToApproval(approval, decision: decision) }
                            }
                        }
                    }
                    .padding(.horizontal, PIMetrics.pageMargin)
                    .padding(.vertical, PISpacing.s8)
                }
                .frame(maxHeight: 280)
            }
        }
        .overlay(alignment: .top) {
            Rectangle()
                .fill(PIColor.separator)
                .frame(height: 1 / max(displayScale, 1))
        }
    }

    private func visibleMessages(_ topic: WorkspaceBoard.Topic) -> [WorkspaceBoard.Message] {
        var messages = earlierResults + topic.messages
        if let saved = store.archivedResult, saved.run.topicId == topic.id,
           !messages.contains(where: { $0.id == saved.message.id }) { messages.append(saved.message) }
        return messages
    }

    private func messageList(
        board: WorkspaceBoard,
        topic: WorkspaceBoard.Topic,
        entries: [DiscussionEntry],
        approvals: [WorkspaceBoard.PendingApproval]
    ) -> some View {
        let providerNames = Dictionary(store.providers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let membersByID = Dictionary(topic.members.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let liveChatActors = store.liveChatActors(forTopic: topic.id)
        let activeOptimistic: OptimisticUserMessage? = {
            guard let optimistic = optimisticMessage else { return nil }
            let threshold = Int(optimistic.sentAt.timeIntervalSince1970 * 1000) - 5_000
            let mirrored = topic.messages.last(where: { $0.author == "user" })
            return mirrored?.text == optimistic.text && (mirrored?.at ?? 0) >= threshold ? nil : optimistic
        }()

        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: PISpacing.s16) {
                    let remaining = (topic.archivedResultCount ?? 0) - earlierResults.count
                    if remaining > 0 {
                        PISecondaryButton(title: loadingResults ? "正在加载…" : "加载更早结果（剩余 \(remaining) 条）", isEnabled: !loadingResults) {
                            loadingResults = true
                            followsLatest = false
                            Task {
                                defer { loadingResults = false }
                                guard let page = await store.earlierResults(topic: topic, before: remaining) else { return }
                                earlierResults.insert(contentsOf: page, at: 0)
                                if let first = page.first { proxy.scrollTo("message-" + first.id, anchor: .top) }
                            }
                        }
                    }
                    if entries.isEmpty && activeOptimistic == nil && liveChatActors.isEmpty {
                        PIEmptyState(
                            title: topic.isPrivate ? "开始私聊" : "一起讨论",
                            detail: discussionHint(topic),
                            icon: topic.isPrivate ? "person.fill" : "person.3.fill"
                        )
                        .padding(.top, PISpacing.s24)
                    }
                    ForEach(entries) { entry in
                        switch entry {
                        case .message(let message):
                            let mine = message.author == "user"
                            let bot = mine ? nil : membersByID[message.author]
                            let modelDescription: String? = {
                                guard !mine, let providerID = message.providerId, let modelID = message.modelId else { return nil }
                                let service = providerNames[providerID] ?? providerID
                                return WorkspaceTaskModel.description(provider: service, model: modelID, thinking: message.thinking)
                            }()
                            DiscussionMessageBubble(
                                message: message,
                                botName: mine ? "我" : (bot?.name ?? "助手"),
                                botPrompt: bot?.prompt ?? "",
                                botID: bot?.id ?? message.author,
                                isCoordinator: !mine && !topic.isPrivate && message.author == topic.coordinator,
                                leader: leader,
                                modelDescription: modelDescription,
                                supportsDispatch: supportsDispatch,
                                chiefId: board.chiefId,
                                topic: topic,
                                onCompose: compose,
                                onShare: { store.open(.share(message.text, id)) },
                                onSaveMemory: { store.open(.memory(nil, message.text, id)) }
                            )
                            .equatable()
                        case .chat(let actor):
                            WorkspaceChatStreamingBubble(
                                actor: actor,
                                bot: membersByID[actor.botId] ?? board.bots.first { $0.id == actor.botId },
                                providers: store.providers
                            )
                        case .task(let segment):
                            let run = segment.run
                            WorkspaceRunBubbleStream(
                                run: run,
                                liveActors: segment.actors,
                                pendingApprovals: approvals,
                                segment: segment,
                                board: board,
                                providers: store.providers,
                                inDiscussion: true,
                                isActionDisabled: run.status == "approval" ? !store.readyForAcceptance(run) : store.blocked,
                                onOpenDetail: { store.open(.task(run.id)) },
                                onStart: {
                                    Task { await store.apply(.init(.start, id: run.id), snapshot: board) }
                                },
                                onPause: {
                                    Task { await store.apply(.init(.pause, id: run.id), snapshot: board) }
                                },
                                onResume: {
                                    Task { await store.apply(.init(.resume, id: run.id), snapshot: board) }
                                },
                                onAccept: {
                                    acceptTarget = DiscussionRunTarget(snapshot: board, run: run)
                                },
                                onRevise: {
                                    revisionTarget = DiscussionRunTarget(snapshot: board, run: run)
                                },
                                onEdit: {
                                    store.open(.compose(.init(runID: run.id)))
                                },
                                onShowDiff: {
                                    diffTarget = run
                                }
                            )
                        }
                    }
                    if let optimistic = activeOptimistic {
                        let statusLabel = store.awaitingReceipt
                            ? "等待回执…"
                            : (optimistic.phase == .sending ? "正在发送…" : "等待回复…")
                        HStack(spacing: 0) {
                            Spacer(minLength: 48)
                            VStack(alignment: .trailing, spacing: PISpacing.s4) {
                                HStack(spacing: 6) {
                                    Text("我").piCaptionStrong()
                                    ProgressView().controlSize(.mini)
                                    Text(statusLabel)
                                        .font(PIFont.metaSmall)
                                        .foregroundStyle(PIColor.text3)
                                }
                                Text(optimistic.text).piBody()
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 10)
                                    .background(
                                        PIColor.accentSoft,
                                        in: RoundedRectangle(cornerRadius: PIRadius.card, style: .continuous)
                                    )
                            }
                        }
                        .accessibilityIdentifier("workspace.discussion.optimisticMessage")
                    }
                    if topic.pending != nil && topic.pendingDiscussionID == nil && liveChatActors.isEmpty {
                        HStack(spacing: PISpacing.s8) {
                            ProgressView().controlSize(.small)
                            Text("正在回复…").piCaptionStrong()
                        }
                        .piRowInsets(vertical: 10)
                        .piGlassCapsule()
                    }
                    if let error = topic.error {
                        PIInlineMessage(kind: .warning, text: error)
                    } else if topic.pending == nil, let last = topic.messages.last, last.discussionId != nil {
                        if topic.discussionStopped == true {
                            Text("讨论已停止").piCaption().frame(maxWidth: .infinity)
                        } else if last.author == "user" {
                            Text("暂时没有新观点").piCaption().frame(maxWidth: .infinity)
                                .accessibilityIdentifier("workspace.discussion.quiet")
                        }
                    }
                    if topic.isBotDesignChat(in: board) {
                        WorkspaceBotDesignPanel(board: board, topic: topic, hasUnsentText: hasUnsentText) { automatic in
                            requestDesign(topic, board: board, automatic: automatic)
                        }
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, PIMetrics.pageMargin)
                .padding(.top, PISpacing.s12)
                .padding(.bottom, PISpacing.s16)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
                    if followsLatest { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }
            .modifier(DiscussionScrollTracking(followsLatest: $followsLatest))
            .task(id: store.focusedResultMessageID) {
                guard let target = store.focusedResultMessageID, visibleMessages(topic).contains(where: { $0.id == target }) else { return }
                followsLatest = topic.messages.last?.id == target
                await Task.yield()
                guard !Task.isCancelled, store.focusedResultMessageID == target else { return }
                proxy.scrollTo("message-" + target, anchor: .top)
                store.focusedResultMessageID = nil
            }
            .defaultScrollAnchor(entries.isEmpty && activeOptimistic == nil && liveChatActors.isEmpty ? .top : .bottom)
            .onChange(of: approvals.map(\.approvalId)) { _, _ in
                if followsLatest { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: activeOptimistic?.id) { _, next in
                guard next != nil else { return }
                followsLatest = true
                proxy.scrollTo("bottom", anchor: .bottom)
            }
            .onChange(of: board.botDesign?.status) { _, _ in
                if topic.isBotDesignChat(in: board), board.botDesign?.topicId == id {
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .piDismissKeyboardOnTap()
        }
        .refreshable { await store.refresh(models: true) }
    }

    @ToolbarContentBuilder
    private func discussionToolbar(_ board: WorkspaceBoard, topic: WorkspaceBoard.Topic, runs: [WorkspaceBoard.Run]) -> some ToolbarContent {
        if !runs.isEmpty {
            ToolbarItem(placement: .topBarTrailing) {
                taskHistory(runs)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                if !store.usesFreeDiscussion(topic), board.supportsBotModels == true, let bot = respondingBot(topic), board.bots.contains(where: { $0.id == bot.id }) {
                    Button("配置「\(bot.name)」的模型", systemImage: "cpu") { store.open(.bot(bot.id)) }
                }
                Button(store.board?.reviewSettings == nil ? "模型与成员" : "讨论设置", systemImage: "slider.horizontal.3") {
                    showingModels = true
                }
                if store.supportsSoloRoutines && topic.isPrivate {
                    Button("新建例行任务", systemImage: "calendar.badge.plus") {
                        draftHolder.dismissKeyboard?()
                        store.open(.compose(.init(topicID: topic.id, goal: draftHolder.text.workspaceTrimmed,
                                                  routine: true, botID: topic.botId, dispatch: "direct")))
                    }
                    .accessibilityIdentifier("workspace.topic.newSoloRoutine")
                    ForEach(board.routines.filter { $0.plan.isSolo && $0.plan.topicId == topic.id }) { routine in
                        Button("管理 · \(routine.name)", systemImage: "calendar") { store.open(.delegation(routine.id)) }
                    }
                }
                if topic.canDesignBot(in: board), board.botDesign?.status != "ready" {
                    Button("先预览再创建", systemImage: "person.crop.rectangle") {
                        requestDesign(topic, board: board, automatic: false)
                    }
                    .disabled(!store.canSend(to: topic.members.first))
                }
                WorkspaceDiscussionTaskActions(
                    topic: topic,
                    supportsDispatch: supportsDispatch,
                    chiefId: board.chiefId,
                    goalProvider: { draftHolder.text },
                    onCompose: compose
                )
                Button("记忆管理", systemImage: "bookmark") { store.open(.memories) }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(PIColor.text)
                    .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("讨论选项")
        }
    }

    private func requestDesign(_ topic: WorkspaceBoard.Topic, board: WorkspaceBoard, automatic: Bool) {
        guard store.canSend(to: topic.members.first), var command = topic.botDesignCommand(in: board, automatic: automatic) else { return }
        draftHolder.dismissKeyboard?()
        store.configure(&command, for: topic.members.first)
        Task { await store.apply(command, snapshot: board) }
    }

    private func discussionHint(_ topic: WorkspaceBoard.Topic) -> String {
        guard supportsDispatch else { return "只讨论，不执行工具。回复会参考最近 12 条消息和已启用的相关记忆。" }
        if let board = store.board, topic.isBotDesignChat(in: board) {
            return "跟首席聊聊你需要怎样的助手。聊好后可根据对话一键创建，也可以先预览。"
        }
        if topic.isPrivate {
            return topic.botId == store.board?.chiefId
                ? "发送消息与首席讨论，点「首席分工」核对任务后再由首席安排助手。"
                : "发送消息与助手讨论，点「单独指派」核对目标和验收条件后再执行。"
        }
        if store.supportsFreeDiscussion && !topic.discussionMembers.isEmpty {
            return store.usesFreeDiscussion(topic)
                ? "群首席根据你的要求邀请合适的成员，有新想法才发言。"
                : "点「@群首席」切换自由讨论或指定成员。需要执行时点「派任务」。"
        }
        return topic.members.count >= 2
            ? "@ 可指定回复成员。点「派任务」让群首席分工、验证和审查，也可单独指派。"
            : "@ 可指定回复成员。点「派任务」可单独指派，首席分工需要至少两位成员。"
    }

    private func taskHistory(_ runs: [WorkspaceBoard.Run]) -> some View {
        let pending = runs.filter { $0.status == "approval" }.count
        return Menu {
            ForEach(runs.sorted { ($0.status == "approval") && $1.status != "approval" }) { run in
                Button("\(run.stateTitle) · \(run.goal.prefix(40))", systemImage: run.statusIcon) {
                    store.open(.task(run.id))
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "checklist")
                Text(pending > 0 ? "\(pending) 待验收" : "\(runs.count)")
                    .font(PIFont.captionStrong)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .foregroundStyle(pending > 0 ? PIColor.warning : PIColor.accent)
            .frame(minHeight: PIMetrics.minHitTarget)
        }
        .accessibilityLabel("话题任务 \(runs.count) 项，\(pending) 项待验收")
    }

    private func discussionSettingsSheet(_ topic: WorkspaceBoard.Topic) -> some View {
        NavigationStack {
            WorkspacePage {
                membersGroup(topic)
                if store.supportsFreeDiscussion && !topic.discussionMembers.isEmpty {
                    Text("群首席按职责邀请可用成员，核对结果后决定继续、结束或追问。首席和受邀成员的模型会收到本群近期消息，未发言也可能产生用量。")
                        .piCaption(PIColor.text2)
                }
                WorkspaceModelPickerGroup(title: "默认对话模型")

                if let board = store.board, store.supportsTools {
                    let hostDefault = board.taskBudgetDefaults?.effectiveChatReadOnlyTools ?? true
                    let currentTag = topic.readOnlyTools == nil ? 0 : (topic.readOnlyTools == true ? 1 : 2)
                    let toolDisplay = currentTag == 0
                        ? "跟随默认（\(hostDefault ? "开" : "关")）"
                        : (currentTag == 1 ? "本话题开启" : "本话题关闭")
                    PIGroup("讨论工具权限") {
                        PIPickerRow(
                            title: "只读代码工具",
                            selection: Binding(
                                get: { currentTag },
                                set: { nextTag in
                                    guard nextTag != currentTag, let latestBoard = store.board else { return }
                                    var command = WorkspaceCommand(.topicSettings)
                                    command.topicId = topic.id
                                    switch nextTag {
                                    case 1: command.readOnlyTools = true
                                    case 2: command.readOnlyTools = false
                                    default: command.clearReadOnlyTools = true
                                    }
                                    Task { await store.apply(command, snapshot: latestBoard) }
                                }
                            ),
                            displayValue: toolDisplay,
                            showsDivider: false,
                            identifier: "workspace.discussion.readOnlyTools"
                        ) {
                            Text("跟随主机默认（当前：\(hostDefault ? "开启" : "关闭")）").tag(0)
                            Text("本话题开启").tag(1)
                            Text("本话题关闭").tag(2)
                        }
                        .disabled(store.blocked || topic.pendingDiscussionID != nil)
                    }
                }

                if let board = store.board, board.reviewSettings != nil {
                    if topic.isPrivate, let bot = board.bots.first(where: { $0.id == topic.botId }) {
                        WorkspaceReviewSwitches(target: .bot(bot))
                    } else if !topic.isPrivate, let team = board.teams.first(where: { $0.id == topic.teamId }) {
                        WorkspaceReviewSwitches(target: .team(team))
                    }
                    if let error = store.error {
                        PIInlineMessage(kind: .warning, text: error)
                    }
                }

                let hasRoutine = store.board?.routines.contains { $0.plan.isSolo && $0.plan.topicId == topic.id } == true
                if hasRoutine {
                    PIInlineMessage(kind: .info, text: "此私聊用于接收例行任务结果。删除私聊前，请先删除关联的例行任务。")
                }
                let deleteDisabledReason: String? = {
                    if hasRoutine { return "请先删除关联的单人例行任务" }
                    if topic.pending != nil { return "正在回复或讨论中，请等待或停止后再删除" }
                    return nil
                }()
                PIGroup {
                    PIDangerRow(
                        title: "删除讨论",
                        isEnabled: !hasRoutine && topic.pending == nil && !store.blocked,
                        disabledReason: deleteDisabledReason
                    ) {
                        pendingDelete = PIDestructiveRequest(
                            id: "workspace.topic.delete",
                            title: "删除「\(topic.name)」？",
                            consequence: "将同时删除此讨论与对应记忆，无法恢复。"
                        )
                    }
                }
                .piDestructiveConfirmation(request: $pendingDelete) { _ in
                    Task {
                        showingModels = false
                        if await store.remove(id, from: "topic") { store.back() }
                    }
                }
            }
            .piDetailNavBar("讨论设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showingModels = false }
                }
            }
        }
    }

    private func membersGroup(_ topic: WorkspaceBoard.Topic) -> some View {
        let supportsModels = store.board?.supportsBotModels == true
        return PIGroup("当前成员 · \(topic.members.count)") {
            ForEach(topic.members) { bot in
                let isCoordinator = bot.id == topic.coordinator && !topic.isPrivate
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: PISpacing.s8) {
                        Text(bot.prompt).piBody()
                            .textSelection(.enabled)
                        if supportsModels, store.board?.bots.contains(where: { $0.id == bot.id }) == true {
                            Button("配置助手模型", systemImage: "cpu") {
                                editingBotID = bot.id
                                showingModels = false
                            }
                            .font(PIFont.captionStrong)
                            .foregroundStyle(PIColor.accent)
                            .frame(minHeight: PIMetrics.minHitTarget)
                            .accessibilityLabel("配置「\(bot.name)」的模型")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, PISpacing.s8)
                } label: {
                    HStack(spacing: PISpacing.s12) {
                        WorkspaceBotIcon(name: bot.name, prompt: bot.prompt, id: bot.id, size: 36)
                        VStack(alignment: .leading, spacing: PISpacing.s4) {
                            HStack(spacing: PISpacing.s8) {
                                Text(bot.name).piRowTitle()
                                    .lineLimit(1)
                                if isCoordinator { PIStatusPill(text: leader, tone: .accent) }
                            }
                            if supportsModels {
                                let model = store.chatModel(bot)
                                Text(model.issue(in: store.providers) ?? model.label(store.providers)).piCaption()
                                    .lineLimit(2)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else if !bot.modelId.isEmpty {
                                Text(bot.modelId).piCaption()
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                .piRowInsets()
                if bot.id != topic.members.last?.id { PIRowDivider(leadingInset: 64) }
            }
        }
    }

    private func compose(_ seed: WorkspaceSeed) {
        draftHolder.dismissKeyboard?()
        store.open(.compose(seed))
    }

    private func respondingBot(_ topic: WorkspaceBoard.Topic) -> WorkspaceBoard.Bot? {
        topic.members.first { $0.id == (mention.isEmpty ? topic.coordinator : mention) }
    }
}

private struct WorkspaceDiscussionTaskActions: View {
    let topic: WorkspaceBoard.Topic
    let supportsDispatch: Bool
    let chiefId: String?
    let goalProvider: () -> String
    let onCompose: (WorkspaceSeed) -> Void

    var body: some View {
        if supportsDispatch {
            if topic.isPrivate {
                if topic.botId == chiefId {
                    Button("首席分工", systemImage: "person.3") {
                        onCompose(topic.taskSeed(goal: goalProvider(), dispatch: "chief"))
                    }
                }
                Button("单独指派", systemImage: "person") {
                    onCompose(topic.taskSeed(goal: goalProvider(), dispatch: "direct"))
                }
            } else {
                if topic.members.count >= 2 {
                    Button("首席分工", systemImage: "person.3") {
                        onCompose(topic.taskSeed(goal: goalProvider(), dispatch: "chief"))
                    }
                }
                Menu("单独指派", systemImage: "person") {
                    ForEach(topic.members) { bot in
                        let glyph = WorkspaceBotGlyph.resolve(name: bot.name, prompt: bot.prompt, id: bot.id)
                        Button(bot.name, systemImage: glyph.symbol) {
                            onCompose(topic.taskSeed(goal: goalProvider(), dispatch: "direct", botID: bot.id))
                        }
                    }
                }
            }
        }
        if !supportsDispatch || topic.isPrivate || topic.members.count >= 2 {
            Button(supportsDispatch ? "团队固定分工" : "转为团队任务", systemImage: "checklist") {
                onCompose(topic.taskSeed(goal: goalProvider()))
            }
        }
    }
}

private struct DiscussionMessageBubble: View, Equatable {
    @Environment(WorkspaceStore.self) private var store
    let message: WorkspaceBoard.Message
    let botName: String
    let botPrompt: String
    let botID: String
    let isCoordinator: Bool
    let leader: String
    let modelDescription: String?
    let supportsDispatch: Bool
    let chiefId: String?
    let topic: WorkspaceBoard.Topic
    let onCompose: (WorkspaceSeed) -> Void
    let onShare: () -> Void
    let onSaveMemory: () -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message
            && lhs.botName == rhs.botName
            && lhs.botPrompt == rhs.botPrompt
            && lhs.botID == rhs.botID
            && lhs.isCoordinator == rhs.isCoordinator
            && lhs.leader == rhs.leader
            && lhs.modelDescription == rhs.modelDescription
            && lhs.supportsDispatch == rhs.supportsDispatch
            && lhs.chiefId == rhs.chiefId
            && lhs.topic.id == rhs.topic.id
            && lhs.topic.isPrivate == rhs.topic.isPrivate
            && lhs.topic.botId == rhs.topic.botId
            && lhs.topic.teamId == rhs.topic.teamId
            && lhs.topic.members == rhs.topic.members
    }

    var body: some View {
        let mine = message.author == "user"
        let timestamp = Date(timeIntervalSince1970: Double(message.at) / 1000)
        let replyTarget = topic.replyTarget(for: message)

        return HStack(spacing: 0) {
            if mine { Spacer(minLength: 48) }
            VStack(alignment: mine ? .trailing : .leading, spacing: PISpacing.s4) {
                VStack(alignment: mine ? .trailing : .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        if !mine {
                            WorkspaceBotIcon(
                                name: botName,
                                prompt: botPrompt,
                                id: botID,
                                overrideTone: isCoordinator ? .accent : nil,
                                size: 24
                            )
                        }
                        Text(botName).piCaptionStrong()
                            .lineLimit(1)
                        if mine, message.discussionId != nil {
                            Text("自由讨论").piCaption()
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        if isCoordinator {
                            Text(leader).piCaptionStrong(PIColor.accent)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        if !mine { Spacer(minLength: PISpacing.s4) }
                        if message.tokens > 0 {
                            Text("\(PIFormat.compactTokens(message.tokens)) Token")
                                .font(PIFont.metaSmall)
                                .monospacedDigit()
                                .foregroundStyle(PIColor.text3)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        Text(timestamp, style: .time)
                            .font(PIFont.metaSmall)
                            .monospacedDigit()
                            .foregroundStyle(PIColor.text3)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        if !mine {
                            Menu {
                                actionsMenu
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(PIColor.text3)
                                    .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                                    .contentShape(Rectangle())
                            }
                            .padding(.vertical, -10)
                            .padding(.trailing, -10)
                            .accessibilityLabel("消息操作")
                            .accessibilityIdentifier("workspace.discussion.actions." + message.id)
                        }
                    }
                    if let replyTarget {
                        Text("回复 " + replyTarget)
                            .font(PIFont.metaSmall)
                            .foregroundStyle(PIColor.text3)
                            .lineLimit(1)
                            .padding(.leading, mine ? 0 : 30)
                    }
                }

                if isCoordinator, let outcome = message.outcome {
                    Text(outcome == "met" ? "符合要求" : outcome == "needsInput" ? "需要你确认" : "仍有缺口")
                        .piCaptionStrong(outcome == "met" ? PIColor.text2 : PIColor.warning)
                        .accessibilityIdentifier("workspace.discussion.assessment")
                }
                if let tools = message.tools, !tools.isEmpty {
                    WorkspaceStepToolsCard(tools: tools)
                }
                if let name = message.routineName, let runID = message.routineRunId {
                    Button {
                        Task {
                            if store.board?.runs.contains(where: { $0.id == runID }) != true {
                                guard await store.loadArchivedResult(runID) else { store.error = "任务记录已移除。"; return }
                            }
                            store.open(.task(runID))
                        }
                    } label: {
                        HStack(spacing: PISpacing.s8) {
                            PIStatusPill(text: message.routineFailed == true ? "执行失败" : (message.manualRoutine == true ? "手动执行" : "例行任务"),
                                         icon: message.manualRoutine == true ? "play.circle" : "calendar",
                                         tone: message.routineFailed == true ? .warning : .accent)
                                .fixedSize(horizontal: true, vertical: false)
                            Text(name).piCaptionStrong(PIColor.text2).lineLimit(1)
                            Image(systemName: "chevron.right").font(PIFont.metaSmall).foregroundStyle(PIColor.text3)
                        }.frame(minHeight: PIMetrics.minHitTarget)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("workspace.routine.result.\(runID)")
                }
                Group {
                    if mine {
                        Text(message.text).piBody()
                            .textSelection(.enabled)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(
                                PIColor.accentSoft,
                                in: RoundedRectangle(cornerRadius: PIRadius.card, style: .continuous)
                            )
                    } else {
                        PIMarkdownView(text: message.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .contextMenu {
                    actionsMenu
                }

                if !mine, let modelDescription {
                    Text(modelDescription)
                        .font(PIFont.metaSmall)
                        .foregroundStyle(PIColor.text3)
                        .lineLimit(1)
                        .textSelection(.enabled)
                }
            }
        }
    }

    @ViewBuilder
    private var actionsMenu: some View {
        if let seed = topic.discussionTaskSeed(idea: message) {
            Button("转为任务", systemImage: "checklist") { onCompose(seed) }
                .accessibilityHint("带入问题和选中的观点，核对后再执行")
                .accessibilityIdentifier("workspace.discussion.toTask")
        }
        WorkspaceDiscussionTaskActions(
            topic: topic,
            supportsDispatch: supportsDispatch,
            chiefId: chiefId,
            goalProvider: { message.text },
            onCompose: onCompose
        )
        Button("复制文本", systemImage: "doc.on.doc") {
            UIPasteboard.general.string = message.text
            PIHaptics.light()
        }
        Button("带到群聊", systemImage: "arrowshape.turn.up.right", action: onShare)
        Button("保存为记忆", systemImage: "bookmark", action: onSaveMemory)
    }
}

/// 独立输入栏子视图：持有文本输入与焦点状态，避免每次按键触发讨论列表重排。
private struct WorkspaceDiscussionComposer: View {
    @Environment(WorkspaceStore.self) private var store
    let id: String
    let topic: WorkspaceBoard.Topic
    let supportsDispatch: Bool
    let leader: String
    @Binding var mention: String
    @Binding var showingModels: Bool
    @Binding var optimisticMessage: OptimisticUserMessage?
    let draftHolder: WorkspaceDiscussionDraftHolder
    let onHasUnsentTextChanged: (Bool) -> Void
    let onCompose: (WorkspaceSeed) -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    @State private var requestedTools: WorkspaceToolPolicy?
    private var tools: WorkspaceToolPolicy {
        if let activeTools = topic.discussion?.toolPolicy, activeRound != nil { return activeTools }
        return store.discussionToolsAvailable(topic) ? (requestedTools ?? .readOnly) : .none
    }
    private var discussing: Bool { store.usesFreeDiscussion(topic) }
    private var activeRound: String? { store.supportsFreeDiscussion ? topic.pendingDiscussionID : nil }
    private var respondingBot: WorkspaceBoard.Bot? {
        topic.members.first { $0.id == (mention.isEmpty ? topic.coordinator : mention) }
    }

    var body: some View {
        let designing = store.board?.botDesign?.topicId == topic.id && store.board?.botDesign?.status == "pending"
        let actor = respondingBot
        let issue = actor.flatMap { store.chatModel($0).issue(in: store.providers) }
        let needsDefault = discussing && topic.members.contains { ($0.providerId ?? "").isEmpty } && !store.canSend
        let canSendNow = !store.blocked && actor != nil && !needsDefault && issue == nil && !designing && topic.pending == nil &&
            !text.workspaceTrimmed.isEmpty && text.utf16.count <= 8192
        let (modelTitle, fullModelTitle) = actor.map(store.chatModelLabels) ?? ("选择模型", "选择模型")

        VStack(alignment: .leading, spacing: PISpacing.s8) {
            if activeRound != nil {
                HStack(spacing: PISpacing.s8) {
                    ProgressView().controlSize(.mini)
                    Text(topic.discussionActivity)
                        .piCaptionStrong()
                        .lineLimit(1)
                        .layoutPriority(1)
                    if let focus = topic.discussion?.focus, topic.discussion?.mode != "opinion" {
                        Text(focus).piCaption().lineLimit(1)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("workspace.discussion.progress")
            } else if text.utf16.count > 8192 {
                PIInlineMessage(kind: .warning, text: "消息不能超过 8192 个字符")
            } else if let issue {
                PIInlineMessage(kind: .warning, text: issue)
            } else if needsDefault && !store.blocked {
                PIInlineMessage(kind: .warning, text: "请先在成员设置中选择默认模型。")
            } else if discussing {
                Text(tools == .coding ? "群首席 \(topic.chairName) 主持，命令和修改逐次确认" : "群首席 \(topic.chairName) 主持，有新观点才发言")
                    .piCaption(PIColor.text2)
                    .accessibilityIdentifier("workspace.discussion.hint")
            }

            PIComposerContainer(showsShadow: true, horizontalPadding: 5, verticalPadding: 4) {
                HStack(alignment: .bottom, spacing: PISpacing.s8) {
                    TextField(placeholder, text: $text, axis: .vertical)
                        .lineLimit(1...6)
                        .textFieldStyle(.plain)
                        .font(PIFont.body)
                        .foregroundStyle(PIColor.text)
                        .padding(.leading, PISpacing.s12)
                        .padding(.vertical, 10)
                        .frame(minHeight: PIMetrics.minHitTarget)
                        .focused($focused)
                        .accessibilityIdentifier("workspace.discussion.message")

                    if let activeRound {
                        Button { stopDiscussion(activeRound) } label: {
                            actionIcon("stop.fill", enabled: !store.blocked)
                        }
                        .buttonStyle(PIPressableButtonStyle())
                        .disabled(store.blocked)
                        .accessibilityLabel("停止本轮讨论")
                        .accessibilityHint("保留已有消息，已执行的操作不会撤销")
                        .accessibilityIdentifier("workspace.discussion.stop")
                    } else {
                        Button(action: send) {
                            actionIcon("arrow.up", enabled: canSendNow)
                        }
                        .buttonStyle(PIPressableButtonStyle())
                        .disabled(!canSendNow)
                        .accessibilityLabel(discussing ? "发起自由讨论" : "发送")
                        .accessibilityIdentifier("workspace.discussion.send")
                    }
                }
            }

            HStack(spacing: PISpacing.s8) {
                if supportsDispatch { taskButton }
                if !topic.isPrivate { replyMenu }
                Spacer(minLength: 0)
                if discussing || activeRound != nil {
                    discussionToolsMenu
                } else {
                    PIComposerModelChip(
                        title: modelTitle,
                        leadingIcon: "slider.horizontal.3",
                        usesGlassCapsule: true,
                        accessibilityLabelText: "回复模型，" + fullModelTitle,
                        identifier: "workspace.discussion.model"
                    ) { showingModels = true }
                }
            }
        }
        .padding(.horizontal, PIMetrics.pageMargin)
        .padding(.top, PISpacing.s8)
        .padding(.bottom, PISpacing.s8)
        .onAppear {
            draftHolder.dismissKeyboard = { focused = false }
        }
        .onChange(of: text) { _, newValue in
            draftHolder.text = newValue
            onHasUnsentTextChanged(!newValue.workspaceTrimmed.isEmpty)
        }
    }

    private var discussionToolsMenu: some View {
        let label = tools == .coding ? "逐次确认" : tools == .readOnly ? "仅读取" : "仅讨论"
        return Menu {
            Picker("本次讨论权限", selection: Binding(get: { tools }, set: { requestedTools = $0 })) {
                Text("仅讨论").tag(WorkspaceToolPolicy.none)
                if store.discussionToolsAvailable(topic) {
                    Text("只读查证").tag(WorkspaceToolPolicy.readOnly)
                    Text("命令与修改 · 逐次确认").tag(WorkspaceToolPolicy.coding)
                }
            }
            .disabled(activeRound != nil)
            Button("成员模型与设置", systemImage: "slider.horizontal.3") { showingModels = true }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "slider.horizontal.3").font(.caption2)
                Text(label).font(PIFont.captionStrong).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .foregroundStyle(tools == .coding ? PIColor.warning : PIColor.text2)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .piGlassCapsule(isInteractive: true)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minHeight: PIMetrics.minHitTarget)
        }
        .accessibilityLabel("本次讨论权限")
        .accessibilityValue(label)
        .accessibilityIdentifier("workspace.discussion.tools")
    }

    private var placeholder: String {
        if topic.isPrivate { return "发送消息…" }
        if activeRound != nil { return "可先写下追问…" }
        if discussing { return "想和大家讨论什么？" }
        return "向 \(mention.isEmpty ? leader : respondingBot?.name ?? leader) 提问…"
    }

    private func actionIcon(_ icon: String, enabled: Bool) -> some View {
        Image(systemName: icon)
            .font(.subheadline.weight(.bold))
            .foregroundStyle(enabled ? PIColor.onAccent : PIColor.text3)
            .frame(width: 36, height: 36)
            .background(enabled ? PIColor.accent : PIColor.surface3, in: Circle())
            .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
            .contentShape(Rectangle())
    }

    private enum ReplyChoice: Hashable { case leader, discussion, member(String) }

    private var replyChoice: Binding<ReplyChoice> {
        Binding(get: {
            discussing ? .discussion : (mention.isEmpty ? .leader : .member(mention))
        }, set: { choice in
            PIHaptics.selection()
            if case .member(let id) = choice { mention = id } else { mention = "" }
            requestedTools = nil
            store.setFreeDiscussion(choice == .discussion, for: topic)
        })
    }

    private var replyMenu: some View {
        let label = discussing || activeRound != nil ? "自由讨论" : "@" + (mention.isEmpty ? leader : respondingBot?.name ?? leader)
        let highlighted = discussing || !mention.isEmpty
        return Menu {
            Picker("回复方式", selection: replyChoice) {
                Text("\(leader)回复").tag(ReplyChoice.leader)
                if !topic.discussionMembers.isEmpty && store.supportsFreeDiscussion {
                    Text("自由讨论").tag(ReplyChoice.discussion)
                }
                ForEach(topic.members) { Text("@" + $0.name).tag(ReplyChoice.member($0.id)) }
            }
            if !topic.discussionMembers.isEmpty && !store.supportsFreeDiscussion {
                Text("更新主机后可用自由讨论")
            }
        } label: {
            HStack(spacing: 4) {
                Text(label)
                    .font(PIFont.captionStrong)
                    .lineLimit(1)
                    .foregroundStyle(highlighted ? PIColor.accent : PIColor.text2)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(PIColor.text3)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .piGlassCapsule(isInteractive: true, accented: highlighted)
            .frame(minHeight: PIMetrics.minHitTarget)
        }
        .disabled(activeRound != nil)
        .accessibilityLabel("指定回复成员")
        .accessibilityValue(label)
        .accessibilityIdentifier("workspace.discussion.mode")
    }

    private func stopDiscussion(_ round: String) {
        guard let snapshot = store.board else { return }
        PIHaptics.light()
        var command = WorkspaceCommand(.stopDiscussion, id: round)
        command.topicId = id
        Task { await store.apply(command, snapshot: snapshot) }
    }

    private func send() {
        let sent = text
        let trimmed = sent.workspaceTrimmed
        guard let snapshot = store.board, !trimmed.isEmpty else { return }
        let command: WorkspaceCommand
        if discussing {
            guard let round = store.discussionCommand(topic, text: trimmed, tools: tools) else { return }
            command = round
            if tools == .coding { requestedTools = nil }
        } else {
            guard let actor = respondingBot else { return }
            var reply = WorkspaceCommand(.send)
            reply.topicId = id
            reply.botId = actor.id
            reply.text = trimmed
            store.configure(&reply, for: actor)
            command = reply
        }
        PIHaptics.light()
        text = ""
        optimisticMessage = OptimisticUserMessage(id: command.key, text: trimmed, sentAt: Date(), phase: .sending)
        Task {
            let result = await store.apply(command, snapshot: snapshot)
            guard optimisticMessage?.id == command.key else { return }
            if let result {
                let mirrored = result.topics.first(where: { $0.id == id })?.messages.last(where: { $0.author == "user" })
                if mirrored?.text == trimmed { optimisticMessage = nil } else { optimisticMessage?.phase = .waiting }
            } else if store.awaitingReceipt {
                optimisticMessage?.phase = .waiting
            } else {
                optimisticMessage = nil
                if text.workspaceTrimmed.isEmpty { text = sent }
            }
        }
    }

    private var taskButton: some View {
        let chief = topic.botId == store.board?.chiefId
        let title = topic.isPrivate ? (chief ? "首席分工" : "单独指派") : "派任务"
        let label = Label(title, systemImage: "checklist")
            .labelStyle(.titleAndIcon)
            .font(PIFont.captionStrong)
            .foregroundStyle(discussing ? PIColor.text2 : PIColor.accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .piGlassCapsule(isInteractive: true, accented: !discussing)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minHeight: PIMetrics.minHitTarget)
        return Group {
            if topic.isPrivate {
                Button {
                    onCompose(topic.taskSeed(goal: text, dispatch: chief ? "chief" : "direct"))
                } label: { label }
                .buttonStyle(PIPressableButtonStyle())
            } else {
                Menu {
                    WorkspaceDiscussionTaskActions(
                        topic: topic,
                        supportsDispatch: supportsDispatch,
                        chiefId: store.board?.chiefId,
                        goalProvider: { text },
                        onCompose: onCompose
                    )
                } label: { label }
            }
        }
        .accessibilityIdentifier("workspace.discussion.assign")
        .accessibilityHint("带入当前输入，核对后再执行")
    }
}

struct WorkspaceForward: View {
    @Environment(WorkspaceStore.self) private var store
    @State private var text: String
    @State private var target = ""
    @State private var localModel = WorkspaceLocalModelSelection()
    let source: String

    init(text: String, source: String) {
        _text = State(initialValue: text)
        self.source = source
    }

    var body: some View {
        let groups = (store.board?.topics ?? []).filter { !$0.isPrivate && $0.id != source }
        let destination = groups.first { $0.id == target }
        let responder = destination?.members.first { $0.id == destination?.coordinator }
        let responderModel = responder.map { localModel.chatModel(for: $0, in: store.providers) }
        let canSendResponder = responder != nil && !store.blocked && responderModel?.issue(in: store.providers) == nil
        let canForward = !text.workspaceTrimmed.isEmpty && text.utf16.count <= 8192 && canSendResponder &&
            destination?.pending == nil

        WorkspacePage {
            PIGroup("目标群聊") {
                PIPickerRow(
                    title: "发送到",
                    selection: $target,
                    displayValue: destination?.name ?? "请选择群聊",
                    showsDivider: true
                ) {
                    Text("请选择群聊").tag("")
                    ForEach(groups) { Text($0.name).tag($0.id) }
                }
                PIListRow(
                    title: "新建群聊",
                    icon: "plus.circle.fill",
                    iconTint: PIColor.accent,
                    showsChevron: true,
                    showsDivider: false
                ) {
                    store.open(.newTopic(nil, ""))
                }
            }

            VStack(alignment: .leading, spacing: PISpacing.s8) {
                PIFormField(label: "确认公开范围") {
                    TextField("要分享的文字", text: $text, axis: .vertical)
                        .lineLimit(5...14)
                }
                PIInlineMessage(
                    kind: .info,
                    text: "只发送框内文字，不附带原讨论、其他消息或私有记忆。由目标群的\(store.board?.chiefId == nil ? "协调人" : "首席")回复。"
                )
            }

            if let responder, responder.providerId?.isEmpty == false, let responderModel {
                PIGroup("群首席的专用模型") {
                    WorkspaceTaskModelRows(
                        models: [responderModel],
                        providers: store.providers,
                        showsTrailingDivider: false
                    )
                }
                if let issue = responderModel.issue(in: store.providers) {
                    PIInlineMessage(kind: .warning, text: issue)
                }
            } else {
                WorkspaceModelPickerGroup(
                    title: "模型服务",
                    providerID: $localModel.providerID,
                    modelID: $localModel.modelID
                )
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            PIBottomActionBar {
                PIPrimaryButton(title: "确认发送到群聊", isEnabled: canForward) {
                    guard let snapshot = store.board, let responder else { return }
                    var c = WorkspaceCommand(.send)
                    c.topicId = target
                    c.text = text.workspaceTrimmed
                    localModel.configure(&c, for: responder, providers: store.providers)
                    Task { if await store.apply(c, snapshot: snapshot) != nil { store.back(replacing: .topic(target)) } }
                }
            }
        }
        .navigationTitle("带到群聊")
        .onAppear {
            localModel.syncInitial(providerID: store.providerID, modelID: store.modelID, providers: store.providers)
        }
        .onChange(of: store.providers) { _, next in
            localModel.syncInitial(providerID: store.providerID, modelID: store.modelID, providers: next)
        }
        .onChange(of: store.providerID) { _, nextProviderID in
            if !localModel.initialized {
                localModel.syncInitial(providerID: nextProviderID, modelID: store.modelID, providers: store.providers)
            }
        }
    }
}
