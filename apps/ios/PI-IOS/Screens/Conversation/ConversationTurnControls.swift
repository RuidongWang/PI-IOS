import SwiftUI
import PIiOSCore
import PIiOSNet

private struct BranchConversationKey: EnvironmentKey {
    static let defaultValue: (@MainActor (String) -> Void)? = nil
}

extension EnvironmentValues {
    var branchConversation: (@MainActor (String) -> Void)? {
        get { self[BranchConversationKey.self] }
        set { self[BranchConversationKey.self] = newValue }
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

    var branchAction: (@MainActor (String) -> Void)? {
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
                    Button("创建分支") { branchAction(entryID) }
                        .font(PIFont.metaSmall.weight(.semibold))
                        .foregroundStyle(PIColor.accent)
                }
                Button { connection.tasks.continuation = nil } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(PIColor.text3)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("取消关联")
            }
            .padding(.horizontal, PISpacing.s12)
            .padding(.vertical, 6)
            .piGlassSurface(
                cornerRadius: PIRadius.control,
                fallback: AnyShapeStyle(PIColor.surface),
                hairline: PIColor.separator
            )
        }
        if let budget = session.nextTurnBudget {
            Button {
                PIHaptics.selection()
                showingBudget = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "gauge.with.dots.needle.50percent")
                        .font(.system(size: 11, weight: .semibold))
                        .accessibilityHidden(true)
                    Text("预算 · " + budget.label(persistent: session.nextPersistent != nil))
                        .font(PIFont.metaSmall.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .accessibilityHidden(true)
                }
                .foregroundStyle(PIColor.accent)
                .padding(.horizontal, PISpacing.s12)
                .padding(.vertical, 7)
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
                    .piGlassCapsule(
                        isInteractive: true,
                        tint: PIColor.accentSoft,
                        fallback: AnyShapeStyle(PIColor.accentSoft),
                        hairline: PIColor.accent.opacity(0.24)
                    )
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
    @ObservedObject var session: SessionController
    @EnvironmentObject private var connection: ConnectionModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            WorkspacePage(spacing: PISpacing.s16) {
                if let turn = session.isTurnRunning ? session.view.activeTurn : session.view.lastTurn, let progress = turn.progress {
                    PICard(contentPadding: PISpacing.s16) {
                        VStack(alignment: .leading, spacing: PISpacing.s8) {
                            PIStatusPill(
                                text: session.isTurnRunning ? "本轮用量" : "最近一轮用量",
                                icon: "bolt.fill",
                                tone: session.isTurnRunning ? .accent : .neutral
                            )
                            Text(progress.reportedTokens)
                                .font(PIFont.hero.monospacedDigit())
                                .foregroundStyle(PIColor.text)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("本轮总计")
                                .accessibilityValue(progress.reportedTokens)
                                .accessibilityIdentifier("usage.turnTotal")
                            Text("模型请求 \(progress.requests.formatted()) 次")
                                .font(PIFont.caption)
                                .monospacedDigit()
                                .foregroundStyle(PIColor.text2)
                        }
                    }

                    if progress.tokens.total > 0 || turn.budget != nil {
                        PIGroup("明细") {
                            if progress.tokens.total > 0 {
                                WorkspaceKeyValueRow(title: "输入", value: progress.tokens.input.formatted(), showsDivider: true)
                                WorkspaceKeyValueRow(title: "输出", value: progress.tokens.output.formatted(), showsDivider: true)
                                WorkspaceKeyValueRow(title: "缓存读取", value: progress.tokens.cacheRead.formatted(), showsDivider: true)
                                WorkspaceKeyValueRow(title: "缓存写入", value: progress.tokens.cacheWrite.formatted(), showsDivider: turn.budget != nil)
                            }
                            if let budget = turn.budget {
                                WorkspaceKeyValueRow(title: "执行预算", value: budget.label(persistent: turn.persistent != nil), showsDivider: false)
                            }
                        }
                    }

                    if progress.sessionTokens != nil || progress.context != nil {
                        VStack(alignment: .leading, spacing: PISpacing.s8) {
                            PIGroup("会话与上下文") {
                                if let total = progress.sessionTokens {
                                    WorkspaceKeyValueRow(title: "会话累计", value: "\(total.formatted()) Token", showsDivider: progress.context != nil)
                                }
                                if let context = progress.context {
                                    if let tokens = context.tokens, let fraction = context.fraction {
                                        VStack(alignment: .leading, spacing: PISpacing.s8) {
                                            HStack {
                                                Text("上下文估算")
                                                    .font(PIFont.body)
                                                    .foregroundStyle(PIColor.text2)
                                                Spacer()
                                                Text("\(tokens.formatted()) / \(context.contextWindow.formatted())")
                                                    .font(PIFont.body.monospacedDigit())
                                                    .foregroundStyle(PIColor.text)
                                            }
                                            GeometryReader { proxy in
                                                ZStack(alignment: .leading) {
                                                    Capsule().fill(PIColor.surface3)
                                                    Capsule()
                                                        .fill(fraction >= 0.85 ? PIColor.warning : PIColor.accent)
                                                        .frame(width: max(6, proxy.size.width * min(1, max(0, fraction))))
                                                }
                                            }
                                            .frame(height: 5)
                                        }
                                        .padding(.horizontal, PISpacing.s16)
                                        .padding(.vertical, PISpacing.s12)
                                    } else {
                                        WorkspaceKeyValueRow(title: "上下文估算", value: "等待下一次模型回复", showsDivider: false)
                                    }
                                }
                            }
                            WorkspaceFieldNote(text: "用量以模型返回的数据为准，未上报的 Token 不计入统计。上下文占用不等于累计用量。")
                        }
                    }
                } else {
                    PIEmptyState(title: "暂无任务用量", icon: "chart.bar")
                        .padding(.top, PISpacing.s24)
                }
                if let hostID = connection.currentHostID {
                    PIGroup {
                        NavigationLink {
                            TokenActivityScreen(hostID: hostID)
                        } label: {
                            PIListRow(
                                title: "Token 活动",
                                subtitle: "用量趋势与每日热力图",
                                icon: "chart.bar.xaxis",
                                iconTint: PIColor.accent,
                                showsChevron: true,
                                showsDivider: false
                            )
                        }
                        .buttonStyle(PIPressableButtonStyle())
                        .accessibilityIdentifier("usage.activity")
                    }
                }
            }
            .navigationTitle("任务用量")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
        }
        .onChange(of: session.attachmentSelectionGeneration) { _, _ in dismiss() }
    }
}

struct TurnBudgetSheet: View {
    @ObservedObject var session: SessionController
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var connection: ConnectionModel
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
            ScrollView {
                VStack(alignment: .leading, spacing: PISpacing.s24) {
                    TurnBudgetFields(draft: $draft, persistent: persistent, allowsUnlimited: allowsUnlimited)
                    if session.nextTurnBudget != nil {
                        PIGroup {
                            PIDangerRow(title: persistent ? "恢复服务器默认预算" : "移除预算", showsDivider: false) {
                                save(nil)
                            }
                        }
                    }
                }
                .padding(.horizontal, PIMetrics.pageMargin)
                .padding(.top, PISpacing.s12)
                .padding(.bottom, PISpacing.s32)
            }
            .scrollDismissesKeyboard(.interactively)
            .piDismissKeyboardOnTap()
            .piPageBackground()
            .navigationTitle("下次发送预算")
            .navigationBarTitleDisplayMode(.inline)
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
