import SwiftUI
import PIiOSCore

private struct BranchConversationKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (String) -> Void)? = nil
}

extension EnvironmentValues {
    var branchConversation: (@MainActor @Sendable (String) -> Void)? {
        get { self[BranchConversationKey.self] }
        set { self[BranchConversationKey.self] = newValue }
    }
}

/// 输入栏上方的设置入口。仅采用文字和图标，主发送控件保留强调色实底。
struct ComposerSettingLabel: View {
    let title: String
    let icon: String

    var body: some View {
        HStack(spacing: PISpacing.s8) {
            Image(systemName: icon).accessibilityHidden(true)
            Text(title).lineLimit(2).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .accessibilityHidden(true)
        }
        .font(PIFont.captionStrong)
        .foregroundStyle(PIColor.accent)
        .padding(.horizontal, PISpacing.s12)
        .padding(.vertical, PISpacing.s4)
        .frame(minHeight: PIMetrics.minHitTarget)
        .contentShape(Rectangle())
    }
}

extension ConversationScreen {
    func supports(_ capability: RACPServerCapability) -> Bool {
        connection.info?.supports(capability) == true
    }

    var displayedTurn: RACPTurnRef? {
        session.isTurnRunning ? session.view.activeTurn : session.view.lastTurn
    }

    var compactionConfirmation: Binding<Bool> {
        Binding(get: { compactionIntent != nil }, set: { if !$0 { compactionIntent = nil } })
    }

    var branchAction: (@MainActor @Sendable (String) -> Void)? {
        guard supports(.sessionBranches), session.isOnline, session.openingSessionID == nil,
              session.view.summary?.readOnlyReason == nil, let hostID = currentHost?.id,
              connection.currentCatalogHostID == hostID else { return nil }
        let selection = session.attachmentSelectionGeneration
        return { entryID in
            guard session.attachmentSelectionGeneration == selection, !isSubmitting, !session.isBusy,
                  let intent = session.makeSendIntent(), connection.beginSessionAction() else { return }
            let generation = connection.currentConnectionGeneration
            Task { @MainActor in
                defer { connection.endSessionAction() }
                guard let child = await session.branch(from: entryID, expected: intent),
                      currentHost?.id == hostID, connection.currentCatalogHostID == hostID,
                      generation == connection.currentConnectionGeneration else { return }
                model.recordCreatedSession(hostID: hostID, sessionID: child.id, projectID: child.projectId, title: child.title)
                if !connection.sessions.contains(where: { $0.id == child.id }) { connection.sessions.insert(child, at: 0) }
                if let projectID = child.projectId { model.rememberProject(projectID) }
                model.rememberSession(child.id)
                session.prepareToOpen(sessionId: child.id)
                await session.attach(sessionId: child.id, source: "branch")
            }
        }
    }

