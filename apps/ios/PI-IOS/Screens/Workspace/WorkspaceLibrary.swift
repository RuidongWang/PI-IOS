import SwiftUI
import UniformTypeIdentifiers
import PIiOSCore

extension String {
    var workspaceTrimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct WorkspaceLibrary: View {
    @EnvironmentObject private var store: WorkspaceStore

    var body: some View {
        let teams = store.board?.teams ?? []
        let bots = store.board?.bots ?? []
        WorkspacePage(spacing: PISpacing.s24) {
            if store.board?.sharedLibrary == true {
                PIStatusBanner(
                    kind: .info,
                    text: "这台主机上的所有项目共用角色与团队",
                    detail: store.isLibrary
                        ? "当前配对下的助手、模型和团队可跨项目使用。请到「Bots」选择项目后发起聊天、派任务或设置复盘。"
                        : "修改会同步到其他项目。聊天、任务、记忆和复盘设置仍按项目保存。"
                )
                .accessibilityIdentifier("workspace.library.scope")
            }
            PIGroup {
                PIListRow(
                    title: "Bots 模板库",
                    subtitle: "一键添加或从文件导入",
                    icon: "square.and.arrow.down",
                    iconTint: PIColor.accent,
                    showsChevron: true,
                    showsDivider: false
                ) {
                    store.open(.templates)
                }
            }

            PIGroup("团队 · \(teams.count)") {
                ForEach(teams) { team in
                    let memberBots = team.members.compactMap { memberID in bots.first { $0.id == memberID } }
                    VStack(spacing: 0) {
                        NavigationLink(value: WorkspaceRoute.team(team.id)) {
                            HStack(alignment: .center, spacing: PISpacing.s12) {
                                WorkspaceTeamIconStack(
                                    bots: memberBots,
                                    fallbackNames: team.members.map(store.botName),
                                    iconSize: 28
                                )
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: PISpacing.s8) {
                                        Text(team.name)
                                            .font(PIFont.listTitle)
                                            .foregroundStyle(PIColor.text)
                                            .lineLimit(1)
                                        PIStatusPill(text: "\(team.members.count) 人", tone: .neutral)
                                    }
                                    Text(team.members.map(store.botName).joined(separator: " · "))
                                        .font(PIFont.caption)
                                        .foregroundStyle(PIColor.text2)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: PISpacing.s8)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(PIColor.text3.opacity(0.85))
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, PISpacing.s16)
                            .padding(.vertical, PISpacing.s12)
                            .frame(minHeight: 60)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PIPressableButtonStyle())
                        PIRowDivider()
                    }
                }
                PIListRow(
                    title: "组建团队",
                    icon: "plus.circle.fill",
                    iconTint: PIColor.accent,
                    showsChevron: true,
                    showsDivider: false
                ) {
                    store.open(.team(nil))
                }
            }

            PIGroup("助手 · \(bots.count)") {
                ForEach(bots) { bot in
                    let trimmedPrompt = bot.prompt.workspaceTrimmed
                    let showsPrompt = !trimmedPrompt.isEmpty && trimmedPrompt != bot.name.workspaceTrimmed
                    VStack(spacing: 0) {
                        NavigationLink(value: WorkspaceRoute.bot(bot.id)) {
                            HStack(alignment: .center, spacing: PISpacing.s12) {
                                WorkspaceBotIcon(name: bot.name, prompt: bot.prompt, id: bot.id, size: 38)
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: PISpacing.s8) {
                                        Text(bot.name)
                                            .font(PIFont.listTitle)
                                            .foregroundStyle(PIColor.text)
                                            .lineLimit(1)
                                        if store.board?.chiefId == bot.id {
                                            PIStatusPill(text: "首席", tone: .accent)
                                        }
                                    }
                                    Label(WorkspaceBotModelDraft(bot: bot).summary(in: store.providers), systemImage: "cpu")
                                        .font(PIFont.metaSmall)
                                        .foregroundStyle(PIColor.text2)
                                        .lineLimit(1)
                                    if showsPrompt {
                                        Text(trimmedPrompt)
                                            .font(PIFont.caption)
                                            .foregroundStyle(PIColor.text3)
                                            .lineLimit(1)
                                            .multilineTextAlignment(.leading)
                                    }
                                }
                                Spacer(minLength: PISpacing.s8)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(PIColor.text3.opacity(0.85))
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, PISpacing.s16)
                            .padding(.vertical, PISpacing.s12)
                            .frame(minHeight: 60)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(PIPressableButtonStyle())
                        .contextMenu {
                            if !store.isLibrary {
                                Button("发起私聊", systemImage: "bubble.left") { store.open(.newTopic(bot.id, nil)) }
                                if let chief = store.board?.chiefId {
                                    Button(chief == bot.id ? "首席分工" : "单独指派", systemImage: "paperplane") {
                                        store.open(.compose(.init(botID: bot.id, dispatch: chief == bot.id ? "chief" : "direct")))
                                    }
                                }
                            }
                        }
                        PIRowDivider(leadingInset: 64)
                    }
                }
                PIListRow(
                    title: "创建助手",
                    icon: "person.badge.plus",
                    iconTint: PIColor.accent,
                    showsChevron: true,
                    showsDivider: false
                ) {
                    store.open(.bot(nil))
                }
            }

