import SwiftUI
import PIiOSCore

extension WorkspaceBoard.Topic {
    func isBotDesignChat(in board: WorkspaceBoard) -> Bool {
        board.supportsBotDesign == true && isPrivate && teamId.isEmpty && botId == board.chiefId &&
            coordinator == botId && members.count == 1 && members.first?.id == botId
    }

    func hasCurrentChief(in board: WorkspaceBoard) -> Bool {
        guard let chief = board.bots.first(where: { $0.id == board.chiefId }) else { return false }
        return members.first?.version == chief.version
    }

    func canDesignBot(in board: WorkspaceBoard) -> Bool {
        guard isBotDesignChat(in: board), hasCurrentChief(in: board), pending == nil,
              messages.suffix(24).contains(where: { $0.author == "user" && !$0.text.workspaceTrimmed.isEmpty }) else { return false }
        guard let design = board.botDesign else { return true }
        if design.status == "created" {
            return design.topicId != id || design.messageId != messages.last?.id
        }
        return design.topicId == id && ["ready", "failed", "interrupted"].contains(design.status)
    }

    func botDesignCommand(in board: WorkspaceBoard, automatic: Bool) -> WorkspaceCommand? {
        guard canDesignBot(in: board) else { return nil }
        let previousID = board.botDesign?.status == "created" ? nil : board.botDesign?.id
        var command = WorkspaceCommand(.designBot, id: previousID)
        command.topicId = id
        command.enabled = automatic
        return command
    }
}

/// The proposal is frozen by the server. Edits stay local until the user creates the bot.
struct WorkspaceBotDesignDraft {
    let design: WorkspaceBoard.BotDesign
    var name, prompt, skill: String

    init(design: WorkspaceBoard.BotDesign) {
        self.design = design
        name = design.name
        prompt = design.prompt
        skill = design.skill
    }

    func issue(board: WorkspaceBoard, topic: WorkspaceBoard.Topic) -> String? {
        guard design.status == "ready", let current = board.botDesign, current.status == "ready", current.id == design.id,
              current.messageId == design.messageId, current.topicId == design.topicId,
              topic.id == design.topicId, topic.canDesignBot(in: board),
              topic.messages.last?.id == design.messageId else { return "对话或方案已更新，请重新分析。" }
        let title = name.workspaceTrimmed
        if title.isEmpty || title.utf16.count > 64 || title.contains(where: { $0.isNewline || $0 == "\t" }) {
            return "请填写单行名称，最多 64 个字符。"
        }
        if board.bots.contains(where: { $0.name.caseInsensitiveCompare(title) == .orderedSame }) {
            return board.sharedLibrary == true ? "共享库中已有同名助手，请编辑名称。" : "项目中已有同名助手，请编辑名称。"
        }
        if prompt.workspaceTrimmed.isEmpty || prompt.workspaceTrimmed.utf16.count > 8192 {
            return "请填写助手职责，最多 8192 个字符。"
        }
        if skill.workspaceTrimmed.utf16.count > 16384 { return "技能文本最多 16384 个字符。" }
        return nil
    }

    func command() -> WorkspaceCommand {
        var request = WorkspaceCommand(.createDesignedBot, id: design.id)
        request.name = name.workspaceTrimmed
        request.prompt = prompt.workspaceTrimmed
        request.skill = skill.workspaceTrimmed
        return request
    }
}

