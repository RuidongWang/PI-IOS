import SwiftUI
import UIKit
import PIiOSCore

private func runLabel(_ status: String, running: String = "进行中") -> String {
    switch status {
    case "draft": "待开始"
    case "planning": "规划中"
    case "planned": "计划待确认"
    case "running": running
    case "paused": "已暂停"
    case "budget": "等待补充预算"
    case "approval": "待验收"
    case "conflict": "需要解决冲突"
    case "uncertain": "请核对上次执行"
    case "failed": "未通过"
    case "completed": "文本验证通过并交付"
    case "accepted": "已人工接收"
    case "canceled": "已取消"
    default: "状态待核对"
    }
}

extension WorkspaceInboxSnapshot.Item {
    var stateTitle: String { runLabel(status) }
}

extension WorkspaceBoard.Run {
    func member(_ id: String) -> String { id == "user" ? "我" : members.first { $0.id == id }?.name ?? "原成员" }
    var dispatchTitle: String { WorkspaceDispatch(dispatch).title }
    func taskModels(planningOnly: Bool = false) -> [WorkspaceTaskModel] {
        modelMembers(planningOnly: planningOnly).map {
            WorkspaceTaskModel($0, providerId: providerId, baseUrl: baseUrl, modelId: modelId)
        }
    }
    func recordedModel(_ step: WorkspaceBoard.Step) -> String? {
        guard step.author != "user", let provider = step.providerId, let model = step.modelId else { return nil }
        return WorkspaceTaskModel.description(provider: provider, model: model, thinking: step.thinking)
    }
    var stateTitle: String { runLabel(status, running: (repairs > 0 ? "返工 · " : "") + WorkspaceTaskDetail.stage(stage)) }
    var statusDetail: String? {
        note.isEmpty || note == stateTitle ? nil : note
    }
    var budgetSummary: String {
        let limits = WorkspaceBudgetText.limits(requests: maxRequests, tokens: maxTokens, seconds: maxSeconds,
                                                repairs: maxRepairs, unlimitedRepairs: unlimitedRepairs == true)
        let usage = "已请求 \(requests.formatted()) 次，已用 \(tokens.formatted()) Token，已结算 \((elapsed / 1000).formatted()) 秒，已返工 \(repairs) 次。"
        return limits + "。" + usage + (maxRequests == 0 || maxTokens == 0 || maxSeconds == 0 || unlimitedRepairs == true ? "请留意模型费用。" : "")
    }
    var report: String { report(including: []) }
    func report(including earlier: [WorkspaceBoard.Step]) -> String {
        var lines = ["# " + goal, stateTitle, statusDetail ?? "",
                     "请求 \(requestUsage) · Token \(WorkspaceTokenBudget.usage(tokens, limit: maxTokens)) · 已结算时长 \(durationUsage) · 返工 \(repairUsage)",
                     "验收条件："] + criteria
        lines.append(dispatchTitle + " · " + member(coordinator))
        lines += taskModels().map { $0.bot.name + " · " + $0.label() }
        if let assignment {
            lines += assignment.writers.map { "撰写 · " + member($0.botId) + " · " + $0.task }
            lines.append("独立验证 · " + member(assignment.testerId))
            lines.append("只读审查 · " + member(assignment.reviewerId))
        } else if dispatch == "direct" {
            lines.append("单人交付仅核对文本规则，需人工验收。")
        }
        if !destination.isEmpty { lines.append("交付目标：" + destination) }
        lines.append("当前内容标识：" + digest)
        let remaining = (archivedStepCount ?? 0) - earlier.count
        if remaining > 0 { lines.append("还有 \(remaining) 条较早的步骤未载入，可在任务详情中查看。") }
        for step in earlier + steps {
            lines.append("第 \(step.taskRevision + 1) 版 / 第 \(step.attempt + 1) 次 / " + member(step.author) + " · " + WorkspaceTaskDetail.stage(step.kind))
            if let model = recordedModel(step) { lines.append(model) }
            lines += [step.digest, step.text] + step.evidence
        }
        lines.append("文本核对和模型意见不代表已执行项目测试或已部署。")
        return lines.joined(separator: "\n")
    }
}

