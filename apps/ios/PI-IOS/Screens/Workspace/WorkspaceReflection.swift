import SwiftUI
import PIiOSCore

private extension WorkspaceBoard.Reflection {
    @MainActor var badge: PIStatusPill {
        switch status {
        case "running": PIStatusPill(text: "复盘中", tone: .accent, showsSpinner: true)
        case "ready": PIStatusPill(text: "已复盘", icon: "checkmark.circle", tone: .success)
        case "failed": PIStatusPill(text: "复盘失败", icon: "exclamationmark.circle", tone: .danger)
        case "interrupted": PIStatusPill(text: "复盘中断", icon: "pause.circle", tone: .warning)
        default: PIStatusPill(text: "状态待核对")
        }
    }
}

struct WorkspaceReviewLimits {
    var idleMinutes = 15
    var hours = 1
    var count = 1
    var tokenLimit = 64_000
    var unlimitedTokens = false

    var hasUnlimited: Bool { hours == 0 || count == 0 || unlimitedTokens }
    var validDuration: Bool { hours == 0 || idleMinutes < hours * 60 }
    var validTokens: Bool { unlimitedTokens || (4096...128000).contains(tokenLimit) }
    var summary: String {
        let duration = hours == 0 ? "授权时长不限" : "授权 \(hours) 小时"
        let calls = count == 0 ? "次数不限" : "最多 \(count) 次"
        let tokens = unlimitedTokens ? "单次 Token 不限" : "单次最多 \(tokenLimit.formatted()) Token"
        return "空闲 \(idleMinutes) 分钟后复盘，\(duration)，\(calls)，\(tokens)。"
    }
    func command(for board: WorkspaceBoard) -> WorkspaceCommand? {
        guard board.idleReview == nil, board.reviewStorageLimited != true, board.reviewSettings?.hasEnabledTargets != false,
              validDuration, validTokens, !hasUnlimited || board.supportsUnlimitedReview == true else { return nil }
        var command = WorkspaceCommand(.idleReview)
        command.enabled = true
        command.minutes = hours * 60
        command.intervalMinutes = idleMinutes
        command.count = count
        command.maxTokens = unlimitedTokens ? 0 : tokenLimit
        return command
    }
}

struct WorkspaceReflectionScreen: View {
    @Environment(WorkspaceStore.self) private var store
    @State private var limits = WorkspaceReviewLimits()
    @State private var localModel = WorkspaceLocalModelSelection()
    @State private var page = 0
    @State private var confirmation: Authorization?

    init(page: Int = 0) { _page = State(initialValue: page) }

    private struct Authorization {
        let board: WorkspaceBoard
        let command: WorkspaceCommand
        let summary: String
    }

    private let materials = "只将已保存的目标、验收条件、交付文本与返工证据发送给所选模型。不会读取项目文件、对话或记忆。"
    private func coverage(_ board: WorkspaceBoard) -> String {
        guard let settings = board.reviewSettings else { return "当前主机按整个项目复盘，更新 PI-adaptor 后可按助手和团队设置。" }
        if !settings.hasEnabledTargets { return "已暂停全部对象的复盘。" }
        let evolving = settings.bots.values.filter(\.canEvolve).count + settings.teams.values.filter(\.canEvolve).count
        return "已选 \(settings.enabledBotCount) 个助手、\(settings.enabledTeamCount) 个团队，其中 \(evolving) 个开启持续进化。"
    }

    private var canAuthorizeWithLocalModel: Bool {
        !store.blocked && localModel.isValid(in: store.providers)
    }

    var body: some View {
        WorkspacePage {
            if let board = store.board {
                if board.reviewStorageLimited == true {
                    PIInlineMessage(kind: .warning, text: "剩余空间不足，已暂停派发复盘。请先清理不需要的讨论或任务记录。")
                }
                if board.reviewSettings != nil {
                    PISegmentedControl(items: [
                        PISegmentedItem(value: 0, title: "复盘范围"),
                        PISegmentedItem(value: 1, title: "运行配置"),
                        PISegmentedItem(value: 2, title: "复盘记录")
                    ], selection: $page)
                    switch page {
                    case 0: targets(board)
                    case 2: history(board)
                    default: configuration(board)
                    }
                } else {
                    configuration(board)
                    history(board)
                }
            }
        }
        .navigationTitle("闲时复盘")
        .piKeyboardDoneToolbar()
        .refreshable { await store.refresh(models: true) }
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
        .confirmationDialog(
            "授权当前主机闲时复盘？",
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
            titleVisibility: .visible,
            presenting: confirmation
        ) { request in
            Button("确认授权") { Task { await store.apply(request.command, snapshot: request.board) } }
        } message: { request in
            Text(request.summary)
        }
    }