/// This panel is the last item in the chief's chat and never touches the message composer.
struct WorkspaceBotDesignPanel: View {
    @EnvironmentObject private var store: WorkspaceStore
    let board: WorkspaceBoard
    let topic: WorkspaceBoard.Topic
    let hasUnsentText: Bool
    let request: (Bool) -> Void
    @State private var discarding: WorkspaceBoard.BotDesign?

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s12) {
            if let design = board.botDesign, design.topicId == topic.id {
                proposal(design)
            } else if let design = board.botDesign, design.status != "created" {
                otherConversation(design)
            }
            if !topic.hasCurrentChief(in: board) {
                PICard {
                    Text("首席的配置已更新，请在新私聊中创建助手。")
                        .font(PIFont.body).foregroundStyle(PIColor.text2)
                    PISecondaryButton(title: "新建首席私聊") { store.open(.newTopic(topic.botId, nil)) }
                }
            } else if topic.canDesignBot(in: board), board.botDesign == nil || board.botDesign?.status == "created" {
                launch
            }
        }
        .confirmationDialog(
            "丢弃助手方案？",
            isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }),
            titleVisibility: .visible, presenting: discarding
        ) { design in
            Button("丢弃方案", role: .destructive) { discard(design) }
            Button("保留", role: .cancel) {}
        } message: { _ in
            Text("保留全部聊天记录，可以随时根据对话重新生成。")
        }
    }

    private var launch: some View {
        PICard(contentPadding: PISpacing.s16) {
            Label("根据对话创建助手", systemImage: "person.badge.plus")
                .font(PIFont.navTitle).foregroundStyle(PIColor.text)
            Text("首席会用本次私聊最近 24 条消息（最多 24,000 字符）和已有助手名称生成角色。新助手默认关闭闲时复盘和持续进化。")
                .font(PIFont.caption).foregroundStyle(PIColor.text2)
            if board.sharedLibrary == true {
                Text("新助手的资料会在当前配对下跨项目共享。涉及项目隐私时，建议先预览。")
                    .font(PIFont.captionStrong).foregroundStyle(PIColor.text)
            }
            actions
        }
    }

    @ViewBuilder
    private var actions: some View {
        if hasUnsentText {
            Text("输入框里的草稿不会参与分析。")
                .font(PIFont.caption).foregroundStyle(PIColor.text2)
        }
        if !store.canSend(to: topic.members.first) && !store.blocked {
            PIInlineMessage(kind: .warning, text: "请先在讨论设置中选择模型。")
        }
        HStack(spacing: PISpacing.s12) {
            PISecondaryButton(title: "先预览再创建", isEnabled: store.canSend(to: topic.members.first)) { request(false) }
                .accessibilityIdentifier("workspace.design.preview")
            PIPrimaryButton(title: "一键创建", isEnabled: store.canSend(to: topic.members.first), identifier: "workspace.design.create") {
                request(true)
            }
            .accessibilityHint(board.sharedLibrary == true ? "根据本次私聊在共享库中创建助手" : "根据本次私聊在当前项目中创建助手")
        }
    }

    @ViewBuilder
    private func proposal(_ design: WorkspaceBoard.BotDesign) -> some View {
        switch design.status {
        case "pending":
            PICard {
                HStack(spacing: PISpacing.s12) {
                    ProgressView().controlSize(.small)
                    Text("首席正在分析对话…").font(PIFont.compactTitle).foregroundStyle(PIColor.text)
                    Spacer(minLength: 0)
                    Button("取消") { discard(design) }
                        .frame(minHeight: PIMetrics.minHitTarget)
                        .disabled(store.blocked)
                        .accessibilityIdentifier("workspace.design.cancel")
                }
            }
        case "ready":
            WorkspaceBotDesignPreview(design: design, board: board, topic: topic,
                                      regenerate: { request(false) }, discard: { discarding = design })
                .id(design.id)
        case "created":
            created(design)
        default:
            PICard {
                PIInlineMessage(kind: .warning, text: design.note.isEmpty ? "未能完成分析，请重新生成。" : design.note)
                if topic.canDesignBot(in: board) { actions }
                Button("丢弃方案", role: .destructive) { discarding = design }
                    .disabled(store.blocked)
            }
        }
    }

    private func otherConversation(_ design: WorkspaceBoard.BotDesign) -> some View {
        PICard {
            Text("另一段首席私聊有未处理的助手方案。")
                .font(PIFont.compactTitle).foregroundStyle(PIColor.text)
            HStack(spacing: PISpacing.s12) {
                if board.topics.contains(where: { $0.id == design.topicId && $0.isBotDesignChat(in: board) }) {
                    PISecondaryButton(title: "查看原对话") { store.open(.topic(design.topicId)) }
                }
                Button("丢弃方案", role: .destructive) { discarding = design }
                    .frame(minHeight: PIMetrics.minHitTarget)
                    .disabled(store.blocked)
            }
        }
    }

    private func created(_ design: WorkspaceBoard.BotDesign) -> some View {
        let bot = board.bots.first { $0.id == design.createdBotId }
        return PICard(contentPadding: PISpacing.s16) {
            HStack(spacing: PISpacing.s8) {
                if let bot {
                    WorkspaceBotIcon(name: bot.name, prompt: bot.prompt, id: bot.id, size: 36)
                    Text(bot.name).font(PIFont.navTitle).foregroundStyle(PIColor.text)
                    PIStatusPill(text: "已创建", tone: .success)
                } else {
                    Text("已创建的助手已移除").font(PIFont.compactTitle).foregroundStyle(PIColor.text2)
                }
                Spacer(minLength: 0)
                Button { discard(design) } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(PIColor.text3)
                        .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                }
                .accessibilityLabel("关闭卡片，保留助手")
                .disabled(store.blocked)
            }
            if let bot {
                Text(verbatim: bot.prompt).font(PIFont.body).foregroundStyle(PIColor.text2).lineLimit(3)
                if !design.note.isEmpty {
                    Text(design.note).font(PIFont.caption).foregroundStyle(PIColor.text2)
                }
                HStack(spacing: PISpacing.s12) {
                    PISecondaryButton(title: "编辑助手") { store.open(.bot(bot.id)) }
                    PIPrimaryButton(title: "开始私聊", isEnabled: !store.blocked, identifier: "workspace.design.chat") {
                        openChat(bot)
                    }
                }
            }
            if design.messageId == topic.messages.last?.id {
                Text("继续告诉首席新需求，即可再创建一位助手。")
                    .font(PIFont.caption).foregroundStyle(PIColor.text2)
            }
        }
    }

    private func openChat(_ bot: WorkspaceBoard.Bot) {
        if let existing = board.topics.first(where: { $0.botId == bot.id && $0.members.first?.version == bot.version }) {
            store.open(.topic(existing.id))
            return
        }
        var command = WorkspaceCommand(.topic)
        command.name = bot.name
        command.botId = bot.id
        Task {
            guard let result = await store.apply(command, snapshot: board), store.routes.last == .topic(topic.id),
                  let created = result.topics.first(where: { $0.botId == bot.id }) else { return }
            store.open(.topic(created.id))
        }
    }

    private func discard(_ design: WorkspaceBoard.BotDesign) {
        guard board.botDesign?.id == design.id, board.botDesign?.status == design.status else { return }
        Task { await store.apply(.init(.discardBotDesign, id: design.id), snapshot: board) }
    }
}