struct WorkspaceTaskDetail: View {
    @EnvironmentObject private var store: WorkspaceStore
    let id: String
    @State private var confirmation: WorkspaceCommand.Action?
    @State private var confirmingBoard: WorkspaceBoard?
    @State private var showsRawArtifact = false
    @State private var copiedDigest = false
    @State private var revisionTarget: RevisionTarget?
    @State private var revisionNote = ""
    @State private var earlierSteps: [WorkspaceBoard.Step] = []
    @State private var loadingSteps = false

    private struct RevisionTarget: Identifiable {
        let snapshot: WorkspaceBoard
        let run: WorkspaceBoard.Run
        var id: String { run.digest }
    }

    nonisolated static func stage(_ key: String) -> String {
        switch key {
        case "plan": "规划"
        case "write": "撰写"
        case "merge": "合并草稿"
        case "test": "逐项验证"
        case "review": "独立审查"
        case "revise": "退回修改"
        default: "等待确认"
        }
    }

    var body: some View {
        if let task = store.board?.runs.first(where: { $0.id == id }) {
            WorkspacePage {
                overviewCard(task)
                if !task.artifact.isEmpty && task.stage != "merge" { artifactCard(task) }
                if task.reflection != nil { WorkspaceReflectionCard(run: task) }
                if !task.plan.isEmpty { planCard(task) }
                if task.assignment != nil { assignmentGroup(task) }
                criteriaGroup(task)
                if !task.steps.isEmpty { historyGroup(task) }
                configurationGroup(task)
                footerGroup(task)
            }
            .refreshable { await store.refresh(models: true) }
            .onChange(of: task.archivedStepCount) { _, _ in earlierSteps = [] }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !task.terminal {
                    decisionBar(task)
                }
            }
            .navigationTitle(task.dispatch == "direct" ? "单人任务" : "团队任务")
            .sheet(item: $revisionTarget) { revisionSheet($0.run, snapshot: $0.snapshot) }
            .toolbar {
                if !task.terminal && task.confirmation == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("编辑") { store.open(.compose(.init(runID: id))) }
                    }
                }
            }
            .confirmationDialog(
                "核对本次操作",
                isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
                titleVisibility: .visible,
                presenting: confirmation
            ) { action in
                Button(buttonName(action), role: action == .cancel ? .destructive : nil) {
                    guard let snapshot = confirmingBoard,
                          let original = snapshot.runs.first(where: { $0.id == id }) else { return }
                    var command = WorkspaceCommand(action, id: id)
                    if action == .accept { command.digest = original.digest }
                    Task { await store.apply(command, snapshot: snapshot) }
                }
            } message: { action in
                Text(prompt(action, task: confirmingBoard?.runs.first(where: { $0.id == id }) ?? task))
            }
        } else {
            WorkspacePage {
                PIEmptyState(title: "任务已移除", icon: "tray")
                    .padding(.top, PISpacing.s32)
            }
        }
    }

    private func confirm(_ action: WorkspaceCommand.Action) {
        confirmingBoard = store.board
        confirmation = action
    }

    private func buttonName(_ action: WorkspaceCommand.Action) -> String {
        switch action {
        case .plan: "只生成计划"
        case .start: "确认开始"
        case .resume: "重新核对后继续"
        case .accept: "我已核对，确认接收"
        default: "取消任务"
        }
    }

    private func prompt(_ action: WorkspaceCommand.Action, task: WorkspaceBoard.Run) -> String {
        switch action {
        case .cancel: return "停止后不会自动重试，也不会回滚已发生的操作。"
        case .accept:
            let file = task.path.isEmpty ? "仅接收文稿，不写入项目。" : "将创建 \(task.destination)，不覆盖已有文件。"
            if task.dispatch == "direct" {
                return "\(file)\n内容标识 \(task.digest.prefix(12))。单人任务仅核对文本规则，请自行审核并确认交付。"
            }
            return "\(file)\n内容标识 \(task.digest.prefix(12))。模型意见不代表运行过项目测试；非自动条件按人工验收记录。"
        default:
            let planning = action == .plan || (action == .resume && task.planOnly)
            let models = WorkspaceTaskModel.serviceSummary(task.taskModels(planningOnly: planning), providers: store.providers)
            if planning {
                return "\(models)\n\(task.budgetSummary)\n本次只生成计划，计入任务预算。生成后将等待你确认，不会直接执行或写入文件。"
            }
            let source = task.path.isEmpty ? "" : "如文件已存在，其内容将发送至模型。"
            let owner = task.dispatch == "chief" && (task.assignment == nil || task.status == "conflict") ? "首席可从以下服务中分配任务" : "本次授权的模型服务"
            return "\(owner)\n\(models)\n\(task.budgetSummary)\n\(source)写文件仍需另行确认。"
        }
    }

    // MARK: - 概览卡

    private func overviewCard(_ task: WorkspaceBoard.Run) -> some View {
        PICard {
            VStack(alignment: .leading, spacing: PISpacing.s12) {
                HStack(spacing: PISpacing.s8) {
                    WorkspaceRunStatusPill(run: task)
                    if task.sourceRunId?.isEmpty == false {
                        PIStatusPill(text: task.status == "draft" ? "改进草稿" : "复盘改进", tone: .accent)
                    }
                    if task.automatic {
                        PIStatusPill(text: "限时委托", icon: "clock", tone: .warning)
                    }
                    Spacer(minLength: PISpacing.s4)
                    Text("第 \(task.taskRevision + 1) 版")
                        .font(PIFont.metaSmall)
                        .monospacedDigit()
                        .foregroundStyle(PIColor.text3)
                }

                Text(task.goal)
                    .font(PIFont.display)
                    .foregroundStyle(PIColor.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                if let lead = task.members.first(where: { $0.id == task.coordinator }) {
                    HStack(spacing: PISpacing.s8) {
                        WorkspaceBotIcon(name: lead.name, prompt: lead.prompt, id: lead.id, size: 24)
                        Text(lead.name).piCaptionStrong(PIColor.text)
                        Text(task.dispatchTitle).piCaption()
                    }
                }
                if task.dispatch == "direct" {
                    if let model = task.taskModels().first {
                        Text(model.label(store.providers)).piCaptionStrong()
                    }
                    WorkspaceFieldNote(text: "单人执行，仅自动核对文本规则。请在交付前人工审核。")
                }

                if let step = task.steps.last, step.kind == "revise", step.taskRevision == task.taskRevision {
                    PIInlineMessage(kind: .warning, text: "修改意见 · \(step.text)")
                }

                if let detail = task.statusDetail {
                    if ["conflict", "budget", "uncertain", "failed"].contains(task.status) {
                        PIInlineMessage(kind: task.status == "failed" ? .danger : .warning, text: detail)
                    } else {
                        Text(detail).piBody(PIColor.text2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                WorkspaceStagePipeline(run: task)
                WorkspaceBudgetBar(run: task)
            }
        }
    }

    // MARK: - 执行计划

    @ViewBuilder
    private func assignmentGroup(_ task: WorkspaceBoard.Run) -> some View {
        if let assignment = task.assignment {
            PIGroup("首席分工") {
                ForEach(assignment.writers, id: \.botId) { writer in
                    assignee(task, botID: writer.botId, title: "撰写", note: writer.task, tone: .accent)
                    PIRowDivider(leadingInset: 58)
                }
                assignee(task, botID: assignment.testerId, title: "独立验证", tone: .success)
                PIRowDivider(leadingInset: 58)
                assignee(task, botID: assignment.reviewerId, title: "只读审查", tone: .warning)
            }
        }
    }

    private func assignee(_ task: WorkspaceBoard.Run, botID: String, title: String, note: String = "", tone: PIPillTone) -> some View {
        HStack(alignment: .top, spacing: PISpacing.s12) {
            let bot = task.members.first { $0.id == botID }
            WorkspaceBotIcon(name: task.member(botID), prompt: bot?.prompt ?? "", id: botID, size: 30)
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                HStack(spacing: PISpacing.s8) {
                    Text(task.member(botID)).piRowTitle()
                    Spacer(minLength: 0)
                    PIStatusPill(text: title, tone: tone)
                }
                if !note.isEmpty {
                    Text(note).piBody(PIColor.text2)
                        .textSelection(.enabled)
                }
                if let bot {
                    let model = WorkspaceTaskModel(bot, providerId: task.providerId, baseUrl: task.baseUrl, modelId: task.modelId)
                    Text(model.label(store.providers)).piCaption()
                }
            }
        }
        .piRowInsets()
    }

    private func planCard(_ task: WorkspaceBoard.Run) -> some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PISectionHeader(text: "执行计划")
            PICard {
                PIMarkdownView(text: task.plan)
            }
        }
    }

    // MARK: - 交付文稿

    private func artifactCard(_ task: WorkspaceBoard.Run) -> some View {
        let isDraft = task.digest.isEmpty || task.status == "draft"
        let draftTitle = task.sourceRunId?.isEmpty == false ? "改进草稿" : "待修改文稿"
        let title = isDraft ? draftTitle : "交付文稿"
        let isStructuredCode = [".json", ".swift", ".ts", ".py"].contains { task.destination.hasSuffix($0) }
        let useRaw = showsRawArtifact || isStructuredCode

        return VStack(alignment: .leading, spacing: PISpacing.s8) {
            if isStructuredCode {
                PISectionHeader(text: title)
            } else {
                WorkspaceSectionAction(title: title, actionTitle: showsRawArtifact ? "切换预览" : "查看原文") {
                    PIHaptics.selection()
                    showsRawArtifact.toggle()
                }
            }
            PICard {
                if !task.destination.isEmpty {
                    Label(task.destination, systemImage: "doc.text")
                        .font(PIFont.metaMono)
                        .foregroundStyle(PIColor.text2)
                        .textSelection(.enabled)
                }
                if useRaw {
                    Text(task.artifact)
                        .font(PIFont.codeMono)
                        .foregroundStyle(PIColor.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    PIMarkdownView(text: task.artifact)
                }
                PIRowDivider(leadingInset: 0)
                artifactActions(task)
            }
        }
    }

    private func artifactActions(_ task: WorkspaceBoard.Run) -> some View {
        HStack(spacing: PISpacing.s12) {
            if !task.digest.isEmpty {
                Button {
                    UIPasteboard.general.string = task.digest
                    PIHaptics.selection()
                    copiedDigest = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copiedDigest = false
                    }
                } label: {
                    Label(copiedDigest ? "已复制" : String(task.digest.prefix(10)), systemImage: copiedDigest ? "checkmark" : "number")
                        .font(PIFont.metaMono)
                        .foregroundStyle(copiedDigest ? PIColor.success : PIColor.text2)
                        .frame(minHeight: PIMetrics.minHitTarget)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("复制内容摘要 \(task.digest.prefix(12))")
            }
            Spacer(minLength: 0)
            ShareLink(item: task.artifact) {
                Text("分享文本")
                    .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
            }
            Button { store.open(.memory(nil, task.artifact, id)) } label: {
                Text("记到项目记忆")
                    .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
            }
        }
        .font(PIFont.captionStrong)
        .foregroundStyle(PIColor.accent)
        .buttonStyle(PIPressableButtonStyle())
    }

    // MARK: - 验收条件

    private func criteriaGroup(_ task: WorkspaceBoard.Run) -> some View {
        PIGroup("验收条件 · \(task.criteria.count)") {
            ForEach(Array(task.criteria.enumerated()), id: \.offset) { index, rule in
                WorkspaceCriterionRow(raw: rule, showsDivider: index < task.criteria.count - 1)
            }
        }
    }

    // MARK: - 步骤与证据

    private func historyGroup(_ task: WorkspaceBoard.Run) -> some View {
        let remaining = (task.archivedStepCount ?? 0) - earlierSteps.count
        let reversedSteps = Array((earlierSteps + task.steps).reversed())
        return VStack(alignment: .leading, spacing: PISpacing.s8) {
            PIGroup("步骤与证据 · \(reversedSteps.count + remaining)") {
                ForEach(Array(reversedSteps.enumerated()), id: \.element.id) { index, step in
                    let expired = step.taskRevision != task.taskRevision || step.attempt != task.attempt
                    let stepTone: PIPillTone = expired ? .neutral : (step.passed ? .success : .warning)
                    VStack(spacing: 0) {
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: PISpacing.s8) {
                                if let model = task.recordedModel(step) {
                                    Text(model)
                                        .font(PIFont.metaMono)
                                        .foregroundStyle(PIColor.text2)
                                        .textSelection(.enabled)
                                }
                                Text(step.text).piBody()
                                    .textSelection(.enabled)
                                ForEach(Array(step.evidence.enumerated()), id: \.offset) { _, value in
                                    Text(value).piCaption()
                                        .padding(.horizontal, PISpacing.s12)
                                        .padding(.vertical, 8)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(PIColor.surface2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .textSelection(.enabled)
                                }
                                Text("\(PIFormat.compactTokens(step.tokens)) Token · \(step.digest.prefix(12))")
                                    .font(PIFont.metaMono)
                                    .foregroundStyle(PIColor.text3)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, PISpacing.s8)
                        } label: {
                            let authorBot = task.members.first { $0.id == step.author }
                            let authorName = authorBot?.name ?? task.member(step.author)
                            HStack(spacing: PISpacing.s12) {
                                ZStack(alignment: .bottomTrailing) {
                                    if step.author == "user" {
                                        WorkspaceAvatar(style: .icon("person.fill"), size: 34)
                                    } else {
                                        WorkspaceBotIcon(
                                            name: authorName,
                                            prompt: authorBot?.prompt ?? "",
                                            id: authorBot?.id ?? step.author,
                                            size: 34
                                        )
                                    }
                                    Image(systemName: step.passed ? "checkmark.circle.fill" : "arrow.uturn.backward.circle.fill")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(stepTone.foreground)
                                        .background(PIColor.surface, in: Circle())
                                        .offset(x: 4, y: 4)
                                        .accessibilityHidden(true)
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(Self.stage(step.kind)) · \(authorName)").piRowTitle()
                                    Text("第 \(step.taskRevision + 1) 版 · 尝试 \(step.attempt + 1)" + (expired ? " · 历史记录" : step.passed ? "" : " · 未通过"))
                                        .font(PIFont.metaSmall)
                                        .foregroundStyle(expired ? PIColor.text3 : (step.passed ? PIColor.text2 : PIColor.warning))
                                }
                            }
                        }
                        .piRowInsets()
                        if index < reversedSteps.count - 1 {
                            PIRowDivider(leadingInset: 58)
                        }
                    }
                }
            }
            if remaining > 0 {
                PISecondaryButton(title: loadingSteps ? "正在加载…" : "加载更早步骤（剩余 \(remaining) 条）", isEnabled: !loadingSteps) {
                    loadingSteps = true
                    Task {
                        defer { loadingSteps = false }
                        guard let page = await store.earlierSteps(for: task, before: remaining),
                              earlierSteps.count + remaining == task.archivedStepCount else { return }
                        earlierSteps.insert(contentsOf: page, at: 0)
                    }
                }
            }
            WorkspaceFieldNote(text: "自动核对仅针对交付文本，不执行仓库命令。变更前的结论仅用于追溯。")
        }
    }

    // MARK: - 执行配置

    @ViewBuilder
    private func configurationGroup(_ task: WorkspaceBoard.Run) -> some View {
        let models = task.taskModels()
        let hasExtraRows = !task.path.isEmpty || task.taskRevision > 0 || task.dispatch == nil
        if !models.isEmpty || hasExtraRows {
            let candidates = task.dispatch == "chief" && (task.assignment == nil || task.status == "conflict")
            PIGroup(candidates ? "执行配置 · 候选成员" : "执行配置 · 成员模型") {
                WorkspaceTaskModelRows(models: models, providers: store.providers, showsTrailingDivider: hasExtraRows)
                if !task.path.isEmpty {
                    WorkspaceKeyValueRow(title: "交付文件", value: task.path, isMonospaced: true, showsDivider: task.taskRevision > 0 || task.dispatch == nil)
                }
                if task.taskRevision > 0 {
                    VStack(spacing: 0) {
                        DisclosureGroup("最初的要求") {
                            VStack(alignment: .leading, spacing: PISpacing.s8) {
                                Text(task.originalGoal).piBody()
                                ForEach(task.originalCriteria, id: \.self) { item in
                                    Text("• \(item)").piCaption()
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, PISpacing.s8)
                        }
                        .font(PIFont.listTitle)
                        .foregroundStyle(PIColor.text)
                        .piRowInsets()
                        if task.dispatch == nil { PIRowDivider() }
                    }
                }
                if task.dispatch == nil {
                    PIListRow(
                        title: "保存为例行任务",
                        icon: "calendar.badge.plus",
                        iconTint: PIColor.accent,
                        showsChevron: true,
                        showsDivider: false
                    ) {
                        store.open(.compose(.init(runID: task.id, routine: true)))
                    }
                }
            }
        }
    }

    // MARK: - 底部操作区

    private func revisionSheet(_ task: WorkspaceBoard.Run, snapshot: WorkspaceBoard) -> some View {
        let note = revisionNote.workspaceTrimmed
        let expired = store.board?.revision != snapshot.revision
        let valid = !note.isEmpty && note.utf16.count <= 2048 && !expired && !store.blocked
        return NavigationStack {
            WorkspacePage {
                Text(task.goal)
                    .font(PIFont.navTitle)
                    .foregroundStyle(PIColor.text)
                    .lineLimit(3)
                PIFormField(label: "修改意见 · \(note.utf16.count)/2048") {
                    TextField("需要修改哪些地方？", text: $revisionNote, axis: .vertical)
                        .lineLimit(4...12)
                        .accessibilityIdentifier("workspace.revisionNote")
                }
                WorkspaceFieldNote(text: task.unlimitedRepairs == true
                    ? "返工不限，本次退回仍计入返工次数。保留原分工，点「开始执行」后重新撰写。"
                    : "本次退回将使用 1 次返工额度，保留原分工。之后点「开始执行」才会重新撰写。")
                if expired {
                    PIInlineMessage(kind: .warning, text: "工作空间已变化，请返回核对交付物后再退回。")
                }
            }
            .piDetailNavBar("退回修改")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { revisionTarget = nil }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                PIBottomActionBar {
                    PIPrimaryButton(title: "确认退回", isEnabled: valid) {
                        var command = WorkspaceCommand(.revise, id: task.id)
                        command.digest = task.digest
                        command.text = note
                        revisionTarget = nil
                        Task {
                            if await store.apply(command, snapshot: snapshot) != nil { revisionNote = "" }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func footerGroup(_ task: WorkspaceBoard.Run) -> some View {
        if task.terminal {
            PIGroup {
                ShareLink(item: task.report(including: earlierSteps)) {
                    PIListRow(
                        title: "分享任务报告",
                        subtitle: earlierSteps.count < (task.archivedStepCount ?? 0) ? "含已加载步骤。如需全部记录，请先加载更早步骤。" : nil,
                        icon: "square.and.arrow.up",
                        iconTint: PIColor.accent,
                        showsChevron: false,
                        showsDivider: false
                    )
                }
                .buttonStyle(PIPressableButtonStyle())
            }
            if task.reflection?.status == "running" {
                WorkspaceFieldNote(text: "复盘进行中。请在复盘结束或撤销授权后再删除记录。")
            } else if store.board?.runs.contains(where: { $0.sourceRunId == task.id && !$0.terminal }) == true {
                WorkspaceFieldNote(text: "改进任务仍在使用这份记录。请先结束改进任务。")
            } else {
                WorkspaceDeleteGroup(
                    name: "任务记录",
                    id: task.id,
                    target: "run",
                    detail: "只删除记录，不会删除已交付的文件。"
                )
            }
        } else {
            PIGroup {
                PIDangerRow(title: "取消任务", isEnabled: !store.blocked) {
                    confirm(.cancel)
                }
            }
        }
    }

    @ViewBuilder
    private func decisionBar(_ task: WorkspaceBoard.Run) -> some View {
        switch task.status {
        case "running", "planning":
            PIBottomActionBar {
                PISecondaryButton(title: "暂停执行", isEnabled: !store.blocked) {
                    PIHaptics.medium()
                    Task { await store.apply(.init(.pause, id: id)) }
                }
            }
        case "approval":
            PIBottomActionBar {
                if store.board?.chiefId != nil && !task.canRepair {
                    WorkspaceFieldNote(text: task.maxRepairs == 0
                        ? "返工已关闭。如需退回，请在编辑中提高返工上限。"
                        : "返工次数已用尽。如需退回，请在编辑中调整预算或修改目标。")
                }
                HStack(spacing: PISpacing.s12) {
                    if store.board?.chiefId != nil && task.canRepair {
                        PISecondaryButton(title: "退回修改", isEnabled: !store.blocked) {
                            if let snapshot = store.board, let original = snapshot.runs.first(where: { $0.id == id }),
                               original.status == "approval", original.digest == task.digest {
                                revisionTarget = RevisionTarget(snapshot: snapshot, run: original)
                            } else {
                                store.error = "交付物已变化，请重新核对后再退回。"
                            }
                        }
                    }
                    PIPrimaryButton(
                        title: task.path.isEmpty ? "验收文稿" : "验收并写入文件",
                        isEnabled: !store.blocked
                    ) {
                        PIHaptics.medium()
                        confirm(.accept)
                    }
                }
            }
        case "draft":
            PIBottomActionBar {
                HStack(spacing: PISpacing.s12) {
                    PISecondaryButton(title: "只规划", isEnabled: !store.blocked) {
                        PIHaptics.light()
                        confirm(.plan)
                    }
                    PIPrimaryButton(title: "开始执行", isEnabled: !store.blocked, identifier: "workspace.start") {
                        PIHaptics.medium()
                        confirm(.start)
                    }
                }
            }
        case "planned":
            PIBottomActionBar {
                PIPrimaryButton(title: "开始执行", isEnabled: !store.blocked, identifier: "workspace.start") {
                    PIHaptics.medium()
                    confirm(.start)
                }
            }
        case "paused", "conflict", "budget", "uncertain":
            PIBottomActionBar {
                if task.confirmation == nil {
                    PIPrimaryButton(
                        title: task.planOnly ? "继续规划" : "确认后继续",
                        isEnabled: !store.blocked
                    ) {
                        PIHaptics.medium()
                        confirm(.resume)
                    }
                } else {
                    PIInlineMessage(kind: .warning, text: "结果尚未核实。请先核对文件，不能再次交付。")
                }
            }
        default:
            EmptyView()
        }
    }
}