            WorkspaceFieldNote(text: "修改角色和分工只影响新讨论和新任务，已开始的协作保留原成员配置。")
        }
        .navigationTitle("角色与团队")
    }
}

struct WorkspaceBotEditor: View {
    @EnvironmentObject private var store: WorkspaceStore
    let bot: WorkspaceBoard.Bot?
    @State private var originalVersion: Int?
    @State private var name: String
    @State private var prompt: String
    @State private var skill: String
    @State private var model: WorkspaceBotModelDraft
    @State private var document: PortableTeam?
    @State private var exporting = false

    init(bot: WorkspaceBoard.Bot?) {
        self.bot = bot
        _originalVersion = State(initialValue: bot?.version)
        _name = State(initialValue: bot?.name ?? "")
        _prompt = State(initialValue: bot?.prompt ?? "")
        _skill = State(initialValue: bot?.skill ?? "")
        _model = State(initialValue: WorkspaceBotModelDraft(bot: bot))
    }

    private var supportsBotModels: Bool { store.board?.supportsBotModels == true }
    private var stale: Bool { originalVersion != bot?.version }

    private var canSave: Bool {
        !store.blocked && !stale && model.issue(in: store.providers, supportsPinning: supportsBotModels) == nil &&
        !name.workspaceTrimmed.isEmpty && !prompt.workspaceTrimmed.isEmpty &&
        name.utf16.count <= 64 && prompt.utf16.count <= 8192 && skill.utf16.count <= 16384
    }