    @ViewBuilder
    private func targets(_ board: WorkspaceBoard) -> some View {
        let granted = board.idleReview != nil
        PICard {
            HStack(spacing: PISpacing.s8) {
                PIStatusPill(text: granted ? "已授权" : "未授权", icon: "moon.stars.fill", tone: granted ? .success : .neutral)
                Spacer()
                Button { page = 1 } label: {
                    Text(granted ? "查看或撤销授权" : "配置并授权").piCaptionStrong(PIColor.accent)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minHeight: PIMetrics.minHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PIPressableButtonStyle())
                .accessibilityIdentifier("workspace.reflection.configure")
            }
            Text(coverage(board)).piCaptionStrong(PIColor.text)
            Text("复盘分析已结束的任务。持续进化会提炼经验并按需生成改进稿。" + (granted ? "" : "授权后才会运行。")).piCaption()
        }
        WorkspaceReviewScopeList(board: board)
    }

    private func prepare(_ board: WorkspaceBoard) {
        guard canAuthorizeWithLocalModel, var command = limits.command(for: board) else { return }
        localModel.configure(&command, providers: store.providers)
        let selectedProvider = localModel.provider(in: store.providers)
        let summary = """
        \(localModel.modelID) · \(selectedProvider?.baseUrl ?? "")
        \(coverage(board))\(limits.summary)
        \(materials)
        手机离线时也可能产生费用。授权仅保存在当前主机进程，可随时撤销，服务重启后失效。不会自动写入项目或记忆。
        """
        confirmation = Authorization(board: board, command: command, summary: summary)
    }

    @ViewBuilder
    private func configuration(_ board: WorkspaceBoard) -> some View {
        if let grant = board.idleReview {
            activeGrant(grant, board: board)
        } else {
            let unlimited = board.supportsUnlimitedReview == true
            PIInlineMessage(kind: .info, text: coverage(board))
            WorkspaceModelPickerGroup(
                title: "复盘模型",
                providerID: $localModel.providerID,
                modelID: $localModel.modelID
            )
            PIGroup("触发条件与额度") {
                PIPickerRow(
                    title: "空闲时长",
                    selection: $limits.idleMinutes,
                    displayValue: "\(limits.idleMinutes) 分钟"
                ) {
                    ForEach([5, 15, 30, 60], id: \.self) { Text("\($0) 分钟").tag($0) }
                }
                PIPickerRow(
                    title: "授权时长",
                    selection: $limits.hours,
                    displayValue: limits.hours == 0 ? "不限" : "\(limits.hours) 小时"
                ) {
                    ForEach([1, 6, 12, 24], id: \.self) { Text("\($0) 小时").tag($0) }
                    if unlimited { Text("不限").tag(0) }
                }
                PIPickerRow(
                    title: "复盘次数",
                    selection: $limits.count,
                    displayValue: limits.count == 0 ? "不限" : "\(limits.count) 次"
                ) {
                    ForEach(1...10, id: \.self) { Text("\($0) 次").tag($0) }
                    if unlimited { Text("不限").tag(0) }
                }
                if unlimited {
                    WorkspaceToggleRow(title: "单次 Token 不限", isOn: $limits.unlimitedTokens, showsDivider: !limits.unlimitedTokens)
                }
                if !limits.unlimitedTokens {
                    WorkspaceNumberRow(title: "每次 Token 上限", value: $limits.tokenLimit, showsDivider: false)
                }
            }
            if !limits.validTokens { PIInlineMessage(kind: .warning, text: "每次 Token 上限为 4,096 至 128,000。") }
            if !limits.validDuration { PIInlineMessage(kind: .warning, text: "授权时间需要长于空闲时长，请延长授权或缩短等待时间。") }
            if limits.hasUnlimited {
                PIInlineMessage(kind: .warning, text: "已选择不限。手机离线后仍可能持续计费，模型本身的上下文和输出限制仍然有效。")
            }
            PIInlineMessage(kind: .info, text: "仅发送目标、验收条件、交付与返工记录，不读项目文件或对话；重启后失效。")
            PIPrimaryButton(title: "核对并授权闲时复盘", isEnabled: limits.command(for: board) != nil && canAuthorizeWithLocalModel,
                            identifier: "workspace.reflection.authorize") { prepare(board) }
        }
    }

