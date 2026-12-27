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
    func supports(_ capability: String) -> Bool {
        connection.info?.capabilities?.value(at: [capability])?.boolValue == true
    }

    var displayedTurn: RACPTurnRef? {
        session.isTurnRunning ? session.view.activeTurn : session.view.lastTurn
    }

    var compactionConfirmation: Binding<Bool> {
        Binding(get: { compactionIntent != nil }, set: { if !$0 { compactionIntent = nil } })
    }

    var branchAction: (@MainActor (String) -> Void)? {
        guard supports("sessionBranches"), session.isOnline, session.openingSessionID == nil,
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
                Label("预算 · " + budget.label, systemImage: "gauge.with.dots.needle.50percent")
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
    var label: String {
        [maxRequests.map { "\($0) 次请求" }, maxTokens.map { "\(PIFormat.compactTokens($0)) Token" },
         maxSeconds.map { "\($0) 秒" }].compactMap { $0 }.joined(separator: " · ")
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
                        if let budget = turn.budget { LabeledContent("执行预算", value: budget.label) }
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
    @State private var requests: String
    @State private var tokens: String
    @State private var seconds: String
    private let selection: Int

    init(session: SessionController) {
        self.session = session
        selection = session.attachmentSelectionGeneration
        _requests = State(initialValue: session.nextTurnBudget?.maxRequests.map(String.init) ?? "")
        _tokens = State(initialValue: session.nextTurnBudget?.maxTokens.map(String.init) ?? "")
        _seconds = State(initialValue: session.nextTurnBudget?.maxSeconds.map(String.init) ?? "")
    }

    private var budget: RACPTurnBudget {
        func limit(_ text: String) -> Int? { text.isEmpty ? nil : Int(text) ?? 0 }
        return RACPTurnBudget(maxRequests: limit(requests), maxTokens: limit(tokens), maxSeconds: limit(seconds))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("模型请求次数") { TextField("1–1000", text: $requests).accessibilityIdentifier("budget.requests") }
                    LabeledContent("总 Token") { TextField("1–100000000", text: $tokens) }
                    LabeledContent("执行秒数") { TextField("1–86400", text: $seconds) }
                } header: {
                    Text("仅下一次发送 · 留空表示不限")
                } footer: {
                    Text("任一项超限即停止本轮，不撤回已完成的操作。时间含审批和重试，不含排队。Token 在模型返回后核算，单次请求可能超额；未上报用量时停止。")
                }
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                if session.nextTurnBudget != nil {
                    Button("移除预算", role: .destructive) { save(nil) }
                }
            }
            .scrollContentBackground(.hidden)
            .piPageBackground()
            .navigationTitle("下次发送预算")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用") { save(budget) }.disabled(!budget.isValid || session.isBusy)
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