    var body: some View {
        WorkspacePage(spacing: PISpacing.s24) {
            PICard(contentPadding: PISpacing.s16) {
                HStack(spacing: PISpacing.s16) {
                    WorkspaceBotIcon(
                        name: name.workspaceTrimmed.isEmpty ? "新助手" : name.workspaceTrimmed,
                        prompt: prompt,
                        id: bot?.id ?? name,
                        size: 52
                    )
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name.workspaceTrimmed.isEmpty ? "未命名助手" : name.workspaceTrimmed)
                            .font(PIFont.display)
                            .foregroundStyle(PIColor.text)
                            .lineLimit(1)
                        Text(model.summary(in: store.providers))
                            .font(PIFont.caption)
                            .foregroundStyle(PIColor.text2)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
            }

            if stale {
                PIInlineMessage(kind: .warning, text: "此助手已在别处修改。请返回后重新打开，核对最新配置。")
            } else if store.board?.sharedLibrary == true {
                WorkspaceFieldNote(text: "当前配对下的所有项目共用助手资料和模型。已保存的任务和例行计划保留原配置。")
            }
            if let bot, !store.isLibrary {
                HStack(spacing: PISpacing.s12) {
                    PISecondaryButton(title: "发起私聊") {
                        store.open(.newTopic(bot.id, nil))
                    }
                    if let chief = store.board?.chiefId {
                        PIPrimaryButton(title: chief == bot.id ? "首席分工" : "单独指派") {
                            store.open(.compose(.init(botID: bot.id, dispatch: chief == bot.id ? "chief" : "direct")))
                        }
                    }
                }
            }

            if bot == nil {
                // 新建助手时优先填写名称与职责，再按需指定模型。
                roleIdentitySection
                WorkspaceBotModelEditor(draft: $model, supportsPinning: supportsBotModels)
                skillSection
            } else {
                WorkspaceBotModelEditor(draft: $model, supportsPinning: supportsBotModels)
                if let bot, !store.isLibrary { WorkspaceReviewSwitches(target: .bot(bot)) }
                roleIdentitySection
                skillSection
            }

            if let bot {
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    PIGroup("模板") {
                        PIListRow(title: "导出已保存的助手模板", icon: "square.and.arrow.up", iconTint: PIColor.accent,
                                  showsChevron: false, showsDivider: false) {
                            do {
                                document = try PortableTeam(data: WorkspaceStarterTemplate(bot: bot).encoded())
                                exporting = true
                            } catch {
                                store.error = "未能生成助手模板，请重试。"
                            }
                        }
                    }
                    WorkspaceFieldNote(text: "只导出名称、职责和技能文本。分享前请检查其中是否有敏感信息。")
                }
                if !stale, store.board?.chiefId != bot.id {
                    WorkspaceDeleteGroup(
                        name: "助手",
                        id: bot.id,
                        target: "bot",
                        detail: store.board?.sharedLibrary == true
                            ? "请先从团队中移除这位助手。删除后，所有项目都会移除该助手及其专属记忆、复盘偏好。已有聊天、任务和交付物保留。"
                            : "请先从团队中移除该成员。删除会一并移除其专属记忆。"
                    )
                }
            }
        }
        .refreshable { await store.refresh(models: true) }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: "bot") {
            if case .failure = $0 { store.error = "保存失败，请检查文件位置。" }
        }
        .navigationTitle(bot?.name ?? "创建助手")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    guard canSave, let board = store.board else { return }
                    var c = WorkspaceCommand(.bot, id: bot?.id)
                    c.name = name.workspaceTrimmed
                    c.prompt = prompt.workspaceTrimmed
                    c.skill = skill.workspaceTrimmed
                    model.configure(&c, supportsPinning: supportsBotModels)
                    Task { if await store.apply(c, snapshot: board) != nil { store.back() } }
                }
                .disabled(!canSave)
                .accessibilityIdentifier("workspace.bot.save")
            }
        }
    }

    private var roleIdentitySection: some View {
        PIGroup("角色设定") {
            VStack(alignment: .leading, spacing: 4) {
                Text("名称")
                    .font(PIFont.metaSmall.weight(.semibold))
                    .foregroundStyle(PIColor.text3)
                TextField("例如：全栈开发", text: $name)
                    .font(PIFont.body)
                    .foregroundStyle(PIColor.text)
                    .accessibilityLabel("助手名称")
            }
            .padding(.horizontal, PISpacing.s16)
            .padding(.vertical, PISpacing.s12)
            PIRowDivider()
            VStack(alignment: .leading, spacing: 4) {
                Text("职责与工作方法")
                    .font(PIFont.metaSmall.weight(.semibold))
                    .foregroundStyle(PIColor.text3)
                TextField("描述角色职责、产出要求和协作习惯", text: $prompt, axis: .vertical)
                    .font(PIFont.body)
                    .foregroundStyle(PIColor.text)
                    .lineLimit(4...14)
            }
            .padding(.horizontal, PISpacing.s16)
            .padding(.vertical, PISpacing.s12)
        }
    }

    private var skillSection: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PIGroup("技能文本") {
                TextField("可选，填写参考规则或技能正文", text: $skill, axis: .vertical)
                    .font(PIFont.body)
                    .foregroundStyle(PIColor.text)
                    .lineLimit(3...10)
                    .padding(.horizontal, PISpacing.s16)
                    .padding(.vertical, 14)
            }
            WorkspaceFieldNote(text: "仅用于文本提示，不授予系统或文件权限，请勿填写密钥。")
        }
    }
}

private struct PortableTeam: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct WorkspaceTeamEditor: View {
    @EnvironmentObject private var store: WorkspaceStore
    let team: WorkspaceBoard.Team?
    @State private var originalVersion: Int?
    @State private var name: String
    @State private var members: [String]
    @State private var document: PortableTeam?
    @State private var exporting = false

    init(team: WorkspaceBoard.Team?) {
        self.team = team
        _originalVersion = State(initialValue: team?.version)
        _name = State(initialValue: team?.name ?? "")
        _members = State(initialValue: team.map { t in [t.coordinator] + t.members.filter { $0 != t.coordinator } } ?? [])
    }

