import SwiftUI
import PIiOSCore
import PIiOSNet

extension RACPTurnRef {
    var needsDecision: Bool { status == "waiting_approval" || status == "waiting_input" }

    var taskStatusText: String {
        if let state = persistent, !needsDecision, status != "queued" { return state.phaseLabel }
        return switch status {
        case "waiting_approval": "待审批"
        case "waiting_input": "等待输入"
        case "running": "执行中"
        case "queued": "排队中"
        case "completed": "已完成"
        case "failed": "执行失败"
        case "canceled": "已取消"
        case "interrupted": "已中止"
        default: "结果未确认"
        }
    }

    var taskIcon: String {
        switch status {
        case "waiting_approval": "hand.raised"
        case "running": "play.circle"
        case "queued": "clock"
        case "completed": "checkmark.circle"
        case "failed": "exclamationmark.circle"
        default: "questionmark.circle"
        }
    }

    var taskSubtitle: String {
        let time = Self.timestamp(settledAt ?? createdAt)?.formatted(.dateTime.month().day().hour().minute().second())
        return [compact == true ? "上下文压缩" : nil, time].compactMap { $0 }.joined(separator: " · ")
    }

    var elapsed: String? {
        guard let start = Self.timestamp(startedAt), let end = Self.timestamp(settledAt), end >= start else { return nil }
        return Duration.seconds(end.timeIntervalSince(start)).formatted(.units(allowed: [.hours, .minutes, .seconds]))
    }
}

extension TurnReport.Evidence {
    var changeCount: String {
        switch coverage {
        case .unavailable: "未采集"
        case .partial: "\(files.count) 个文件（部分）"
        case .workspace: "\(files.count) 个文件"
        }
    }

    var testResult: String {
        switch verification.status {
        case .passed: "测试通过 · \(verification.passed) 项"
        case .failed: "测试失败 · \(verification.failed) 项"
        case .partial: "仅部分验证"
        case .unconfirmed: "测试未确认"
        }
    }

    var summary: String { [coverage == .unavailable ? nil : changeCount, testResult].compactMap { $0 }.joined(separator: " · ") }
}

extension RACPTurnProgress {
    var reportedTokens: String {
        guard tokens.total > 0 else { return "未上报" }
        return "\(tokens.total.formatted()) Token" + (missingUsage == true ? " · 部分统计" : "")
    }
}

struct TaskReportScreen: View {
    @EnvironmentObject private var connection: ConnectionModel
    @EnvironmentObject private var model: AppModel
    let binding: TaskBinding
    let turnID: String
    @State private var fetched: TurnReport?
    @State private var error: String?
    @State private var retry = 0
    @State private var saving = false
    @State private var expandedFiles = false

    private var index: TaskIndex? {
        guard let current = connection.tasks.index, current.binding == binding else { return nil }
        return current
    }

    private var report: TurnReport? { fetched ?? index?.reports.first { $0.turn.id == turnID } }
    private var online: Bool { connection.onlineTaskBinding == binding }
    private var accepted: Bool { index?.accepted.contains(Data(turnID.utf8)) == true }

