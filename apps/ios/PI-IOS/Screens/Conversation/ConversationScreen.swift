import SwiftUI
import UIKit
import QuartzCore
import PhotosUI
import CoreTransferable
import ImageIO
import PIiOSCore
import PIiOSNet

/// Latest frame geometry for synchronous restore confirmation. Kept as an
/// unobserved reference so scrolling does not schedule another SwiftUI render.
final class ConversationFrameSnapshot {
    var contextKey: HostSessionReference?
    var frames: [String: CGRect] = [:]
    var layout: ConversationContentLayout?
}

/// S-02 会话（根）。
///
/// 线程、审批、提问、排队与中止都走真实的 RACP 调用；离线时只显示本机缓存并标注可能不是最新。
/// 没有向量（vector）能力：不渲染示例对话，也不在缺数据时假装有内容。
struct ConversationScreen: View {
    private struct ComposerRegion<Content: View>: View {
        @ViewBuilder let content: () -> Content
        var body: some View { content() }
    }

    @EnvironmentObject var model: AppModel
    @EnvironmentObject var connection: ConnectionModel
    @ObservedObject var session: SessionController

    @State var showingConfig = false
    @State var showingUsage = false
    @State var showingBudget = false
    @State var showingPersistent = false
    @State var persistentTarget: PersistentEditTarget?
    @State var persistentInput: PersistentInputRequest?
    @State var shownInput: InputCheckpoint?
    @State var compactionIntent: SendIntent?
    @State var filePicker: ProjectFilePickerTarget?
    @State var showingRename = false
    @State var renameDraft = ""
    @State var isNearBottom = true
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @State var hasNewBelow = false
    @State var scrollToBottomRequest = 0
    @State var modelAvailabilityGeneration = 0
    @State var submissionID: UUID?
    @State var enhancementID: UUID?
    @State var enhancementTask: Task<Void, Never>?
    @State var enhancedDraft: EnhancedComposerDraft?
    var isSubmitting: Bool { submissionID != nil }
    @State var automaticFollowTask: Task<Void, Never>?
    @State var automaticFollowID: UUID?
    @State var isDraggingThread = false
    @State var previewWindowLimit = 80
    @State var topVisibleItemID: String?
    @State var lastMeasuredTopItemID: String?
    @State var readingRestoreTargetItemID: String?
    @State var readingRestoreRequestID = 0
    @State var activeReadingContext: HostSessionReference?
    @State var isRestoringReadingPosition = false
    @State var newMessagesDuringRestore = false
    @State var restoreBaselineCount = 0
    @State var restoreBaselineLastItemID: String?
    @State var readingRestoreGeneration = 0
    @State var historyPagingID: UUID?
    @State var historyPagingCancelled = false
    @State var historyPositionRestoreID: UUID?
    @State var historyReadingAnchorID: String?
    @State var viewportMeasurement = ConversationViewportMeasurement()
    @State var frameSnapshot = ConversationFrameSnapshot()
    @State var laidOutReadingContext: HostSessionReference?
    var rowIndex: ConversationRowIndex { session.timeline.index }
    /// Programmatic scroll target. `ScrollViewReader.scrollTo` cannot reach a
    /// `LazyVStack` row that has never been laid out, so restore/paging pin the
    /// anchor through `scrollPosition` first; the UIKit anchor then corrects the
    /// exact pixel offset once that row exists.
    @State var scrollPositionID: String?
#if DEBUG
    @State var activeAnchorCount = 0
    @State var measuredTopY: CGFloat = 0
    @State var debugLastRowFrame = "unmeasured"
    @State var debugBottomDistance: CGFloat = 0
#endif
    @State var readingRestoreFailed = false
    @State var readingRestoreRetryAvailable = false
    @State var readingRestoreRetryNonce = 0
    /// A prepend that could not be pixel-compensated keeps this logical anchor
    /// authoritative until the user scrolls or a later correction applies.
    @State var readingPositionHoldAnchorID: String?
    @State var approvalFullInput: ApprovalFullInput?
    @State var approvalPreviewHeight: CGFloat = 24
    @State var sessionGrant: RACPApprovalRequest?
    @State var reviewedApprovalDigests: [String: (revision: Int?, digest: String)] = [:]
    /// 选图批次的读取/上传仍在进行时禁止发送，避免用户看不到尚未完成的图片。
    @State var isReadingPhotos = false
    @State var photoReadCompletedCount = 0
    @State var photoReadTotalCount = 0
    @State var selectedPhotos: [PhotosPickerItem] = []
    @State var showingPhotos = false
    @State var photoSelectionID = UUID()
    @State var photoReadTask: Task<Void, Never>?
    /// U16：最近一次选图的读取失败数 / 成功读取数 / 部分失败是否已确认发送子集。
    @State var photoReadFailureCount = 0
    @State var photoReadSucceededCount = 0
    @State var photoReadAcknowledged = false
    @State var quotedSnippet: String?
    @State var offlineDraftText = ""
    @State var offlineDraftSessionKey: String?

