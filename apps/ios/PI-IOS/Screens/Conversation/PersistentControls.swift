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
    let isSubmitting: Bool

    var body: some View {
        // A consumed resume ID must not leak into the next submission. Reflect
        // the running task independently from the next message’s options.
        let running = session.isTurnRunning && session.view.activeTurn?.persistent?.options.enabled == true
        let enabled = session.nextPersistent != nil || running
        return Button {
            PIHaptics.selection()
            session.nextPersistent = enabled ? nil : RACPPersistentOptions()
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
            .piGlassCapsule(
                isInteractive: true,
                tint: enabled ? PIColor.accentSoft : nil,
                fallback: AnyShapeStyle(enabled ? PIColor.accentSoft : PIColor.surface),
                hairline: enabled ? PIColor.accent.opacity(0.28) : PIColor.separator
            )
            .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(PIPressableButtonStyle())
        .accessibilityLabel(running ? "当前任务正在持续执行" : "下一轮持续执行")
        .accessibilityValue(enabled ? "开" : "关")
        .accessibilityIdentifier("composer.persistent")
        .disabled(running || session.isBusy || isSubmitting || !session.isOnline)
    }
}

struct PersistentStatus: View {
    @ObservedObject var session: SessionController
    let isSubmitting: Bool
    @Binding var showingPersistent: Bool
    @Binding var persistentTarget: PersistentEditTarget?
    let answer: (RACPTurnRef) -> Void
    @EnvironmentObject private var connection: ConnectionModel
    @State private var checkpointToResume: RACPTurnRef?

    private var persistentTurn: RACPTurnRef? { connection.tasks.persistentTurn(for: session) }

    private func statusPillAction(_ label: String, prominent: Bool = false, onTintedCard: Bool = false) -> some View {
        Text(label)
            .font(PIFont.metaSmall.weight(.semibold))
            .fixedSize()
            .foregroundStyle(prominent ? PIColor.onAccent : PIColor.accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                prominent ? PIColor.accent : (onTintedCard ? PIColor.surface.opacity(0.92) : PIColor.accentSoft),
                in: Capsule()
            )
            .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
            .contentShape(Rectangle())
    }

    var body: some View {
        if let turn = persistentTurn, let state = turn.persistent, session.openingSessionID == nil {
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
                        statusPillAction(editable ? "编辑" : "查看", onTintedCard: needsInput)
                    }
                    .buttonStyle(PIPressableButtonStyle())
                    .disabled(session.isBusy || isSubmitting)
                    .accessibilityIdentifier("persistent.edit")

                    if session.isTurnRunning {
                        Button { Task { await session.interrupt(pausing: turn.id) } } label: {
                            statusPillAction("暂停", onTintedCard: needsInput)
                        }
                        .buttonStyle(PIPressableButtonStyle())
                        .disabled(!session.canInterrupt)
                        .accessibilityIdentifier("persistent.pause")
                    } else if isResumingThis {
                        Button { session.nextPersistent = nil } label: {
                            statusPillAction("取消恢复", onTintedCard: needsInput)
                        }
                        .buttonStyle(PIPressableButtonStyle())
                    } else {
                        Button {
                            if needsInput { answer(turn) }
                            else { checkpointToResume = turn }
                        } label: {
                            statusPillAction("恢复", prominent: needsInput, onTintedCard: needsInput)
                        }
                        .buttonStyle(PIPressableButtonStyle())
                        .disabled(!session.pendingApprovals.isEmpty || !session.sendAdmission.isAllowed)
                        .accessibilityIdentifier("persistent.resume")
                    }
                }
                .disabled(!session.isOnline || (!session.isTurnRunning && (session.isBusy || isSubmitting)))
                .padding(.horizontal, PISpacing.s12)
                .padding(.vertical, 6)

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
            .piGlassSurface(
                cornerRadius: PIRadius.card,
                tint: needsInput ? PIColor.accentSoft : nil,
                fallback: AnyShapeStyle(PIColor.surface),
                hairline: needsInput ? PIColor.accent.opacity(0.28) : PIColor.separator
            )
            .confirmationDialog(
                "恢复持续任务",
                isPresented: Binding(get: { checkpointToResume != nil }, set: { if !$0 { checkpointToResume = nil } }),
                titleVisibility: .visible,
                presenting: checkpointToResume
            ) { target in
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
                PIStatusPill(text: "已选择检查点，发送后恢复任务", icon: "checkmark.circle.fill", tone: .accent)
                    .padding(.vertical, 2)
            } else {
                Button {
                    PIHaptics.selection()
                    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    showingPersistent = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11, weight: .semibold))
                            .accessibilityHidden(true)
                        Text(options.review == false ? "持续执行 · 配置验收条件" : "持续执行 · 独立验收 · 设置")
                            .font(PIFont.metaSmall.weight(.semibold))
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    .foregroundStyle(PIColor.accent)
                    .padding(.horizontal, PISpacing.s12)
                    .padding(.vertical, 8)
                    .piGlassSurface(
                        cornerRadius: PIRadius.control,
                        isInteractive: true,
                        tint: PIColor.accentSoft,
                        fallback: AnyShapeStyle(PIColor.accentSoft),
                        hairline: PIColor.accent.opacity(0.28)
                    )
                    .contentShape(Rectangle())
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

                Text(state.goal)
                    .font(PIFont.listTitle)
                    .foregroundStyle(PIColor.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                HStack(spacing: PISpacing.s12) {
                    statItem("验收", "\(state.checks) 次")
                    statItem("续跑", "\(state.continuations) 次")
                    statItem("重规划", "\(state.replans) 次")
                    if let level = state.thinkingLevel {
                        statItem("思考", level)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, PISpacing.s12)
                .padding(.vertical, 8)
                .background(PIColor.surface2, in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous))

                if state.stalled > 0 {
                    PIInlineMessage(kind: .warning, text: "连续 \(state.stalled) 次无进展")
                }

                if state.phase != "completed" && !state.detail.isEmpty {
                    Text(state.detail)
                        .font(PIFont.caption)
                        .foregroundStyle(PIColor.text2)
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

    private func statItem(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(PIColor.text3)
            Text(value)
                .font(PIFont.metaSmall.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(PIColor.text)
        }
    }

    @ViewBuilder
    private func steps(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            DisclosureGroup("\(title) · \(items.count)") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items.indices, id: \.self) { index in
                        Text(items[index])
                            .font(PIFont.caption)
                            .foregroundStyle(PIColor.text)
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
