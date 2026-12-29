import SwiftUI
import PIiOSCore

struct WorkspaceNewTopic: View {
    @EnvironmentObject private var store: WorkspaceStore
    @State private var title = ""
    @State private var selection: String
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
        Task { if let topic = await store.apply(c)?.topics.first { store.back(replacing: .topic(topic.id)) } }
    }

    var body: some View {
        let teams = store.board?.teams ?? []
        let bots = store.board?.bots ?? []
        let leader = store.board?.chiefId == nil ? "协调人" : "群首席"
        WorkspacePage(spacing: PISpacing.s24) {
            PIGroup("话题名称") {
                TextField("可选，留空自动使用成员名称", text: $title)
                    .font(PIFont.body)
                    .foregroundStyle(PIColor.text)
                    .padding(.horizontal, PISpacing.s16)
                    .padding(.vertical, 14)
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
                WorkspaceFieldNote(
                    text: group
                        ? "成员配置在创建时固定。消息默认由\(leader)回答，也可随时 @ 指定成员。"
                        : "私聊拥有独立上下文，不会自动出现在群聊中。"
                )
            }

            PIGroup {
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
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("创建", action: createTopic).disabled(!canCreate)
            }
        }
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
                        Text(name)
                            .font(PIFont.listTitle)
                            .foregroundStyle(PIColor.text)
                            .lineLimit(1)
                        Text(detail)
                            .font(PIFont.caption)
                            .foregroundStyle(PIColor.text2)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: PISpacing.s8)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 19))
                        .foregroundStyle(isSelected ? PIColor.accent : PIColor.text3.opacity(0.6))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, isSelected ? 12 : PISpacing.s16)
                .padding(.vertical, isSelected ? 10 : PISpacing.s12)
                .frame(minHeight: 58)
                .background(
                    isSelected ? PIColor.accentSoft : Color.clear,
                    in: RoundedRectangle(cornerRadius: PIRadius.innerHighlight, style: .continuous)
                )
                .padding(.horizontal, isSelected ? 4 : 0)
                .padding(.vertical, isSelected ? 4 : 0)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            if showsDivider {
                PIRowDivider(leadingInset: 64)
            }
        }
    }
}

extension WorkspaceBoard.Topic {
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

/// 任务卡片与聊天消息共用一条时间线，更新任务时保持原位置，不写入模型的聊天历史。
private enum DiscussionEntry: Identifiable {
    case message(WorkspaceBoard.Message)
    case task(WorkspaceBoard.Run)

    var id: String {
        switch self {
        case .message(let message): "message-" + message.id
        case .task(let run): "run-" + run.id
        }
    }

    var timestamp: Int {
        switch self {
        case .message(let message): message.at
        case .task(let run): run.createdAt
        }
    }
}

struct WorkspaceDiscussion: View {
    @EnvironmentObject private var store: WorkspaceStore
    let id: String
    @State private var text = ""
    @State private var mention = ""
    @State private var showingModels = false
    @State private var editingBotID: String?
    @State private var confirmDelete = false
    @FocusState private var focused: Bool

    private var supportsDispatch: Bool { store.board?.chiefId != nil }
    private var leader: String { supportsDispatch ? "群首席" : "协调人" }

    var body: some View {
        if let board = store.board, let topic = board.topics.first(where: { $0.id == id }) {
            let runs = board.runs.filter { $0.topicId == id }
            let entries = (topic.messages.map(DiscussionEntry.message) + runs.map(DiscussionEntry.task))
                .sorted { $0.timestamp < $1.timestamp }
            VStack(spacing: 0) {
                messageList(board: board, topic: topic, entries: entries)
                input(topic)
            }
            .piPageBackground()
            .navigationTitle(topic.name)
            .toolbar { discussionToolbar(board, topic: topic, runs: runs) }
            .sheet(isPresented: $showingModels, onDismiss: {
                guard let editingBotID else { return }
                self.editingBotID = nil
                if store.board?.bots.contains(where: { $0.id == editingBotID }) == true {
                    store.open(.bot(editingBotID))
                }
            }) {
                discussionSettingsSheet(topic)
            }
        } else {
            WorkspacePage {
                PIEmptyState(title: "讨论已移除", icon: "bubble.left")
                    .padding(.top, PISpacing.s32)
            }
        }
    }

