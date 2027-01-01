import SwiftUI
import UIKit
import PIiOSCore

// MARK: - 策略与阶段文案映射

enum WorkspacePolicyLabel {
    struct Meta: Equatable, Sendable {
        let title: String
        let shortTitle: String
        let icon: String
        let tone: PIPillTone
        let hint: String
    }

    static func toolPolicy(_ policy: WorkspaceToolPolicy) -> Meta {
        switch policy {
        case .readOnly:
            Meta(
                title: "仅读代码",
                shortTitle: "仅读代码",
                icon: "doc.text.magnifyingglass",
                tone: .accent,
                hint: "全阶段开放只读代码工具（读取与搜索项目代码），自动放行，零审批打扰。"
            )
        case .coding:
            Meta(
                title: "代码修改与测试",
                shortTitle: "代码修改",
                icon: "wrench.and.screwdriver",
                tone: .warning,
                hint: "工具获准后会立即修改文件或运行命令。并行撰写时，成员只读分析，由协调人合并修改。"
            )
        case .fullAccess:
            Meta(
                title: "完全权限",
                shortTitle: "完全权限",
                icon: "lock.open",
                tone: .danger,
                hint: "执行助手可用主机当前用户的权限读写项目外文件、运行命令，无需逐次审批。修改立即生效，暂停不会回滚。"
            )
        case .none:
            Meta(
                title: "纯文本",
                shortTitle: "纯文本",
                icon: "text.alignleft",
                tone: .neutral,
                hint: "不调用本地文件或命令行工具，仅进行纯文本流式协作。"
            )
        }
    }

    static func approvalMode(_ mode: WorkspaceApprovalMode) -> Meta {
        switch mode {
        case .ask:
            Meta(
                title: "每次询问",
                shortTitle: "每次询问",
                icon: "hand.raised",
                tone: .warning,
                hint: "每次写文件或运行命令前都弹出风险审批卡。"
            )
        case .auto:
            Meta(
                title: "本任务自动",
                shortTitle: "任务自动",
                icon: "bolt.shield",
                tone: .accent,
                hint: "本任务可自动修改文件和运行命令，包括高风险命令。"
            )
        }
    }

    static func deliveryMode(_ mode: WorkspaceDeliveryMode) -> Meta {
        switch mode {
        case .direct:
            Meta(
                title: "直接修改并 Diff 验收",
                shortTitle: "直接修改",
                icon: "doc.badge.gearshape",
                tone: .accent,
                hint: "工具已修改的文件可直接核对改动。文稿在验收确认后写入目标文件。"
            )
        case .proposal:
            Meta(
                title: "另存 .proposal 对比",
                shortTitle: ".proposal 对比",
                icon: "doc.on.doc",
                tone: .neutral,
                hint: "执行期间只读。验收时可为已有文件另存 .proposal 副本，也可选择覆盖原件。"
            )
        }
    }

    static func risk(_ risk: WorkspaceApprovalRisk) -> (title: String, tone: PIPillTone) {
        switch risk {
        case .high: ("高风险", .danger)
        case .medium: ("中风险", .warning)
        case .low: ("低风险", .neutral)
        }
    }

    static func stageRole(_ kind: String, run: WorkspaceBoard.Run) -> (title: String, verb: String, tone: PIPillTone) {
        if kind == "write" && run.effectiveToolPolicy.allowsCodeChanges && run.effectiveDeliveryMode == .direct {
            return run.parallel ? ("并行分析", "分析", .accent) : ("代码实现", "实现", .accent)
        }
        return switch kind {
        case "plan": ("规划与分工", "规划", .accent)
        case "write": ("撰稿", "撰写", .accent)
        case "merge": ("合并", "合并", .accent)
        case "test": ("独立验证", "验证", .success)
        case "review": ("只读审查", "审查", .warning)
        case "revise": ("退回修改", "修订", .warning)
        case "chat": ("回复", "回复", .accent)
        default: (WorkspaceTaskDetail.stage(kind), "处理", .neutral)
        }
    }

    static func defaultsSummary(_ defaults: WorkspaceBoard.TaskBudget) -> String {
        let budget = WorkspaceBudgetText.limits(
            requests: defaults.maxRequests,
            tokens: defaults.maxTokens,
            seconds: defaults.maxSeconds,
            repairs: defaults.maxRepairs,
            unlimitedRepairs: defaults.unlimitedRepairs
        )
        var parts = [toolPolicy(defaults.effectiveToolPolicy).title]
        if defaults.effectiveToolPolicy == .coding {
            parts.append(approvalMode(defaults.effectiveApprovalMode).title)
        }
        parts.append(deliveryMode(defaults.effectiveDeliveryMode).shortTitle)
        parts.append(defaults.effectiveChatReadOnlyTools ? "讨论读代码开启" : "讨论读代码关闭")
        return parts.joined(separator: " · ") + "；" + budget
    }

    static func compactManagementSubtitle(_ defaults: WorkspaceBoard.TaskBudget) -> String {
        var parts = [
            toolPolicy(defaults.effectiveToolPolicy).shortTitle,
            deliveryMode(defaults.effectiveDeliveryMode).shortTitle,
        ]
        let reqText = defaults.maxRequests == 0 ? "请求不限" : "\(defaults.maxRequests) 次"
        let tokText = defaults.maxTokens == 0 ? "Token 不限" : "\(PIFormat.compactTokens(defaults.maxTokens)) Token"
        parts.append("\(reqText) / \(tokText)")
        return parts.joined(separator: " · ")
    }
}

// MARK: - 阶段交接与返工时间线构建

enum WorkspaceStreamTimelineItem: Identifiable, Equatable {
    case divider(id: String, text: String, isRework: Bool)
    case step(WorkspaceBoard.Step)

    var id: String {
        switch self {
        case .divider(let id, _, _): return id
        case .step(let step): return "step-\(step.id)"
        }
    }
}

enum WorkspaceStreamTimeline {
    static func build(
        run: WorkspaceBoard.Run,
        committedSteps: [WorkspaceBoard.Step],
        liveActors: [WorkspaceLiveActor],
        previousStep: WorkspaceBoard.Step? = nil
    ) -> (items: [WorkspaceStreamTimelineItem], leadingLiveDivider: (text: String, isRework: Bool)?) {
        var items: [WorkspaceStreamTimelineItem] = []
        var previous = previousStep

        for (index, step) in committedSteps.enumerated() {
            if let prev = previous,
               let divider = transitionDivider(
                   fromRevision: prev.taskRevision,
                   fromAttempt: prev.attempt,
                   fromKind: prev.kind,
                   fromPassed: prev.passed,
                   toRevision: step.taskRevision,
                   toAttempt: step.attempt,
                   toKind: step.kind,
                   run: run
               ) {
                items.append(.divider(id: "div-\(index)-\(step.id)", text: divider.text, isRework: divider.isRework))
            }
            items.append(.step(step))
            previous = step
        }

        var leadingLiveDivider: (text: String, isRework: Bool)?
        if let firstLive = liveActors.first, let prev = previous {
            leadingLiveDivider = transitionDivider(
                fromRevision: prev.taskRevision,
                fromAttempt: prev.attempt,
                fromKind: prev.kind,
                fromPassed: prev.passed,
                toRevision: firstLive.taskRevision,
                toAttempt: firstLive.attempt,
                toKind: firstLive.kind,
                run: run
            )
        }
        return (items, leadingLiveDivider)
    }

    private static func transitionDivider(
        fromRevision: Int,
        fromAttempt: Int,
        fromKind: String,
        fromPassed: Bool,
        toRevision: Int,
        toAttempt: Int,
        toKind: String,
        run: WorkspaceBoard.Run
    ) -> (text: String, isRework: Bool)? {
        if toRevision > fromRevision {
            return ("第 \(toRevision + 1) 版 · 要求更新后重新执行", true)
        }
        if toAttempt > fromAttempt {
            let reason = fromKind == "revise" ? "按用户意见修订" : (fromPassed ? "重新执行" : "未通过项退回修订")
            return ("第 \(toAttempt) 轮返工 · \(reason)", true)
        }
        guard fromKind != toKind else { return nil }
        switch toKind {
        case "write":
            if fromKind == "plan" {
                let writers = writerNames(for: run)
                if !writers.isEmpty {
                    let list = writers.joined(separator: "、")
                    let mode = run.effectiveToolPolicy.allowsCodeChanges && run.effectiveDeliveryMode == .direct
                        ? (writers.count > 1 ? "并行分析" : "实现") : (writers.count > 1 ? "并行撰稿" : "撰稿")
                    let lead = run.dispatch == "chief" ? "首席已分工" : "规划完成"
                    return ("\(lead) → 交由 \(list) \(mode)", false)
                }
                return ("规划完成 → 进入撰稿", false)
            }
            return nil
        case "merge":
            return ("并行工作完成 → 进入合并", false)
        case "test":
            return ("进入独立验证", false)
        case "review":
            return ("进入只读审查", false)
        case "revise":
            return ("退回修改", true)
        default:
            return nil
        }
    }