    @ViewBuilder var referenceAndBudgetBar: some View {
        if let source = connection.tasks.continuation, source.sessionId == session.attachedSessionId, session.openingSessionID == nil {
            HStack(spacing: PISpacing.s8) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(PIColor.accent)
                    .accessibilityHidden(true)
                Text(source.persistent?.canResume == true ? "已关联原任务" : "继续修改 · 接在最新消息后")
                    .font(PIFont.metaSmall.weight(.medium))
                    .foregroundStyle(PIColor.text2)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let branchAction, let entryID = session.view.items.last(where: { $0.turnId == source.id && $0.branchEntryID != nil })?.branchEntryID {
                    Button {
                        branchAction(entryID)
                    } label: {
                        Text("创建分支")
                            .font(PIFont.metaSmall.weight(.semibold))
                            .foregroundStyle(PIColor.accent)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, PISpacing.s8)
                            .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Button { connection.tasks.continuation = nil } label: {
                    Image(systemName: "xmark")
                        .font(PIFont.captionStrong)
                        .foregroundStyle(PIColor.text3)
                        .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消关联")
            }
            .padding(.leading, PISpacing.s12)
            .piContentSurface(cornerRadius: PIRadius.control)
        }
        if let budget = session.nextTurnBudget {
            Button {
                PIHaptics.selection()
                showingBudget = true
            } label: {
                ComposerSettingLabel(
                    title: "预算 · " + budget.label(persistent: session.nextPersistent != nil),
                    icon: "gauge.with.dots.needle.50percent"
                )
            }
            .buttonStyle(PIPressableButtonStyle())
            .disabled(isSubmitting || session.isBusy)
            .accessibilityIdentifier("composer.pendingBudget")
        }
        if supportsProjectFiles, let target = fileTarget, let mention = target.mention {
            ProjectFileSuggestions(session: session, target: target, query: mention.query) { path in
                openFilePicker(path: path)
            }
        }
    }

    @ViewBuilder var latestReportLink: some View {
        if let turn = displayedTurn, turn.isFinished, let index = connection.tasks.index,
           index.binding.hostID == currentHost?.id, index.turn(turn.id)?.sessionId == session.attachedSessionId {
            Button {
                model.navigation.taskSheet = TaskSheet(hostID: index.binding.hostID, binding: index.binding, turnID: turn.id)
            } label: {
                Label("查看本轮报告", systemImage: "doc.text")
                    .font(PIFont.captionStrong)
                    .foregroundStyle(PIColor.accent)
                    .padding(.horizontal, PISpacing.s12)
                    .padding(.vertical, 8)
                    .piGlassCapsule(isInteractive: true, accented: true)
                    .frame(minHeight: PIMetrics.minHitTarget, alignment: .leading)
            }
            .buttonStyle(PIPressableButtonStyle())
            .accessibilityIdentifier("conversation.report")
        }
    }
}

private extension RACPTurnBudget {
    func label(persistent: Bool) -> String {
        let seconds = maxSeconds ?? (persistent ? 7200 : nil)
        let tokens = maxTokens ?? (persistent ? 1_000_000 : nil)
        let requests = maxRequests ?? (persistent ? (seconds == 0 && tokens == 0 ? 0 : 100) : nil)
        return [seconds.map { $0 == 0 ? "时间不限" : $0 % 3600 == 0 ? "\($0 / 3600) 小时" : "\($0) 秒" },
                tokens.map { $0 == 0 ? "Token 不限" : "\(PIFormat.compactTokens($0)) Token" },
                requests.map { $0 == 0 ? "请求不限" : "\($0) 次请求" }].compactMap { $0 }.joined(separator: " · ")
    }
}

struct TurnUsageSheet: View {
    let session: SessionController
    @Environment(ConnectionModel.self) private var connection
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            PIPage {
                if let turn = session.isTurnRunning ? session.view.activeTurn : session.view.lastTurn, let progress = turn.progress {
                    VStack(alignment: .leading, spacing: PISpacing.s4) {
                        Text(session.isTurnRunning ? "本轮用量" : "最近一轮用量").piCaptionStrong()
                        let primaryTotal = progress.tokens.total > 0 ? "\(progress.tokens.total.formatted()) Token" : "未上报"
                        HStack(alignment: .firstTextBaseline, spacing: PISpacing.s8) {
                            Text(primaryTotal)
                                .font(PIFont.hero.monospacedDigit())
                                .foregroundStyle(PIColor.text)
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                            if progress.tokens.total > 0 && progress.missingUsage == true {
                                PIStatusPill(text: "部分统计", tone: .neutral)
                            }
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("本轮总计")
                        .accessibilityValue(progress.reportedTokens)
                        .accessibilityIdentifier("usage.turnTotal")
                        Text("模型请求 \(progress.requests.formatted()) 次").piCaption().monospacedDigit()
                    }
                    .padding(.horizontal, PISpacing.s8)

                    if progress.tokens.total > 0 || turn.budget != nil {
                        PIGroup("明细") {
                            if progress.tokens.total > 0 {
                                PIKeyValueRow(title: "输入", value: progress.tokens.input.formatted(), showsDivider: true)
                                PIKeyValueRow(title: "输出", value: progress.tokens.output.formatted(), showsDivider: true)
                                PIKeyValueRow(title: "缓存读取", value: progress.tokens.cacheRead.formatted(), showsDivider: true)
                                PIKeyValueRow(title: "缓存写入", value: progress.tokens.cacheWrite.formatted(), showsDivider: turn.budget != nil)
                            }
                            if let budget = turn.budget {
                                PIKeyValueRow(title: "执行预算", value: budget.label(persistent: turn.persistent != nil), showsDivider: false)
                            }
                        }
                    }

                    if progress.sessionTokens != nil || progress.context != nil {
                        VStack(alignment: .leading, spacing: PISpacing.s8) {
                            PIGroup("会话与上下文") {
                                if let total = progress.sessionTokens {
                                    PIKeyValueRow(title: "会话累计", value: "\(total.formatted()) Token", showsDivider: progress.context != nil)
                                }
                                if let context = progress.context {
                                    if let tokens = context.tokens, let fraction = context.fraction {
                                        let ratioText = "\(tokens.formatted()) / \(context.contextWindow.formatted())"
                                        VStack(alignment: .leading, spacing: PISpacing.s8) {
                                            ViewThatFits(in: .horizontal) {
                                                HStack {
                                                    Text("上下文估算").piBody(PIColor.text2)
                                                        .lineLimit(1)
                                                        .fixedSize(horizontal: true, vertical: false)
                                                    Spacer(minLength: PISpacing.s8)
                                                    Text(ratioText)
                                                        .font(PIFont.body.monospacedDigit())
                                                        .foregroundStyle(PIColor.text)
                                                        .lineLimit(1)
                                                        .fixedSize(horizontal: true, vertical: false)
                                                }
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text("上下文估算").piCaption(PIColor.text2)
                                                    Text(ratioText)
                                                        .font(PIFont.body.monospacedDigit())
                                                        .foregroundStyle(PIColor.text)
                                                }
                                            }
                                            ProgressView(value: min(1, max(0, fraction)))
                                                .tint(fraction >= 0.85 ? PIColor.warning : PIColor.accent)
                                                .accessibilityLabel("上下文占用")
                                        }
                                        .piRowInsets()
                                    } else {
                                        PIKeyValueRow(title: "上下文估算", value: "等待下一次模型回复", showsDivider: false)
                                    }
                                }
                            }
                            PIInlineMessage(
                                kind: .info,
                                text: "用量以模型返回的数据为准，未上报的 Token 不计入统计。上下文占用不等于累计用量。"
                            )
                        }
                    }
                } else {
                    PIEmptyState(title: "暂无任务用量", icon: "chart.bar")
                        .padding(.top, PISpacing.s24)
                }
                if let hostID = connection.currentHostID {
                    TokenActivityLink(hostID: hostID, identifier: "usage.activity")
                }
            }
            .piDetailNavBar("任务用量")
            .toolbar { Button("完成") { dismiss() } }
        }
        .onChange(of: session.attachmentSelectionGeneration) { _, _ in dismiss() }
    }
}