    var body: some View {
        let availableBots = (store.board?.bots ?? []).filter { !members.contains($0.id) }
        let stale = originalVersion != team?.version
        let missingMember = members.contains { id in store.board?.bots.contains { $0.id == id } != true }
        let canSave = !store.blocked && !stale && !missingMember && !members.isEmpty && !name.workspaceTrimmed.isEmpty && name.utf16.count <= 64
        WorkspacePage(spacing: PISpacing.s24) {
            if stale {
                PIInlineMessage(kind: .warning, text: "此团队已在别处修改。请返回后重新打开，核对最新配置。")
            } else if missingMember {
                PIInlineMessage(kind: .warning, text: "所选助手已移除。请从成员列表中移除该助手后再保存。")
            } else if store.board?.sharedLibrary == true {
                WorkspaceFieldNote(text: "当前配对下的所有项目共用团队成员与分工。已有群聊和任务保留原成员。")
            }
            if let team, !store.isLibrary {
                HStack(spacing: PISpacing.s12) {
                    PISecondaryButton(title: "发起群聊") {
                        store.open(.newTopic(nil, team.id))
                    }
                    if team.members.count >= 3 {
                        let supportsChief = store.board?.chiefId != nil
                        PIPrimaryButton(title: supportsChief ? "首席分工" : "交给团队") {
                            let seed = supportsChief ? WorkspaceSeed(teamID: team.id, dispatch: "chief") : WorkspaceSeed(teamID: team.id)
                            store.open(.compose(seed))
                        }
                    }
                }
                WorkspaceReviewSwitches(target: .team(team))
            }

            PIGroup("团队名称") {
                TextField("例如：轻量开发组", text: $name)
                    .font(PIFont.body)
                    .foregroundStyle(PIColor.text)
                    .padding(.horizontal, PISpacing.s16)
                    .padding(.vertical, 14)
                    .accessibilityLabel("团队名称")
            }

            VStack(alignment: .leading, spacing: PISpacing.s8) {
                PIGroup("成员与分工 · \(members.count)/6") {
                    if members.isEmpty {
                        PIListRow(
                            title: "尚未添加成员",
                            subtitle: "从下方点选助手加入团队",
                            isReadOnly: true,
                            showsDivider: false
                        )
                    } else {
                        ForEach(Array(members.enumerated()), id: \.element) { index, id in
                            let role = WorkspaceRoleKind.forIndex(index)
                            let bot = store.board?.bots.first { $0.id == id }
                            let botName = bot?.name ?? store.botName(id)
                            VStack(spacing: 0) {
                                HStack(spacing: PISpacing.s12) {
                                    WorkspaceBotIcon(
                                        name: botName,
                                        prompt: bot?.prompt ?? "",
                                        id: id,
                                        overrideTone: role.tone,
                                        size: 36
                                    )
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(botName)
                                            .font(PIFont.listTitle)
                                            .foregroundStyle(PIColor.text)
                                        PIStatusPill(text: role.title, tone: role.tone)
                                    }
                                    Spacer(minLength: PISpacing.s4)
                                    if index > 0 {
                                        Button {
                                            PIHaptics.selection()
                                            withAnimation(PIMotion.quick) {
                                                members.swapAt(index, index - 1)
                                            }
                                        } label: {
                                            Image(systemName: "arrow.up")
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(PIColor.text2)
                                                .frame(width: 34, height: 34)
                                                .background(PIColor.surface2, in: Circle())
                                                .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("上移\(botName)")
                                    }
                                    Button {
                                        PIHaptics.light()
                                        withAnimation(PIMotion.quick) {
                                            members.removeAll { $0 == id }
                                        }
                                    } label: {
                                        Image(systemName: "minus.circle.fill")
                                            .font(.system(size: 18))
                                            .foregroundStyle(PIColor.danger)
                                            .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("移除\(botName)")
                                }
                                .padding(.leading, PISpacing.s16)
                                .padding(.trailing, PISpacing.s8)
                                .padding(.vertical, 8)
                                if index < members.count - 1 {
                                    PIRowDivider(leadingInset: 62)
                                }
                            }
                        }
                    }
                }
                WorkspaceFieldNote(text: store.board?.chiefId != nil
                    ? "第一位是群首席。至少 3 人可由首席按任务分工。选择固定分工时按上面的顺序执行。"
                    : "第一位协调群聊并实现。执行任务至少需 3 位不同成员，第 4 位起可并行起草。")
            }

            if !availableBots.isEmpty {
                PIGroup("可添加的助手") {
                    ForEach(Array(availableBots.enumerated()), id: \.element.id) { index, bot in
                        VStack(spacing: 0) {
                            Button {
                                PIHaptics.selection()
                                withAnimation(PIMotion.quick) {
                                    members.append(bot.id)
                                }
                            } label: {
                                HStack(spacing: PISpacing.s12) {
                                    WorkspaceBotIcon(name: bot.name, prompt: bot.prompt, id: bot.id, size: 34)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(bot.name)
                                            .font(PIFont.listTitle)
                                            .foregroundStyle(members.count >= 6 ? PIColor.text2 : PIColor.text)
                                        Text(bot.prompt)
                                            .font(PIFont.caption)
                                            .foregroundStyle(PIColor.text2)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: PISpacing.s8)
                                    Image(systemName: "plus.circle.fill")
                                        .font(.system(size: 19))
                                        .foregroundStyle(members.count >= 6 ? PIColor.text3 : PIColor.accent)
                                        .accessibilityHidden(true)
                                }
                                .padding(.horizontal, PISpacing.s16)
                                .padding(.vertical, PISpacing.s12)
                                .frame(minHeight: 56)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(PIPressableButtonStyle())
                            .disabled(members.count >= 6)
                            if index < availableBots.count - 1 {
                                PIRowDivider(leadingInset: 62)
                            }
                        }
                    }
                }
            }

            if let team {
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    PIGroup("模板") {
                        PIListRow(
                            title: "导出已保存的团队模板",
                            icon: "square.and.arrow.up",
                            iconTint: PIColor.accent,
                            showsChevron: false,
                            showsDivider: false
                        ) {
                            Task {
                                do {
                                    document = try await PortableTeam(data: store.export(team.id))
                                    exporting = true
                                } catch {
                                    store.error = "未能导出，请刷新后重试。"
                                }
                            }
                        }
                    }
                    WorkspaceFieldNote(text: "包含角色提示和技能正文，不包含密钥、记忆、聊天或授权。")
                }
                if !stale {
                    WorkspaceDeleteGroup(
                        name: "团队", id: team.id, target: "team",
                        detail: store.board?.sharedLibrary == true
                            ? "所有项目都会移除该团队及其复盘偏好。成员助手、已有群聊、任务和交付物保留。"
                            : "删除后无法恢复。"
                    )
                }
            }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json, defaultFilename: "team") {
            if case .failure = $0 { store.error = "保存失败，请检查文件位置。" }
        }
        .navigationTitle(team?.name ?? "组建团队")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    guard canSave, let board = store.board else { return }
                    var c = WorkspaceCommand(.team, id: team?.id)
                    c.members = members
                    c.coordinator = members.first
                    c.name = name.workspaceTrimmed
                    Task { if await store.apply(c, snapshot: board) != nil { store.back() } }
                }
                .disabled(!canSave)
            }
        }
    }
}

