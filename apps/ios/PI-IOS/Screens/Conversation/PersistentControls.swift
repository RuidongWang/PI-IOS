import SwiftUI
import PIiOSCore

extension RACPPersistentState {
    var phaseLabel: String {
        switch phase {
        case "planning": "正在规划"
        case "reviewing": "正在验收"
        case "replanning": "正在调整计划"
        case "sleeping": "休眠中"
        case "waiting_event": "等待事件"
        case "needs_input": "等待补充信息"
        case "paused": "已暂停"
        case "blocked": "暂时无法继续"
        case "budget_exhausted": "预算已用完"
        case "uncertain": "结果待核对"
        case "completed": "已完成"
        case "stopped": "已中止"
        default: "持续执行中"
        }
    }

    var detail: String {
        if let wakeAt, let date = RACPTurnRef.timestamp(wakeAt) {
            let time = date.formatted(.dateTime.month().day().hour().minute().second())
            return event.map { "等待 \($0) · \(time) 超时" } ?? "\(time) 唤醒"
        }
        return nextAction.isEmpty ? remaining.first ?? goal : nextAction
    }
}

struct PersistentToggle: View {
    @ObservedObject var session: SessionController
    let isSubmitting: Bool

    var body: some View {
        let enabled = session.nextPersistent != nil
        return Button {
            PIHaptics.selection()
            session.nextPersistent = enabled ? nil : RACPPersistentOptions()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "infinity").font(.system(size: 15, weight: .semibold))
                if enabled { Text(session.nextPersistent?.resumeTurnId == nil ? "持续" : "恢复").font(PIFont.metaSmall) }
            }
            .foregroundStyle(enabled ? PIColor.accent : PIColor.text2)
            .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("下一轮持续执行")
        .accessibilityValue(enabled ? "开" : "关")
        .accessibilityIdentifier("composer.persistent")
        .disabled(session.isBusy || isSubmitting || !session.isOnline)
    }

}

struct PersistentStatus: View {
    @ObservedObject var session: SessionController
    let isSubmitting: Bool
    @Binding var showingPersistent: Bool
    @Binding var persistentTarget: PersistentEditTarget?
    @EnvironmentObject private var connection: ConnectionModel
    @State private var checkpointToResume: RACPTurnRef?

    private var persistentTurn: RACPTurnRef? { connection.tasks.persistentTurn(for: session) }

    var body: some View {
        if let turn = persistentTurn, let state = turn.persistent, session.openingSessionID == nil {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Label(state.phaseLabel, systemImage: "infinity").foregroundStyle(PIColor.accent)
                    if let progress = turn.progress {
                        Text("\(progress.requests) 次 · \(PIFormat.compactTokens(progress.tokens.total)) Token")
                            .monospacedDigit().lineLimit(1).foregroundStyle(PIColor.text2)
                    }
                    Spacer(minLength: 0)
                    let editable = connection.info?.supports(.persistentEditing) == true
                        && session.view.summary?.readOnlyReason == nil
                    Button(editable ? "编辑" : "查看") { persistentTarget = PersistentEditTarget(turn) }
                        .disabled(session.isBusy || isSubmitting)
                        .accessibilityIdentifier("persistent.edit")
                    if session.isTurnRunning {
                        Button("暂停") { Task { await session.interrupt(pausing: turn.id) } }
                            .disabled(!session.canInterrupt)
                            .accessibilityIdentifier("persistent.pause")
                    } else if session.nextPersistent?.resumeTurnId == turn.id {
                        Button("取消恢复") { session.nextPersistent = nil }
                    } else {
                        Button("恢复") { checkpointToResume = turn }
                            .accessibilityIdentifier("persistent.resume")
                    }
                }
                .disabled(!session.isOnline || (!session.isTurnRunning && (session.isBusy || isSubmitting)))
                Text(state.detail).lineLimit(2).foregroundStyle(PIColor.text).textSelection(.enabled)
            }
            .font(PIFont.meta).padding(10)
            .background(PIColor.surface2, in: RoundedRectangle(cornerRadius: 12))
            .confirmationDialog("恢复持续任务", isPresented: Binding(get: { checkpointToResume != nil },
                set: { if !$0 { checkpointToResume = nil } }), titleVisibility: .visible, presenting: checkpointToResume) { target in
                Button("已核对，准备恢复") {
                    guard !session.isTurnRunning, target.id == persistentTurn?.id, session.isOnline, !session.isBusy else { return }
                    session.nextPersistent = .resume(confirmedTurnID: target.id)
                    if session.trimmedDraft.isEmpty && target.persistent?.phase != "needs_input" {
                        session.draftText = "请先核对已有结果，再继续未完成的工作。"
                    }
                }
                Button("取消", role: .cancel) {}
            } message: { target in
                Text("请先核对会话和文件，已执行的操作不会撤回。恢复后使用本轮预算和当前模型凭据。补充信息后点发送继续。\n\n\(target.persistent?.goal ?? "")")
            }
        }
        if let options = session.nextPersistent {
            if options.resumeTurnId != nil {
                Text("已选择检查点，发送后恢复任务").font(PIFont.meta).foregroundStyle(PIColor.accent)
            } else {
                Button {
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    showingPersistent = true
                } label: {
                    Label(options.review == false ? "持续执行 · 配置验收条件" : "持续执行 · 独立验收 · 设置", systemImage: "slider.horizontal.3")
                        .font(PIFont.meta).foregroundStyle(PIColor.accent).frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityIdentifier("persistent.options")
                .disabled(isSubmitting || session.isBusy)
            }
        }
    }
}

struct PersistentDetails: View {
    let state: RACPPersistentState
    let budget: RACPTurnBudget?
    var body: some View {
        PICard {
            Label("持续执行 · " + state.phaseLabel, systemImage: "infinity").font(PIFont.body.weight(.semibold))
            Text(state.goal).font(PIFont.body).textSelection(.enabled)
            DisclosureGroup("查看原始内容") {
                PersistentConfigurationSummary(value: state.originalConfiguration(budget: budget))
            }
            DisclosureGroup("当前要求与配置") {
                PersistentConfigurationSummary(value: state.configuration(budget: budget))
            }
            Text("验收 \(state.checks) 次 · 续跑 \(state.continuations) 次 · 重新规划 \(state.replans) 次")
            Text(state.verification == "reviewed" ? "已通过模型审查" : state.verification == "checked" ? "已通过文本检查" : "尚未验证")
            if state.stalled > 0 { Text("连续 \(state.stalled) 次无进展") }
            if let level = state.thinkingLevel { Text("思考档位 · " + level) }
            if state.phase != "completed" { Text(state.detail).textSelection(.enabled) }
            steps("补充要求", state.constraints)
            steps("验收条件", state.criteria)
            steps("必须包含", state.options.requiredText ?? [])
            steps("已完成", state.completed)
            steps("待处理", state.remaining)
            steps("未成功的尝试", state.failedApproaches)
            steps("执行记录", state.evidence)
        }
        .font(PIFont.caption)
    }

    @ViewBuilder private func steps(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            DisclosureGroup(title) {
                ForEach(items.indices, id: \.self) { index in
                    Text(items[index]).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
            }
        }
    }
}