    var currentHost: HostRecord? { model.currentHost }

    var showsComposer: Bool {
        session.openingSessionID == nil && connection.state.isOnline && session.attachedSessionId != nil
    }

    /// 已有当前会话的实时视图且仍在同一个上下文时，短暂断连/自动重连期间保持实时列表，
    /// 避免在 `threadSection` 与 `offlineThread` 之间反复切换并重渲染缓存内容。
    var shouldShowLiveThread: Bool {
        guard let attachedSessionId = session.attachedSessionId else { return false }
        if connection.state.isOnline { return true }
        return session.view.sessionId == attachedSessionId
            && (cachedSessionId == nil || cachedSessionId == attachedSessionId)
    }

    var historyTextLoader: @MainActor (RACPItem) async -> String? {
        let selection = session.attachmentSelectionGeneration
        return { item in
            guard session.attachmentSelectionGeneration == selection else { return nil }
            return await session.copyableHistoryText(for: item)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            sessionStatusStrip
            readingRestoreRetryStrip
                // 待审批卡片固定在滚动区之上，不随会话滚动：它是「工具正在等你的决定」的
                // 唯一入口，放进滚动内容时会被自动滚到底部的逻辑顶出视口（长历史下差上千点），
                // 用户看不到卡片就只能中止，表现为「工具一直在执行中」。
                if connection.state.isOnline,
                   session.attachedSessionId != nil,
                   session.openingSessionID == nil,
                   !session.pendingApprovals.isEmpty {
                    approvalSection
                        .padding(.horizontal, PIMetrics.pageMargin)
                        .padding(.top, PISpacing.s8)
                        .padding(.bottom, PISpacing.s8)
                        .layoutPriority(1)
                        .accessibilityElement(children: .contain)
                        .piOptionalIdentifier(session.pendingApprovals.count > 1 ? "conversation.pendingApprovalsNotice" : nil)
                }
                GeometryReader { viewport in
                    let viewportHeight = viewport.size.height
                    let context = liveReadingContext
                    let restoreRequest = readingRestoreTaskKey
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 0) {
                                VStack(alignment: .leading, spacing: PISpacing.s16) {
                                    if let target = session.openingSessionID {
                                        openingThread(sessionID: target, proxy: proxy)
                                    } else {
                                        emptySessionNotice
                                        if shouldShowLiveThread {
                                            queueSection
                                            threadSection(proxy: proxy)
                                            latestReportLink
                                        } else if !connection.state.isOnline, let sessionId = cachedSessionId {
                                            offlineThread(sessionId: sessionId)
                                        }
                                    }
                                }
                                Color.clear.frame(height: 1).id("thread-bottom")
                            }
                            .padding(.horizontal, PIMetrics.pageMargin)
                            .padding(.top, PISpacing.s16)
                            .padding(.bottom, showsComposer ? PISpacing.s8 : PISpacing.s32)
                            .onGeometryChange(for: ConversationContentLayout?.self) { content in
                                guard viewportHeight > 0, content.size.height > 0 else { return nil }
                                return ConversationContentLayout(
                                    context: context,
                                    bottomDistance: content.frame(in: .named("conversation-scroll")).maxY - viewportHeight
                                )
                            } action: { layout in
                                guard let layout, layout.context == liveReadingContext else { return }
                                updateContentLayout(layout)
                            }
                        }
                        .coordinateSpace(name: "conversation-scroll")
                        .accessibilityIdentifier("conversation.timeline")
                        .scrollPosition(id: trackedScrollPosition, anchor: .top)
                        .scrollDismissesKeyboard(.immediately)
                        // 点消息区任意空白处收起键盘；输入框在滚动区之外，不受影响。
                        .simultaneousGesture(TapGesture().onEnded { dismissKeyboard() })
                        .id(readingContextKey)
                        .transaction { transaction in
                            if isRestoringReadingPosition || historyPagingID != nil {
                                transaction.animation = nil
                                transaction.disablesAnimations = true
                            }
                        }
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 2).onChanged { _ in
                                guard !isDraggingThread else { return }
                                isDraggingThread = true
                                automaticFollowTask?.cancel()
                                automaticFollowTask = nil
                                cancelHistoryPaging()
                                cancelReadingPositionRestore()
                            }.onEnded { _ in isDraggingThread = false }
                        )
                        .onPreferenceChange(ConversationItemFrameKey.self) { frames in
                            guard let context, context == liveReadingContext else { return }
                            frameSnapshot.contextKey = context
                            frameSnapshot.frames = frames
                            let visibleItemID = ConversationViewportGeometry.firstVisibleItemID(
                                frames: frames, viewportBottom: viewportHeight
                            )
                            lastMeasuredTopItemID = visibleItemID
#if DEBUG
                            measuredTopY = visibleItemID.flatMap { frames[$0]?.minY } ?? 0
                            activeAnchorCount = viewportMeasurement.activeAnchorCount
                            if let lastID = session.view.items.last?.id {
                                let anchor = rowIndex.anchorItemID(for: lastID)
                                let frame = frames[anchor].map { "minY=\($0.minY),maxY=\($0.maxY)" } ?? "missing"
                                debugLastRowFrame = "last=\(lastID),anchor=\(anchor),frame=\(frame)"
                            } else {
                                debugLastRowFrame = "empty"
                            }
#endif

                            guard isReadingCurrentContext else { return }
                            if isRestoringReadingPosition {
                                confirmReadingRestoreIfAligned(in: frames)
                                return
                            }

                            if let lastAnchor = rowIndex.rows.last?.anchorItemID {
                                let lastFrame = frames[lastAnchor]
                                let near = lastFrame.map {
                                    $0.maxY > 0 && $0.minY <= viewportHeight + 96
                                } ?? false
                                if isNearBottom != near {
                                    isNearBottom = near
                                    if near { hasNewBelow = false }
                                    recordReadingPosition()
                                }
                            }
                            guard let visibleItemID,
                                  visibleItemID != topVisibleItemID
                            else { return }
                            topVisibleItemID = visibleItemID
                            recordReadingPosition()
                        }
                        .onChange(of: session.timeline) { previous, current in
                            recordVisibleMessageCount()
                            guard isReadingCurrentContext else { return }
                            // 前置旧历史不是新消息，不应把读者拉回底部或显示“新消息”。
                            if historyPagingID != nil {
                                if previous.items.last?.id != current.items.last?.id { hasNewBelow = true }
                                return
                            }
                            guard !isRestoringReadingPosition else {
                                if session.view.items.count > restoreBaselineCount,
                                   session.view.items.last?.id != restoreBaselineLastItemID {
                                    newMessagesDuringRestore = true
                                }
                                return
                            }
                            if isNearBottom && !isDraggingThread {
                                scheduleAutomaticFollow(proxy: proxy)
                            } else {
                                hasNewBelow = true
                            }
                        }
                        .onChange(of: session.view.runningTurnId) { _, _ in
                            scheduleAutomaticFollow(proxy: proxy)
                        }
                        .onChange(of: session.view.activeItems) { _, _ in
                            scheduleAutomaticFollow(proxy: proxy)
                        }
                        .onChange(of: session.view.queuedTurns) { _, _ in
                            scheduleAutomaticFollow(proxy: proxy)
                        }
                        .onChange(of: connection.tasks.focusedQueueTurn) { _, focus in
                            guard let focus, focus.sessionId == session.attachedSessionId,
                                  session.queuedTurns.contains(where: { $0.id == focus.id }) else { return }
                            cancelReadingPositionRestore()
                            connection.tasks.focusedQueueTurn = nil
                            proxy.scrollTo("queued-\(focus.id)", anchor: .top)
                        }
                        .onChange(of: scrollToBottomRequest) { _, _ in
                            cancelHistoryPaging()
                            cancelReadingPositionRestore()
                            isNearBottom = true
                            hasNewBelow = false
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                                proxy.scrollTo("thread-bottom", anchor: .bottom)
                            }
                            recordReadingPosition()
                        }
                        .task(id: restoreRequest) {
                            guard restoreRequest == readingRestoreTaskKey else { return }
                            await restoreReadingPosition(proxy: proxy)
                        }
                        .overlay(alignment: .bottomTrailing) {
                            scrollToLatestButton(proxy: proxy)
                        }
                    }
                }
                if showsComposer {
                    ComposerRegion { composer }
                        .onChange(of: automaticInput, initial: true) { _, key in
                            guard let key, key != shownInput, let target = pendingPersistentInput else { return }
                            openPersistentInput(for: target, fromSend: false)
                        }
                        .sheet(item: $persistentInput) { request in
                            PersistentInputSheet(request: request, session: session) {
                                guard request.isCurrent(session: session, tasks: connection.tasks) else { return }
                                sendComposerDraft()
                            }
                        }
                } else if !connection.state.isOnline, let sessionId = cachedSessionId, let hostID = currentHost?.id {
                    offlineDraftComposer(hostID: hostID, sessionID: sessionId)
                }
            }
            // 仅忽略底部容器安全区（键盘安全区仍正常避让），避免外层 VStack 在滚动区与输入栏之间留出安全区空白带。
            .ignoresSafeArea(.container, edges: .bottom)
            .toolbar(.hidden, for: .tabBar)
            .environment(\.conversationHistoryTextLoader, historyTextLoader)
            .environment(\.branchConversation, branchAction)
            .environment(\.quoteMessage, quoteAction)
            .sheet(isPresented: $showingUsage) {
                TurnUsageSheet(session: session)
            }
            .sheet(isPresented: $showingPersistent) {
                PersistentSettingsSheet(session: session, model: model)
            }
            .sheet(item: $persistentTarget) { target in
                PersistentSettingsSheet(session: session, model: model, target: target)
            }
            .sheet(isPresented: $showingBudget) {
                TurnBudgetSheet(session: session)
            }
            .sheet(item: $filePicker) { target in
                ProjectFilePicker(session: session, target: target)
            }
            .confirmationDialog("用当前模型压缩上下文？", isPresented: compactionConfirmation, presenting: compactionIntent) { intent in
                Button("压缩上下文") { Task { await session.compact(expected: intent) } }
                Button("取消", role: .cancel) {}
            } message: { _ in
                Text("原始历史会保留。摘要将用于后续对话，生成摘要会消耗模型 Token。")
            }
            .piPageBackground()
            .sheet(item: $approvalFullInput) { item in
                ApprovalInputSheet(item: item, load: session.loadApprovalInput) { digest in
                    if let digest {
                        reviewedApprovalDigests[item.id] = (item.revision, digest)
                    }
                    approvalFullInput = nil
                }
            }
            .onChange(of: session.pendingApprovals.map(\.id)) { _, ids in
                reviewedApprovalDigests = reviewedApprovalDigests.filter { ids.contains($0.key) }
                if let selected = connection.tasks.focusApprovalID, !ids.contains(selected) { connection.tasks.focusApprovalID = nil }
                if !ids.isEmpty { dismissKeyboard() }
            }
            .task(id: session.notice) {
                guard let notice = session.notice, ["已中止", "已加入队列", "已取消排队项", "已提交审批结果", "会话配置已更新", "引导已提交给当前任务"].contains(notice) else { return }
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                if session.notice == notice { session.clearNotice() }
            }
            .alert("允许本会话使用此工具？", isPresented: Binding(get: { sessionGrant != nil }, set: { if !$0 { sessionGrant = nil } }), presenting: sessionGrant) { card in
                Button("取消", role: .cancel) {}
                Button("确认本会话允许") {
                    let review = reviewedApprovalDigests[card.id]
                    guard card.inputByteLength == nil || (review != nil && review?.revision == card.revision) else { return }
                    Task { await session.decide(approvalId: card.id, decision: .allowSession, reviewedInputDigest: review?.digest, displayed: card) }
                }
            } message: { card in
                Text("本会话后续使用同名工具「\(card.toolName ?? "未知工具")」时可能不再询问，授权不限于这次参数。只想批准当前请求，请选允许一次。")
            }
            .overlay(alignment: .topLeading) {
#if DEBUG
                Text(topVisibleItemID ?? "none")
                    .font(.system(size: 1))
                    .foregroundStyle(PIColor.text)
                    .frame(width: 1, height: 1)
                    .clipped()
                    .accessibilityIdentifier("conversation.debugTopVisibleItem")
                    .allowsHitTesting(false)
                Text("target=\(readingRestoreTargetItemID ?? "none"),measured=\(lastMeasuredTopItemID ?? "none"),y=\(measuredTopY),active=\(activeAnchorCount),items=\(rowIndex.indexedItemCount)")
                    .font(.system(size: 1))
                    .foregroundStyle(PIColor.text)
                    .frame(width: 1, height: 1)
                    .clipped()
                    .accessibilityIdentifier("conversation.debugRestorationState")
                    .allowsHitTesting(false)
                Text(session.timeline.debugIdentity)
                    .font(.system(size: 1))
                    .frame(width: 1, height: 1).clipped()
                    .accessibilityIdentifier("conversation.debugItemIdentity")
                    .allowsHitTesting(false)
                Text(verbatim: "near=\(isNearBottom),items=\(session.view.items.count),indexed=\(rowIndex.indexedItemCount),distance=\(debugBottomDistance),restoring=\(isRestoringReadingPosition),\(debugLastRowFrame)")
                    .font(.system(size: 1)).frame(width: 1, height: 1).clipped()
                    .accessibilityIdentifier("conversation.debugBottomFollowState")
                    .allowsHitTesting(false)
                if SessionController.observesUITestTurnOutcome {
                    if let turnID = session.uiTestSubmittedTurnID {
                        Text(verbatim: turnID)
                            .font(.system(size: 1)).frame(width: 1, height: 1).clipped()
                            .accessibilityIdentifier("conversation.debugSubmittedTurn")
                            .allowsHitTesting(false)
                    }
                    if let turn = connection.uiTestTerminalTurn, turn.sessionId == session.attachedSessionId,
                       let status = turn.status {
                        Text(verbatim: "\(turn.id):\(status)")
                            .font(.system(size: 1)).frame(width: 1, height: 1).clipped()
                            .accessibilityIdentifier("conversation.debugTerminalTurn")
                            .allowsHitTesting(false)
                    }
                }
#endif
            }
            // 会话页内容自带常驻状态区，用 inline 标题：大标题会跟着内嵌滚动视图
            // 下拉进出，压在状态区上（标题被同步下拉）。
            .piRootNavBar(sessionTitle, displayMode: .inline) {
                TaskCenterButton(onlyPending: true, excludingSessionID: session.pendingApprovals.isEmpty ? nil : session.attachedSessionId)
                Menu {
#if DEBUG
                    if UITestFixture.stabilityControlsEnabled {
                        Button("追加测试消息") { session.appendStabilityFixtureMessage() }
                            .accessibilityIdentifier("conversation.fixture.appendMessage")
                    }
#endif
                    if supports(.turnProgress), displayedTurn?.progress != nil {
                        Button("任务用量", systemImage: "chart.bar") { showingUsage = true }
                            .accessibilityIdentifier("conversation.usage")
                    }
                    if supports(.manualCompaction) {
                        Button("压缩上下文", systemImage: "rectangle.compress.vertical") { compactionIntent = session.makeSendIntent() }
                            .disabled(!session.canCompact || isSubmitting)
                    }
                    Button("重命名会话") {
                        renameDraft = sessionTitle
                        showingRename = true
                    }
                    .disabled(session.attachedSessionId == nil)
                    Button("归档会话", role: .destructive) {
                        archiveCurrentSession()
                    }
                    .disabled(session.attachedSessionId == nil)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(PIColor.text)
                        .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                }
                .disabled(session.openingSessionID != nil || session.attachedSessionId == nil || !connection.state.isOnline)
                .accessibilityLabel("会话操作")
            }
            .sheet(isPresented: $showingConfig) {
                SessionConfigSheet(
                    session: session,
                    groups: model.currentModelGroups,
                    diagnostics: model.currentModelDiagnostics
                )
            }
            .sheet(item: $enhancedDraft) { suggestion in
                enhancementPreview(suggestion)
            }
            .alert("重命名会话", isPresented: $showingRename) {
                TextField("会话标题", text: $renameDraft)
                Button("取消", role: .cancel) {}
                Button("保存") { renameCurrentSession() }
            }
            // 操作失败与完成都不再弹窗：结论放在常驻状态条里（见 `sessionStatusStrip`），
            // 用户在处理审批 / 工具卡时不会因为一个模态框丢掉当前上下文。
            .task(id: connection.modelAvailabilityContextKey) {
                await refreshModelAvailability(reuseRecent: true)
            }
            .task(id: session.attachedSessionId) {
                if session.isTurnRunning {
                    await session.reconcileTurnStatusWithServer(source: "conversationAppear")
                }
            }
            // A frame snapshot only describes the session that produced it. Do
            // not let a previous visit's geometry confirm a restore in a newly
            // attached session.
            .onChange(of: readingContextKey) { _, context in
                filePicker = nil
                showingPhotos = false
                sessionGrant = nil
                approvalFullInput = nil
                reviewedApprovalDigests.removeAll()
                compactionIntent = nil
                showingBudget = false
                showingPersistent = false
                persistentTarget = nil
                persistentInput = nil
                shownInput = nil
                showingUsage = false
                cancelPhotoRead()
                cancelPromptEnhancement()
                quotedSnippet = nil
                submissionID = nil
                isDraggingThread = false
                automaticFollowTask?.cancel()
                automaticFollowTask = nil
                if frameSnapshot.contextKey != context {
                    frameSnapshot.contextKey = nil
                    frameSnapshot.frames = [:]
                }
                if laidOutReadingContext != context {
                    laidOutReadingContext = nil
                    frameSnapshot.layout = nil
                }
            }
            .onDisappear {
                cancelPhotoRead()
                cancelPromptEnhancement()
                submissionID = nil
                recordReadingPosition()
                automaticFollowTask?.cancel()
                automaticFollowTask = nil
            }
            .onChange(of: session.openingSessionID) { _, _ in
                cancelPhotoRead()
                cancelPromptEnhancement()
                previewWindowLimit = 80
                submissionID = nil
                automaticFollowTask?.cancel()
                automaticFollowTask = nil
            }
            // 会话配置浮层关闭：用户可能去改了模型，也可能什么都没改就退出。
            // 只在明确不可用 / 未知时补一次，其余交给绑定变化与页面出现。
            .onChange(of: showingConfig) { _, isPresented in
                guard !isPresented else { return }
                recheckModelAvailabilityIfNeeded()
            }
            .onChange(of: session.pendingAttachments.count) { _, count in
                // 附件清空（发送成功或手动移除）后，上次部分读取失败的提示不再适用。
                guard count == 0, photoReadAcknowledged else { return }
                photoReadFailureCount = 0
                photoReadSucceededCount = 0
                photoReadAcknowledged = false
            }
    }

    var sessionTitle: String {
        guard let sessionID = session.openingSessionID ?? (!connection.state.isOnline ? cachedSessionId : nil) ?? session.attachedSessionId,
              let hostID = model.currentHost?.id
        else { return "会话" }
        let fallback = connection.catalog.title(for: sessionID)
            ?? (session.attachedSummary?.id == sessionID ? session.attachedSummary?.title : nil)
            ?? "会话 \(sessionID)"
        return model.sessionDisplayTitle(hostID: hostID, sessionID: sessionID, fallback: fallback)
    }

    @ViewBuilder
    private func scrollToLatestButton(proxy: ScrollViewProxy) -> some View {
        if !isNearBottom, session.openingSessionID == nil {
            Button {
                automaticFollowTask?.cancel()
                automaticFollowTask = nil
                cancelHistoryPaging()
                cancelReadingPositionRestore()
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    proxy.scrollTo("thread-bottom", anchor: .bottom)
                }
                isNearBottom = true
                hasNewBelow = false
                recordReadingPosition()
            } label: {
                HStack(spacing: PISpacing.s4) {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 11, weight: .bold))
                        .accessibilityHidden(true)
                    Text(hasNewBelow ? "新消息 · 回到最新" : "回到最新")
                        .font(PIFont.captionStrong)
                }
                .foregroundStyle(hasNewBelow ? PIColor.accent : PIColor.text)
                .padding(.horizontal, PISpacing.s12)
                .padding(.vertical, PISpacing.s8)
                .piGlassCapsule(
                    isInteractive: true,
                    tint: hasNewBelow ? PIColor.accentSoft : nil,
                    fallback: AnyShapeStyle(hasNewBelow ? PIColor.accentSoft : PIColor.surface),
                    hairline: hasNewBelow ? PIColor.accent.opacity(0.28) : PIColor.separator
                )
                .shadow(color: PIColor.floatingShadow, radius: 12, y: 4)
            }
            .buttonStyle(PIPressableButtonStyle())
            .padding(PISpacing.s12)
            .accessibilityIdentifier("conversation.scrollToLatest")
            .accessibilityLabel(hasNewBelow ? "有新消息，回到最新" : "回到最新")
        }
    }

    struct StatusLine {
        let id: String
        let text: String
        let tint: Color
        var dismiss: (() -> Void)?
    }

    var currentStatus: StatusLine? {
        guard session.openingSessionID == nil else { return nil }
        if let error = connection.offlineCacheLoadError,
           error == OfflineCacheEncryptionError.unavailable.localizedDescription {
            return StatusLine(id: "conversation.cacheEncryptionError", text: error, tint: PIColor.danger)
        }
        if isSubmitting { return StatusLine(id: "conversation.submitting", text: "正在提交…", tint: PIColor.text2) }
        if let error = session.lastError, session.isTurnRunning || !duplicatesModelAvailabilityWarning(error) {
            return StatusLine(id: "conversation.errorNotice", text: error, tint: PIColor.danger, dismiss: session.clearError)
        }
        if session.sendAdmission == .blockedReadOnly {
            return StatusLine(id: "conversation.readOnly", text: RACPErrorCode.sessionReadOnly.userMessage, tint: PIColor.text2)
        }
        if let notice = session.notice, notice != "已加入队列" {
            return StatusLine(id: "conversation.notice", text: notice, tint: PIColor.text2, dismiss: session.clearNotice)
        }
        guard session.pendingApprovals.isEmpty else { return nil }
        let queued = session.queuedTurns.isEmpty ? nil : "排队 \(session.queuedTurns.count)"
        if session.isTurnRunning {
            return StatusLine(id: "conversation.streamingCount", text: [streamingStatusText, queued].compactMap { $0 }.joined(separator: " · "), tint: PIColor.text2)
        }
        if let queued { return StatusLine(id: "conversation.queuedNotice", text: queued, tint: PIColor.text2) }
        return nil
    }

    /// 发送前的模型准入失败会同时写入 lastError；同一原因已由模型警告表达时不再画第二条。
    /// 其他独立的连接、审批或工具错误仍原样保留。
    func duplicatesModelAvailabilityWarning(_ error: String) -> Bool {
        switch session.modelAvailability {
        case .unavailable, .unknown:
            return error == session.modelAvailability.displayText
                || error == "当前模型不可用，请重新选择模型"
        case .available, .checking:
            return false
        }
    }

    /// 与旧线程内的「正在生成…」同义：纯工具长任务期间 activeItems 为空，
    /// 只看 activeItems 会缺这段时间的状态。
    var streamingStatusText: String {
        if !session.pendingApprovals.isEmpty { return "等待工具审批" }
        if let progress = session.view.activeTurn?.progress, progress.phase == "retrying" {
            guard let retry = progress.retry else { return "正在重试…" }
            let seconds = (Double(retry.delayMs) / 1000).formatted(.number.precision(.fractionLength(0...1)))
            return "正在重试（\(retry.attempt)/\(retry.maxAttempts)）· 间隔 \(seconds) 秒"
        }
        if session.view.activeTurn?.progress?.phase == "compacting" || session.view.activeTurn?.compact == true {
            return "正在压缩上下文…"
        }
        return session.activeItems.isEmpty ? "运行中" : "运行中 · \(session.activeItems.count) 条"
    }

    @ViewBuilder
    var sessionStatusStrip: some View {
        if !connection.state.isOnline {
            TaskRecoveryRow()
                .padding(.horizontal, PIMetrics.pageMargin)
                .padding(.vertical, PISpacing.s8)
        } else if currentStatus != nil || model.hosts.count > 1 {
            HStack(spacing: PISpacing.s8) {
                if model.hosts.count > 1, let currentHost {
                    HStack(spacing: PISpacing.s4) {
                        Image(systemName: "server.rack")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(PIColor.text3)
                            .accessibilityHidden(true)
                        Text(currentHost.name)
                            .foregroundStyle(PIColor.text2)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .accessibilityIdentifier("conversation.host")
                    }
                    .padding(.horizontal, PISpacing.s8)
                    .padding(.vertical, 3)
                    .background(PIColor.surface2, in: Capsule())
                }
                if let line = currentStatus {
                    HStack(spacing: 6) {
                        if session.isTurnRunning && line.id == "conversation.streamingCount" {
                            Circle()
                                .fill(PIColor.success)
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                        }
                        Text(line.text)
                            .foregroundStyle(line.tint)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier(line.id)
                    }
                    if let dismiss = line.dismiss {
                        Spacer(minLength: 0)
                        Button(action: dismiss) {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(PIColor.text3)
                                .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                        }
                        .accessibilityLabel("关闭提示")
                        .accessibilityIdentifier("\(line.id).dismiss")
                    }
                }
            }
            .font(PIFont.captionStrong)
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.vertical, PISpacing.s4)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("conversation.statusStrip")
        }
    }

    @ViewBuilder
    var readingRestoreRetryStrip: some View {
        if readingRestoreRetryAvailable {
            HStack(spacing: PISpacing.s8) {
                Text("阅读位置尚未恢复")
                    .font(PIFont.meta.weight(.semibold))
                    .foregroundStyle(PIColor.text)
                Spacer(minLength: PISpacing.s4)
                Button("重试定位") {
                    readingRestoreRetryAvailable = false
                    readingRestoreRetryNonce &+= 1
                }
                .font(PIFont.meta.weight(.semibold))
                .accessibilityIdentifier("conversation.retryReadingPosition")
            }
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.vertical, PISpacing.s8)
            .background(PIColor.surface)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(PIColor.separator)
                    .frame(height: PIMetrics.hairline)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("conversation.readingRestoreNotice")
        }
    }

    // MARK: - 状态区

    @ViewBuilder
    var emptySessionNotice: some View {
        if connection.state.isOnline, session.attachedSessionId == nil {
            PIEmptyState(
                title: "还没有打开会话",
                actionTitle: "返回工作台",
                action: model.closeConversation,
                actionIdentifier: "conversation.openProjects",
                icon: "bubble.left.and.text.bubble.right"
            )
            .padding(.top, 56)
        }
    }

    var quoteAction: @MainActor (String) -> Void {
        { rawText in
            let cleaned = rawText
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\n", with: " ")
            guard !cleaned.isEmpty else { return }
            let excerpt = cleaned.count <= 140 ? cleaned : String(cleaned.prefix(140)) + "…"
            quotedSnippet = excerpt
            PIHaptics.light()
        }
    }

}
