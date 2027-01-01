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
    var stateTitle: String { resultTopicId != nil && status == "completed" ? "已发送到私聊" : runLabel(status) }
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
    var stateTitle: String {
        if resultTopicId != nil && status == "completed" { return "已发送到私聊" }
        let label = stage == "write" ? WorkspacePolicyLabel.stageRole(stage, run: self).title : WorkspaceTaskDetail.stage(stage)
        return runLabel(status, running: (repairs > 0 ? "返工 · " : "") + label)
    }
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
            if !assignment.testerId.isEmpty {
                lines.append("独立验证 · " + member(assignment.testerId))
            }
            if !assignment.reviewerId.isEmpty {
                lines.append("只读审查 · " + member(assignment.reviewerId))
            }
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
    @Environment(WorkspaceStore.self) private var store
    let id: String
    @State private var confirmation: WorkspaceCommand.Action?
    @State private var confirmingBoard: WorkspaceBoard?
    @State private var pendingCancel: PIDestructiveRequest?
    @State private var showsRawArtifact = false
    @State private var copiedArtifact = false
    @State private var copiedDigest = false
    @State private var revisionTarget: RevisionTarget?
    @State private var revisionNote = ""
    @State private var earlierSteps: [WorkspaceBoard.Step] = []
    @State private var loadingSteps = false
    @State private var showingDiff = false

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
        if let board = store.board, let rawTask = board.runs.first(where: { $0.id == id }) ?? store.archivedResult?.run, rawTask.id == id {
            let task = store.effectiveRun(rawTask)
            let liveActors = store.liveActors(forRun: task.id)
            let runApprovals = store.approvals(forRun: task.id)
            let hasDiff = !(task.deliveryDiff ?? "").isEmpty || !(task.changedFiles ?? []).isEmpty
            let hasStream = !task.steps.isEmpty || !earlierSteps.isEmpty || !liveActors.isEmpty

            WorkspacePage {
                overviewCard(task)
                if !runApprovals.isEmpty {
                    approvalsSection(runApprovals, task: task, board: board)
                }
                if hasDiff && !hasStream {
                    diffShortcutCard(task)
                }
                if !task.artifact.isEmpty && task.stage != "merge" { artifactCard(task) }
                if task.reflection != nil && store.archivedResult?.run.id != task.id { WorkspaceReflectionCard(run: task) }
                if !task.plan.isEmpty { planCard(task) }
                if task.assignment != nil { assignmentGroup(task) }
                if !task.criteria.isEmpty { criteriaGroup(task) }
                if hasStream {
                    streamSection(task, board: board, liveActors: liveActors, hasDiff: hasDiff)
                }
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
            .sheet(item: $revisionTarget) { target in
                WorkspaceRevisionSheet(task: target.run, revisionNote: $revisionNote) {
                    revisionTarget = nil
                }
            }
            .sheet(isPresented: $showingDiff) {
                WorkspaceDiffSheet(
                    changedFiles: task.changedFiles ?? [],
                    diff: task.deliveryDiff ?? ""
                )
            }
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
                let targetTask = confirmingBoard?.runs.first(where: { $0.id == id }).map { store.effectiveRun($0) } ?? task
                if action == .accept {
                    ForEach(WorkspaceAcceptCopy.choices(for: targetTask, legacy: store.usesLegacyWorkspace), id: \.title) { choice in
                        Button(choice.title) {
                            guard let snapshot = confirmingBoard,
                                  let original = snapshot.runs.first(where: { $0.id == id }) else { return }
                            var command = WorkspaceCommand(.accept, id: id)
                            command.digest = original.digest
                            command.applyMode = choice.applyMode
                            Task { await store.apply(command, snapshot: snapshot) }
                        }
                    }
                } else {
                    Button(buttonName(action)) {
                        guard let snapshot = confirmingBoard else { return }
                        let command = WorkspaceCommand(action, id: id)
                        Task { await store.apply(command, snapshot: snapshot) }
                    }
                }
            } message: { action in
                let targetTask = confirmingBoard?.runs.first(where: { $0.id == id }).map { store.effectiveRun($0) } ?? task
                Text(prompt(action, task: targetTask))
            }
            .piDestructiveConfirmation(request: $pendingCancel) { _ in
                guard let snapshot = confirmingBoard else { return }
                Task { await store.apply(WorkspaceCommand(.cancel, id: id), snapshot: snapshot) }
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
        if action == .cancel {
            pendingCancel = PIDestructiveRequest(
                id: "workspace.task.cancel",
                title: "取消这个任务？",
                consequence: "停止后不会自动重试，也不会回滚已发生的操作。",
                confirmTitle: "取消任务"
            )
        } else {
            confirmation = action
        }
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
            return WorkspaceAcceptCopy.message(for: task, legacy: store.usesLegacyWorkspace)
        default:
            let planning = action == .plan || (action == .resume && task.planOnly)
            let models = WorkspaceTaskModel.serviceSummary(task.taskModels(planningOnly: planning), providers: store.providers)
            if planning {
                return "\(models)\n\(task.budgetSummary)\n本次只生成计划，计入任务预算。生成后将等待你确认，不会直接执行或写入文件。"
            }
            let source = task.path.isEmpty ? "" : "如文件已存在，其内容将发送至模型。"
            let owner = task.dispatch == "chief" && (task.assignment == nil || task.status == "conflict") ? "首席可从以下服务中分配任务" : "本次授权的模型服务"
            let policy = task.effectiveToolPolicy == .fullAccess && task.effectiveDeliveryMode == .direct
                ? WorkspacePolicyLabel.toolPolicy(.fullAccess).hint
                : task.effectiveToolPolicy == .coding && task.effectiveDeliveryMode == .direct
                ? WorkspacePolicyLabel.approvalMode(task.effectiveApprovalMode).hint
                : "验收前不会写入项目。"
            return "\(owner)\n\(models)\n\(task.budgetSummary)\n\(source)\(policy)"
        }
    }

    // MARK: - 概览卡（极简）

    private func overviewCard(_ task: WorkspaceBoard.Run) -> some View {
        let subtitleTag: String? = {
            if task.sourceRunId?.isEmpty == false { return task.status == "draft" ? "改进草稿" : "复盘改进" }
            if task.manualRoutine == true { return "手动执行" }
            if task.automatic { return task.dispatch == "direct" ? "定时执行" : "限时委托" }
            return nil
        }()
        return PICard {
            VStack(alignment: .leading, spacing: PISpacing.s12) {
                HStack(spacing: 6) {
                    if task.active {
                        ProgressView().controlSize(.mini).tint(PIColor.accent)
                    } else {
                        Circle()
                            .fill(task.statusTone.foreground)
                            .frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                    }
                    Text(subtitleTag.map { "\(task.stateTitle) · \($0)" } ?? task.stateTitle)
                        .piCaptionStrong(PIColor.text2)
                        .lineLimit(2)
                    Spacer(minLength: PISpacing.s4)
                    if task.taskRevision > 0 {
                        Text("v\(task.taskRevision + 1)")
                            .font(PIFont.metaSmall)
                            .monospacedDigit()
                            .foregroundStyle(PIColor.text3)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                VStack(alignment: .leading, spacing: PISpacing.s4) {
                    Text(task.goal)
                        .font(PIFont.display)
                        .foregroundStyle(PIColor.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)

                    if let lead = task.members.first(where: { $0.id == task.coordinator }) {
                        Text("\(lead.name) · \(task.dispatchTitle)")
                            .piCaption(PIColor.text3)
                    }
                }

                if let step = task.steps.last, step.kind == "revise", step.taskRevision == task.taskRevision {
                    PIInlineMessage(kind: .warning, text: "修改意见 · \(step.text)")
                }

                if let detail = task.statusDetail {
                    if ["conflict", "budget", "uncertain", "failed"].contains(task.status) {
                        PIInlineMessage(kind: task.status == "failed" ? .danger : .warning, text: detail)
                    } else if task.status != "approval" {
                        Text(detail).piCaption(PIColor.text2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                WorkspaceStagePipeline(run: task)
                WorkspaceBudgetBar(run: task)
            }
        }
    }

    // MARK: - 工具审批与 Diff

    private func approvalsSection(
        _ approvals: [WorkspaceBoard.PendingApproval],
        task: WorkspaceBoard.Run,
        board: WorkspaceBoard
    ) -> some View {
        let botsByID = Dictionary((task.members + board.bots).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return VStack(alignment: .leading, spacing: PISpacing.s8) {
            PISectionHeader(text: "待审批工具调用 · \(approvals.count)")
            ForEach(approvals) { approval in
                WorkspaceToolApprovalCard(
                    approval: approval,
                    bot: botsByID[approval.botId],
                    isSubmitting: store.approvingIDs.contains(approval.approvalId)
                ) { decision in
                    Task { await store.respondToApproval(approval, decision: decision) }
                }
            }
        }
    }

    private func diffShortcutCard(_ task: WorkspaceBoard.Run) -> some View {
        let files = task.changedFiles ?? []
        let stats = WorkspaceUnifiedDiffParser.summary(diff: task.deliveryDiff ?? "")
        return PICard(contentPadding: PISpacing.s12) {
            HStack(spacing: PISpacing.s8) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(PIColor.accent)
                    .accessibilityHidden(true)
                Text(files.isEmpty ? "已生成改动 Diff" : "改动 \(files.count) 个文件")
                    .piCaptionStrong(PIColor.text)
                    .lineLimit(1)
                if stats.additions > 0 {
                    Text("+\(stats.additions)")
                        .font(PIFont.metaMono.weight(.semibold))
                        .foregroundStyle(PIColor.success)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                if stats.deletions > 0 {
                    Text("-\(stats.deletions)")
                        .font(PIFont.metaMono.weight(.semibold))
                        .foregroundStyle(PIColor.danger)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Spacer(minLength: PISpacing.s8)
                Button {
                    PIHaptics.selection()
                    showingDiff = true
                } label: {
                    HStack(spacing: 3) {
                        Text("查看 Diff")
                            .font(PIFont.captionStrong)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(PIColor.accent)
                    .frame(minHeight: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PIPressableButtonStyle())
                .accessibilityIdentifier("workspace.task.showDiff")
            }
        }
    }

    // MARK: - 执行计划

    @ViewBuilder
    private func assignmentGroup(_ task: WorkspaceBoard.Run) -> some View {
        if let assignment = task.assignment {
            let hasTester = !assignment.testerId.isEmpty
            let hasReviewer = !assignment.reviewerId.isEmpty
            PIGroup("首席分工") {
                ForEach(Array(assignment.writers.enumerated()), id: \.element.botId) { index, writer in
                    assignee(task, botID: writer.botId, title: "撰写", note: writer.task, tone: .accent)
                    if index < assignment.writers.count - 1 || hasTester || hasReviewer {
                        PIRowDivider(leadingInset: 58)
                    }
                }
                if hasTester {
                    assignee(task, botID: assignment.testerId, title: "独立验证", tone: .success)
                    if hasReviewer { PIRowDivider(leadingInset: 58) }
                }
                if hasReviewer {
                    assignee(task, botID: assignment.reviewerId, title: "只读审查", tone: .warning)
                }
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
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    PIStatusPill(text: title, tone: tone)
                }
                if !note.isEmpty {
                    Text(note).piBody(PIColor.text2)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if let bot {
                    let model = WorkspaceTaskModel(bot, providerId: task.providerId, baseUrl: task.baseUrl, modelId: task.modelId)
                    Text(model.label(store.providers)).piCaption()
                        .fixedSize(horizontal: false, vertical: true)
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
            Button {
                UIPasteboard.general.string = task.artifact
                PIHaptics.selection()
                copiedArtifact = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copiedArtifact = false
                }
            } label: {
                Text(copiedArtifact ? "已复制" : "复制文稿")
                    .foregroundStyle(copiedArtifact ? PIColor.success : PIColor.accent)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
            }
            ShareLink(item: task.artifact) {
                Text("分享")
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
            }
            Button { store.open(.memory(nil, task.artifact, id)) } label: {
                Text("存为记忆")
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
            }
            Spacer(minLength: 0)
            if !task.digest.isEmpty {
                Menu {
                    Button {
                        UIPasteboard.general.string = task.digest
                        PIHaptics.selection()
                        copiedDigest = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copiedDigest = false
                        }
                    } label: {
                        Label("复制内容摘要（\(task.digest.prefix(10))）", systemImage: "number")
                    }
                } label: {
                    Group {
                        if copiedDigest {
                            Label("已复制", systemImage: "checkmark")
                                .font(PIFont.metaSmall.weight(.semibold))
                                .foregroundStyle(PIColor.success)
                        } else {
                            Image(systemName: "ellipsis")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(PIColor.text3)
                        }
                    }
                    .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("更多文稿操作")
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

    // MARK: - 正序协作气泡流

    private func streamSection(
        _ task: WorkspaceBoard.Run,
        board: WorkspaceBoard,
        liveActors: [WorkspaceLiveActor],
        hasDiff: Bool
    ) -> some View {
        let remaining = (task.archivedStepCount ?? 0) - earlierSteps.count
        let total = earlierSteps.count + task.steps.count + remaining
        return VStack(alignment: .leading, spacing: PISpacing.s8) {
            PISectionHeader(text: "协作过程 · \(total)")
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
            WorkspaceRunBubbleStream(
                run: task,
                earlierSteps: earlierSteps,
                liveActors: liveActors,
                pendingApprovals: store.approvals(forRun: task.id),
                board: board,
                providers: store.providers,
                inDiscussion: false,
                showsKickoffHeader: false,
                isActionDisabled: store.blocked,
                onShowDiff: hasDiff ? { showingDiff = true } : nil
            )
        }
    }

    // MARK: - 执行配置

    @ViewBuilder
    private func configurationGroup(_ task: WorkspaceBoard.Run) -> some View {
        let models = task.taskModels()
        let showsApproval = task.effectiveToolPolicy.allowsCodeChanges && task.effectiveDeliveryMode == .direct
        let showsDelivery = !store.usesLegacyWorkspace && (!task.path.isEmpty || task.effectiveToolPolicy.allowsCodeChanges)
        let hasPath = !task.path.isEmpty
        let hasOriginal = task.taskRevision > 0
        let linkedRoutine = store.board?.routines.first { $0.id == task.routineId }
        let hasRoutineSave = linkedRoutine != nil || (store.archivedResult?.run.id != task.id && (task.dispatch == nil || (task.dispatch == "direct" && store.supportsSoloRoutines)))
        let candidates = task.dispatch == "chief" && (task.assignment == nil || task.status == "conflict")

        PIGroup(candidates ? "执行配置 · 候选成员" : "执行配置") {
            if !models.isEmpty {
                WorkspaceTaskModelRows(models: models, providers: store.providers, showsTrailingDivider: true)
            }
            WorkspaceKeyValueRow(
                title: "工具权限",
                value: store.usesLegacyWorkspace ? "纯文本" : WorkspacePolicyLabel.toolPolicy(task.effectiveToolPolicy).title,
                showsDivider: showsApproval || showsDelivery || hasPath || hasOriginal || hasRoutineSave
            )
            if showsApproval {
                WorkspaceKeyValueRow(
                    title: "审批方式",
                    value: WorkspacePolicyLabel.approvalMode(task.effectiveApprovalMode).title,
                    showsDivider: showsDelivery || hasPath || hasOriginal || hasRoutineSave
                )
            }
            if showsDelivery {
                WorkspaceKeyValueRow(
                    title: "交付方式",
                    value: WorkspacePolicyLabel.deliveryMode(task.effectiveDeliveryMode).title,
                    showsDivider: hasPath || hasOriginal || hasRoutineSave
                )
            }
            if hasPath {
                WorkspaceKeyValueRow(
                    title: "交付文件",
                    value: task.path,
                    isMonospaced: true,
                    showsDivider: hasOriginal || hasRoutineSave
                )
            }
            if hasOriginal {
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
                    if hasRoutineSave { PIRowDivider() }
                }
            }
            if hasRoutineSave {
                PIListRow(
                    title: linkedRoutine == nil ? "保存为例行任务" : "管理例行任务",
                    subtitle: linkedRoutine?.name,
                    icon: linkedRoutine == nil ? "calendar.badge.plus" : "calendar",
                    iconTint: PIColor.accent,
                    showsChevron: true,
                    showsDivider: false
                ) {
                    if let linkedRoutine { store.open(.delegation(linkedRoutine.id)) }
                    else { store.open(.compose(.init(runID: task.id, routine: true, botID: task.botId, dispatch: task.dispatch))) }
                }
            }
        }
    }

    // MARK: - 底部操作区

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
            if store.archivedResult?.run.id == task.id {
                PIInlineMessage(kind: .info, text: "这是私聊中已归档的例行结果。")
            } else if task.reflection?.status == "running" {
                PIInlineMessage(kind: .info, text: "复盘进行中。请在复盘结束或撤销授权后再删除记录。")
            } else if store.board?.runs.contains(where: { $0.sourceRunId == task.id && !$0.terminal }) == true {
                PIInlineMessage(kind: .info, text: "改进任务仍在使用这份记录。请先结束改进任务。")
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
                    PIInlineMessage(
                        kind: .info,
                        text: task.maxRepairs == 0
                            ? "返工已关闭。如需退回，请在编辑中提高返工上限。"
                            : "返工次数已用尽。如需退回，请在编辑中调整预算或修改目标。"
                    )
                }
                HStack(spacing: PISpacing.s12) {
                    if store.board?.chiefId != nil && task.canRepair {
                        PISecondaryButton(title: "退回修改", isEnabled: store.readyForAcceptance(task)) {
                            if let snapshot = store.board, let original = snapshot.runs.first(where: { $0.id == id }),
                               original.status == "approval", original.digest == task.digest {
                                revisionTarget = RevisionTarget(snapshot: snapshot, run: original)
                            } else {
                                store.error = "交付物已变化，请重新核对后再退回。"
                            }
                        }
                    }
                    PIPrimaryButton(
                        title: WorkspaceAcceptCopy.title(for: task),
                        isEnabled: store.readyForAcceptance(task)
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