/// Encode only the role text and group layout. Never serialize a live workspace Bot into a template.
struct WorkspaceStarterTemplate: Encodable, Identifiable, Sendable {
    struct Role: Encodable, Sendable {
        let ref: String
        let name: String
        let systemPrompt: String
        let skillText: String

        init(_ ref: String, _ name: String, _ prompt: String, skill: String = "") {
            self.ref = ref
            self.name = name
            systemPrompt = prompt
            skillText = skill
        }
    }

    struct Group: Encodable, Sendable {
        let name: String
        let members: [String]
        let coordinator: String
    }

    let format = "pibot-team"
    let version = 3
    let bots: [Role]
    let groups: [Group]
    var id: String { bots[0].ref }
    var name: String { groups.first?.name ?? bots[0].name }
    var summary: String { groups.isEmpty ? bots[0].systemPrompt : bots.map(\.name).joined(separator: " · ") }

    private init(_ lead: Role, team: String? = nil, others: [Role] = []) {
        let roles = [lead] + others
        bots = roles
        groups = team.map { [Group(name: $0, members: roles.map(\.ref), coordinator: lead.ref)] } ?? []
    }

    init(bot: WorkspaceBoard.Bot) {
        self.init(Role("bot", bot.name, bot.prompt, skill: bot.skill))
    }

    func encoded() throws -> Data { try JSONEncoder().encode(self) }