struct TurnBudgetSheet: View {
    let session: SessionController
    @Environment(\.dismiss) private var dismiss
    @Environment(ConnectionModel.self) private var connection
    @State private var draft: TurnBudgetDraft
    private let selection: Int

    init(session: SessionController) {
        self.session = session
        selection = session.attachmentSelectionGeneration
        _draft = State(initialValue: TurnBudgetDraft(session.nextTurnBudget))
    }

    private var persistent: Bool { session.nextPersistent != nil }
    private var budget: RACPTurnBudget? { draft.budget(persistent: persistent) }
    private var allowsUnlimited: Bool { connection.info?.supports(.persistentUnlimitedBudget) == true }

    var body: some View {
        NavigationStack {
            PIPage {
                TurnBudgetFields(draft: $draft, persistent: persistent, allowsUnlimited: allowsUnlimited)
                if session.nextTurnBudget != nil {
                    PIGroup {
                        PIDangerRow(title: persistent ? "恢复服务器默认预算" : "移除预算", showsDivider: false) {
                            save(nil)
                        }
                    }
                }
            }
            .piDetailNavBar("下次发送预算")
            .piKeyboardDoneToolbar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") { save(budget) }
                        .disabled(session.isBusy || budget?.isValid(persistent: persistent) == false ||
                                  (budget == nil && session.nextTurnBudget == nil) ||
                                  (budget?.hasUnlimitedLimit == true && !allowsUnlimited))
                }
            }
        }
        .onChange(of: session.attachmentSelectionGeneration) { _, _ in dismiss() }
    }

    private func save(_ value: RACPTurnBudget?) {
        if selection == session.attachmentSelectionGeneration && session.isOnline { session.nextTurnBudget = value }
        dismiss()
    }
}