    private func activeGrant(_ grant: WorkspaceBoard.IdleReview, board: WorkspaceBoard) -> some View {
        let until = grant.until == 0 ? nil : Date(timeIntervalSince1970: Double(grant.until) / 1000)
        let tokens = grant.maxTokens == 0 ? "单次 Token 不限" : "单次最多 \(grant.maxTokens.formatted()) Token"
        return VStack(alignment: .leading, spacing: PISpacing.s12) {
            PICard {
                TimelineView(.explicit([Date.now, until].compactMap { $0 }.sorted())) { context in
                    let expired = until.map { context.date >= $0 } ?? false
                    HStack(spacing: PISpacing.s8) {
                        PIStatusPill(text: expired ? "授权已到期" : "已授权", icon: "clock", tone: expired ? .neutral : .success)
                        Spacer(minLength: 0)
                        Text(grant.unlimitedCount == true ? "次数不限" : "剩余 \(expired ? 0 : grant.remaining) 次").piCaptionStrong().monospacedDigit()
                    }
                }
                Text(until.map { "到期时间 " + $0.formatted(date: .abbreviated, time: .shortened) } ?? "授权时长不限").piRowTitle()
                Text("空闲 \(grant.intervalMinutes) 分钟 · " + tokens).piCaption()
                Text("\(grant.modelId) · \(grant.baseUrl)").font(PIFont.metaMono).foregroundStyle(PIColor.text2)
                if grant.remaining == 0 && grant.unlimitedCount != true {
                    PIInlineMessage(kind: .info, text: "次数已用完，仍可撤销正在进行的复盘。")
                }
                PIDecisionButton(kind: .danger, title: "撤销闲时复盘授权", isEnabled: !store.blocked) {
                    var command = WorkspaceCommand(.idleReview, id: grant.id)
                    command.enabled = false
                    Task { await store.apply(command, snapshot: board) }
                }
                .accessibilityIdentifier("workspace.reflection.revoke")
            }
        }
    }

    @ViewBuilder
    private func history(_ board: WorkspaceBoard) -> some View {
        let reviewed = board.runs.filter { $0.reflection != nil }.sorted { ($0.reflection?.at ?? 0) > ($1.reflection?.at ?? 0) }
        let waiting = board.runs.filter {
            $0.reflection == nil && ["completed", "accepted", "failed"].contains($0.status) &&
                (board.reviewSettings == nil || board.reviewSettings?.preference(for: $0)?.review == true)
        }
        if reviewed.isEmpty && waiting.isEmpty {
            PIEmptyState(title: "暂无符合条件的任务", icon: "checklist")
        } else {
            if !reviewed.isEmpty { taskList("复盘记录", runs: reviewed) }
            if !waiting.isEmpty { taskList("待复盘", runs: waiting) }
        }
    }

    private func taskList(_ title: String, runs: [WorkspaceBoard.Run]) -> some View {
        PIGroup("\(title) · \(runs.count)") {
            ForEach(Array(runs.enumerated()), id: \.element.id) { index, run in
                PIListRow(
                    title: String(run.goal.prefix(60)),
                    subtitle: "\(owner(run, board: store.board)) · \(run.stateTitle) · 第 \(run.taskRevision + 1) 版",
                    showsChevron: true,
                    showsDivider: index < runs.count - 1,
                    action: { store.open(.task(run.id)) }
                ) {
                    if let reflection = run.reflection { reflection.badge }
                }
            }
        }
    }