    // These are local role texts. Keep the source requirements in every exported role,
    // even when a team member is later used alone in a private conversation.
    private static func stockRole(_ ref: String, _ name: String, _ prompt: String, _ method: String) -> Role {
        Role(ref, name, prompt, skill: """
        \(method)
        只依据用户提供的材料。先核对证券代码、交易所、研究截止时点和期间。每项关键数据标明来源、披露日期、币种与单位，区分已披露事实、估算和假设。不要使用截止日之后才披露的信息。
        行情需注明交易日、频率及前复权、后复权或不复权口径，不混用价格序列。无行情或资料不全时列出缺口及影响，不杜撰行情、数据或出处。说明风险和结论的适用局限。仅供研究，不执行交易，不承诺收益。
        """)
    }

    static let stockCatalog: [Self] = [
        Self(stockRole("stock-lead", "投研主笔", "协调分工，整合公司、行业与估值证据，撰写可核验的个股研究报告。",
                       "先列投资逻辑和关键假设，再列反面证据、可比公司、估值方法与失效条件。保留尚未解决的分歧。"),
             team: "股票投研组", others: [
                stockRole("stock-check", "财务核验员", "独立验证数据、计算和验收条件，逐条说明通过依据或退回原因。",
                          "逐项复算同比、毛利率、每股指标和估值倍数，区分单季与累计、归母与扣非、万元与亿元。证据不足时明确标为未核实。"),
                stockRole("stock-audit", "风险审查员", "只读审查研究结论，识别遗漏的风险、选择性引用和过度推断。",
                          "检查时点偏差、样本偏差、分红除权和流动性影响，核对悲观情景与反证。指出需返工的具体段落和原因。"),
                stockRole("stock-industry", "行业研究员", "从行业周期、市场份额和竞争格局独立起草对照分析。",
                          "解释可比公司选择依据，对齐行业分类、业务结构和报告期。区分行业变化与公司自身改善，注明不能横向比较的项目。")
             ]),
        Self(stockRole("stock-research", "股票研究员", "拆解公司业务、竞争优势和估值假设，列出支持与反对的证据。",
                       "从业务分部、增长来源、竞争位置和资本开支出发。用同一时点的价格和可获得的财务数据估算市盈率或市净率，亏损时说明市盈率的局限。")),
        Self(stockRole("stock-financials", "财报分析师", "交叉核对三张报表，分析利润质量、现金流和偿债压力。",
                       "核对合并口径、会计政策与重述。区分单季、累计与滚动十二个月，比较归母净利润、扣非净利润与经营现金流，关注应收、存货和债务期限。")),
        Self(stockRole("stock-technical", "技术面分析师", "结合量价、趋势和回撤解读走势，说明指标与信号失效条件。",
                       "要求按日期排序的开高低收和成交量，标明样本窗口、缺失交易日、成交量是股还是手。列出均线和回撤算法，处理停牌与除权，样本不足时不推断信号。")),
        Self(stockRole("stock-risk", "风险评估师", "分析集中度、流动性和极端情景，找出可能放大损失的因素。",
                       "针对 A 股核对板块规则、涨跌停、停牌、解禁和质押风险，避免统一假定涨跌幅限制。按给定仓位测算压力情景，缺少持仓时仅讨论单一标的。"))
    ]

    static let generalCatalog: [Self] = [
        Self(Role("research", "研究助理", "对照材料，梳理观点、证据与分歧。区分事实和推测，标明出处与待核实项，不杜撰来源。")),
        Self(Role("writer", "写作助手", "按读者和场合拟写、润色文稿。保留原意、数字和限定条件，缺少的信息标记待补。")),
        Self(Role("analyst", "数据分析师", "核对数据口径、单位和时间范围。列出关键计算、异常和局限，区分相关性与因果关系。")),
        Self(Role("product", "产品策划", "把想法整理成用户场景、优先级、边界和验收标准。优先指出影响方案的未决问题。")),
        Self(Role("editor", "简报编辑", "围绕读者关心的问题组织材料，先列结论和证据，再给下一步建议。保留必要出处。"),
             team: "简报编辑组", others: [
                Role("factcheck", "事实验证员", "逐项核对原文、引用、数据和验收条件。无法核实的结论要列明缺少的证据。"),
                Role("proofread", "文字校对员", "独立审查逻辑、措辞、歧义和遗漏。按严重程度写明待改位置与理由。")
             ])
    ]

    static let catalog = stockCatalog + generalCatalog
}