    private static func writerNames(for run: WorkspaceBoard.Run) -> [String] {
        if let assignment = run.assignment, !assignment.writers.isEmpty {
            return assignment.writers.map { run.member($0.botId) }
        }
        if run.dispatch == "direct" {
            return [run.member(run.coordinator)]
        }
        guard !run.members.isEmpty else { return [] }
        let writers = run.parallel ? ([run.members[0]] + Array(run.members.dropFirst(3))) : [run.members[0]]
        return writers.map(\.name)
    }
}

// MARK: - 顶部粘性接力条

struct WorkspaceStickyRelayBar: View {
    let run: WorkspaceBoard.Run
    let liveActors: [WorkspaceLiveActor]
    var isBlocked: Bool = false
    let onPause: () -> Void
    let onOpenDetail: () -> Void

    private enum NodeState {
        case done, active, pending
    }

    private struct RelaySlot: Identifiable {
        let id: String
        let entries: [(name: String, state: NodeState)]
    }

    private var slots: [RelaySlot] {
        let activeBotIDs = Set(liveActors.map(\.botId))
        let activeKinds = Set(liveActors.map(\.kind))
        let completedSteps = run.steps.filter { $0.taskRevision == run.taskRevision && $0.attempt == run.attempt }
        let completedByKind = Dictionary(grouping: completedSteps, by: \.kind)
        let isApprovalOrDone = ["approval", "completed", "accepted"].contains(run.status)

        func stageOrder(_ stage: String) -> Int {
            switch stage {
            case "plan": 0
            case "write", "merge": 1
            case "test": 2
            case "review": 3
            default: 0
            }
        }
        let currentOrder = isApprovalOrDone ? 4 : stageOrder(run.stage)

        if run.dispatch == "direct" {
            let lead = run.member(run.coordinator)
            let isLive = activeBotIDs.contains(run.coordinator) || (run.active && ["plan", "write"].contains(run.stage))
            let done = isApprovalOrDone || (!isLive && completedByKind["write"]?.isEmpty == false)
            return [
                RelaySlot(id: "direct-lead", entries: [(lead, isLive ? .active : (done ? .done : .pending))]),
                RelaySlot(id: "direct-accept", entries: [("人工验收", run.status == "approval" ? .active : (["completed", "accepted"].contains(run.status) ? .done : .pending))]),
            ]
        }

        var result: [RelaySlot] = []

        // 阶段 0：规划 / 分工
        let planName = run.dispatch == "chief" ? run.member(run.coordinator) : "规划"
        let planLive = activeKinds.contains("plan") || (run.active && run.stage == "plan")
        let planDone = !planLive && (currentOrder > 0 || completedByKind["plan"]?.isEmpty == false || !run.plan.isEmpty)
        result.append(RelaySlot(id: "plan", entries: [(planName, planLive ? .active : (planDone ? .done : .pending))]))

        // 阶段 1：撰稿（支持并行多 Bot 独立亮绿勾/旋转）
        let writerIDs: [String]
        if let assignment = run.assignment, !assignment.writers.isEmpty {
            writerIDs = assignment.writers.map(\.botId)
        } else if run.dispatch != "chief", !run.members.isEmpty {
            let fixed = run.parallel ? ([run.members[0]] + Array(run.members.dropFirst(3))) : [run.members[0]]
            writerIDs = fixed.map(\.id)
        } else {
            writerIDs = []
        }

        if writerIDs.isEmpty {
            let writeLive = activeKinds.contains("write") || activeKinds.contains("merge") || (run.active && ["write", "merge"].contains(run.stage))
            let writeDone = !writeLive && currentOrder > 1
            result.append(RelaySlot(id: "write", entries: [("撰稿", writeLive ? .active : (writeDone ? .done : .pending))]))
        } else {
            let completedWriters = Set((completedByKind["write"] ?? []).map(\.author))
            let entries: [(String, NodeState)] = writerIDs.map { botID in
                let name = run.member(botID)
                let botLive = liveActors.contains { $0.botId == botID && ($0.kind == "write" || ($0.kind == "merge" && writerIDs.count <= 1)) }
                if botLive { return (name, .active) }
                if currentOrder > 1 || completedWriters.contains(botID) { return (name, .done) }
                if run.active && (run.stage == "write" || run.stage == "merge") && liveActors.isEmpty {
                    return (name, .active)
                }
                return (name, .pending)
            }
            result.append(RelaySlot(id: "writers", entries: entries))
        }

        if writerIDs.count > 1 {
            let merging = activeKinds.contains("merge") || (run.active && run.stage == "merge")
            let done = !merging && (currentOrder > 1 || completedByKind["merge"]?.contains(where: \.passed) == true)
            result.append(RelaySlot(id: "merge", entries: [("合并", merging ? .active : (done ? .done : .pending))]))
        }

        // 阶段 2：独立验证（2 人团队跳过）
        let testerID: String? = {
            if let assignment = run.assignment {
                return assignment.testerId.isEmpty ? nil : assignment.testerId
            }
            if run.members.count == 2 { return nil }
            if run.dispatch != "chief", run.members.count >= 3 { return run.members[1].id }
            return ""
        }()
        if let testerID {
            let name = testerID.isEmpty ? "测试" : run.member(testerID)
            let testLive = activeKinds.contains("test") || (run.active && run.stage == "test")
            let testDone = !testLive && (currentOrder > 2 || completedByKind["test"]?.contains(where: \.passed) == true)
            result.append(RelaySlot(id: "test", entries: [(name, testLive ? .active : (testDone ? .done : .pending))]))
        }

        // 阶段 3：只读审查
        let reviewerID: String? = {
            if let assignment = run.assignment {
                return assignment.reviewerId.isEmpty ? nil : assignment.reviewerId
            }
            if run.dispatch != "chief" {
                if run.members.count == 2 { return run.members[1].id }
                if run.members.count >= 3 { return run.members[2].id }
            }
            return ""
        }()
        if let reviewerID {
            let name = reviewerID.isEmpty ? "审查" : run.member(reviewerID)
            let reviewLive = activeKinds.contains("review") || (run.active && run.stage == "review")
            let reviewDone = !reviewLive && (isApprovalOrDone || completedByKind["review"]?.contains(where: \.passed) == true)
            result.append(RelaySlot(id: "review", entries: [(name, reviewLive ? .active : (reviewDone ? .done : .pending))]))
        }

        return result
    }