    var body: some View {
        SettingsPage(title: "任务报告") {
            if let turn = index?.turn(turnID), let sessionID = turn.sessionId {
                let summary = connection.catalog.session(for: sessionID)
                let title = model.sessionDisplayTitle(hostID: binding.hostID, sessionID: sessionID,
                    fallback: summary?.title ?? index?.titles[Data(sessionID.utf8)] ?? sessionID)
                let evidence = report?.turn.status == turn.status ? report?.evidence : nil
                if !online { TaskRecoveryRow() }
                PICard {
                    let badgeTint: Color = turn.status == "failed" ? PIColor.danger : (accepted || turn.status == "completed" ? PIColor.success : PIColor.text2)
                    let badgeSoft: Color = turn.status == "failed" ? PIColor.dangerSoft : (accepted || turn.status == "completed" ? PIColor.successSoft : PIColor.surface2)
                    Label(accepted ? "已确认完成" : turn.taskStatusText, systemImage: accepted ? "checkmark.seal" : turn.taskIcon)
                        .font(PIFont.metaSmall.weight(.semibold))
                        .foregroundStyle(badgeTint)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(badgeSoft, in: Capsule())
                    Text(title).font(PIFont.display).foregroundStyle(PIColor.text).lineLimit(2)
                    if !turn.taskSubtitle.isEmpty { Text(turn.taskSubtitle).font(PIFont.caption).foregroundStyle(PIColor.text2) }
                }
                if let state = turn.persistent { PersistentDetails(state: state, budget: turn.budget) }
                if turn.status == "failed" && turn.persistent?.phase != "needs_input" { PIInlineMessage(kind: .danger, text: SessionController.failureMessage(turn.settledReason)) }
                if turn.status == "canceled" { PIInlineMessage(kind: .info, text: "本轮在队列中被取消，未进入执行。") }
                if turn.status == "interrupted" && turn.persistent?.phase != "paused" { PIInlineMessage(kind: .warning, text: "执行已中止，之前的文件操作未自动撤回。") }
                if turn.status == "uncertain" { PIInlineMessage(kind: .warning, text: "服务器无法确认执行结果。请先核对会话，避免重复提交。") }
                if let error { PIInlineMessage(kind: .warning, text: error) }
                PICard {
                    let result = evidence?.testResult ?? "测试未确认"
                    metric("工作区变化", value: evidence?.changeCount ?? "未确认")
                    metric("测试", value: result.hasPrefix("测试") ? String(result.dropFirst(2)) : result,
                           warning: evidence?.verification.status == .failed)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(result)
                        .accessibilityIdentifier("tasks.verification")
                    metric("本轮用量", value: turn.progress?.reportedTokens ?? "未上报")
                    metric("耗时", value: turn.elapsed ?? "暂无")
                }
                .font(PIFont.body.monospacedDigit())
                if let evidence {
                    if !evidence.files.isEmpty { changes(evidence) }
                } else if turn.isFinished {
                    Text(!online ? "本机尚未缓存这份报告。" : !connection.supportsTaskReports ? "当前服务器不支持任务报告。" :
                         report?.state == .unavailable ? "本轮没有可用报告。" : "报告尚未就绪。")
                        .font(PIFont.caption).foregroundStyle(PIColor.text2)
                } else {
                    Text("执行结束后可查看结果。")
                        .font(PIFont.caption).foregroundStyle(PIColor.text2)
                }
                details(turn, evidence: evidence)
                if online, let summary, turn.isFinished, turn.status != "uncertain" {
                    Button("查看完整会话") { open(summary, continuing: nil) }
                        .disabled(connection.sessionActionInFlight || saving)
                }
                if online && connection.supportsTaskReports && (error != nil || report?.state == .pending) {
                    Button("刷新报告") { connection.scheduleTaskSync(); retry += 1 }
                }
            } else {
                Text("未找到这一轮。记录可能已过期、被删除或配对已变化。")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if online, let turn = index?.turn(turnID) {
                actions(turn, summary: turn.sessionId.flatMap { connection.catalog.session(for: $0) })
            }
        }
        .task(id: "\(online)-\(index?.turn(turnID)?.isFinished == true)-\(retry)") { await load() }
    }

    private func metric(_ title: String, value: String, warning: Bool = false) -> some View {
        LabeledContent {
            Text(value).foregroundStyle(warning ? PIColor.danger : PIColor.text)
        } label: { Text(title).foregroundStyle(PIColor.text2) }
    }

    private func details(_ turn: RACPTurnRef, evidence: TurnReport.Evidence?) -> some View {
        PICard {
            DisclosureGroup("报告详情") {
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    if let evidence {
                        let tests = evidence.verification
                        if tests.status == .unconfirmed { Text("未取得可核对的测试结果，不代表没有执行。") }
                        else { Text("Vitest JSON · \(tests.suites) 个套件\n通过 \(tests.passed) · 失败 \(tests.failed) · 跳过 \(tests.skipped)") }
                        Text(evidence.coverage == .unavailable ? "无法取得工作区快照。" : "比较执行前后的文件元数据，含可见的未跟踪文件。并发变化不一定来自 Agent。")
                    }
                    if let source = index?.sources[Data(turn.id.utf8)] { Text("来源轮次：\(source)") }
                    Text("任务 ID：\(turn.id)").font(PIFont.metaMono).textSelection(.enabled)
                    if turn.canAccept { Text("确认仅在本机标记，可撤销，不会提交代码或归档会话。") }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, PISpacing.s8)
                .font(PIFont.caption).foregroundStyle(PIColor.text2)
            }
            .font(PIFont.captionStrong)
            .accessibilityIdentifier("tasks.reportDetails")
        }
    }

