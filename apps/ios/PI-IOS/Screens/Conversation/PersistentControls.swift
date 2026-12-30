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

    var pillTone: PIPillTone {
        switch phase {
        case "completed": return .success
        case "budget_exhausted", "blocked", "uncertain", "paused", "stopped": return .warning
        default: return .accent
        }
    }
}

struct PersistentToggle: View {
    @ObservedObject var session: SessionController
    let model: AppModel
    let isSubmitting: Bool

    var body: some View {
        let enabled = session.nextPersistent != nil
        return Button {
            PIHaptics.selection()
            if enabled {
                session.nextPersistent = nil
            } else {
                let defaults = model.resolvedPersistentDefaults(for: session)
                session.nextPersistent = defaults.options
                session.nextTurnBudget = defaults.budget
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "infinity")
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityHidden(true)
                if enabled {
                    Text(session.nextPersistent?.resumeTurnId == nil ? "持续" : "恢复")
                        .font(PIFont.metaSmall.weight(.semibold))
                }
            }
            .foregroundStyle(enabled ? PIColor.accent : PIColor.text2)
            .padding(.horizontal, enabled ? 10 : 9)
            .padding(.vertical, 6)
            .piGlassCapsule(isInteractive: true, accented: enabled)
            .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(PIPressableButtonStyle())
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
    let answer: (RACPTurnRef) -> Void
    let persistentTurn: RACPTurnRef?
    @EnvironmentObject private var connection: ConnectionModel
    @State private var checkpointToResume: RACPTurnRef?

    private func statusAction(_ label: String) -> some View {
        Text(label).piCaptionStrong(PIColor.accent)
            .fixedSize()
            .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
            .contentShape(Rectangle())
    }

    var body: some View {
        if let turn = persistentTurn, let state = turn.persistent {
            let needsInput = state.phase == "needs_input"
            let showsInputPrompt = needsInput && !session.isTurnRunning && session.nextPersistent?.resumeTurnId == nil
            let showsDetail = !needsInput && !state.detail.isEmpty
            let isResumingThis = session.nextPersistent?.resumeTurnId == turn.id

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: PISpacing.s8) {
                    PIStatusPill(text: state.phaseLabel, icon: "infinity", tone: state.pillTone)
                        .layoutPriority(1)
                    if let progress = turn.progress {
                        Text("\(progress.requests) 次 · \(PIFormat.compactTokens(progress.tokens.total)) Token")
                            .font(PIFont.metaSmall)
                            .monospacedDigit()
                            .lineLimit(1)
                            .foregroundStyle(PIColor.text2)
                    }
                    Spacer(minLength: 0)
                    let editable = connection.info?.supports(.persistentEditing) == true
                        && session.view.summary?.readOnlyReason == nil
                    Button { persistentTarget = PersistentEditTarget(turn) } label: {
                        statusAction(editable ? "编辑" : "查看")
                    }
                    .buttonStyle(PIPressableButtonStyle())
                    .disabled(session.isBusy || isSubmitting)
                    .accessibilityIdentifier("persistent.edit")

                    if session.isTurnRunning {
                        Button { Task { await session.interrupt(pausing: turn.id) } } label: {
                            statusAction("暂停")
                        }
                        .buttonStyle(PIPressableButtonStyle())
                        .disabled(!session.canInterrupt)
                        .accessibilityIdentifier("persistent.pause")
                    } else if isResumingThis {
                        Button { session.nextPersistent = nil } label: {
                            statusAction("取消恢复")
                        }
                        .buttonStyle(PIPressableButtonStyle())
                    } else {
                        Button {
                            if needsInput { answer(turn) }
                            else { checkpointToResume = turn }
                        } label: {
                            statusAction("恢复")
                        }
                        .buttonStyle(PIPressableButtonStyle())
                        .disabled(!session.pendingApprovals.isEmpty || !session.sendAdmission.isAllowed)
                        .accessibilityIdentifier("persistent.resume")
                    }
                }
                .disabled(!session.isOnline || (!session.isTurnRunning && (session.isBusy || isSubmitting)))
                .padding(.horizontal, PISpacing.s12)
                .padding(.vertical, PISpacing.s4)

                if showsInputPrompt {
                    PIRowDivider(leadingInset: PISpacing.s12, trailingInset: PISpacing.s12)
                    Button { answer(turn) } label: {
                        HStack(spacing: PISpacing.s8) {
                            Text(state.detail)
                                .font(PIFont.caption)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .foregroundStyle(PIColor.text)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(PIColor.accent)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, PISpacing.s12)
                        .padding(.vertical, 8)
                        .frame(minHeight: PIMetrics.minHitTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!session.sendAdmission.isAllowed || session.isBusy || isSubmitting || !session.pendingApprovals.isEmpty)
                    .accessibilityLabel("查看问题并补充信息")
                    .accessibilityIdentifier("persistent.showInput")
                } else if showsDetail {
                    PIRowDivider(leadingInset: PISpacing.s12, trailingInset: PISpacing.s12)
                    Text(state.detail)
                        .font(PIFont.caption)
                        .lineLimit(2)
                        .foregroundStyle(PIColor.text2)
                        .textSelection(.enabled)
                        .padding(.horizontal, PISpacing.s12)
                        .padding(.vertical, 8)
                }
            }
            .accessibilityElement(children: .contain)
            .piContentSurface()
            .confirmationDialog(
                "恢复持续任务",
                isPresented: Binding(get: { checkpointToResume != nil }, set: { if !$0 { checkpointToResume = nil } }),
                titleVisibility: .visible,
                presenting: checkpointToResume
            ) { target in
                Button("已核对，准备恢复") {
                    guard !session.isTurnRunning, target.id == connection.tasks.persistentTurn(for: session)?.id, session.isOnline, !session.isBusy else { return }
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
                PIStatusPill(text: "已选择检查点，发送后恢复任务", icon: "checkmark.circle.fill", tone: .accent)
                    .padding(.vertical, 2)
            } else {
                Button {
                    PIHaptics.selection()
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    showingPersistent = true
                } label: {
                    ComposerSettingLabel(
                        title: options.review == false ? "持续执行 · 配置验收条件" : "持续执行 · 独立验收",
                        icon: "slider.horizontal.3"
                    )
                }
                .buttonStyle(PIPressableButtonStyle())
                .accessibilityIdentifier("persistent.options")
                .disabled(isSubmitting || session.isBusy)
            }
        }
    }
}

struct PersistentDetails: View {
    let state: RACPPersistentState
    let budget: RACPTurnBudget?