    private func relay(_ visible: [RelaySlot]) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(visible.enumerated()), id: \.element.id) { index, slot in
                if index > 0 {
                    Image(systemName: "arrow.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(PIColor.text3)
                        .accessibilityHidden(true)
                }
                ForEach(Array(slot.entries.enumerated()), id: \.offset) { entryIndex, entry in
                    if entryIndex > 0 {
                        Text("/").font(PIFont.metaSmall).foregroundStyle(PIColor.text3)
                    }
                    relayChip(name: entry.name, state: entry.state)
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var compactStatusText: String {
        if run.status == "approval" {
            return "已完成 · 待验收"
        }
        if !liveActors.isEmpty {
            let names = liveActors.prefix(2).map { run.member($0.botId) }.joined(separator: "、")
            let suffix = liveActors.count > 2 ? "等" : ""
            let verb = WorkspacePolicyLabel.stageRole(liveActors.first?.kind ?? run.stage, run: run).verb
            return "\(names)\(suffix)\(verb)中…"
        }
        return run.stateTitle
    }

    var body: some View {
        HStack(spacing: PISpacing.s8) {
            HStack(spacing: 6) {
                if run.active {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(PIColor.accent)
                } else {
                    Circle()
                        .fill(run.statusTone.foreground)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                }
                Text(compactStatusText)
                    .piCaptionStrong(PIColor.text)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: PISpacing.s4) {
                if run.active {
                    Button {
                        PIHaptics.medium()
                        onPause()
                    } label: {
                        Text("暂停")
                            .font(PIFont.captionStrong)
                            .foregroundStyle(isBlocked ? PIColor.text3 : PIColor.text2)
                            .padding(.horizontal, 10)
                            .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PIPressableButtonStyle())
                    .disabled(isBlocked)
                    .accessibilityIdentifier("workspace.relay.pause")

                    Button {
                        PIHaptics.selection()
                        onOpenDetail()
                    } label: {
                        Text("详情")
                            .font(PIFont.captionStrong)
                            .foregroundStyle(PIColor.accent)
                            .padding(.horizontal, 8)
                            .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PIPressableButtonStyle())
                    .accessibilityIdentifier("workspace.relay.detail")
                } else if run.status == "approval" {
                    Button {
                        PIHaptics.light()
                        onOpenDetail()
                    } label: {
                        HStack(spacing: 3) {
                            Text("去验收")
                                .font(PIFont.captionStrong)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(PIColor.accent)
                        .padding(.horizontal, 8)
                        .frame(minHeight: PIMetrics.minHitTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PIPressableButtonStyle())
                    .accessibilityIdentifier("workspace.relay.approval")
                } else {
                    Button {
                        PIHaptics.selection()
                        onOpenDetail()
                    } label: {
                        Text("详情")
                            .font(PIFont.captionStrong)
                            .foregroundStyle(PIColor.accent)
                            .padding(.horizontal, 8)
                            .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PIPressableButtonStyle())
                    .accessibilityIdentifier("workspace.relay.detail")
                }
            }
        }
        .padding(.leading, PIMetrics.pageMargin)
        .padding(.trailing, PISpacing.s8)
        .frame(minHeight: PIMetrics.minHitTarget)
        .background(.ultraThinMaterial)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(PIColor.separator)
                .frame(height: PIMetrics.hairline)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.discussion.stickyRelay.\(run.id)")
    }

    private func relayChip(name: String, state: NodeState) -> some View {
        HStack(spacing: 4) {
            Text(name)
                .font(state == .active ? PIFont.metaSmall.weight(.semibold) : PIFont.metaSmall)
                .foregroundStyle(state == .pending ? PIColor.text3 : PIColor.text)
                .lineLimit(1)
            switch state {
            case .done:
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(PIColor.success)
                    .accessibilityHidden(true)
            case .active:
                ProgressView()
                    .controlSize(.mini)
                    .tint(PIColor.accent)
            case .pending:
                EmptyView()
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            state == .active ? PIColor.accentSoft : PIColor.surface2,
            in: Capsule()
        )
    }
}

// MARK: - 统一多 Bot 正序气泡流（群聊 + 任务详情共用）

struct WorkspaceRunBubbleStream: View {
    let run: WorkspaceBoard.Run
    var earlierSteps: [WorkspaceBoard.Step] = []
    let liveActors: [WorkspaceLiveActor]
    var pendingApprovals: [WorkspaceBoard.PendingApproval] = []
    var segment: DiscussionRunSegment?
    let board: WorkspaceBoard
    let providers: [RACPV2Provider]
    let inDiscussion: Bool
    var showsKickoffHeader: Bool? = nil
    var isActionDisabled: Bool = false
    var onOpenDetail: (() -> Void)? = nil
    var onStart: (() -> Void)? = nil
    var onPause: (() -> Void)? = nil
    var onResume: (() -> Void)? = nil
    var onAccept: (() -> Void)? = nil
    var onRevise: (() -> Void)? = nil
    var onEdit: (() -> Void)? = nil
    var onShowDiff: (() -> Void)? = nil

    private var committedSteps: [WorkspaceBoard.Step] {
        if let segment { return segment.steps }
        return earlierSteps + run.steps
    }

    private var hasDiff: Bool {
        !(run.deliveryDiff ?? "").isEmpty || !(run.changedFiles ?? []).isEmpty
    }

    private var shouldShowKickoffHeader: Bool {
        segment?.includesHeader ?? showsKickoffHeader ?? inDiscussion
    }

    var body: some View {
        let timeline = WorkspaceStreamTimeline.build(
            run: run,
            committedSteps: committedSteps,
            liveActors: liveActors,
            previousStep: segment?.previousStep
        )
        let providerNames = Dictionary(providers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })

        VStack(alignment: .leading, spacing: PISpacing.s12) {
            if shouldShowKickoffHeader {
                kickoffHeaderCard
            } else if let segment, !segment.includesHeader {
                Button { onOpenDetail?() } label: {
                    Label(run.goal, systemImage: "checklist")
                        .font(PIFont.captionStrong)
                        .foregroundStyle(PIColor.accent)
                        .lineLimit(1)
                        .frame(minHeight: PIMetrics.minHitTarget)
                }
                .buttonStyle(.plain)
            }

            ForEach(timeline.items) { item in
                switch item {
                case .divider(_, let text, let isRework):
                    WorkspaceStageDivider(text: text, isRework: isRework)
                case .step(let step):
                    WorkspaceCommittedStepBubble(
                        run: run,
                        step: step,
                        providerNames: providerNames,
                        collapsibleLongBody: inDiscussion
                    )
                }
            }

            if let liveDivider = timeline.leadingLiveDivider {
                WorkspaceStageDivider(text: liveDivider.text, isRework: liveDivider.isRework)
            }

            ForEach(liveActors) { actor in
                WorkspaceLiveActorBubble(
                    run: run,
                    actor: actor,
                    awaitingApproval: pendingApprovals.contains { $0.stepId == actor.stepId },
                    bot: run.members.first { $0.id == actor.botId } ?? board.bots.first { $0.id == actor.botId },
                    botName: run.member(actor.botId),
                    providerNames: providerNames
                )
            }

            if segment?.includesFooter != false, hasDiff, let onShowDiff {
                diffSummaryBar(onShowDiff: onShowDiff)
            }

            if inDiscussion && segment?.includesFooter != false {
                inlineFooterBar
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(inDiscussion ? "workspace.discussion.task.\(segment?.id ?? run.id)" : "workspace.task.stream.\(run.id)")
    }

    private var kickoffHeaderCard: some View {
        let policy = WorkspacePolicyLabel.toolPolicy(run.effectiveToolPolicy)
        let meta = [run.path.isEmpty ? nil : run.destination, policy.shortTitle].compactMap { $0 }.joined(separator: " · ")
        return PICard(contentPadding: PISpacing.s12) {
            HStack(alignment: .center, spacing: PISpacing.s8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(run.goal)
                        .piRowTitle()
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    if !meta.isEmpty {
                        Text(meta)
                            .font(PIFont.metaSmall)
                            .foregroundStyle(PIColor.text3)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: PISpacing.s8)
                if inDiscussion, let onOpenDetail {
                    Button {
                        PIHaptics.selection()
                        onOpenDetail()
                    } label: {
                        HStack(spacing: 3) {
                            Text("详情").font(PIFont.captionStrong)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(PIColor.accent)
                        .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PIPressableButtonStyle())
                    .accessibilityIdentifier("workspace.stream.detail.\(run.id)")
                }
            }
        }
    }

    private func diffSummaryBar(onShowDiff: @escaping () -> Void) -> some View {
        let files = run.changedFiles ?? []
        let stats = WorkspaceUnifiedDiffParser.summary(diff: run.deliveryDiff ?? "")
        return PICard(contentPadding: PISpacing.s12) {
            HStack(spacing: PISpacing.s8) {
                Text(files.isEmpty ? "已生成改动" : "改动 \(files.count) 个文件")
                    .piCaptionStrong(PIColor.text)
                if stats.additions > 0 {
                    Text("+\(stats.additions)")
                        .font(PIFont.metaMono.weight(.semibold))
                        .foregroundStyle(PIColor.success)
                }
                if stats.deletions > 0 {
                    Text("-\(stats.deletions)")
                        .font(PIFont.metaMono.weight(.semibold))
                        .foregroundStyle(PIColor.danger)
                }
                Spacer(minLength: PISpacing.s8)
                Button {
                    PIHaptics.selection()
                    onShowDiff()
                } label: {
                    HStack(spacing: 3) {
                        Text("查看 Diff").font(PIFont.captionStrong)
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(PIColor.accent)
                    .frame(minHeight: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PIPressableButtonStyle())
                .accessibilityIdentifier("workspace.stream.diff.\(run.id)")
            }
        }
    }

    @ViewBuilder
    private var inlineFooterBar: some View {
        if let detail = run.statusDetail, ["failed", "conflict", "budget", "uncertain"].contains(run.status) {
            PIInlineMessage(kind: run.status == "failed" ? .danger : .warning, text: detail)
        }

        switch run.status {
        case "approval":
            HStack(spacing: PISpacing.s8) {
                if board.chiefId != nil && run.canRepair, let onRevise {
                    PIDecisionButton(kind: .secondary, title: "退回修改", isEnabled: !isActionDisabled) {
                        PIHaptics.light()
                        onRevise()
                    }
                    .accessibilityIdentifier("workspace.stream.revise.\(run.id)")
                }
                if let onAccept {
                    PIDecisionButton(kind: .primary, title: WorkspaceAcceptCopy.title(for: run), isEnabled: !isActionDisabled) {
                        PIHaptics.medium()
                        onAccept()
                    }
                    .accessibilityIdentifier("workspace.stream.accept.\(run.id)")
                }
            }
        case "draft", "planned":
            HStack(spacing: PISpacing.s8) {
                if let onEdit {
                    PIDecisionButton(kind: .secondary, title: "调整配置", isEnabled: !isActionDisabled) {
                        PIHaptics.selection()
                        onEdit()
                    }
                }
                if let onStart {
                    PIDecisionButton(kind: .primary, title: "立即开始", isEnabled: !isActionDisabled) {
                        PIHaptics.medium()
                        onStart()
                    }
                    .accessibilityIdentifier("workspace.stream.start.\(run.id)")
                }
            }
        case "paused", "budget", "conflict":
            if run.confirmation == nil {
                HStack(spacing: PISpacing.s8) {
                    if let onEdit {
                        PIDecisionButton(kind: .secondary, title: "调整配置", isEnabled: !isActionDisabled) {
                            PIHaptics.selection()
                            onEdit()
                        }
                    }
                    if let onResume {
                        PIDecisionButton(kind: .primary, title: "继续执行", isEnabled: !isActionDisabled) {
                            PIHaptics.medium()
                            onResume()
                        }
                        .accessibilityIdentifier("workspace.stream.resume.\(run.id)")
                    }
                }
            }
        default:
            EmptyView()
        }
    }
}

// MARK: - 阶段交接与返工分割线

private struct WorkspaceStageDivider: View {
    let text: String
    let isRework: Bool

    var body: some View {
        HStack(spacing: PISpacing.s8) {
            Rectangle()
                .fill(isRework ? PIColor.warning : PIColor.separator)
                .frame(height: PIMetrics.hairline)
            HStack(spacing: 4) {
                if isRework {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(PIColor.warning)
                        .accessibilityHidden(true)
                }
                Text(text)
                    .font(PIFont.metaSmall.weight(.medium))
                    .foregroundStyle(isRework ? PIColor.warning : PIColor.text3)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
            Rectangle()
                .fill(isRework ? PIColor.warning : PIColor.separator)
                .frame(height: PIMetrics.hairline)
        }
        .padding(.vertical, PISpacing.s4)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 已提交步骤气泡

private struct WorkspaceCommittedStepBubble: View {
    let run: WorkspaceBoard.Run
    let step: WorkspaceBoard.Step
    let providerNames: [String: String]
    let collapsibleLongBody: Bool
    @State private var expandedBody = false

    private static let collapseThreshold = 600

    private var isExpired: Bool {
        step.taskRevision != run.taskRevision || step.attempt != run.attempt
    }

    private var isRawCode: Bool {
        let codeExtensions = [".json", ".swift", ".ts", ".tsx", ".js", ".py", ".go", ".rs", ".sh", ".yaml", ".yml"]
        let isCodeFile = codeExtensions.contains { run.destination.lowercased().hasSuffix($0) }
        return isCodeFile && (step.kind == "write" || step.kind == "merge") && !step.text.contains("```")
    }

    private var modelCaption: String? {
        guard step.author != "user", let modelID = step.modelId, !modelID.isEmpty else { return nil }
        if let providerID = step.providerId, let providerName = providerNames[providerID] {
            return "\(providerName) · \(modelID)"
        }
        return modelID
    }

    var body: some View {
        if step.author == "user" {
            HStack(spacing: 0) {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: PISpacing.s4) {
                    HStack(spacing: 6) {
                        PIStatusPill(text: "退回修改", tone: .warning)
                        Text("我").piCaptionStrong()
                    }
                    Text(step.text)
                        .piBody()
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(
                            PIColor.accentSoft,
                            in: RoundedRectangle(cornerRadius: PIRadius.card, style: .continuous)
                        )
                }
            }
        } else {
            let bot = run.members.first { $0.id == step.author }
            let botName = bot?.name ?? run.member(step.author)
            let role = WorkspacePolicyLabel.stageRole(step.kind, run: run)
            let needsCollapse = collapsibleLongBody && step.text.count > Self.collapseThreshold
            let displayedText = (needsCollapse && !expandedBody)
                ? String(step.text.prefix(Self.collapseThreshold)) + "…"
                : step.text

            VStack(alignment: .leading, spacing: PISpacing.s8) {
                HStack(alignment: .center, spacing: 6) {
                    WorkspaceBotIcon(
                        name: botName,
                        prompt: bot?.prompt ?? "",
                        id: step.author,
                        size: 22
                    )
                    Text(botName)
                        .piCaptionStrong(PIColor.text)
                        .lineLimit(1)
                    Text("· \(role.title)" + (isExpired ? " · 历史" : ""))
                        .font(PIFont.metaSmall)
                        .foregroundStyle(PIColor.text3)
                        .lineLimit(1)
                    Spacer(minLength: PISpacing.s4)
                    Image(systemName: step.passed ? "checkmark" : "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(step.passed ? PIColor.text3 : PIColor.warning)
                        .accessibilityLabel(step.passed ? "通过" : "未通过")
                }

                if let tools = step.tools, !tools.isEmpty {
                    WorkspaceStepToolsCard(tools: tools)
                }

                if !displayedText.isEmpty {
                    if isRawCode {
                        Text(displayedText)
                            .font(PIFont.codeMono)
                            .foregroundStyle(PIColor.text)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        PIMarkdownView(text: displayedText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if needsCollapse {
                        Button {
                            PIHaptics.selection()
                            withAnimation(PIMotion.quick) { expandedBody.toggle() }
                        } label: {
                            Text(expandedBody ? "收起" : "展开全文")
                                .font(PIFont.captionStrong)
                                .foregroundStyle(PIColor.accent)
                                .frame(minHeight: PIMetrics.minHitTarget, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(PIPressableButtonStyle())
                    }
                }

                if !step.evidence.isEmpty {
                    WorkspaceEvidenceList(evidence: step.evidence, defaultPassed: step.passed)
                }
            }
            .padding(.vertical, PISpacing.s4)
        }
    }
}

// MARK: - 实时流式 Bot 气泡（与已提交步骤同构、无嵌套盒）

private struct WorkspaceLiveActorBubble: View {
    let run: WorkspaceBoard.Run
    let actor: WorkspaceLiveActor
    let awaitingApproval: Bool
    let bot: WorkspaceBoard.Bot?
    let botName: String
    let providerNames: [String: String]

    var body: some View {
        let role = WorkspacePolicyLabel.stageRole(actor.kind, run: run)
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            HStack(alignment: .center, spacing: 6) {
                WorkspaceBotIcon(
                    name: botName,
                    prompt: bot?.prompt ?? "",
                    id: actor.botId,
                    size: 22
                )
                Text(botName)
                    .piCaptionStrong(PIColor.text)
                    .lineLimit(1)
                Text("· \(role.title)")
                    .font(PIFont.metaSmall)
                    .foregroundStyle(PIColor.text3)
                    .lineLimit(1)
                Spacer(minLength: PISpacing.s4)
                if awaitingApproval {
                    Text("待审批")
                        .font(PIFont.metaSmall.weight(.semibold))
                        .foregroundStyle(PIColor.warning)
                } else {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(PIColor.accent)
                }
            }

            if let assignedTask = actor.assignedTask, !assignedTask.isEmpty {
                Text(assignedTask)
                    .font(PIFont.metaSmall)
                    .foregroundStyle(PIColor.text2)
            }

            let visibleTools = awaitingApproval ? actor.tools.filter { $0.status != "running" } : actor.tools
            if !visibleTools.isEmpty { WorkspaceLiveToolsCard(tools: visibleTools) }
            if !actor.text.isEmpty {
                PIMarkdownView(text: actor.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if !awaitingApproval && !actor.tools.contains(where: { $0.status == "running" }) {
                Text("正在准备回复…").piCaption(PIColor.text3)
            }
        }
        .padding(.vertical, PISpacing.s4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.stream.liveActor.\(actor.stepId)")
    }
}

// MARK: - 普通讨论流式气泡（替代不透明「正在回复…」）

struct WorkspaceChatStreamingBubble: View {
    let actor: WorkspaceLiveActor
    let bot: WorkspaceBoard.Bot?
    let providers: [RACPV2Provider]

    private var botName: String {
        bot?.name ?? "助手"
    }

    private var modelCaption: String? {
        guard !actor.modelId.isEmpty else { return nil }
        if !actor.providerId.isEmpty,
           let provider = providers.first(where: { $0.id == actor.providerId }) {
            return "\(provider.name) · \(actor.modelId)"
        }
        return actor.modelId
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s4) {
            HStack(spacing: 6) {
                WorkspaceBotIcon(
                    name: botName,
                    prompt: bot?.prompt ?? "",
                    id: bot?.id ?? actor.botId,
                    size: 24
                )
                Text(botName).piCaptionStrong()
                ProgressView()
                    .controlSize(.mini)
                    .tint(PIColor.accent)
                Spacer(minLength: 0)
                if let modelCaption {
                    Text(modelCaption)
                        .font(PIFont.metaSmall)
                        .foregroundStyle(PIColor.text3)
                        .lineLimit(1)
                }
            }

            if !actor.tools.isEmpty {
                WorkspaceLiveToolsCard(tools: actor.tools)
            }

            if actor.text.isEmpty {
                Text("正在回复…")
                    .piCaption(PIColor.text3)
            } else {
                PIMarkdownView(text: actor.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.discussion.streamingChat.\(actor.stepId)")
    }
}

// MARK: - 内嵌折叠工具活动卡（历史步骤 & 实时流式）

struct WorkspaceStepToolsCard: View {
    let tools: [WorkspaceBoard.Step.ToolTrace]
    @State private var expanded = false

    private var summaryLine: String {
        WorkspaceToolSummaryFormatter.summarize(
            names: tools.map(\.name),
            durationsMs: tools.compactMap(\.durationMs)
        )
    }

    private var hasFailure: Bool {
        tools.contains { $0.status == "failed" || $0.status == "denied" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                PIHaptics.selection()
                withAnimation(PIMotion.standard) { expanded.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "wrench.and.screwdriver")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(hasFailure ? PIColor.danger : PIColor.text3)
                        .accessibilityHidden(true)
                    Text(summaryLine)
                        .font(PIFont.metaSmall)
                        .foregroundStyle(PIColor.text2)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(PIColor.text3)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .accessibilityHidden(true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, expanded ? PISpacing.s12 : 0)
                .frame(minHeight: 32)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "expanded" : "collapsed")

            if expanded {
                VStack(alignment: .leading, spacing: 0) {
                    PIRowDivider(leadingInset: PISpacing.s12)
                    ForEach(Array(tools.enumerated()), id: \.element.id) { index, tool in
                        WorkspaceToolTraceRow(tool: tool)
                        if index < tools.count - 1 {
                            PIRowDivider(leadingInset: PISpacing.s12)
                        }
                    }
                }
                .padding(.bottom, PISpacing.s4)
            }
        }
        .background(
            expanded ? PIColor.surface : Color.clear,
            in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous)
                .strokeBorder(expanded ? PIColor.separator : Color.clear, lineWidth: PIMetrics.hairline)
        )
    }
}

private struct WorkspaceToolTraceRow: View {
    let tool: WorkspaceBoard.Step.ToolTrace
    @State private var showsOutput = false

    private var hasPreview: Bool {
        !(tool.outputPreview ?? "").isEmpty
    }

    private var statusColor: Color {
        switch tool.status {
        case "failed", "denied": PIColor.danger
        case "running": PIColor.accent
        default: PIColor.success
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s4) {
            Button {
                guard hasPreview else { return }
                PIHaptics.selection()
                withAnimation(PIMotion.quick) { showsOutput.toggle() }
            } label: {
                HStack(spacing: PISpacing.s8) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Text(tool.name)
                        .font(PIFont.metaMono.weight(.semibold))
                        .foregroundStyle(PIColor.text)
                        .lineLimit(1)
                    if let summary = tool.inputSummary, !summary.isEmpty {
                        Text(summary)
                            .font(PIFont.metaMono)
                            .foregroundStyle(PIColor.text2)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: PISpacing.s4)
                    if let ms = tool.durationMs {
                        Text(WorkspaceToolSummaryFormatter.formatDuration(ms))
                            .font(PIFont.metaSmall)
                            .monospacedDigit()
                            .foregroundStyle(PIColor.text3)
                    }
                    if hasPreview {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(PIColor.text3)
                            .rotationEffect(.degrees(showsOutput ? 90 : 0))
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, PISpacing.s12)
                .frame(minHeight: PIMetrics.minHitTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!hasPreview)

            if showsOutput, let preview = tool.outputPreview, !preview.isEmpty {
                Group {
                    if ToolOutputDiffLineKind.looksLikeDiff(preview) {
                        DiffColoredOutputView(text: preview, lineLimit: 24)
                            .equatable()
                    } else {
                        Text(preview)
                            .font(PIFont.codeMono)
                            .foregroundStyle(PIColor.text)
                            .lineLimit(24)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(PISpacing.s8)
                .background(PIColor.surface, in: RoundedRectangle(cornerRadius: PIRadius.inset, style: .continuous))
                .padding(.horizontal, PISpacing.s12)
                .padding(.bottom, PISpacing.s8)
            }
        }
    }
}

struct WorkspaceLiveToolsCard: View {
    let tools: [WorkspaceBoard.ActiveActorTool]

    private var runningTools: [WorkspaceBoard.ActiveActorTool] {
        tools.filter { $0.status == "running" }
    }

    private var finishedTools: [WorkspaceBoard.ActiveActorTool] {
        tools.filter { $0.status != "running" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s4) {
            ForEach(runningTools) { tool in
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(PIColor.accent)
                    Text(WorkspaceToolSummaryFormatter.runningPhrase(name: tool.toolName, inputSummary: tool.inputSummary))
                        .font(PIFont.metaMono)
                        .foregroundStyle(PIColor.text2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
            }

            if !finishedTools.isEmpty {
                let traces = finishedTools.map {
                    WorkspaceBoard.Step.ToolTrace(
                        id: $0.toolCallId,
                        name: $0.toolName,
                        status: $0.status,
                        inputSummary: $0.inputSummary,
                        outputPreview: $0.outputPreview,
                        durationMs: $0.durationMs
                    )
                }
                WorkspaceStepToolsCard(tools: traces)
            }
        }
    }
}

enum WorkspaceToolSummaryFormatter {
    static func summarize(names: [String], durationsMs: [Int]) -> String {
        var reads = 0
        var edits = 0
        var commands = 0
        var others = 0
        for raw in names {
            let name = raw.lowercased()
            if ["read", "read_file", "grep", "find", "ls", "search_files", "glob"].contains(name) {
                reads += 1
            } else if ["edit", "write", "write_file", "patch"].contains(name) {
                edits += 1
            } else if ["bash", "run_command", "shell", "exec"].contains(name) {
                commands += 1
            } else {
                others += 1
            }
        }
        var segments: [String] = []
        if reads > 0 { segments.append("读取/检索 \(reads) 次") }
        if edits > 0 { segments.append("修改 \(edits) 次") }
        if commands > 0 { segments.append("运行 \(commands) 次命令") }
        if others > 0 { segments.append("\(others) 次工具调用") }
        if segments.isEmpty { segments.append("\(names.count) 次工具调用") }
        let totalMs = durationsMs.reduce(0, +)
        if totalMs > 0 {
            segments.append(formatDuration(totalMs))
        }
        return segments.joined(separator: " · ")
    }

    static func runningPhrase(name: String, inputSummary: String?) -> String {
        let lower = name.lowercased()
        let target = (inputSummary ?? "").workspaceTrimmed
        let verb: String
        switch lower {
        case "read", "read_file": verb = "正在读取"
        case "grep", "find", "ls", "search_files": verb = "正在检索"
        case "edit", "write", "write_file": verb = "正在编辑"
        case "bash", "run_command", "shell": verb = "正在执行 \(name)"
        default: verb = "正在调用 \(name)"
        }
        if target.isEmpty { return verb + "…" }
        return "\(verb) \(target)…"
    }

    static func formatDuration(_ ms: Int) -> String {
        if ms < 1000 { return "\(ms)ms" }
        return String(format: "%.1fs", Double(ms) / 1000.0)
    }
}

// MARK: - 验证清单（自然语言化机器前缀）

enum WorkspaceEvidenceFormatter {
    struct Entry: Equatable {
        let passed: Bool
        let title: String
        let detail: String?
    }

    static func parse(_ raw: String, defaultPassed: Bool) -> Entry {
        var trimmed = raw.workspaceTrimmed
        var passed = defaultPassed
        let failPrefixes = ["✗", "×", "❌", "[FAIL]", "FAIL:"]
        let passPrefixes = ["✓", "✅", "[PASS]", "PASS:"]
        for prefix in failPrefixes where trimmed.hasPrefix(prefix) {
            passed = false
            trimmed = String(trimmed.dropFirst(prefix.count)).workspaceTrimmed
            break
        }
        for prefix in passPrefixes where trimmed.hasPrefix(prefix) {
            passed = true
            trimmed = String(trimmed.dropFirst(prefix.count)).workspaceTrimmed
            break
        }
        if trimmed.hasPrefix("未通过") || trimmed.hasPrefix("失败") { passed = false }
        else if trimmed.hasPrefix("通过") { passed = true }

        let rulePrefixes: [(String, String)] = [
            ("contains:", "包含"),
            ("excludes:", "排除"),
            ("heading:", "包含标题"),
            ("jsonKey:", "包含字段"),
        ]
        for (prefix, label) in rulePrefixes where trimmed.hasPrefix(prefix) {
            let body = String(trimmed.dropFirst(prefix.count))
            let parts = body.components(separatedBy: " · ")
            let target = (parts.first ?? body).workspaceTrimmed
            let rest = parts.dropFirst().map(\.workspaceTrimmed).filter { !$0.isEmpty }.joined(separator: " · ")
            let title = target.isEmpty ? label : "\(label)「\(target)」"
            return Entry(passed: passed, title: title, detail: rest.isEmpty ? nil : rest)
        }
        return Entry(passed: passed, title: trimmed, detail: nil)
    }
}

private struct WorkspaceEvidenceList: View {
    let evidence: [String]
    let defaultPassed: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(evidence.enumerated()), id: \.offset) { _, raw in
                let parsed = WorkspaceEvidenceFormatter.parse(raw, defaultPassed: defaultPassed)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: parsed.passed ? "checkmark" : "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(parsed.passed ? PIColor.success : PIColor.danger)
                        .accessibilityLabel(parsed.passed ? "通过" : "未通过")
                    VStack(alignment: .leading, spacing: 1) {
                        Text(parsed.title)
                            .piCaption(PIColor.text2)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                        if let detail = parsed.detail {
                            Text(detail)
                                .font(PIFont.metaSmall)
                                .foregroundStyle(PIColor.text3)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.leading, PISpacing.s8)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(PIColor.separator)
                .frame(width: 2)
        }
    }
}

// MARK: - 内嵌工具审批卡

struct WorkspaceToolApprovalCard: View {
    let approval: WorkspaceBoard.PendingApproval
    let bot: WorkspaceBoard.Bot?
    let isSubmitting: Bool
    let onDecide: (WorkspaceApprovalDecision) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var previewExpanded: Bool
    @State private var confirmingGrant = false

    private var operation: String {
        switch approval.toolName {
        case "edit": "修改文件"
        case "write": "写入文件"
        case "bash": "运行命令"
        default: "执行 \(approval.toolName)"
        }
    }

    private var editPreview: String? {
        struct Edit: Decodable { let oldText, newText: String }
        struct Input: Decodable { let edits: [Edit] }
        guard approval.toolName == "edit",
              let input = try? JSONDecoder().decode(Input.self, from: Data(approval.inputPreview.utf8)),
              !input.edits.isEmpty else { return nil }
        return input.edits.map { edit in
            let removed = edit.oldText.components(separatedBy: "\n").map { "- " + $0 }
            let added = edit.newText.components(separatedBy: "\n").map { "+ " + $0 }
            return (removed + added).joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    init(
        approval: WorkspaceBoard.PendingApproval,
        bot: WorkspaceBoard.Bot?,
        isSubmitting: Bool,
        onDecide: @escaping (WorkspaceApprovalDecision) -> Void
    ) {
        self.approval = approval
        self.bot = bot
        self.isSubmitting = isSubmitting
        self.onDecide = onDecide
        _previewExpanded = State(initialValue: !approval.inputPreview.isEmpty && approval.inputPreview.count <= 260)
    }

    var body: some View {
        let riskInfo = WorkspacePolicyLabel.risk(approval.risk)
        PICard(contentPadding: PISpacing.s12) {
            VStack(alignment: .leading, spacing: PISpacing.s12) {
                HStack(alignment: .top, spacing: PISpacing.s8) {
                    WorkspaceBotIcon(
                        name: approval.botName,
                        prompt: bot?.prompt ?? "",
                        id: approval.botId,
                        size: 28
                    )
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("\(approval.botName) 请求\(operation)")
                                .piCaptionStrong(PIColor.text)
                                .fixedSize(horizontal: false, vertical: true)
                            PIStatusPill(text: riskInfo.title, tone: riskInfo.tone)
                        }
                        if !approval.summary.isEmpty {
                            Text(approval.summary)
                                .piCaption()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }

                if let editPreview {
                    ScrollView {
                        DiffColoredOutputView(text: editPreview).equatable()
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(maxHeight: 132)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(PISpacing.s8)
                    .background(PIColor.surface2, in: RoundedRectangle(cornerRadius: PIRadius.inset, style: .continuous))
                } else if !approval.inputPreview.isEmpty {
                    VStack(alignment: .leading, spacing: PISpacing.s4) {
                        Button {
                            PIHaptics.selection()
                            withAnimation(PIMotion.quick) { previewExpanded.toggle() }
                        } label: {
                            HStack(spacing: 6) {
                                Text(previewExpanded ? "收起参数预览" : "展开参数预览")
                                    .font(PIFont.metaSmall.weight(.semibold))
                                    .foregroundStyle(PIColor.accent)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(PIColor.accent)
                                    .rotationEffect(.degrees(previewExpanded ? 90 : 0))
                                    .accessibilityHidden(true)
                                Spacer(minLength: 0)
                            }
                            .frame(minHeight: PIMetrics.minHitTarget)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if previewExpanded {
                            ScrollView {
                                if ToolOutputDiffLineKind.looksLikeDiff(approval.inputPreview) {
                                    DiffColoredOutputView(text: approval.inputPreview, lineLimit: nil)
                                        .equatable()
                                } else {
                                    Text(approval.inputPreview)
                                        .font(PIFont.codeMono)
                                        .foregroundStyle(PIColor.text)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .scrollBounceBehavior(.basedOnSize)
                            .frame(maxHeight: 160)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(PISpacing.s12)
                            .background(PIColor.surface2, in: RoundedRectangle(cornerRadius: PIRadius.inset, style: .continuous))
                        }
                    }
                }

                if isSubmitting {
                    HStack(spacing: PISpacing.s8) {
                        ProgressView().controlSize(.small)
                        Text("正在提交审批…").piCaption()
                    }
                }

                let buttonLayout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: PISpacing.s8))
                    : AnyLayout(HStackLayout(spacing: PISpacing.s8))
                buttonLayout {
                    PIDecisionButton(kind: .danger, title: "拒绝", isEnabled: !isSubmitting) {
                        PIHaptics.medium()
                        onDecide(.deny)
                    }
                    .accessibilityIdentifier("workspace.approval.\(approval.approvalId).deny")

                    PIDecisionButton(kind: .primary, title: "允许一次", isEnabled: !isSubmitting) {
                        PIHaptics.medium()
                        onDecide(.allowOnce)
                    }
                    .accessibilityIdentifier("workspace.approval.\(approval.approvalId).allowOnce")

                    PIDecisionButton(kind: .secondary, title: "本任务允许", isEnabled: !isSubmitting) {
                        PIHaptics.medium()
                        confirmingGrant = true
                    }
                    .accessibilityIdentifier("workspace.approval.\(approval.approvalId).allowTask")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workspace.approval.\(approval.approvalId)")
        .confirmationDialog("允许本任务中的所有助手使用 \(approval.toolName)？", isPresented: $confirmingGrant, titleVisibility: .visible) {
            Button("本任务允许") { onDecide(.allowTask) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("本任务后续的同类操作将自动执行。暂停任务或修改要求会撤销授权。")
        }
    }
}

// MARK: - 结构化 Unified Diff 解析器 & 审阅弹窗

struct WorkspaceDiffLine: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case context, addition, deletion
    }
    let id: Int
    let kind: Kind
    let lineNumber: Int?
    let text: String
}

struct WorkspaceDiffHunk: Identifiable, Equatable, Sendable {
    let id: Int
    let header: String
    let lines: [WorkspaceDiffLine]
}

struct WorkspaceDiffFile: Identifiable, Equatable, Sendable {
    let id: String
    let path: String
    let additions: Int
    let deletions: Int
    let hunks: [WorkspaceDiffHunk]

    var shortName: String {
        (path as NSString).lastPathComponent
    }
}

enum WorkspaceUnifiedDiffParser {
    static func summary(diff: String) -> (additions: Int, deletions: Int) {
        var additions = 0
        var deletions = 0
        for raw in diff.split(separator: "\n", omittingEmptySubsequences: false) {
            if raw.hasPrefix("+++") || raw.hasPrefix("---") { continue }
            if raw.hasPrefix("+") { additions += 1 }
            else if raw.hasPrefix("-") { deletions += 1 }
        }
        return (additions, deletions)
    }

    static func parse(diff: String, changedFiles: [String]) -> [WorkspaceDiffFile] {
        guard !diff.workspaceTrimmed.isEmpty else {
            return changedFiles.map { WorkspaceDiffFile(id: $0, path: $0, additions: 0, deletions: 0, hunks: []) }
        }

        let lines = diff.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var parsed: [WorkspaceDiffFile] = []
        var currentPath: String?
        var currentHunks: [WorkspaceDiffHunk] = []
        var currentHunkHeader: String?
        var currentHunkLines: [WorkspaceDiffLine] = []
        var oldLine = 1
        var newLine = 1
        var additions = 0
        var deletions = 0
        var lineCounter = 0

        func flushHunk() {
            guard !currentHunkLines.isEmpty || currentHunkHeader != nil else { return }
            currentHunks.append(WorkspaceDiffHunk(
                id: currentHunks.count,
                header: currentHunkHeader ?? "改动片段",
                lines: currentHunkLines
            ))
            currentHunkHeader = nil
            currentHunkLines = []
        }

        func flushFile() {
            flushHunk()
            guard let path = currentPath ?? (currentHunks.isEmpty ? nil : (changedFiles.first ?? "变更详情")) else { return }
            let id = parsed.contains(where: { $0.id == path }) ? "\(path)#\(parsed.count)" : path
            parsed.append(WorkspaceDiffFile(
                id: id,
                path: path,
                additions: additions,
                deletions: deletions,
                hunks: currentHunks
            ))
            currentPath = nil
            currentHunks = []
            additions = 0
            deletions = 0
        }

        for raw in lines {
            if raw.hasPrefix("diff --git ") {
                flushFile()
                currentPath = extractGitPath(from: raw)
                continue
            }
            if raw.hasPrefix("index ") || raw.hasPrefix("new file mode") || raw.hasPrefix("deleted file mode") || raw.hasPrefix("similarity index") || raw.hasPrefix("rename ") {
                continue
            }
            if raw.hasPrefix("--- ") {
                continue
            }
            if raw.hasPrefix("+++ ") {
                let candidate = cleanPath(String(raw.dropFirst(4)))
                if !candidate.isEmpty && candidate != "/dev/null" {
                    if currentPath == nil { currentPath = candidate }
                }
                continue
            }
            if raw.hasPrefix("@@") {
                flushHunk()
                let meta = parseHunkHeader(raw)
                oldLine = meta.oldStart
                newLine = meta.newStart
                currentHunkHeader = meta.label
                continue
            }
            if raw.hasPrefix("\\ No newline") { continue }
            if currentPath == nil && raw.isEmpty && currentHunks.isEmpty && currentHunkLines.isEmpty { continue }

            lineCounter += 1
            if raw.hasPrefix("+") {
                additions += 1
                currentHunkLines.append(WorkspaceDiffLine(id: lineCounter, kind: .addition, lineNumber: newLine, text: raw))
                newLine += 1
            } else if raw.hasPrefix("-") {
                deletions += 1
                currentHunkLines.append(WorkspaceDiffLine(id: lineCounter, kind: .deletion, lineNumber: oldLine, text: raw))
                oldLine += 1
            } else {
                currentHunkLines.append(WorkspaceDiffLine(id: lineCounter, kind: .context, lineNumber: newLine, text: raw))
                oldLine += 1
                newLine += 1
            }
        }
        flushFile()

        // 补齐在 changedFiles 中存在但无文本 Diff 的文件（例如二进制或截断项）
        let known = Set(parsed.map(\.path))
        for path in changedFiles where !known.contains(path) {
            parsed.append(WorkspaceDiffFile(id: path, path: path, additions: 0, deletions: 0, hunks: []))
        }
        return parsed
    }

    private static func extractGitPath(from line: String) -> String? {
        let rest = String(line.dropFirst("diff --git ".count))
        if let range = rest.range(of: " b/") {
            return cleanPath(String(rest[range.upperBound...]))
        }
        return rest.split(separator: " ").last.map { cleanPath(String($0)) }
    }

    private static func cleanPath(_ raw: String) -> String {
        var value = raw.workspaceTrimmed
        if value.hasPrefix("a/") || value.hasPrefix("b/") {
            value = String(value.dropFirst(2))
        }
        return value
    }

    private static func parseHunkHeader(_ raw: String) -> (oldStart: Int, newStart: Int, label: String) {
        // @@ -1,2 +1,3 @@ optional context
        var oldStart = 1
        var newStart = 1
        var newCount = 1
        let pieces = raw.components(separatedBy: "@@")
        let rangePart = pieces.count > 1 ? pieces[1].workspaceTrimmed : ""
        let contextPart = pieces.count > 2 ? pieces[2].workspaceTrimmed : ""

        for token in rangePart.split(separator: " ") {
            if token.hasPrefix("-") {
                let nums = token.dropFirst().split(separator: ",")
                if let first = nums.first, let parsed = Int(first) { oldStart = parsed }
            } else if token.hasPrefix("+") {
                let nums = token.dropFirst().split(separator: ",")
                if let first = nums.first, let parsed = Int(first) { newStart = parsed }
                if nums.count > 1, let parsedCount = Int(nums[1]) { newCount = parsedCount }
            }
        }
        let endLine = max(newStart, newStart + max(1, newCount) - 1)
        let rangeLabel = endLine > newStart ? "第 \(newStart)–\(endLine) 行" : "第 \(newStart) 行"
        let label = contextPart.isEmpty ? rangeLabel : "\(rangeLabel) · \(contextPart)"
        return (oldStart, newStart, label)
    }
}

struct WorkspaceDiffSheet: View {
    var title: String = "改动 Diff"
    let changedFiles: [String]
    let diff: String
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var selectedFileID: String? = nil
    @State private var cardWidth: CGFloat = 360

    private var files: [WorkspaceDiffFile] {
        WorkspaceUnifiedDiffParser.parse(diff: diff, changedFiles: changedFiles)
    }

    var body: some View {
        let allFiles = files
        let totalAdd = allFiles.reduce(0) { $0 + $1.additions }
        let totalDel = allFiles.reduce(0) { $0 + $1.deletions }
        let visibleFiles = selectedFileID.flatMap { id in
            let match = allFiles.filter { $0.id == id }
            return match.isEmpty ? nil : match
        } ?? allFiles

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PISpacing.s12) {
                    if !allFiles.isEmpty {
                        if allFiles.count > 1 {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: PISpacing.s8) {
                                    filterChip(
                                        title: "全部（\(allFiles.count)）",
                                        additions: totalAdd,
                                        deletions: totalDel,
                                        isSelected: selectedFileID == nil,
                                        identifier: "workspace.diff.filter.all"
                                    ) {
                                        selectedFileID = nil
                                    }
                                    ForEach(Array(allFiles.enumerated()), id: \.element.id) { index, file in
                                        filterChip(
                                            title: file.shortName,
                                            additions: file.additions,
                                            deletions: file.deletions,
                                            isSelected: selectedFileID == file.id,
                                            identifier: "workspace.diff.filter.\(index)"
                                        ) {
                                            selectedFileID = (selectedFileID == file.id) ? nil : file.id
                                        }
                                    }
                                }
                            }
                        }
                    }

                    if visibleFiles.isEmpty {
                        PIEmptyState(
                            title: "暂无文本 Diff 详情",
                            detail: changedFiles.isEmpty ? nil : "以上文件记录了改动，可在项目仓库中查看完整变更。",
                            icon: "doc.text.magnifyingglass"
                        )
                    } else {
                        ForEach(visibleFiles) { file in
                            fileDiffCard(file)
                        }
                    }
                }
                .padding(PIMetrics.pageMargin)
            }
            .piPageBackground()
            .piDetailNavBar(title)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        UIPasteboard.general.string = diff
                        PIHaptics.selection()
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    } label: {
                        Label(copied ? "已复制" : "复制 Diff", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .disabled(diff.isEmpty)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func filterChip(
        title: String,
        additions: Int,
        deletions: Int,
        isSelected: Bool,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            PIHaptics.selection()
            action()
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(PIFont.metaMono.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? PIColor.accent : PIColor.text)
                    .lineLimit(1)
                if additions > 0 {
                    Text("+\(additions)")
                        .font(PIFont.metaSmall.weight(.semibold))
                        .foregroundStyle(PIColor.success)
                }
                if deletions > 0 {
                    Text("-\(deletions)")
                        .font(PIFont.metaSmall.weight(.semibold))
                        .foregroundStyle(PIColor.danger)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(isSelected ? PIColor.accentSoft : PIColor.surface, in: Capsule())
            .overlay(Capsule().strokeBorder(isSelected ? PIColor.accent : PIColor.separator, lineWidth: PIMetrics.hairline))
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(PIPressableButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private func fileDiffCard(_ file: WorkspaceDiffFile) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: PISpacing.s8) {
                Image(systemName: "doc.text")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PIColor.accent)
                    .accessibilityHidden(true)
                Text(file.path)
                    .font(PIFont.metaMono.weight(.semibold))
                    .foregroundStyle(PIColor.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: PISpacing.s8)
                if file.additions > 0 {
                    Text("+\(file.additions)")
                        .font(PIFont.metaMono.weight(.semibold))
                        .foregroundStyle(PIColor.success)
                }
                if file.deletions > 0 {
                    Text("-\(file.deletions)")
                        .font(PIFont.metaMono.weight(.semibold))
                        .foregroundStyle(PIColor.danger)
                }
            }
            .padding(.horizontal, PISpacing.s12)
            .padding(.vertical, 10)
            .background(PIColor.surface2)

            if file.hunks.isEmpty {
                Text("已记录改动，无文本差异片段。")
                    .piCaption(PIColor.text3)
                    .padding(PISpacing.s12)
            } else {
                ScrollView(.horizontal, showsIndicators: true) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(file.hunks) { hunk in
                            Text(hunk.header)
                                .font(PIFont.metaSmall)
                                .foregroundStyle(PIColor.text3)
                                .padding(.horizontal, PISpacing.s12)
                                .padding(.vertical, 4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(PIColor.page)

                            ForEach(hunk.lines) { line in
                                diffCodeRow(line)
                            }
                        }
                    }
                    .frame(minWidth: cardWidth, alignment: .leading)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    if width > 0 { cardWidth = width }
                }
                .padding(.bottom, PISpacing.s4)
            }
        }
        .background(PIColor.surface)
        .clipShape(RoundedRectangle(cornerRadius: PIRadius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: PIRadius.card, style: .continuous)
                .strokeBorder(PIColor.separator, lineWidth: PIMetrics.hairline)
                .allowsHitTesting(false)
        )
    }

    private func diffCodeRow(_ line: WorkspaceDiffLine) -> some View {
        let fg: Color = switch line.kind {
        case .addition: PIColor.success
        case .deletion: PIColor.danger
        case .context: PIColor.text
        }
        let bg: Color = switch line.kind {
        case .addition: PIColor.successSoft
        case .deletion: PIColor.dangerSoft
        case .context: Color.clear
        }
        return HStack(alignment: .firstTextBaseline, spacing: PISpacing.s8) {
            Text(line.lineNumber.map(String.init) ?? "")
                .font(PIFont.metaMono)
                .monospacedDigit()
                .foregroundStyle(PIColor.text3)
                .frame(width: 28, alignment: .trailing)
                .accessibilityHidden(true)
            Text(line.text)
                .font(PIFont.codeMono)
                .foregroundStyle(fg)
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)
        }
        .padding(.horizontal, PISpacing.s8)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(bg)
    }
}

// MARK: - 子目录项目文件选择器弹窗

struct WorkspaceProjectFilePickerSheet: View {
    @Environment(WorkspaceStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let selectedPath: String
    let onSelect: (String) -> Void

    @State private var query = ""
    @State private var result: RACPProjectFiles?
    @State private var loading = true
    @State private var error: String?
    @State private var reloadToken = 0

    var body: some View {
        NavigationStack {
            WorkspacePage(spacing: PISpacing.s12) {
                if loading && result == nil {
                    HStack(spacing: PISpacing.s8) {
                        ProgressView().controlSize(.small)
                        Text("正在搜索项目文件…").piCaption()
                    }
                    .frame(maxWidth: .infinity, minHeight: PIMetrics.listRowMinHeight)
                } else if let error {
                    PIStatusBanner(
                        kind: .warning,
                        text: error,
                        actionTitle: "重试",
                        action: { reloadToken += 1 }
                    )
                } else if let result {
                    if result.paths.isEmpty {
                        PIEmptyState(title: "没有匹配的项目文件", icon: "doc.text.magnifyingglass")
                            .padding(.top, PISpacing.s24)
                    } else {
                        PIGroup("项目文件 · \(result.paths.count)") {
                            ForEach(Array(result.paths.enumerated()), id: \.offset) { index, path in
                                PIListRow(
                                    title: path,
                                    icon: "doc.text",
                                    iconTint: path == selectedPath ? PIColor.accent : PIColor.text2,
                                    showsDivider: index < result.paths.count - 1,
                                    action: {
                                        PIHaptics.selection()
                                        onSelect(path)
                                        dismiss()
                                    }
                                ) {
                                    if path == selectedPath {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(PIColor.accent)
                                            .accessibilityHidden(true)
                                    }
                                }
                            }
                        }
                        if result.truncated {
                            Text("仅显示部分结果，请输入更具体的路径或文件名缩小范围。")
                                .piMetadata()
                                .padding(.horizontal, PISpacing.s8)
                        }
                    }
                }
            }
            .searchable(text: $query, prompt: "搜索文件名或相对路径，如 src/app.ts")
            .piDetailNavBar("选择交付文件")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            .task(id: "\(query)#\(reloadToken)") {
                loading = true
                error = nil
                do {
                    if !query.isEmpty {
                        try await Task.sleep(for: .milliseconds(250))
                    }
                    let fetched = try await store.searchProjectFiles(query: query)
                    guard !Task.isCancelled else { return }
                    result = fetched
                    loading = false
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    self.error = "未能读取项目文件列表，请检查连接后重试。"
                    loading = false
                }
            }
        }
    }
}

// MARK: - 共享退回修改与验收辅助

struct WorkspaceRevisionSheet: View {
    @Environment(WorkspaceStore.self) private var store
    let task: WorkspaceBoard.Run
    @Binding var revisionNote: String
    let onDismiss: () -> Void

    var body: some View {
        let note = revisionNote.workspaceTrimmed
        let latestBoard = store.board
        let latestRun = latestBoard?.runs.first(where: { $0.id == task.id }).map { store.effectiveRun($0) }
        let expired = latestRun == nil || latestRun?.status != "approval" || latestRun?.digest != task.digest
        let valid = !note.isEmpty && note.utf16.count <= 2048 && !expired && !store.blocked && latestBoard != nil
        NavigationStack {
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
                PIInlineMessage(
                    kind: .info,
                    text: task.unlimitedRepairs == true
                        ? "返工不限，本次退回仍计入返工次数。保留原分工，点「开始执行」后重新撰写。"
                        : "本次退回将使用 1 次返工额度，保留原分工。之后点「开始执行」才会重新撰写。"
                )
                if expired {
                    PIInlineMessage(kind: .warning, text: "当前交付物已变化，请返回核对最新内容后再退回。")
                }
            }
            .piDetailNavBar("退回修改")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onDismiss)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                PIBottomActionBar {
                    PIPrimaryButton(title: "确认退回", isEnabled: valid) {
                        guard let submitBoard = store.board,
                              let rawRun = submitBoard.runs.first(where: { $0.id == task.id }),
                              store.effectiveRun(rawRun).status == "approval",
                              rawRun.digest == task.digest else {
                            store.error = "交付物已变化，请重新核对后再退回。"
                            return
                        }
                        var command = WorkspaceCommand(.revise, id: task.id)
                        command.digest = task.digest
                        command.text = note
                        onDismiss()
                        Task {
                            if await store.apply(command, snapshot: submitBoard) != nil { revisionNote = "" }
                        }
                    }
                }
            }
        }
    }
}

enum WorkspaceAcceptCopy {
    static func title(for task: WorkspaceBoard.Run) -> String {
        if task.hasAppliedEdits { return "验收代码改动" }
        return task.path.isEmpty ? "验收文稿" : "验收并写入文件"
    }

    static func message(for task: WorkspaceBoard.Run, legacy: Bool = false) -> String {
        let digestPrefix = task.digest.isEmpty ? "" : "\n内容标识 \(task.digest.prefix(12))。"
        if task.hasAppliedEdits {
            return "工具已修改项目文件。确认后只记录验收结果，不会再次写入。" + digestPrefix
        }
        if !task.path.isEmpty {
            if task.baseline.hasPrefix("new:") { return "将在项目中新建 \(task.path)。" + digestPrefix }
            if legacy { return "该主机会另存为 .proposal 副本，保留原文件。" + digestPrefix }
            let preferred = task.deliveryMode == .direct
                ? "当前策略为直接写入 \(task.path)，也可选择另存为 .proposal 副本保留原件。"
                : "当前策略为另存为 .proposal 副本保留原件，也可直接应用到 \(task.path)。"
            return preferred + digestPrefix
        }
        if task.dispatch == "direct" {
            return "仅接收文稿，不写入项目。" + digestPrefix + "单人任务请自行审核后确认交付。"
        }
        return "仅接收文稿，不写入项目。" + digestPrefix + "非自动条件按人工验收记录。"
    }

    static func choices(for task: WorkspaceBoard.Run, legacy: Bool = false) -> [(title: String, applyMode: WorkspaceDeliveryMode?)] {
        if task.hasAppliedEdits { return [("确认代码改动并验收", nil)] }
        if !task.path.isEmpty {
            if task.baseline.hasPrefix("new:") { return [("确认新建文件", nil)] }
            if legacy { return [("另存为 .proposal 副本", nil)] }
            let direct = ("直接应用到原文件", WorkspaceDeliveryMode.direct)
            let proposal = ("另存为 .proposal 副本", WorkspaceDeliveryMode.proposal)
            return task.deliveryMode == .direct ? [direct, proposal] : [proposal, direct]
        }
        return [("我已核对，确认接收", nil)]
    }
}