    private func messageList(board: WorkspaceBoard, topic: WorkspaceBoard.Topic, entries: [DiscussionEntry]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: PISpacing.s16) {
                    if entries.isEmpty {
                        VStack(spacing: PISpacing.s12) {
                            PIEmptyState(
                                title: topic.isPrivate ? "开始私聊" : "一起讨论",
                                icon: topic.isPrivate ? "person.fill" : "person.3.fill"
                            )
                            WorkspaceFieldNote(text: discussionHint(topic))
                        }
                        .padding(.top, PISpacing.s24)
                    }
                    ForEach(entries) { entry in
                        switch entry {
                        case .message(let message): bubble(message, topic: topic)
                        case .task(let run): DiscussionTaskCard(run: run)
                        }
                    }
                    if topic.pending != nil {
                        HStack(spacing: PISpacing.s8) {
                            ProgressView().controlSize(.small)
                            Text("正在回复…")
                                .font(PIFont.captionStrong)
                                .foregroundStyle(PIColor.text2)
                        }
                        .padding(.horizontal, PISpacing.s16)
                        .padding(.vertical, 10)
                        .piGlassCapsule(fallback: AnyShapeStyle(PIColor.surface), hairline: PIColor.separator)
                    }
                    if let error = topic.error {
                        PIInlineMessage(kind: .warning, text: error)
                    }
                    if topic.isBotDesignChat(in: board) {
                        WorkspaceBotDesignPanel(board: board, topic: topic, hasUnsentText: !text.workspaceTrimmed.isEmpty) { automatic in
                            requestDesign(topic, board: board, automatic: automatic)
                        }
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, PIMetrics.pageMargin)
                .padding(.top, PISpacing.s12)
                .padding(.bottom, PISpacing.s16)
            }
            .defaultScrollAnchor(entries.isEmpty ? .top : .bottom)
            .onChange(of: entries.last?.id) { _, _ in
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
                if board.supportsBotModels == true, let bot = respondingBot(topic), board.bots.contains(where: { $0.id == bot.id }) {
                    Button("配置「\(bot.name)」的模型", systemImage: "cpu") { store.open(.bot(bot.id)) }
                }
                Button(store.board?.reviewSettings == nil ? "模型与成员" : "讨论设置", systemImage: "slider.horizontal.3") {
                    showingModels = true
                }
                if topic.canDesignBot(in: board), board.botDesign?.status != "ready" {
                    Button("先预览再创建", systemImage: "person.crop.rectangle") {
                        requestDesign(topic, board: board, automatic: false)
                    }
                    .disabled(!store.canSend(to: topic.members.first))
                }
                taskActions(topic, goal: text)
                Button("记忆管理", systemImage: "bookmark") { store.open(.memories) }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("讨论选项")
        }
    }