    private var verificationInfo: (text: String, tone: PIPillTone) {
        switch state.verification {
        case "reviewed": return ("已通过模型审查", .success)
        case "checked": return ("已通过文本检查", .success)
        default: return ("尚未验证", .neutral)
        }
    }

    var body: some View {
        let verification = verificationInfo
        PICard(contentPadding: PISpacing.s16) {
            VStack(alignment: .leading, spacing: PISpacing.s12) {
                HStack(spacing: PISpacing.s8) {
                    PIStatusPill(text: "持续执行 · \(state.phaseLabel)", icon: "infinity", tone: state.pillTone)
                    Spacer(minLength: 0)
                    PIStatusPill(text: verification.text, tone: verification.tone)
                }

                Text(state.goal).piRowTitle()
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                Text(metrics).piCaption().monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)

                if state.stalled > 0 {
                    PIInlineMessage(kind: .warning, text: "连续 \(state.stalled) 次无进展")
                }

                if state.phase != "completed" && !state.detail.isEmpty && state.detail != state.goal {
                    Text(state.detail).piCaption()
                        .textSelection(.enabled)
                }

                PIRowDivider(leadingInset: 0, trailingInset: 0)

                DisclosureGroup("查看原始内容") {
                    PersistentConfigurationSummary(value: state.originalConfiguration(budget: budget))
                        .padding(.top, PISpacing.s8)
                }
                .font(PIFont.captionStrong)

                DisclosureGroup("当前要求与配置") {
                    PersistentConfigurationSummary(value: state.configuration(budget: budget))
                        .padding(.top, PISpacing.s8)
                }
                .font(PIFont.captionStrong)

                steps("补充要求", state.constraints)
                steps("验收条件", state.criteria)
                steps("必须包含", state.options.requiredText ?? [])
                steps("已完成", state.completed)
                steps("待处理", state.remaining)
                steps("未成功的尝试", state.failedApproaches)
                steps("执行记录", state.evidence)
            }
        }
    }

    private var metrics: String {
        var values = ["验收 \(state.checks) 次", "续跑 \(state.continuations) 次", "重规划 \(state.replans) 次"]
        if let level = state.thinkingLevel { values.append("思考 \(level)") }
        return values.joined(separator: " · ")
    }

    @ViewBuilder
    private func steps(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            DisclosureGroup("\(title) · \(items.count)") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items.indices, id: \.self) { index in
                        Text(items[index]).piCaption(PIColor.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
                .padding(.top, PISpacing.s4)
            }
            .font(PIFont.captionStrong)
        }
    }
}