    private func changes(_ evidence: TurnReport.Evidence) -> some View {
        let visibleFiles = Array(evidence.files.prefix(expandedFiles ? evidence.files.count : 3))
        return PIGroup("文件变化 · 归属未确认") {
            ForEach(Array(visibleFiles.enumerated()), id: \.offset) { position, file in
                let badgeText = file.kind == .added ? "新增" : file.kind == .modified ? "修改" : "删除"
                let badgeTint: Color = file.kind == .added ? PIColor.success : file.kind == .modified ? PIColor.text2 : PIColor.danger
                let badgeBg: Color = file.kind == .added ? PIColor.successSoft : file.kind == .modified ? PIColor.surface2 : PIColor.dangerSoft
                HStack(alignment: .firstTextBaseline, spacing: PISpacing.s8) {
                    Text(badgeText)
                        .font(PIFont.metaSmall.weight(.semibold))
                        .foregroundStyle(badgeTint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(badgeBg, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Text(file.path)
                        .font(PIFont.metaMono)
                        .foregroundStyle(PIColor.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, PISpacing.s16)
                .padding(.vertical, 10)
                if position < visibleFiles.count - 1 || evidence.files.count > 3 {
                    PIRowDivider()
                }
            }
            if evidence.files.count > 3 {
                Button(expandedFiles ? "收起" : "查看其余 \(evidence.files.count - 3) 个文件") { expandedFiles.toggle() }
                    .font(PIFont.captionStrong)
                    .foregroundStyle(PIColor.accent)
                    .frame(maxWidth: .infinity, minHeight: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
                    .accessibilityIdentifier("tasks.expandFiles")
            }
        }
    }

    private func open(_ summary: RACPSessionSummary, continuing: RACPTurnRef?) {
        guard online, model.currentHost?.id == binding.hostID, summary.id == index?.turn(turnID)?.sessionId,
              !connection.sessionActionInFlight else { return }
        connection.tasks.continuation = continuing
        model.navigation.taskSheet = nil
        model.openCatalogSession(summary, source: "taskReport")
    }

    @ViewBuilder private func actions(_ turn: RACPTurnRef, summary: RACPSessionSummary?) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: PISpacing.s8)) : AnyLayout(HStackLayout(spacing: PISpacing.s12))
        layout {
            if let summary {
                let resumable = turn.persistent?.canResume == true && index?.turns.contains { $0.persistent?.previousTurnId == turn.id } != true
                let continuing = turn.isFinished && (turn.status != "uncertain" || resumable)
                PIPrimaryButton(title: resumable ? "核对并恢复" : continuing ? "继续修改" : turn.needsDecision ? "处理请求" : "核对会话",
                                isEnabled: !connection.sessionActionInFlight && !saving, identifier: "tasks.continue") {
                    open(summary, continuing: continuing ? turn : nil)
                }
            }
            if turn.canAccept {
                PISecondaryButton(title: accepted ? "撤销确认" : "确认完成", isEnabled: !saving) {
                    let next = !accepted
                    saving = true
                    Task {
                        defer { saving = false }
                        do { try await connection.setAccepted(next, turn: turn, binding: binding) }
                        catch { self.error = "未能保存确认状态，请刷新。" }
                    }
                }
                .accessibilityIdentifier("tasks.accept")
                .accessibilityHint("仅在本机标记，可以撤销")
            }
        }
        .padding(.horizontal, PIMetrics.pageMargin)
        .padding(.vertical, PISpacing.s12)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(PIColor.separator.opacity(0.65))
                .frame(height: PIMetrics.hairline)
        }
    }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private func load() async {
        guard online, connection.supportsTaskReports, let turn = index?.turn(turnID), turn.isFinished else { return }
        error = nil
        do {
            for delay in [0, 1, 2, 4] {
                try await Task.sleep(for: .seconds(delay))
                let updated = try await connection.fetchTaskReport(binding: binding, turn: turn)
                try Task.checkCancellation()
                fetched = updated
                if updated.state != .pending { return }
            }
        } catch {
            if !Task.isCancelled { self.error = "报告未刷新，请核对网络或访问权限。" }
        }
    }
}