    private func requestDesign(_ topic: WorkspaceBoard.Topic, board: WorkspaceBoard, automatic: Bool) {
        guard store.canSend(to: topic.members.first), var command = topic.botDesignCommand(in: board, automatic: automatic) else { return }
        focused = false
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
        return topic.members.count >= 3
            ? "@ 可指定回复成员。点「派任务」让群首席分工、验证和审查，也可单独指派。"
            : "@ 可指定回复成员。点「派任务」可单独指派，首席分工需要至少三位成员。"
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
            }
            .foregroundStyle(pending > 0 ? PIColor.warning : PIColor.accent)
            .frame(minHeight: PIMetrics.minHitTarget)
        }
        .accessibilityLabel("话题任务 \(runs.count) 项，\(pending) 项待验收")
    }

    private func discussionSettingsSheet(_ topic: WorkspaceBoard.Topic) -> some View {
        NavigationStack {
            WorkspacePage(spacing: PISpacing.s24) {
                if store.board?.supportsBotModels == true {
                    PIGroup("助手模型") {
                        ForEach(Array(topic.members.enumerated()), id: \.element.id) { index, member in
                            let live = store.board?.bots.contains { $0.id == member.id } == true
                            let model = store.chatModel(member)
                            PIListRow(title: member.name,
                                      subtitle: model.issue(in: store.providers) ?? model.label(store.providers),
                                      icon: WorkspaceBotGlyph.resolve(name: member.name, prompt: member.prompt, id: member.id).symbol,
                                      iconTint: PIColor.accent, isReadOnly: !live, showsChevron: live,
                                      showsDivider: index + 1 < topic.members.count) {
                                guard live else { return }
                                editingBotID = member.id
                                showingModels = false
                            }
                        }
                    }
                    WorkspaceFieldNote(text: "点助手可修改其专用模型。下方的默认设置只用于跟随默认的助手。")
                }
                WorkspaceModelPickerGroup(title: "工作空间默认模型")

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

                PIGroup("当前成员 · \(topic.members.count)") {
                    ForEach(Array(topic.members.enumerated()), id: \.element.id) { index, bot in
                        let isCoordinator = bot.id == topic.coordinator && !topic.isPrivate
                        VStack(spacing: 0) {
                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: PISpacing.s8) {
                                    Text(bot.prompt)
                                        .font(PIFont.body)
                                        .foregroundStyle(PIColor.text)
                                        .textSelection(.enabled)
                                    if !bot.modelId.isEmpty && store.board?.supportsBotModels != true {
                                        PIStatusPill(text: bot.modelId, icon: "cpu", tone: .neutral)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, PISpacing.s8)
                            } label: {
                                HStack(spacing: PISpacing.s12) {
                                    WorkspaceBotIcon(
                                        name: bot.name,
                                        prompt: bot.prompt,
                                        id: bot.id,
                                        overrideTone: isCoordinator ? .accent : nil,
                                        size: 34
                                    )
                                    Text(bot.name)
                                        .font(PIFont.listTitle)
                                        .foregroundStyle(PIColor.text)
                                    if isCoordinator {
                                        PIStatusPill(text: leader, tone: .accent)
                                    }
                                }
                            }
                            .padding(.horizontal, PISpacing.s16)
                            .padding(.vertical, PISpacing.s12)
                            if index < topic.members.count - 1 {
                                PIRowDivider()
                            }
                        }
                    }
                }

                PIGroup {
                    PIDangerRow(title: "删除讨论", isEnabled: topic.pending == nil && !store.blocked) {
                        confirmDelete = true
                    }
                }
                .confirmationDialog("删除讨论和对应记忆？", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("删除", role: .destructive) {
                        Task {
                            showingModels = false
                            if await store.remove(id, from: "topic") { store.back() }
                        }
                    }
                }
            }
            .navigationTitle("讨论设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showingModels = false }
                }
            }
        }
    }

    private func compose(_ seed: WorkspaceSeed) {
        focused = false
        store.open(.compose(seed))
    }

    @ViewBuilder
    private func taskActions(_ topic: WorkspaceBoard.Topic, goal: String) -> some View {
        if supportsDispatch {
            if topic.isPrivate {
                if topic.botId == store.board?.chiefId {
                    Button("首席分工", systemImage: "person.3") {
                        compose(topic.taskSeed(goal: goal, dispatch: "chief"))
                    }
                }
                Button("单独指派", systemImage: "person") {
                    compose(topic.taskSeed(goal: goal, dispatch: "direct"))
                }
            } else {
                if topic.members.count >= 3 {
                    Button("首席分工", systemImage: "person.3") {
                        compose(topic.taskSeed(goal: goal, dispatch: "chief"))
                    }
                }
                Menu("单独指派", systemImage: "person") {
                    ForEach(topic.members) { bot in
                        let glyph = WorkspaceBotGlyph.resolve(name: bot.name, prompt: bot.prompt, id: bot.id)
                        Button(bot.name, systemImage: glyph.symbol) {
                            compose(topic.taskSeed(goal: goal, dispatch: "direct", botID: bot.id))
                        }
                    }
                }
            }
        }
        if !supportsDispatch || topic.isPrivate || topic.members.count >= 3 {
            Button(supportsDispatch ? "团队固定分工" : "转为团队任务", systemImage: "checklist") {
                compose(topic.taskSeed(goal: goal))
            }
        }
    }

    private func taskButton(_ topic: WorkspaceBoard.Topic) -> some View {
        let chief = topic.botId == store.board?.chiefId
        let title = topic.isPrivate ? (chief ? "首席分工" : "单独指派") : "派任务"
        let label = Label(title, systemImage: "checklist")
            .labelStyle(.titleAndIcon)
            .font(PIFont.captionStrong)
            .foregroundStyle(PIColor.accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .piGlassCapsule(
                isInteractive: true,
                tint: PIColor.accentSoft,
                fallback: AnyShapeStyle(PIColor.accentSoft),
                hairline: PIColor.accent.opacity(0.28)
            )
            .fixedSize(horizontal: true, vertical: false)
            .frame(minHeight: PIMetrics.minHitTarget)
        return Group {
            if topic.isPrivate {
                Button {
                    compose(topic.taskSeed(goal: text, dispatch: chief ? "chief" : "direct"))
                } label: { label }
                .buttonStyle(PIPressableButtonStyle())
            } else {
                Menu { taskActions(topic, goal: text) } label: { label }
            }
        }
        .accessibilityIdentifier("workspace.discussion.assign")
        .accessibilityHint("带入当前输入，核对后再执行")
    }

    @ViewBuilder
    private func messageActionsMenu(_ message: WorkspaceBoard.Message, topic: WorkspaceBoard.Topic) -> some View {
        taskActions(topic, goal: message.text)
        Button("带到群聊", systemImage: "arrowshape.turn.up.right") { store.open(.share(message.text, id)) }
        Button("保存为记忆", systemImage: "bookmark") { store.open(.memory(nil, message.text, id)) }
    }

    private func bubble(_ message: WorkspaceBoard.Message, topic: WorkspaceBoard.Topic) -> some View {
        let mine = message.author == "user"
        let bot = topic.members.first { $0.id == message.author }
        let name = mine ? "我" : (bot?.name ?? "助手")
        let isCoordinator = !mine && !topic.isPrivate && message.author == topic.coordinator
        let timestamp = Date(timeIntervalSince1970: Double(message.at) / 1000)

        return HStack {
            if mine { Spacer(minLength: 40) }
            VStack(alignment: mine ? .trailing : .leading, spacing: 6) {
                HStack(spacing: 6) {
                    if !mine {
                        WorkspaceBotIcon(
                            name: name,
                            prompt: bot?.prompt ?? "",
                            id: bot?.id ?? message.author,
                            overrideTone: isCoordinator ? .accent : nil,
                            size: 24
                        )
                    }
                    Text(name)
                        .font(PIFont.captionStrong)
                        .foregroundStyle(PIColor.text2)
                    if isCoordinator {
                        PIStatusPill(text: leader, tone: .accent)
                    }
                    Text(timestamp, style: .time)
                        .font(PIFont.metaSmall)
                        .monospacedDigit()
                        .foregroundStyle(PIColor.text3)
                    if message.tokens > 0 {
                        Text("\(PIFormat.compactTokens(message.tokens)) tok")
                            .font(PIFont.metaSmall)
                            .monospacedDigit()
                            .foregroundStyle(PIColor.text3)
                    }
                    if !mine {
                        Menu {
                            messageActionsMenu(message, topic: topic)
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(PIColor.text3)
                                .frame(minWidth: 32, minHeight: 28)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("消息操作")
                    }
                }

                Group {
                    if mine {
                        Text(message.text)
                            .font(PIFont.body)
                            .foregroundStyle(PIColor.text)
                            .textSelection(.enabled)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(
                                PIColor.accentSoft,
                                in: RoundedRectangle(cornerRadius: PIRadius.card, style: .continuous)
                            )
                    } else {
                        PIMarkdownView(text: message.text)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(
                                PIColor.surface,
                                in: RoundedRectangle(cornerRadius: PIRadius.card, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: PIRadius.card, style: .continuous)
                                    .strokeBorder(PIColor.separator.opacity(0.75), lineWidth: PIMetrics.hairline)
                            )
                    }
                }
                .contextMenu {
                    messageActionsMenu(message, topic: topic)
                }

                if !mine, let providerID = message.providerId, let modelID = message.modelId {
                    let service = store.providers.first { $0.id == providerID }?.name ?? providerID
                    Text(WorkspaceTaskModel.description(provider: service, model: modelID, thinking: message.thinking))
                        .font(PIFont.metaSmall)
                        .foregroundStyle(PIColor.text3)
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                        .textSelection(.enabled)
                }
            }
            if !mine { Spacer(minLength: 24) }
        }
    }

    private func respondingBot(_ topic: WorkspaceBoard.Topic) -> WorkspaceBoard.Bot? {
        topic.members.first { $0.id == (mention.isEmpty ? topic.coordinator : mention) }
    }

    private func input(_ topic: WorkspaceBoard.Topic) -> some View {
        let designing = store.board?.botDesign?.topicId == topic.id && store.board?.botDesign?.status == "pending"
        let actor = respondingBot(topic)
        let canSendNow = store.canSend(to: actor) && !designing && topic.pending == nil && !text.workspaceTrimmed.isEmpty && text.utf16.count <= 8192
        let mentionTarget = topic.members.first { $0.id == mention }
        let modelTitle = actor.map(store.chatModelShortLabel) ?? "选择模型"
        let fullModelTitle = actor.map(store.chatModelLabel) ?? "选择模型"

        return VStack(alignment: .leading, spacing: PISpacing.s8) {
            if text.utf16.count > 8192 {
                PIInlineMessage(kind: .warning, text: "消息不能超过 8192 个字符")
            } else if let actor, let issue = store.chatModel(actor).issue(in: store.providers) {
                PIInlineMessage(kind: .warning, text: issue)
            }

            HStack(alignment: .bottom, spacing: PISpacing.s8) {
                TextField(
                    topic.isPrivate ? "发送消息…" : "向 \(mentionTarget?.name ?? leader) 提问…",
                    text: $text,
                    axis: .vertical
                )
                .lineLimit(1...6)
                .textFieldStyle(.plain)
                .font(PIFont.body)
                .foregroundStyle(PIColor.text)
                .padding(.leading, PISpacing.s12)
                .padding(.vertical, 10)
                .frame(minHeight: PIMetrics.minHitTarget)
                .focused($focused)
                .accessibilityIdentifier("workspace.discussion.message")

                Button {
                    PIHaptics.light()
                    let sent = text
                    guard let snapshot = store.board, let actor else { return }
                    var c = WorkspaceCommand(.send)
                    c.topicId = id
                    c.botId = mention.isEmpty ? topic.coordinator : mention
                    c.text = sent.workspaceTrimmed
                    store.configure(&c, for: actor)
                    Task { if await store.apply(c, snapshot: snapshot) != nil && text == sent { text = "" } }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(canSendNow ? PIColor.onAccent : PIColor.text3)
                        .frame(width: 36, height: 36)
                        .background(canSendNow ? PIColor.accent : PIColor.surface3, in: Circle())
                        .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PIPressableButtonStyle())
                .disabled(!canSendNow)
                .accessibilityLabel("发送")
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 4)
            .accessibilityElement(children: .contain)
            .piGlassInputSurface(cornerRadius: 26)
            .shadow(color: PIColor.floatingShadow, radius: 14, y: 4)

            HStack(spacing: PISpacing.s8) {
                if supportsDispatch { taskButton(topic) }
                if !topic.isPrivate {
                    Menu {
                        Picker("指定回复者", selection: $mention) {
                            Text(leader).tag("")
                            ForEach(topic.members) { Text($0.name).tag($0.id) }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("@\(mentionTarget?.name ?? leader)")
                                .font(PIFont.metaSmall.weight(.semibold))
                                .lineLimit(1)
                                .foregroundStyle(mentionTarget != nil ? PIColor.accent : PIColor.text2)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(PIColor.text3)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .piGlassCapsule(
                            isInteractive: true,
                            tint: mentionTarget != nil ? PIColor.accentSoft : nil,
                            fallback: AnyShapeStyle(mentionTarget != nil ? PIColor.accentSoft : PIColor.surface),
                            hairline: mentionTarget != nil ? PIColor.accent.opacity(0.28) : PIColor.separator
                        )
                        .frame(minHeight: 34)
                    }
                    .accessibilityLabel("指定回复成员")
                }

                Spacer(minLength: 0)

                Button {
                    PIHaptics.selection()
                    showingModels = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(PIColor.text3)
                            .accessibilityHidden(true)
                        Text(modelTitle)
                            .font(PIFont.captionStrong)
                            .foregroundStyle(PIColor.text2)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(PIColor.text3)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .piGlassCapsule(
                        isInteractive: true,
                        fallback: AnyShapeStyle(PIColor.surface),
                        hairline: PIColor.separator
                    )
                    .frame(minHeight: 34)
                }
                .buttonStyle(PIPressableButtonStyle())
                .accessibilityLabel("回复模型，" + fullModelTitle)
                .accessibilityIdentifier("workspace.discussion.model")
            }
        }
        .padding(.horizontal, PIMetrics.pageMargin)
        .padding(.top, PISpacing.s8)
        .padding(.bottom, PISpacing.s8)
    }
}

private struct DiscussionTaskCard: View {
    let run: WorkspaceBoard.Run

    private var title: String {
        switch run.dispatch {
        case "direct": "单独指派"
        case "chief": "首席分工"
        default: "团队任务"
        }
    }

    private var action: String {
        switch run.status {
        case "approval": "查看交付物并验收"
        case "planned": "核对计划与分工"
        case "draft": "核对任务"
        case "completed", "accepted": "查看交付记录"
        case "failed": "查看失败原因"
        default: "查看任务详情"
        }
    }

    var body: some View {
        NavigationLink(value: WorkspaceRoute.task(run.id)) {
            PICard(contentPadding: PISpacing.s16) {
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    HStack(spacing: PISpacing.s8) {
                        Label(title, systemImage: "checklist")
                            .font(PIFont.captionStrong)
                            .foregroundStyle(PIColor.text2)
                        Spacer(minLength: 0)
                        WorkspaceRunStatusPill(run: run)
                    }

                    Text(run.goal)
                        .font(PIFont.listTitle)
                        .foregroundStyle(PIColor.text)
                        .lineLimit(3)

                    if let assignment = run.assignment {
                        ForEach(assignment.writers, id: \.botId) { writer in
                            role(writer.botId, detail: writer.task)
                        }
                        role(assignment.testerId, detail: "独立验证")
                        role(assignment.reviewerId, detail: "只读审查")
                    } else {
                        role(run.coordinator, detail: run.dispatch == "direct" ? "独立执行 · 人工验收" : "协调")
                    }

                    if !run.note.isEmpty {
                        Text(run.note)
                            .font(PIFont.caption)
                            .foregroundStyle(PIColor.text2)
                            .lineLimit(2)
                    }
                    PIRowDivider(leadingInset: 0, trailingInset: 0)
                    HStack(spacing: PISpacing.s8) {
                        if run.repairs > 0 {
                            Text("返工 \(run.repairs) 次")
                                .font(PIFont.metaSmall)
                                .foregroundStyle(PIColor.text2)
                        }
                        Spacer(minLength: 0)
                        Text(action)
                            .font(PIFont.captionStrong)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(PIColor.accent)
                }
                .multilineTextAlignment(.leading)
            }
        }
        .buttonStyle(PIPressableButtonStyle())
        .accessibilityIdentifier("workspace.discussion.task.\(run.id)")
    }

    private func role(_ id: String, detail: String) -> some View {
        let member = run.members.first { $0.id == id }
        let name = member?.name ?? run.member(id)
        return HStack(alignment: .top, spacing: PISpacing.s8) {
            WorkspaceBotIcon(name: name, prompt: member?.prompt ?? "", id: id, size: 22)
            Text(name)
                .font(PIFont.captionStrong)
                .foregroundStyle(PIColor.text)
                .lineLimit(1)
            Text(detail)
                .font(PIFont.caption)
                .foregroundStyle(PIColor.text2)
                .lineLimit(2)
        }
    }
}

struct WorkspaceForward: View {
    @EnvironmentObject private var store: WorkspaceStore
    @State private var text: String
    @State private var target = ""
    let source: String

    init(text: String, source: String) {
        _text = State(initialValue: text)
        self.source = source
    }

    var body: some View {
        let groups = (store.board?.topics ?? []).filter { !$0.isPrivate && $0.id != source }
        let destination = groups.first { $0.id == target }
        let responder = destination?.members.first { $0.id == destination?.coordinator }
        let canForward = !text.workspaceTrimmed.isEmpty && text.utf16.count <= 8192 && store.canSend(to: responder) &&
            destination?.pending == nil

        WorkspacePage(spacing: PISpacing.s24) {
            PIGroup("目标群聊") {
                WorkspacePickerRow(title: "发送到", selection: $target, showsDivider: true) {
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
                PIGroup("确认公开范围") {
                    TextField("要分享的文字", text: $text, axis: .vertical)
                        .font(PIFont.body)
                        .foregroundStyle(PIColor.text)
                        .lineLimit(5...14)
                        .padding(.horizontal, PISpacing.s16)
                        .padding(.vertical, 14)
                }
                WorkspaceFieldNote(text: "只发送框内文字，不附带原讨论、其他消息或私有记忆。由目标群的\(store.board?.chiefId == nil ? "协调人" : "首席")回复。")
            }

            if let responder, responder.providerId?.isEmpty == false {
                PIGroup("群首席的专用模型") {
                    WorkspaceTaskModelRows(models: [store.chatModel(responder)], providers: store.providers)
                }
                if let issue = store.chatModel(responder).issue(in: store.providers) {
                    PIInlineMessage(kind: .warning, text: issue)
                }
            } else {
                WorkspaceModelPickerGroup()
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            PIBottomActionBar {
                PIPrimaryButton(title: "确认发送到群聊", isEnabled: canForward) {
                    guard let snapshot = store.board, let responder else { return }
                    var c = WorkspaceCommand(.send)
                    c.topicId = target
                    c.text = text.workspaceTrimmed
                    store.configure(&c, for: responder)
                    Task { if await store.apply(c, snapshot: snapshot) != nil { store.back(replacing: .topic(target)) } }
                }
            }
        }
        .navigationTitle("带到群聊")
    }
}