private struct WorkspaceBotDesignPreview: View {
    @EnvironmentObject private var store: WorkspaceStore
    @State private var draft: WorkspaceBotDesignDraft
    @State private var editing = false
    let board: WorkspaceBoard
    let topic: WorkspaceBoard.Topic
    let regenerate: () -> Void
    let discard: () -> Void

    init(design: WorkspaceBoard.BotDesign, board: WorkspaceBoard, topic: WorkspaceBoard.Topic,
         regenerate: @escaping () -> Void, discard: @escaping () -> Void) {
        _draft = State(initialValue: WorkspaceBotDesignDraft(design: design))
        self.board = board
        self.topic = topic
        self.regenerate = regenerate
        self.discard = discard
    }

    var body: some View {
        let issue = draft.issue(board: board, topic: topic)
        let stale = topic.messages.last?.id != draft.design.messageId
        let canRegenerate = topic.canDesignBot(in: board) && store.canSend(to: topic.members.first)
        PICard(contentPadding: PISpacing.s16) {
            HStack(spacing: PISpacing.s8) {
                WorkspaceBotIcon(name: draft.name, prompt: draft.prompt, size: 38)
                VStack(alignment: .leading, spacing: 3) {
                    Text(draft.name.workspaceTrimmed.isEmpty ? "新助手" : draft.name)
                        .font(PIFont.navTitle).foregroundStyle(PIColor.text)
                    Text("首席方案 · \(PIFormat.compactTokens(draft.design.tokens)) Token")
                        .font(PIFont.metaSmall).foregroundStyle(PIColor.text2)
                }
                Spacer(minLength: 0)
                Button(editing ? "预览" : "编辑") { editing.toggle() }
                    .font(PIFont.captionStrong).foregroundStyle(PIColor.accent)
                    .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                    .accessibilityIdentifier("workspace.design.edit")
            }
            if !draft.design.note.isEmpty && draft.name == draft.design.name {
                PIInlineMessage(kind: .info, text: draft.design.note)
            }
            if editing {
                field("名称", text: $draft.name, lines: 1...1, key: "name")
                field("职责", text: $draft.prompt, lines: 3...8, key: "prompt")
                field("技能文本（可选）", text: $draft.skill, lines: 2...8, key: "skill")
            } else {
                Text(verbatim: draft.prompt)
                    .font(PIFont.body).foregroundStyle(PIColor.text).lineLimit(5).textSelection(.enabled)
                if !draft.skill.workspaceTrimmed.isEmpty {
                    DisclosureGroup("技能与工作方法") {
                        Text(verbatim: draft.skill).font(PIFont.body).foregroundStyle(PIColor.text)
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(PIFont.captionStrong).tint(PIColor.accent)
                }
            }
            if let issue {
                PIInlineMessage(kind: .warning, text: issue)
            } else {
                Text(board.sharedLibrary == true
                     ? "将保存到共享库。请检查职责和技能中的敏感信息。聊天记录与授权不会共享。"
                     : "创建后默认关闭闲时复盘和持续进化。不复制聊天记录或授权。")
                    .font(PIFont.caption).foregroundStyle(PIColor.text2)
            }
            if stale {
                PIPrimaryButton(title: "根据最新对话重新分析", isEnabled: canRegenerate,
                                identifier: "workspace.design.regenerate", action: regenerate)
            } else {
                PIPrimaryButton(title: "创建助手", isEnabled: issue == nil && !store.blocked,
                                identifier: "workspace.design.confirm") {
                    let command = draft.command()
                    Task {
                        guard let result = await store.apply(command, snapshot: board),
                              store.routes.last == .topic(topic.id),
                              let bot = result.bots.first(where: { candidate in
                                  candidate.name == command.name && !board.bots.contains { $0.id == candidate.id }
                              }) else { return }
                        store.open(.bot(bot.id))
                    }
                }
            }
            HStack {
                if !stale {
                    Button("重新分析", action: regenerate)
                        .disabled(!canRegenerate).accessibilityIdentifier("workspace.design.regenerate")
                }
                Spacer()
                Button("丢弃方案", role: .destructive, action: discard)
                    .disabled(store.blocked).accessibilityIdentifier("workspace.design.discard")
            }
            .font(PIFont.captionStrong)
            .frame(minHeight: PIMetrics.minHitTarget)
        }
    }

    private func field(_ title: String, text: Binding<String>, lines: ClosedRange<Int>, key: String) -> some View {
        VStack(alignment: .leading, spacing: PISpacing.s4) {
            PICardLabel(text: title)
            TextField(title, text: text, axis: .vertical)
                .lineLimit(lines).font(PIFont.body).foregroundStyle(PIColor.text)
                .padding(PISpacing.s12)
                .piGlassInputSurface(
                    cornerRadius: PIRadius.control,
                    fallback: AnyShapeStyle(PIColor.surface2)
                )
                .accessibilityIdentifier("workspace.design.\(key)")
        }
    }
}