private struct WorkspaceStarterLibrary: View {
    @EnvironmentObject private var store: WorkspaceStore
    @State private var installing: String?

    var body: some View {
        let general = WorkspaceStarterTemplate.generalCatalog
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            section("股票投研", items: WorkspaceStarterTemplate.stockCatalog)
            WorkspaceFieldNote(text: "请提供财报、公告或行情数据。助手仅分析所给材料，不接入实时行情或交易账户。")
        }
        section("精选助手", items: general.filter { $0.groups.isEmpty })
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            section("协作团队", items: general.filter { !$0.groups.isEmpty })
            WorkspaceFieldNote(text: "只创建 PI 助手和团队，可随时编辑。已有同名助手或团队时可直接查看。")
        }
    }

    private func section(_ title: String, items: [WorkspaceStarterTemplate]) -> some View {
        PIGroup(title) {
            ForEach(items) { item in
                row(item)
                if item.id != items.last?.id { PIRowDivider(leadingInset: 62) }
            }
        }
    }

    private func installed(_ item: WorkspaceStarterTemplate) -> WorkspaceRoute? {
        guard let board = store.board else { return nil }
        if item.groups.isEmpty { return board.bots.first { $0.name == item.name }.map { .bot($0.id) } }
        return board.teams.first { $0.name == item.name }.map { .team($0.id) }
    }

    private func row(_ item: WorkspaceStarterTemplate) -> some View {
        let route = installed(item)
        return HStack(spacing: PISpacing.s12) {
            if item.groups.isEmpty {
                WorkspaceBotIcon(name: item.name, id: item.id, size: 34)
            } else {
                WorkspaceTeamIconStack(bots: [], fallbackNames: item.bots.map(\.name), iconSize: 24)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name)
                    .font(PIFont.listTitle)
                    .foregroundStyle(PIColor.text)
                Text(item.summary)
                    .font(PIFont.caption)
                    .foregroundStyle(PIColor.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button {
                if let route { store.open(route) } else { install(item) }
            } label: {
                if installing == item.id {
                    ProgressView().controlSize(.small)
                } else {
                    Text(route == nil ? "一键导入" : "查看")
                        .font(PIFont.captionStrong)
                        .foregroundStyle(PIColor.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(PIColor.accentSoft, in: Capsule())
                }
            }
            .buttonStyle(PIPressableButtonStyle())
            .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
            .fixedSize()
            .disabled(installing != nil || store.blocked)
            .accessibilityLabel((route == nil ? "一键导入" : "查看") + item.name)
            .accessibilityIdentifier("workspace.template.\(item.id)")
        }
        .padding(.horizontal, PISpacing.s16)
        .padding(.vertical, PISpacing.s12)
    }

    private func install(_ item: WorkspaceStarterTemplate) {
        guard let board = store.board, installed(item) == nil, installing == nil, !store.blocked else { return }
        guard let data = try? item.encoded() else {
            store.error = "生成模板失败，请重试。"
            return
        }
        installing = item.id
        var command = WorkspaceCommand(.import)
        command.archive = data.base64EncodedString()
        command.language = "zh"
        Task {
            defer { installing = nil }
            if await store.apply(command, snapshot: board) != nil { PIHaptics.light() }
        }
    }
}

struct WorkspaceTemplateImport: View {
    @State private var source = 0
    @EnvironmentObject private var store: WorkspaceStore
    @State private var language = "zh"
    @State private var selecting = false
    @State private var loading = false
    @State private var preview: WorkspaceTemplate?
    @State private var data: Data?
    @State private var error: String?

    var body: some View {
        WorkspacePage(spacing: PISpacing.s24) {
            PISegmentedControl(
                items: [PISegmentedItem(value: 0, title: "精选模板"), PISegmentedItem(value: 1, title: "从文件导入")],
                selection: $source
            )
            WorkspaceFieldNote(text: store.board?.sharedLibrary == true
                ? "模板将导入共享库，当前配对下的所有项目都可使用。"
                : "模板将导入当前项目。")
            if source == 0 { WorkspaceStarterLibrary() } else { fileImport }
        }
        .navigationTitle("Bots 模板库")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if source == 1, let preview, let data {
                PIBottomActionBar {
                    PIPrimaryButton(
                        title: "确认导入 \(preview.bots.count) 个助手",
                        isEnabled: !store.blocked
                    ) {
                        var c = WorkspaceCommand(.import)
                        c.language = language
                        c.archive = data.base64EncodedString()
                        Task { if await store.apply(c) != nil { store.back() } }
                    }
                }
            }
        }
        .fileImporter(isPresented: $selecting, allowedContentTypes: [.data]) { result in
            guard case .success(let url) = result else { return }
            loading = true
            preview = nil
            data = nil
            error = nil
            Task {
                defer { loading = false }
                do {
                    let bytes = try await Self.read(url)
                    preview = try await store.preview(bytes, language: language)
                    data = bytes
                } catch {
                    self.error = "请检查大小、格式和必需技能。包含不支持的强制验收契约或权限时不会导入。"
                }
            }
        }
    }

    private var fileImport: some View {
        Group {
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                PIGroup("选择模板") {
                    WorkspacePickerRow(title: "首选语言", selection: $language, showsDivider: true) {
                        Text("中文").tag("zh")
                        Text("English").tag("en")
                    }
                    .disabled(loading)
                    .onChange(of: language) { _, _ in
                        preview = nil
                        data = nil
                    }

                    PIFormRow(showsDivider: false) {
                        VStack(alignment: .leading, spacing: PISpacing.s12) {
                            PISecondaryButton(title: "选择 .pibot、ZIP 或 JSON", isEnabled: !loading && !store.blocked) {
                                selecting = true
                            }
                            if loading {
                                HStack(spacing: PISpacing.s8) {
                                    ProgressView().controlSize(.small)
                                    Text("正在解析模板…")
                                        .font(PIFont.caption)
                                        .foregroundStyle(PIColor.text2)
                                }
                            }
                            if let error {
                                PIInlineMessage(kind: .danger, text: error)
                            }
                        }
                    }
                }
                WorkspaceFieldNote(text: store.board?.chiefId == nil
                    ? "支持 PiBot v3，最大 384 KB。由当前主机预览，不安装程序或授予权限。"
                    : "支持 PiBot v3 和含 name、prompt、可选 skill 的单助手 JSON，最大 384 KB。由当前主机预览，不安装程序或授予权限。")
            }

            if let preview {
                if !preview.warnings.isEmpty {
                    VStack(spacing: PISpacing.s8) {
                        ForEach(preview.warnings, id: \.self) { warning in
                            PIInlineMessage(kind: .warning, text: warning)
                        }
                    }
                }

                if !preview.teams.isEmpty {
                    PIGroup("团队预览 · \(preview.teams.count)") {
                        ForEach(Array(preview.teams.enumerated()), id: \.element.id) { index, team in
                            PIListRow(
                                title: team.name,
                                value: "\(team.members.count) 位成员",
                                icon: "person.3",
                                iconTint: PIColor.accent,
                                isReadOnly: true,
                                showsDivider: index < preview.teams.count - 1
                            )
                        }
                    }
                }

                if !preview.bots.isEmpty {
                    PIGroup("助手预览 · \(preview.bots.count)") {
                        ForEach(Array(preview.bots.enumerated()), id: \.element.id) { index, bot in
                            VStack(spacing: 0) {
                                DisclosureGroup {
                                    VStack(alignment: .leading, spacing: PISpacing.s8) {
                                        Text(bot.prompt)
                                            .font(PIFont.body)
                                            .foregroundStyle(PIColor.text)
                                            .textSelection(.enabled)
                                        if !bot.skill.isEmpty {
                                            Text(bot.skill)
                                                .font(PIFont.caption)
                                                .foregroundStyle(PIColor.text2)
                                                .textSelection(.enabled)
                                                .padding(PISpacing.s12)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .background(PIColor.surface2, in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous))
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.top, PISpacing.s8)
                                } label: {
                                    HStack(spacing: PISpacing.s12) {
                                        WorkspaceBotIcon(name: bot.name, prompt: bot.prompt, id: bot.id, size: 32)
                                        Text(bot.name)
                                            .font(PIFont.listTitle)
                                            .foregroundStyle(PIColor.text)
                                    }
                                }
                                .padding(.horizontal, PISpacing.s16)
                                .padding(.vertical, PISpacing.s12)
                                if index < preview.bots.count - 1 {
                                    PIRowDivider()
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private static func read(_ url: URL) async throws -> Data {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: 393217), !data.isEmpty, data.count <= 393216 else {
            throw CocoaError(.fileReadTooLarge)
        }
        return data
    }
}