    private func owner(_ run: WorkspaceBoard.Run, board: WorkspaceBoard?) -> String {
        if run.teamId.isEmpty { return run.member(run.botId ?? run.coordinator) }
        return board?.teams.first { $0.id == run.teamId }?.name ?? "已移除团队"
    }
}

struct WorkspaceReflectionCard: View {
    @Environment(WorkspaceStore.self) private var store
    let run: WorkspaceBoard.Run
    @State private var showRevision = true

    var body: some View {
        if let reflection = run.reflection {
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                PISectionHeader(text: "闲时复盘")
                PICard {
                    let dateText = Date(timeIntervalSince1970: Double(reflection.at) / 1000).formatted(date: .abbreviated, time: .shortened)
                    let metaText = reflection.tokens > 0
                        ? "\(dateText) · \(PIFormat.compactTokens(reflection.tokens)) Token"
                        : dateText
                    HStack(spacing: PISpacing.s8) {
                        reflection.badge
                        Spacer(minLength: PISpacing.s4)
                        Text(metaText)
                            .monospacedDigit()
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .font(PIFont.metaSmall)
                    .foregroundStyle(PIColor.text2)
                    if !reflection.note.isEmpty {
                        let issue = ["interrupted", "failed"].contains(reflection.status)
                        PIInlineMessage(kind: issue ? .warning : .info, text: reflection.note)
                    }
                    if reflection.status == "ready" { result(reflection) }
                }
            }
        }
    }

    @ViewBuilder
    private func result(_ reflection: WorkspaceBoard.Reflection) -> some View {
        let settings = store.board?.reviewSettings
        let canEvolve = settings == nil || settings?.preference(for: run)?.canEvolve == true
        if !reflection.analysis.isEmpty {
            PICardLabel(text: "复盘与改进建议")
            PIMarkdownView(text: reflection.analysis)
        }
        if !reflection.lesson.isEmpty {
            PIRowDivider(leadingInset: 0)
            PICardLabel(text: "可复用的经验")
            Text(reflection.lesson).piBody()
                .textSelection(.enabled)
            if canEvolve {
                PISecondaryButton(title: "编辑经验并保存为记忆") {
                    store.open(.memory(nil, reflection.lesson, run.id))
                }
            }
        }
        if !reflection.revision.isEmpty { comparison(reflection.revision) }
        if let followUp = store.board?.runs.first(where: { $0.sourceRunId == run.id }) {
            PISecondaryButton(title: "查看改进任务 · \(followUp.stateTitle)") { store.open(.task(followUp.id)) }
        } else if !canEvolve {
            PIInlineMessage(kind: .info, text: "此任务所属对象的持续进化已暂停。")
        } else if !reflection.analysis.isEmpty || !reflection.revision.isEmpty {
            PIPrimaryButton(title: "创建改进草稿", isEnabled: !store.blocked, identifier: "workspace.reflection.improve") {
                Task {
                    guard let board = await store.apply(.init(.improve, id: run.id)),
                          let followUp = board.runs.first(where: { $0.sourceRunId == run.id }),
                          store.routes.last == .task(run.id) else { return }
                    store.open(.task(followUp.id))
                }
            }
        }
    }

    private func comparison(_ revision: String) -> some View {
        let hasOriginal = !run.artifact.isEmpty && run.stage != "merge"
        return DisclosureGroup {
            VStack(alignment: .leading, spacing: PISpacing.s12) {
                if hasOriginal {
                    PISegmentedControl(items: [
                        PISegmentedItem(value: false, title: "原稿"),
                        PISegmentedItem(value: true, title: "改进稿")
                    ], selection: $showRevision)
                }
                Text(verbatim: showRevision || !hasOriginal ? revision : run.artifact).piBody()
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, PISpacing.s8)
        } label: {
            Label(hasOriginal ? "对比原稿和改进稿" : "查看改进稿", systemImage: "doc.on.doc")
                .font(PIFont.captionStrong)
                .foregroundStyle(PIColor.accent)
                .frame(minHeight: PIMetrics.minHitTarget)
        }
    }
}
