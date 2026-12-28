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
            HStack {
                Text(source.persistent?.canResume == true ? "已关联原任务" : "继续修改 · 接在最新消息后")
                    .font(PIFont.caption).foregroundStyle(PIColor.text2)
                if let branchAction, let entryID = session.view.items.last(where: { $0.turnId == source.id && $0.branchEntryID != nil })?.branchEntryID {
                    Button("创建分支") { branchAction(entryID) }
                }
                Button { connection.tasks.continuation = nil } label: { Image(systemName: "xmark.circle") }.accessibilityLabel("取消关联")
            }
        }
        if let budget = session.nextTurnBudget {
            Button { showingBudget = true } label: {
                Label("预算 · " + budget.label(persistent: session.nextPersistent != nil), systemImage: "gauge.with.dots.needle.50percent")
                    .font(PIFont.meta).foregroundStyle(PIColor.accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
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
            List {
                if let turn = session.isTurnRunning ? session.view.activeTurn : session.view.lastTurn, let progress = turn.progress {
                    Section(session.isTurnRunning ? "本轮用量" : "最近一轮用量") {
                        LabeledContent("模型请求", value: progress.requests.formatted())
                        if progress.tokens.total > 0 {
                            LabeledContent("输入", value: progress.tokens.input.formatted())
                            LabeledContent("输出", value: progress.tokens.output.formatted())
                            LabeledContent("缓存读取", value: progress.tokens.cacheRead.formatted())
                            LabeledContent("缓存写入", value: progress.tokens.cacheWrite.formatted())
                        }
                        LabeledContent("总计", value: progress.reportedTokens)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("本轮总计")
                            .accessibilityValue(progress.reportedTokens)
                            .accessibilityIdentifier("usage.turnTotal")
                        if let budget = turn.budget { LabeledContent("执行预算", value: budget.label(persistent: turn.persistent != nil)) }
                    }
                    Section {
                        if let total = progress.sessionTokens {
                            LabeledContent("会话累计", value: "\(total.formatted()) Token")
                        }
                        if let context = progress.context {
                            if let tokens = context.tokens, let fraction = context.fraction {
                                LabeledContent("上下文估算", value: "\(tokens.formatted()) / \(context.contextWindow.formatted())")
                                ProgressView(value: min(1, fraction))
                            } else {
                                LabeledContent("上下文估算", value: "等待下一次模型回复")
                            }
                        }
                    } footer: {
                        Text("用量以模型返回的数据为准，未上报的 Token 不计入统计。上下文占用不等于累计用量。")
                    }
                } else {
                    Text("暂无任务用量").foregroundStyle(PIColor.text2)
                }
                if let hostID = connection.currentHostID {
                    NavigationLink {
                        TokenActivityScreen(hostID: hostID)
                    } label: {
                        Label("Token 活动", systemImage: "chart.bar.xaxis")
                    }
                    .accessibilityIdentifier("usage.activity")
                }
            }
            .scrollContentBackground(.hidden)
            .piPageBackground()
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
            Form {
                TurnBudgetFields(draft: $draft, persistent: persistent, allowsUnlimited: allowsUnlimited)
                if session.nextTurnBudget != nil {
                    Button(persistent ? "恢复服务器默认预算" : "移除预算", role: .destructive) { save(nil) }
                }
            }
            .scrollContentBackground(.hidden)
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
