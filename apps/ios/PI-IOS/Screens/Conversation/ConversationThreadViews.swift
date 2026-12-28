import SwiftUI
import UIKit
import QuartzCore
import PhotosUI
import CoreTransferable
import ImageIO
import PIiOSCore
import PIiOSNet

extension ConversationScreen {
    // MARK: - 线程

    func threadSection(proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            if session.view.hasMoreHistory || session.historyError != nil {
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    Button {
                        Task { await loadEarlierHistoryPreservingPosition(proxy: proxy) }
                    } label: {
                        HStack(spacing: PISpacing.s8) {
                            if session.isLoadingEarlierHistory { ProgressView().controlSize(.small) }
                            Label(
                                session.isLoadingEarlierHistory ? "正在加载更早消息…" : "加载更早消息",
                                systemImage: "clock.arrow.circlepath"
                            )
                        }
                        .font(PIFont.captionStrong)
                        .foregroundStyle(PIColor.text2)
                        .padding(.horizontal, PISpacing.s16)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity)
                        .piGlassCapsule(
                            isInteractive: true,
                            fallback: AnyShapeStyle(PIColor.surface2),
                            hairline: PIColor.separator
                        )
                    }
                    .buttonStyle(PIPressableButtonStyle())
                    .disabled(!session.isOnline || session.isAttaching || session.isLoadingEarlierHistory || historyPagingID != nil || isRestoringReadingPosition)
                    .accessibilityIdentifier("conversation.loadEarlierHistory")
                    if let error = session.historyError {
                        // 状态由图标表达，说明文字走中性色——避免整段红字压在消息流上。
                        PIInlineMessage(kind: .danger, text: "更早消息加载失败：\(error)")
                            .accessibilityIdentifier("conversation.historyError")
                    }
                }
            }
            if session.view.items.isEmpty {
                PIEmptyState(
                    title: "这个会话还没有消息",
                    icon: "bubble.left.and.text.bubble.right"
                )
                .padding(.top, 56)
            } else {
                let snapshot = rowIndex
                let rows = snapshot.rows
                let indexedRows = rows.indices.lazy.map { (index: $0, row: rows[$0]) }
                let current = isReadingCurrentContext
                let restoreAnchor = current ? readingRestoreTargetItemID.map { snapshot.anchorItemID(for: $0) } : nil
                let pagingAnchor = current ? historyReadingAnchorID.map { snapshot.anchorItemID(for: $0) } : nil
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(indexedRows, id: \.row.anchorItemID) { index, row in
                        let spacing = rowSpacing(at: index, rows: rows)
                        conversationRowView(row)
                            .padding(.top, spacing)
                            .background {
                                ReadingRestoreAnchor(
                                    itemID: row.anchorItemID,
                                    targetID: restoreAnchor,
                                    requestID: readingRestoreRequestID,
                                    historyAnchorID: pagingAnchor,
                                    historyTopSpacing: spacing,
                                    historyRequestID: historyPositionRestoreID,
                                    viewportMeasurement: viewportMeasurement,
                                    onUserInteraction: {
                                        cancelHistoryPaging()
                                        cancelReadingPositionRestore()
                                    }
                                )
                            }
                            .background {
                                GeometryReader { frame in
                                    Color.clear.preference(
                                        key: ConversationItemFrameKey.self,
                                        value: [
                                            row.anchorItemID: frame.frame(in: .named("conversation-scroll"))
                                        ]
                                    )
                                }
                            }
                    }
                }
                .scrollTargetLayout()
            }
            // 运行状态已经常驻在 `sessionStatusStrip`，线程末尾不再重复一条同样的文案。
        }
    }

    /// 工具类行之间更紧凑；工具行与正文之间留出正常段落间距。
    func rowSpacing(at index: Int, rows: [ConversationRow]) -> CGFloat {
        guard index > 0 else { return 0 }
        let previous = rows[index - 1]
        let current = rows[index]
        if previous.isToolLike, current.isToolLike { return PISpacing.s8 }
        if previous.isToolLike || current.isToolLike { return PISpacing.s12 }
        return PISpacing.s16
    }

    @ViewBuilder
    func conversationRowView(_ row: ConversationRow) -> some View {
        ConversationRowContentView(row: row)
    }

    /// Coalesce message, status and queue updates without restarting animations.
    func scheduleAutomaticFollow(proxy: ScrollViewProxy) {
        guard isReadingCurrentContext, automaticFollowTask == nil, !isDraggingThread, isNearBottom,
              !isRestoringReadingPosition, historyPagingID == nil,
              session.openingSessionID == nil else { return }
        let context = activeReadingContext
        let requestID = UUID()
        automaticFollowID = requestID
        automaticFollowTask = Task { @MainActor in
            defer {
                if automaticFollowID == requestID { automaticFollowTask = nil }
            }
            do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
            guard !Task.isCancelled, context == liveReadingContext, isReadingCurrentContext,
                  !isDraggingThread, isNearBottom, !isRestoringReadingPosition,
                  historyPagingID == nil, session.openingSessionID == nil else { return }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { proxy.scrollTo("thread-bottom", anchor: .bottom) }
        }
    }

    var readingContextKey: HostSessionReference? {
        guard let hostID = model.currentHost?.id,
              session.openingSessionID == nil, let sessionID = session.attachedSessionId
        else { return nil }
        return HostSessionReference(hostID: hostID, sessionID: sessionID)
    }

    var liveReadingContext: HostSessionReference? {
        guard let context = readingContextKey, session.view.sessionId == context.sessionID,
              shouldShowLiveThread else { return nil }
        return context
    }

    var isReadingCurrentContext: Bool {
        guard let context = activeReadingContext else { return false }
        return context == laidOutReadingContext && context == liveReadingContext
    }

    var readingRestoreTaskKey: ReadingRestoreRequest? {
        guard let context = liveReadingContext, laidOutReadingContext == context else { return nil }
        return ReadingRestoreRequest(context: context, retry: readingRestoreRetryNonce)
    }

    func updateContentLayout(_ layout: ConversationContentLayout) {
        let distance = layout.bottomDistance
#if DEBUG
        debugBottomDistance = distance
#endif
        frameSnapshot.layout = layout
        if laidOutReadingContext != layout.context { laidOutReadingContext = layout.context }
        if layout.context != nil {
            guard isReadingCurrentContext else { return }
            if isRestoringReadingPosition {
                if readingRestoreTargetItemID == nil, layout.isAtBottom {
                    finishBottomRestore()
                }
                return
            }
        }
        let near = distance <= 96
        if near { hasNewBelow = false }
        if near != isNearBottom {
            isNearBottom = near
            recordReadingPosition()
        }
    }

    private func finishBottomRestore() {
        topVisibleItemID = lastMeasuredTopItemID ?? rowIndex.rows.last?.anchorItemID
        isNearBottom = true
        hasNewBelow = false
        isRestoringReadingPosition = false
        recordReadingPosition()
    }

    /// `scrollPosition` also writes the row that happens to be on top while the
    /// user scrolls. Feeding that back would fight the restore/paging offset, so
    /// only the screen writes this state; layout feedback is ignored.
    var trackedScrollPosition: Binding<String?> {
        Binding(get: { isReadingCurrentContext ? scrollPositionID : nil }, set: { _ in })
    }

    func cancelReadingPositionRestore() {
        readingRestoreGeneration &+= 1
        readingRestoreRequestID &+= 1
        readingRestoreTargetItemID = nil
        scrollPositionID = nil
        readingRestoreFailed = false
        readingRestoreRetryAvailable = false
        readingPositionHoldAnchorID = nil
        if isRestoringReadingPosition { hasNewBelow = newMessagesDuringRestore }
        isRestoringReadingPosition = false
    }

    func cancelHistoryPositionRestore() {
        historyPositionRestoreID = nil
        historyReadingAnchorID = nil
        viewportMeasurement.cancel()
        scrollPositionID = nil
    }

    func cancelHistoryPaging() {
        historyPagingCancelled = true
        readingPositionHoldAnchorID = nil
        cancelHistoryPositionRestore()
    }

    /// 只在用户点按钮后读取一页。UIKit 锚点保留原可见条目的像素位置，
    /// 不借用回到最新的 scrollTo，也不在历史页到达时触发消息追随。
    @MainActor
    func loadEarlierHistoryPreservingPosition(proxy: ScrollViewProxy) async {
        guard historyPagingID == nil, !session.isLoadingEarlierHistory, isReadingCurrentContext,
              !isRestoringReadingPosition, let contextKey = activeReadingContext else { return }
        let requestID = UUID()
        historyPagingID = requestID
        historyPagingCancelled = false
        readingPositionHoldAnchorID = nil
        readingRestoreFailed = false
        readingRestoreRetryAvailable = false
        let anchorID = lastMeasuredTopItemID ?? topVisibleItemID ?? session.view.items.first?.id
        historyReadingAnchorID = anchorID
        let rowAnchorID = anchorID.map { rowIndex.anchorItemID(for: $0) }
        let rowTopSpacing = rowAnchorID.flatMap { anchorID in
            rowIndex.rows.firstIndex(where: { $0.anchorItemID == anchorID }).map {
                rowSpacing(at: $0, rows: rowIndex.rows)
            }
        } ?? 0
        viewportMeasurement.begin(
            requestID: requestID,
            itemID: rowAnchorID,
            topSpacing: rowTopSpacing
        )
        let previousNearBottom = isNearBottom
        isNearBottom = false
        var outcome: ConversationPagingPositionOutcome = .unapplied
        defer {
            if historyPagingID == requestID {
                if !historyPagingCancelled,
                   !outcome.recordsVisiblePosition,
                   let anchorID {
                    readingPositionHoldAnchorID = anchorID
                }
                historyPagingID = nil
                historyPagingCancelled = false
                cancelHistoryPositionRestore()
            }
        }
        // 日志：分页请求/历史加载的开始（耗时基准与条数），只记 debug，不记录消息内容。
        let logStartedAt = Date()
        let logItemsBefore = session.view.items.count
        PILog.debug(
            "UI",
            "history page start items=\(logItemsBefore) anchor=\(anchorID.map { String($0.prefix(8)) } ?? "-")"
        )
        let inserted = await session.loadEarlierHistory()
        // 日志：分页请求/历史加载的耗时与条数，只记 debug，不记录消息内容。
        defer {
            PILog.debug(
                "UI",
                "history page end inserted=\(inserted) items=\(session.view.items.count) before=\(logItemsBefore) applied=\(outcome == .applied) elapsedMs=\(Int(Date().timeIntervalSince(logStartedAt) * 1000))"
            )
        }
        outcome = inserted ? .unapplied : .notInserted
        guard !Task.isCancelled, readingContextKey == contextKey,
              historyPagingID == requestID,
              !historyPagingCancelled else { return }
        // 分页跨过工具分组边界时行身份可能变化，像素基准存放在共享测量器中。
        // 只在响应归约后启动补偿；等待期间用户拖动/点回到最新会取消它。
        if inserted, viewportMeasurement.requestID == requestID, let anchorID {
            // A prepend may merge the old row into a new tool group outside the
            // lazy window. Materialize that new row before applying its old Y.
            let target = rowIndex.anchorItemID(for: anchorID)
            if viewportMeasurement.itemID != target {
                scrollPositionID = target
            }
            proxy.scrollTo(target, anchor: .top)
            await Task.yield()
            guard viewportMeasurement.requestID == requestID,
                  !historyPagingCancelled else { return }
            historyPositionRestoreID = requestID
            for _ in 0..<30 {
                guard !Task.isCancelled, readingContextKey == contextKey,
                      viewportMeasurement.requestID == requestID,
                      !historyPagingCancelled else { return }
                if viewportMeasurement.appliedRequestID == requestID {
                    // The pixel baseline is back; stop pinning the row to the top.
                    outcome = .applied
                    scrollPositionID = nil
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            guard outcome == .applied else {
                // The old reading position is still the only verified one. Keep
                // its logical anchor instead of recording the transient pre-page
                // viewport; a later restore/paging action may retry.
                topVisibleItemID = anchorID
                lastMeasuredTopItemID = anchorID
                isNearBottom = previousNearBottom
                return
            }
            topVisibleItemID = anchorID
        }
        guard !Task.isCancelled, readingContextKey == contextKey,
              historyPagingID == requestID,
              !historyPagingCancelled else { return }
        if !inserted, viewportMeasurement.requestID == requestID {
            isNearBottom = previousNearBottom
        }
        guard outcome.recordsVisiblePosition, anchorID != nil else { return }
        readingPositionHoldAnchorID = nil
        historyPagingID = nil
        cancelHistoryPositionRestore()
        recordReadingPosition()
    }

    @MainActor
    func restoreReadingPosition(proxy: ScrollViewProxy) async {
        guard !Task.isCancelled else { return }
        historyPagingID = nil
        historyPagingCancelled = false
        readingPositionHoldAnchorID = nil
        cancelHistoryPositionRestore()
        readingRestoreTargetItemID = nil
        readingRestoreFailed = false
        readingRestoreRetryAvailable = false
        readingRestoreGeneration &+= 1
        let generation = readingRestoreGeneration
        guard let contextKey = liveReadingContext, contextKey == laidOutReadingContext else {
            activeReadingContext = nil
            topVisibleItemID = nil
            lastMeasuredTopItemID = nil
            isRestoringReadingPosition = false
            return
        }
        defer {
            if readingRestoreGeneration == generation, isRestoringReadingPosition {
                isRestoringReadingPosition = false
                readingRestoreTargetItemID = nil
                scrollPositionID = nil
            }
        }
        // 日志：阅读位置恢复的开始/结束（耗时、条数），只记 debug，不记录消息内容。
        let logStartedAt = Date()
        let logItemsAtStart = session.view.items.count
        PILog.debug("UI", "reading restore start items=\(logItemsAtStart)")
        defer {
            PILog.debug(
                "UI",
                "reading restore end items=\(session.view.items.count) startItems=\(logItemsAtStart) restoring=\(isRestoringReadingPosition) failed=\(readingRestoreFailed) elapsedMs=\(Int(Date().timeIntervalSince(logStartedAt) * 1000))"
            )
        }
        activeReadingContext = contextKey
        topVisibleItemID = nil
        if frameSnapshot.contextKey != contextKey { lastMeasuredTopItemID = nil }
        newMessagesDuringRestore = false
        hasNewBelow = false
        guard !isDraggingThread else { return }
        if let focus = connection.tasks.focusedQueueTurn, focus.sessionId == contextKey.sessionID {
            connection.tasks.focusedQueueTurn = nil
            if session.queuedTurns.contains(where: { $0.id == focus.id }) {
                isNearBottom = false
                proxy.scrollTo("queued-\(focus.id)", anchor: .top)
                return
            }
        }
        isRestoringReadingPosition = true
        restoreBaselineCount = session.view.items.count
        restoreBaselineLastItemID = session.view.items.last?.id
        let saved = model.readingPosition(hostID: contextKey.hostID, sessionID: contextKey.sessionID)
        if let saved,
           !saved.isNearBottom,
           let itemID = saved.lastVisibleItemID,
           let anchorID = rowIndex.anchors[itemID] {
            isNearBottom = false
            hasNewBelow = newMessagesDuringRestore
            // LazyVStack does not register off-screen rows with ScrollViewReader,
            // so scrollTo alone can silently do nothing and leave the restored
            // view at the content top. Pinning the anchor through scrollPosition
            // makes SwiftUI instantiate that row before the pixel correction.
            //
            // Arm the target before the scroll. If the scroll settles in the
            // same run loop, assigning the target afterwards produces no new
            // frame preference and the restore times out even though the row is
            // already at the viewport top.
            readingRestoreTargetItemID = itemID
            readingRestoreRequestID &+= 1
            // A restarted restore can start with the view already at the saved
            // row. Arming the target then produces no new frame preference, so
            // confirm against the last geometry before waiting for one.
            let confirmed = frameSnapshot.contextKey == contextKey
                && confirmReadingRestoreIfAligned(in: frameSnapshot.frames)
            if !confirmed {
                scrollPositionID = anchorID
                proxy.scrollTo(anchorID, anchor: .top)
                let retries = [100, 150, 250, 500, 1_000, 1_000]
                for (attempt, delay) in retries.enumerated() {
                    try? await Task.sleep(for: .milliseconds(delay))
                    guard !Task.isCancelled, readingRestoreGeneration == generation,
                          liveReadingContext == contextKey, isRestoringReadingPosition,
                          readingRestoreTargetItemID == itemID else { return }
                    if attempt == retries.count - 1 { break }
                    let currentAnchor = rowIndex.anchorItemID(for: itemID)
                    if frameSnapshot.contextKey == contextKey, frameSnapshot.frames[currentAnchor] != nil {
                        readingRestoreRequestID &+= 1
                        continue
                    }
                    // The lazy stack's content height grows as rows realize. Re-arm
                    // the pinned target so scrollPosition resolves it again against
                    // the new layout instead of keeping the first clamped offset.
                    scrollPositionID = nil
                    await Task.yield()
                    guard !Task.isCancelled, readingRestoreGeneration == generation,
                          liveReadingContext == contextKey,
                          isRestoringReadingPosition else { return }
                    scrollPositionID = currentAnchor
                    // The row may only have become real after the first scroll
                    // request; retry now that scrollTo can resolve it.
                    proxy.scrollTo(currentAnchor, anchor: .top)
                    readingRestoreRequestID &+= 1
                }
                let restoreOutcome = ConversationRestoreOutcome.timedOut
                readingRestoreFailed = restoreOutcome.preservesSavedPosition
                readingRestoreRetryAvailable = restoreOutcome.offersLocalRetry
                hasNewBelow = newMessagesDuringRestore
                topVisibleItemID = lastMeasuredTopItemID
            }
        } else {
            isNearBottom = true
            if frameSnapshot.layout?.context == contextKey, frameSnapshot.layout?.isAtBottom == true {
                finishBottomRestore()
                return
            }
            for delay in [50, 100, 200] {
                proxy.scrollTo("thread-bottom", anchor: .bottom)
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, readingRestoreGeneration == generation,
                      liveReadingContext == contextKey, isRestoringReadingPosition else { return }
            }
            isNearBottom = (frameSnapshot.layout?.bottomDistance ?? 0) <= 96
            topVisibleItemID = lastMeasuredTopItemID
        }
    }

    func recordReadingPosition() {
        guard isReadingCurrentContext, !isRestoringReadingPosition,
              session.openingSessionID == nil,
              !readingRestoreFailed,
              readingPositionHoldAnchorID == nil,
              historyPagingID == nil,
              let context = activeReadingContext
        else { return }
        model.rememberReadingPosition(
            hostID: context.hostID,
            sessionID: context.sessionID,
            lastVisibleItemID: topVisibleItemID ?? session.view.items.last?.id,
            isNearBottom: isNearBottom
        )
    }

    /// Confirms the saved row only from measured geometry. The same predicate is
    /// used by the live probe, so a successful restore cannot report the row above
    /// the saved item as the first visible one.
    @discardableResult
    func confirmReadingRestoreIfAligned(in frames: [String: CGRect]) -> Bool {
        guard isRestoringReadingPosition,
              let target = readingRestoreTargetItemID,
              let frame = frames[rowIndex.anchorItemID(for: target)],
              ConversationViewportGeometry.isAnchorAlignedAtViewportTop(
                  measuredMinY: frame.minY
              )
        else { return false }
        readingRestoreTargetItemID = nil
        scrollPositionID = nil
        readingRestoreFailed = false
        readingRestoreRetryAvailable = false
        topVisibleItemID = target
        isNearBottom = false
        hasNewBelow = newMessagesDuringRestore
        isRestoringReadingPosition = false
        recordReadingPosition()
        return true
    }

    func recordVisibleMessageCount() {
        guard let sessionID = session.attachedSessionId,
              session.view.sessionId == sessionID,
              let hostID = model.currentHost?.id
        else { return }
        model.updateSessionActivity(
            hostID: hostID,
            sessionID: sessionID,
            messageCount: session.view.items.count
        )
    }

    func renameCurrentSession() {
        guard let sessionID = session.attachedSessionId,
              let hostID = model.currentHost?.id
        else { return }
        let generation = model.persistenceGeneration
        if model.renameSession(hostID: hostID, sessionID: sessionID, title: renameDraft) {
            session.clearError()
            let title = renameDraft
            Task { await model.syncSessionTitle(hostID: hostID, sessionID: sessionID, title: title) }
        } else if generation != model.persistenceGeneration {
            model.showToast(model.saveError ?? "会话标题未能保存")
        } else {
            model.showToast("会话标题不能为空")
        }
    }

    func archiveCurrentSession() {
        guard let sessionID = session.attachedSessionId,
              let hostID = model.currentHost?.id,
              connection.currentCatalogHostID == hostID
        else { return }
        guard connection.beginSessionAction() else {
            model.showToast("正在处理上一个会话操作，请稍候")
            return
        }
        let projectID = session.attachedSummary?.projectId
            ?? model.sessionBinding(hostID: hostID, sessionID: sessionID)?.projectID
        Task {
            defer { connection.endSessionAction() }
            guard model.currentHost?.id == hostID, connection.currentCatalogHostID == hostID else { return }
            do {
                try await connection.archiveSession(sessionId: sessionID, archived: true)
                model.setSessionArchived(hostID: hostID, sessionID: sessionID, archived: true)
                let next = connection.sessions
                    .filter {
                        $0.id != sessionID
                            && $0.projectId == projectID
                            && model.sessionBinding(hostID: hostID, sessionID: $0.id).map {
                                !$0.isArchived && !$0.isDeleted
                            } == true
                    }
                    .sorted {
                        (model.sessionBinding(hostID: hostID, sessionID: $0.id)?.lastActivityAt ?? .distantPast)
                            > (model.sessionBinding(hostID: hostID, sessionID: $1.id)?.lastActivityAt ?? .distantPast)
                    }
                    .first
                model.rememberSession(nil)
                PIHaptics.success()
                model.showToast("会话已归档")
                if let next {
                    await connection.session.attach(sessionId: next.id, source: "nextSession")
                    model.rememberSession(next.id)
                } else {
                    session.detach()
                    model.closeConversation()
                }
            } catch {
                PIHaptics.error()
                model.showToast(ConnectionErrorText.describeSessionAction(error))
            }
        }
    }

    /// 离线时只显示用户在侧边栏显式点过、且按当前 PI-adaptor 保存的会话。
    var cachedSessionId: String? {
        guard let hostID = model.currentHost?.id else { return nil }
        return model.cachedSessionSelectionID(for: hostID)
    }

    func openingThread(sessionID: String, proxy: ScrollViewProxy) -> some View {
        let entries = connection.cachedSession(sessionId: sessionID)?.entries ?? []
        let anchorID = model.currentHost.flatMap {
            model.readingPosition(hostID: $0.id, sessionID: sessionID)?.lastVisibleItemID
        }
        return ConversationOpeningThreadView(
            sessionID: sessionID,
            entries: entries,
            anchorID: anchorID,
            previewWindowLimit: previewWindowLimit,
            isAttaching: session.isAttaching,
            lastError: session.lastError,
            onRetry: {
                Task { await session.attach(sessionId: sessionID, source: "previewRetry") }
            },
            onLoadMore: { anchor in
                previewWindowLimit = min(entries.count, previewWindowLimit + 80)
                Task { @MainActor in
                    await Task.yield()
                    guard session.openingSessionID == sessionID, let anchor else { return }
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { proxy.scrollTo("preview-\(anchor)", anchor: .top) }
                }
            }
        )
        .equatable()
    }

    func offlineThread(sessionId: String) -> some View {
        ConversationOfflineThreadView(
            sessionId: sessionId,
            cached: connection.cachedSession(sessionId: sessionId),
            offlineCacheReady: connection.offlineCacheReady,
            offlineCacheLoadError: connection.offlineCacheLoadError
        )
        .equatable()
    }

}

private struct ConversationRowContentView: View {
    let row: ConversationRow

    var body: some View {
        switch row {
        case let .item(item):
            itemRow(item)
        case let .toolGroup(group):
            ToolRunCard(group: group)
        }
    }

    @ViewBuilder
    private func itemRow(_ item: RACPItem) -> some View {
        if item.isCompactionItem {
            CompactionCard(item: item)
        } else if item.isToolItem {
            ToolItemCard(item: item)
        } else if item.role == "user" {
            // 用户消息：右对齐、短文本自然贴合宽度、accentSoft 柔底 + 细润边。
            HStack(alignment: .top, spacing: 0) {
                Spacer(minLength: 48)
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    if !item.attachments.isEmpty {
                        VStack(alignment: .leading, spacing: PISpacing.s8) {
                            ForEach(item.attachments, id: \.id) { attachment in
                                AttachmentThumbnailView(attachment: attachment)
                            }
                        }
                    }
                    SelectableUserMessage(item: item)
                        .fixedSize(horizontal: false, vertical: true)
                    if let status = item.status {
                        Text(status)
                            .font(PIFont.meta)
                            .foregroundStyle(PIColor.text3)
                    }
                }
                .padding(.horizontal, 15)
                .padding(.vertical, 10)
                .background(
                    PIColor.accentSoft,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(PIColor.accent.opacity(0.14), lineWidth: PIMetrics.hairline)
                )
            }
        } else {
            // Agent / 系统消息：直接排在页面上，无气泡、无头像、无角色标签。
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    if !item.attachments.isEmpty {
                        VStack(alignment: .leading, spacing: PISpacing.s8) {
                            ForEach(item.attachments, id: \.id) { attachment in
                                AttachmentThumbnailView(attachment: attachment)
                            }
                        }
                    }
                    // Agent 输出几乎都是 Markdown（表格、围栏代码块、粗体、列表），
                    // 纯 Text 会把标记原样画出来；用户气泡保持纯文本，避免把用户输入的
                    // `*`、`_` 当成语法解释。
                    ConversationAssistantMarkdown(item: item)
                    if let status = item.status {
                        Text(status)
                            .font(PIFont.meta)
                            .foregroundStyle(PIColor.text3)
                    }
                }
                Spacer(minLength: 0)
            }
            .modifier(MessageActions(item: item))
        }
    }
}

/// 隔离打开会话前的本地预览，避免连接状态或目录更新时重排缓存历史。
struct ConversationOpeningThreadView: View, Equatable {
    let sessionID: String
    let entries: [SessionCacheStore.Entry]
    let anchorID: String?
    let previewWindowLimit: Int
    let isAttaching: Bool
    let lastError: String?
    let onRetry: () -> Void
    let onLoadMore: (String?) -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sessionID == rhs.sessionID
            && lhs.entries == rhs.entries
            && lhs.anchorID == rhs.anchorID
            && lhs.previewWindowLimit == rhs.previewWindowLimit
            && lhs.isAttaching == rhs.isAttaching
            && lhs.lastError == rhs.lastError
    }

    var body: some View {
        let anchorIndex = anchorID.flatMap { id in entries.firstIndex { $0.id == id } }
        let range = ConversationPreviewWindow.range(count: entries.count, anchorIndex: anchorIndex, limit: previewWindowLimit)
        let rows = Array(entries[range].reversed())
        let previewRows = ToolCallGroupingPolicy.rows(for: rows.map(\.conversationItem))
        return LazyVStack(alignment: .leading, spacing: PISpacing.s12) {
            if isAttaching {
                ProgressView("正在同步会话…")
                    .font(PIFont.meta)
                    .accessibilityIdentifier("conversation.sessionOpening")
            } else {
                PIInlineMessage(kind: .danger, text: lastError ?? "会话尚未同步")
                    .accessibilityIdentifier("conversation.sessionOpenError")
                Button("重试同步", action: onRetry)
                    .accessibilityIdentifier("conversation.retrySessionOpen")
            }
            if !rows.isEmpty {
                Text("本机历史 · 同步完成后更新")
                    .font(PIFont.meta).foregroundStyle(PIColor.text2)
                if rows.count < entries.count {
                    Button("加载更多本机历史") {
                        onLoadMore(previewRows.first?.anchorItemID)
                    }
                    .font(PIFont.meta)
                    .accessibilityIdentifier("conversation.loadMoreCachedPreview")
                    .accessibilityValue("已显示 \(rows.count) 条，共 \(entries.count) 条")
                }
                ForEach(previewRows, id: \.id) { row in
                    cachedConversationRow(row, namespace: "previewMessage")
                        .id("preview-\(row.anchorItemID)")
                }
            } else if isAttaching {
                ForEach(0..<3) { index in
                    RoundedRectangle(cornerRadius: PIRadius.control)
                        .fill(PIColor.surface2)
                        .frame(maxWidth: index == 1 ? 220 : .infinity)
                        .frame(height: 52)
                        .accessibilityHidden(true)
                }
            }
        }
        .scrollTargetLayout()
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            PILog.debug("UI", "cached preview mounted session=\(sessionID.prefix(8)) rows=\(rows.count) cached=\(entries.count)")
        }
    }

    /// Tool cards own their button identifiers; an outer identifier would replace
    /// the collapsed header's toggle identity in SwiftUI's accessibility tree.
    @ViewBuilder
    private func cachedConversationRow(_ row: ConversationRow, namespace: String) -> some View {
        if row.isToolLike {
            ConversationRowContentView(row: row)
        } else {
            ConversationRowContentView(row: row)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("conversation.\(namespace).\(row.anchorItemID)")
        }
    }
}

/// 隔离离线缓存列表，重连阶段连接状态频繁变化时只要缓存快照未变就跳过视图重算。
struct ConversationOfflineThreadView: View, Equatable {
    let sessionId: String
    let cached: OfflineCachedSession?
    let offlineCacheReady: Bool
    let offlineCacheLoadError: String?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sessionId == rhs.sessionId
            && lhs.cached == rhs.cached
            && lhs.offlineCacheReady == rhs.offlineCacheReady
            && lhs.offlineCacheLoadError == rhs.offlineCacheLoadError
    }

    var body: some View {
        // 缓存按新→旧读取；会话阅读与在线线程一致，按旧→新展示。
        let entries = (cached?.entries ?? []).reversed().filter { !$0.conversationItem.isBlankNonToolItem }
        LazyVStack(alignment: .leading, spacing: PISpacing.s8) {
            if let approvals = cached?.approvals, !approvals.isEmpty {
                PISectionHeader(text: "缓存的待审批（\(approvals.count)）")
                ForEach(approvals, id: \.id) { approval in
                    offlineApprovalCard(approval)
                }
            }
            if let draft = cached?.draft,
               !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                PICard {
                    VStack(alignment: .leading, spacing: PISpacing.s4) {
                        Text("未发送草稿")
                            .font(PIFont.captionStrong)
                            .foregroundStyle(PIColor.text2)
                        Text(draft.text)
                            .font(PIFont.body)
                            .foregroundStyle(PIColor.text)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if !offlineCacheReady {
                ProgressView("正在读取本机历史…")
                    .accessibilityIdentifier("conversation.offlineCacheLoading")
            } else if let error = offlineCacheLoadError {
                PIInlineMessage(kind: .danger, text: "本机历史读取失败：\(error)")
                    .accessibilityIdentifier("conversation.offlineCacheError")
            } else if cached == nil {
                PIListRow(
                    title: "本机没有这个会话的缓存",
                    subtitle: "最多 \(PersistedState.maxCachedConversations) 个会话",
                    isReadOnly: true,
                    showsDivider: false
                )
            } else if entries.isEmpty {
                PIListRow(
                    title: "缓存里没有文本消息",
                    isReadOnly: true,
                    showsDivider: false
                )
            } else {
                ForEach(entries, id: \.id) { entry in
                    let presentation = ToolResultPresentation(text: entry.displayText)
                    // 离线缓存可达数百条，同一张卡重复上百次：用紧凑内边距。
                    PICard(contentPadding: PISpacing.s12) {
                        HStack(alignment: .top, spacing: PISpacing.s8) {
                            VStack(alignment: .leading, spacing: PISpacing.s4) {
                                Text(presentation.preview)
                                    .font(PIFont.body)
                                    .foregroundStyle(PIColor.text)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                                    .accessibilityIdentifier("conversation.offlineMessage.\(entry.id)")
                                if let notice = presentation.truncationNotice {
                                    Text(notice)
                                        .font(PIFont.meta)
                                        .foregroundStyle(PIColor.text2)
                                }
                                Text(entry.createdAt.formatted(date: .abbreviated, time: .shortened))
                                    // 离线缓存里每条消息都带一个时间戳（可达数百条），
                                    // 属于**密集重复**的元信息，用最小档。
                                    .font(PIFont.metaSmall)
                                    .foregroundStyle(PIColor.text2)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    .contextMenu {
                        Button("复制消息", systemImage: "doc.on.doc") { UIPasteboard.general.string = entry.text }
                            .accessibilityIdentifier("conversation.offlineCopyMessage.\(entry.id)")
                    }
                    .accessibilityAction(named: "复制消息") { UIPasteboard.general.string = entry.text }
                }
            }
        }
    }

    private func offlineApprovalCard(_ approval: OfflineSessionApproval) -> some View {
        let contract = cachedApprovalIsContract(approval)
        return PICard {
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                HStack {
                    Text(contract ? "计划契约" : "权限请求")
                        .font(PIFont.captionStrong)
                        .foregroundStyle(PIColor.text2)
                    Spacer()
                    // 状态由图标表达，文案走中性色（quiet-v2：状态色不染正文）。
                    HStack(spacing: PISpacing.s4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(PIColor.warning)
                            .accessibilityHidden(true)
                        Text(approval.offlineStatusText)
                            .font(PIFont.meta)
                            .foregroundStyle(PIColor.text2)
                    }
                }
                Text(cachedApprovalSummary(approval))
                    .font(PIFont.body)
                    .foregroundStyle(PIColor.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func cachedApprovalIsContract(_ approval: OfflineSessionApproval) -> Bool {
        let kind = approval.payload.value(at: ["kind"])?.stringValue?.lowercased() ?? ""
        return kind.contains("plan") || kind.contains("goal") || kind.contains("contract")
    }

    private func cachedApprovalSummary(_ approval: OfflineSessionApproval) -> String {
        var lines: [String] = []
        if let tool = approval.payload.value(at: ["toolName"])?.stringValue {
            lines.append("工具：\(tool)")
        }
        if let preview = ApprovalInputPreview.text(from: approval.payload) {
            lines.append(preview)
        }
        if !lines.isEmpty { return lines.joined(separator: "\n\n") }
        if let text = approval.payload.value(at: ["summary"])?.stringValue {
            return text
        }
        if let text = approval.payload.value(at: ["detail"])?.stringValue {
            return text
        }
        return "服务器没有给出摘要"
    }
}

struct ReadingRestoreRequest: Equatable {
    let context: HostSessionReference
    let retry: Int
}

struct ConversationContentLayout: Equatable {
    let context: HostSessionReference?
    let bottomDistance: CGFloat

    var isAtBottom: Bool {
        bottomDistance <= PISpacing.s16 + ConversationViewportGeometry.restoreAlignmentTolerance
    }
}

struct ConversationItemFrameKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct ConversationHistoryTextLoaderKey: EnvironmentKey {
    static let defaultValue: (@MainActor (RACPItem) async -> String?)? = nil
}

struct QuoteMessageKey: EnvironmentKey {
    static let defaultValue: (@MainActor (String) -> Void)? = nil
}

extension EnvironmentValues {
    var conversationHistoryTextLoader: (@MainActor (RACPItem) async -> String?)? {
        get { self[ConversationHistoryTextLoaderKey.self] }
        set { self[ConversationHistoryTextLoaderKey.self] = newValue }
    }

    var quoteMessage: (@MainActor (String) -> Void)? {
        get { self[QuoteMessageKey.self] }
        set { self[QuoteMessageKey.self] = newValue }
    }
}

private struct SelectableUserMessage: UIViewRepresentable {
    let item: RACPItem
    @Environment(\.branchConversation) private var branch
    @Environment(\.conversationHistoryTextLoader) private var loadHistoryText
    @Environment(\.quoteMessage) private var quoteMessage

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.backgroundColor = .clear
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.adjustsFontForContentSizeCategory = true
        view.font = .preferredFont(forTextStyle: .callout)
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.message = self
        view.accessibilityIdentifier = "conversation.userMessage.\(item.id)"
        view.textColor = UIColor(PIColor.text)
        let text = item.text ?? item.kind ?? "条目"
        if view.text != text { view.text = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let maxWidth = proposal.width, maxWidth > 0 else { return nil }
        let unconstrained = uiView.sizeThatFits(
            CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        )
        let targetWidth = min(ceil(unconstrained.width) + 1, maxWidth)
        let fitted = uiView.sizeThatFits(CGSize(width: targetWidth, height: .greatestFiniteMagnitude))
        return CGSize(width: min(ceil(fitted.width), targetWidth), height: ceil(fitted.height))
    }

    func makeCoordinator() -> Coordinator { Coordinator(message: self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var message: SelectableUserMessage

        init(message: SelectableUserMessage) { self.message = message }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            let target = message
            var actions: [UIMenuElement] = [UIAction(title: "复制消息") { _ in
                PIHaptics.light()
                Task { await copyOriginal(target.item, loader: target.loadHistoryText) }
            }]
            if let quote = target.quoteMessage {
                let selectedText: String? = {
                    guard range.length > 0, let swiftRange = Range(range, in: textView.text ?? "") else {
                        return target.item.text
                    }
                    return String((textView.text ?? "")[swiftRange])
                }()
                if let selectedText, !selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    actions.append(UIAction(title: "引用追问") { _ in quote(selectedText) })
                }
            }
            if let branch = target.branch, let entryID = target.item.branchEntryID {
                actions.append(UIAction(title: "从这里创建分支") { _ in
                    PIHaptics.light()
                    branch(entryID)
                })
            }
            return UIMenu(children: actions + suggestedActions)
        }
    }
}

@MainActor private func copyOriginal(_ item: RACPItem, loader: (@MainActor (RACPItem) async -> String?)?) async {
    if item.historyTextByteLength != nil {
        if let text = await loader?(item) { UIPasteboard.general.string = text }
    } else {
        UIPasteboard.general.string = item.text ?? ""
    }
}

private struct MessageActions: ViewModifier {
    let item: RACPItem
    @Environment(\.branchConversation) private var branch
    @Environment(\.conversationHistoryTextLoader) private var loadHistoryText
    @Environment(\.quoteMessage) private var quoteMessage
    @State private var isLoading = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .contextMenu {
                Button("复制消息", systemImage: "doc.on.doc", action: copy)
                    .disabled(isLoading)
                    .accessibilityIdentifier("conversation.copyMessage.\(item.id)")
                if let quoteMessage, let text = item.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("引用追问", systemImage: "quote.bubble") { quoteMessage(text) }
                        .accessibilityIdentifier("conversation.quote.\(item.id)")
                }
                if let branch, let entryID = item.branchEntryID {
                    Button("从这里创建分支", systemImage: "arrow.triangle.branch") {
                        PIHaptics.light()
                        branch(entryID)
                    }
                    .accessibilityIdentifier("conversation.branch.\(item.id)")
                }
            }
            .accessibilityActions {
                Button("复制消息", action: copy)
                if let quoteMessage, let text = item.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("引用追问") { quoteMessage(text) }
                }
                if let branch, let entryID = item.branchEntryID {
                    Button("从这里创建分支") { branch(entryID) }
                }
            }
    }

    private func copy() {
        guard !isLoading else { return }
        PIHaptics.light()
        isLoading = true
        Task { @MainActor in
            defer { isLoading = false }
            await copyOriginal(item, loader: loadHistoryText)
        }
    }
}

/// Pi compaction is a transcript event, not a regular assistant reply. Keep the
/// summary collapsed by default so a long compaction does not push the current
/// turn off screen, but make the event and its token count unmistakably visible.
private struct CompactionCard: View {
    let item: RACPItem
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ToolRowHeader(
                icon: statusFailed ? "exclamationmark.triangle" : "rectangle.compress.vertical",
                iconTint: statusFailed ? PIColor.danger : PIColor.text2,
                title: statusFailed ? "上下文压缩失败" : "上下文已压缩",
                statusText: tokenText,
                // token 数是普通元数据，失败已由标题与图标表达，不再重复染色。
                statusTint: PIColor.text2,
                summary: statusFailed ? "未生成可用摘要" : "历史已折叠为摘要",
                isExpanded: expanded,
                titleIdentifier: "compaction.\(item.id).title",
                statusIdentifier: tokenText == nil ? nil : "compaction.\(item.id).tokens"
            )
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.22)) {
                    expanded.toggle()
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("compaction.\(item.id).toggle")
            .accessibilityValue(expanded ? "expanded" : "collapsed")
            .accessibilityAddTraits(.isButton)

            if expanded {
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    PIRowDivider(leadingInset: 0)
                    if let summary = summaryText {
                        PIMarkdownView(
                            text: summary,
                            identifier: "compaction.\(item.id).summary"
                        )
                        .textSelection(.enabled)
                    } else {
                        Text("服务器没有提供压缩摘要正文。")
                            .font(PIFont.caption)
                            .foregroundStyle(PIColor.text2)
                            .accessibilityIdentifier("compaction.\(item.id).emptySummary")
                    }
                }
                .modifier(MessageActions(item: item))
                .padding(.top, PISpacing.s4)
                .padding(.bottom, PISpacing.s8)
                .transition(.opacity)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("compaction.\(item.id).body")
            }
        }
        .padding(.horizontal, PISpacing.s12)
        .accessibilityElement(children: .contain)
        .piGlassSurface(
            cornerRadius: PIRadius.innerHighlight,
            fallback: AnyShapeStyle(PIColor.surface),
            hairline: PIColor.separator
        )
        .animation(.easeInOut(duration: 0.22), value: expanded)
    }

    private var statusFailed: Bool {
        item.status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "failed"
    }

    private var summaryText: String? {
        let value = item.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : item.text
    }

    private var tokenText: String? {
        item.compactionTokensBefore.map { "压缩前 \(PIFormat.compactTokens($0)) tokens" }
    }
}

private struct ToolItemCard: View {
    enum Style {
        /// 线程里单独出现的一条工具调用。
        case standalone
        /// 分组展开后的子条目：底色更浅、层级更紧凑。
        case nested
    }

    let item: RACPItem
    var style: Style = .standalone
    var showsStatus: Bool = true
    private let presentation: ToolResultPresentation
    @State private var expanded = false
    @State private var renderStartedAt: TimeInterval?
    @State private var renderMilliseconds: Double?
    @State private var firstFrameMilliseconds: Double?
    private let measuresRender: Bool

    /// 超过这个体积才把正文放进定高滚动区，短结果仍然随卡片自然增高。
    private static let inlineBodyByteLimit = 1_200
    private static let maxBodyHeight: CGFloat = 280

    init(item: RACPItem, style: Style = .standalone, showsStatus: Bool = true) {
        self.item = item
        self.style = style
        self.showsStatus = showsStatus
        presentation = ToolResultPresentation(text: item.text ?? "")
#if DEBUG
        measuresRender = ProcessInfo.processInfo.environment["PI_IOS_MEASURE_TOOL_RENDER"] == "1"
#else
        measuresRender = false
#endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ToolRowHeader(
                icon: ToolVisuals.icon(for: item.status),
                iconTint: ToolVisuals.iconTint(for: item.status),
                title: toolTitle,
                statusText: toolStatusText,
                statusTint: ToolVisuals.statusTint(for: item.status),
                summary: collapsedSummary,
                isExpanded: expanded,
                titleIdentifier: "toolCard.\(item.id).title",
                statusIdentifier: showsStatus ? "toolCard.\(item.id).status" : nil
            )
            .contentShape(Rectangle())
            .onTapGesture { toggleExpansion() }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("toolCard.\(item.id).toggle")
            .accessibilityValue(renderMeasurementValue)
            .accessibilityAddTraits(.isButton)

            if expanded {
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    if let text = item.text, !text.isEmpty {
                        if presentation.preview.utf8.count > Self.inlineBodyByteLimit {
                            ScrollView(.vertical) {
                                resultText
                            }
                            .frame(height: Self.maxBodyHeight)
                            .scrollIndicators(.visible)
                            .clipShape(RoundedRectangle(cornerRadius: PISpacing.s8, style: .continuous))
                        } else {
                            resultText
                        }
                        if let notice = presentation.truncationNotice {
                            Text(notice)
                                .font(PIFont.meta)
                                .foregroundStyle(PIColor.text2)
                                .accessibilityIdentifier("toolCard.\(item.id).truncation")
                        }
                    }
                    if let emptyBodyNotice {
                        Text(emptyBodyNotice)
                            .font(PIFont.caption)
                            .foregroundStyle(PIColor.text2)
                            .accessibilityIdentifier("toolCard.\(item.id).emptyBody")
                    }
                }
                .modifier(MessageActions(item: item))
                .padding(PISpacing.s12)
                // 结果区用 `surface2`（数据槽）跟操作标题分开，留足四周内边距让输出清晰易读。
                .background(
                    PIColor.surface2,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .padding(.top, PISpacing.s4)
                .padding(.bottom, PISpacing.s12)
                .transition(.opacity)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("toolCard.\(item.id).body")
            }
        }
        .padding(.horizontal, style == .nested ? 0 : PISpacing.s12)
        .modifier(ToolCardSurfaceModifier(isStandalone: style == .standalone))
        .animation(.easeInOut(duration: 0.22), value: expanded)
    }

    private var resultText: some View {
        Group {
            if ToolOutputDiffLineKind.looksLikeDiff(presentation.preview) {
                DiffColoredOutputView(text: presentation.preview)
            } else {
                Text(presentation.preview)
                    .font(PIFont.codeMono)
                    .foregroundStyle(PIColor.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityIdentifier("toolCard.\(item.id).preview")
        .onAppear { finishRenderMeasurement() }
        .background {
#if DEBUG
            if measuresRender, let renderStartedAt {
                ToolFirstFrameProbe(startedAt: renderStartedAt) { milliseconds in
                    guard firstFrameMilliseconds == nil else { return }
                    firstFrameMilliseconds = milliseconds
                }
            }
#endif
        }
    }

    /// 无输出时把提示移到展开区，让长按复制有可命中的目标。
    private var collapsedSummary: String? {
        if let summary = presentation.summary() { return summary }
        if expanded || ToolStatusPresentation.isRunning(item.status) { return nil }
        return "无输出"
    }

    private func toggleExpansion() {
        if !expanded {
            renderStartedAt = CACurrentMediaTime()
            renderMilliseconds = nil
            firstFrameMilliseconds = nil
        }
        withAnimation(.easeInOut(duration: 0.22)) {
            expanded.toggle()
        }
    }

    private func finishRenderMeasurement() {
        guard measuresRender,
              renderMilliseconds == nil,
              let started = renderStartedAt
        else { return }
        renderMilliseconds = (CACurrentMediaTime() - started) * 1_000
    }

    private var renderMeasurementValue: String {
        guard let renderMilliseconds, let firstFrameMilliseconds else { return "" }
        return String(
            format: "renderMs=%.3f;firstFrameMs=%.3f",
            renderMilliseconds,
            firstFrameMilliseconds
        )
    }

    /// 工具名就是标题：图标已经说明这是工具调用，不再加「工具 · 」前缀。
    private var toolStatusText: String? {
        let status = showsStatus ? ToolStatusPresentation.label(for: item.status) ?? "状态未知" : nil
        guard let milliseconds = item.toolDurationMs else { return status }
        let duration = milliseconds < 1000 ? "\(milliseconds) ms" : String(format: "%.1f s", Double(milliseconds) / 1000)
        return [status, duration].compactMap { $0 }.joined(separator: " · ")
    }

    private var toolTitle: String {
        let name = item.toolName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "工具调用" : name
    }

    private var emptyBodyNotice: String? {
        if item.status == nil || ToolStatusPresentation.isRunning(item.status) {
            return "执行中"
        }
        return (item.text ?? "").isEmpty ? "无输出" : nil
    }
}

/// 一轮对话的中间过程分组：默认折叠成一行「N 次工具调用 + 工具名汇总 + 状态」，
/// 展开后逐条显示紧凑的工具行与工具之间的过渡消息；工具行仍可再展开查看完整结果。
private struct ToolRunCard: View {
    let group: ToolCallGroup
    @State private var expanded = false

    private var artifactSummary: TurnArtifactSummary {
        TurnArtifactSummary.summarize(group.items)
    }

    var body: some View {
        let summary = artifactSummary
        VStack(alignment: .leading, spacing: 0) {
            ToolRowHeader(
                icon: "wrench.and.screwdriver",
                iconTint: group.hasFailure ? PIColor.danger : PIColor.text2,
                title: group.title,
                statusText: group.statusSummary,
                statusTint: PIColor.text3,
                summary: summary.hasStructuredMetrics ? summary.compactLine : group.toolSummary,
                isExpanded: expanded,
                titleIdentifier: "toolGroup.\(group.items.first?.id ?? group.id).title",
                statusIdentifier: "toolGroup.\(group.items.first?.id ?? group.id).status"
            )
            .contentShape(Rectangle())
            .onTapGesture {
                PIHaptics.selection()
                withAnimation(.easeInOut(duration: 0.22)) {
                    expanded.toggle()
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("toolGroup.\(group.items.first?.id ?? group.id).toggle")
            .accessibilityValue(expanded ? "expanded" : "collapsed")
            .accessibilityAddTraits(.isButton)

            if expanded {
                VStack(alignment: .leading, spacing: 0) {
                    if !summary.editedFiles.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(summary.editedFiles, id: \.self) { fileName in
                                    HStack(spacing: 4) {
                                        Image(systemName: "doc.badge.gearshape")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(PIColor.accent)
                                        Text(fileName)
                                            .font(PIFont.metaMono)
                                            .foregroundStyle(PIColor.text)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(PIColor.surface2, in: Capsule())
                                }
                            }
                            .padding(.vertical, 6)
                        }
                    }
                    PIRowDivider(leadingInset: 0)
                        .padding(.top, PISpacing.s4)
                    ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { PIRowDivider(leadingInset: 0) }
                        if item.isToolItem {
                            ToolItemCard(
                                item: item,
                                style: .nested,
                                showsStatus: !allItemsCompleted
                            )
                        } else {
                            ToolRunMessage(item: item)
                        }
                    }
                }
                .padding(.bottom, PISpacing.s8)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, PISpacing.s12)
        .accessibilityElement(children: .contain)
        .piGlassSurface(
            cornerRadius: PIRadius.innerHighlight,
            fallback: AnyShapeStyle(PIColor.surface),
            hairline: PIColor.separator
        )
        .animation(.easeInOut(duration: 0.22), value: expanded)
    }

    private var allItemsCompleted: Bool {
        !group.toolItems.isEmpty
            && group.toolItems.allSatisfy { ToolStatusPresentation.isCompleted($0.status) }
    }
}

/// 轻量原生 Diff 着色视图：单 Text + AttributedString 实现，避免在外部 LazyVStack 内再嵌套 LazyVStack，
/// 同时完整保留跨行文本选择与原生性能。
private struct DiffColoredOutputView: View {
    let text: String

    var body: some View {
        Text(Self.attributedDiff(from: text))
            .font(PIFont.codeMono)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func attributedDiff(from text: String) -> AttributedString {
        var result = AttributedString()
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, rawLine) in lines.enumerated() {
            let line = String(rawLine)
            let kind = ToolOutputDiffLineKind.classify(line)
            var chunk = AttributedString(index < lines.count - 1 ? line + "\n" : line)
            chunk.foregroundColor = foreground(for: kind)
            if let bg = background(for: kind) {
                chunk.backgroundColor = bg
            }
            result.append(chunk)
        }
        return result
    }

    private static func foreground(for kind: ToolOutputDiffLineKind) -> Color {
        switch kind {
        case .addition: PIColor.success
        case .deletion: PIColor.danger
        case .hunk: PIColor.accent
        case .header: PIColor.text2
        case .context: PIColor.text
        }
    }

    private static func background(for kind: ToolOutputDiffLineKind) -> Color? {
        switch kind {
        case .addition: PIColor.successSoft.opacity(0.65)
        case .deletion: PIColor.dangerSoft.opacity(0.65)
        case .hunk: PIColor.accentSoft.opacity(0.55)
        case .header, .context: nil
        }
    }
}

/// 分组内的中间过程消息：工具调用之间的过渡说明，展开分组后按正文样式展示。
private struct ToolRunMessage: View {
    let item: RACPItem

    var body: some View {
        PIMarkdownView(text: item.text ?? item.kind ?? "条目")
            .padding(.horizontal, PISpacing.s8)
            .padding(.vertical, PISpacing.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("toolGroup.message.\(item.id)")
            .modifier(MessageActions(item: item))
    }
}

private struct ToolCardSurfaceModifier: ViewModifier {
    let isStandalone: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isStandalone {
            content
                .accessibilityElement(children: .contain)
                .piGlassSurface(
                    cornerRadius: PIRadius.innerHighlight,
                    fallback: AnyShapeStyle(PIColor.surface),
                    hairline: PIColor.separator
                )
        } else {
            content
        }
    }
}

/// 工具行标题：圆形微底图标 + 工具名/数量 + 状态与结果摘要，紧凑有序。
private struct ToolRowHeader: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let icon: String
    let iconTint: Color
    let title: String
    let statusText: String?
    let statusTint: Color
    let summary: String?
    let isExpanded: Bool
    var titleIdentifier: String? = nil
    var statusIdentifier: String? = nil

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: PISpacing.s4) {
                HStack(spacing: PISpacing.s8) {
                    leadingContent
                    Spacer(minLength: PISpacing.s4)
                    chevron
                }
                summaryContent
                    .padding(.leading, 32)
            }
            .padding(.vertical, PISpacing.s4)
            .frame(minHeight: PIMetrics.minHitTarget, alignment: .leading)
        } else {
            HStack(spacing: PISpacing.s8) {
                leadingContent
                summaryContent
                if let statusText, !statusText.isEmpty {
                    Text(statusText)
                        .font(PIFont.metaSmall.weight(.medium))
                        .foregroundStyle(statusTint)
                        .lineLimit(1)
                        .layoutPriority(1)
                        .piOptionalIdentifier(statusIdentifier)
                }
                chevron
            }
            .frame(minHeight: PIMetrics.minHitTarget)
        }
    }

    private var leadingContent: some View {
        HStack(spacing: PISpacing.s8) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(iconTint)
                .frame(width: 24, height: 24)
                .background(
                    iconTint == PIColor.danger ? PIColor.dangerSoft : PIColor.surface2,
                    in: Circle()
                )
                .accessibilityHidden(true)
            Text(title)
                .font(PIFont.captionStrong)
                .foregroundStyle(PIColor.text)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
                .layoutPriority(2)
                .piOptionalIdentifier(titleIdentifier)
            if dynamicTypeSize.isAccessibilitySize, let statusText, !statusText.isEmpty {
                Text(statusText)
                    .font(PIFont.metaSmall.weight(.semibold))
                    .foregroundStyle(statusTint)
                    .lineLimit(1)
                    .layoutPriority(1)
                    .piOptionalIdentifier(statusIdentifier)
            }
        }
    }

    @ViewBuilder
    private var summaryContent: some View {
        if let summary, !summary.isEmpty {
            Text(summary)
                .font(PIFont.metaMono)
                .foregroundStyle(PIColor.text2)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if !dynamicTypeSize.isAccessibilitySize {
            Spacer(minLength: 0)
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(PIColor.text3)
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
            .accessibilityHidden(true)
    }
}

private enum ToolVisuals {
    static func icon(for status: String?) -> String {
        if ToolStatusPresentation.isFailure(status) { return "exclamationmark.triangle" }
        if ToolStatusPresentation.isRunning(status) { return "clock" }
        if ToolStatusPresentation.isCancelled(status) { return "xmark.circle" }
        return "wrench.and.screwdriver"
    }

    static func iconTint(for status: String?) -> Color {
        if ToolStatusPresentation.isFailure(status) { return PIColor.danger }
        if ToolStatusPresentation.isRunning(status) { return PIColor.text2 }
        return PIColor.text2
    }

    static func statusTint(for status: String?) -> Color {
        // 状态文案本身已说明「已完成 / 运行中 / 失败 / 已取消」，
        // 颜色只是重复表达（quiet-v2：状态色给图标，文案用文本色）。
        // 图标那一列已经带了失败/完成的语义色。
        return PIColor.text3
    }
}

#if DEBUG
private struct ToolFirstFrameProbe: UIViewRepresentable {
    let startedAt: TimeInterval
    let onFirstFrame: (Double) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.startedAt = startedAt
        view.onFirstFrame = onFirstFrame
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.startedAt = startedAt
        uiView.onFirstFrame = onFirstFrame
    }

    final class ProbeView: UIView {
        var startedAt: TimeInterval = 0
        var onFirstFrame: ((Double) -> Void)?
        private var displayLink: CADisplayLink?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                displayLink?.invalidate()
                displayLink = nil
                return
            }
            guard displayLink == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(frameCommitted(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        @objc private func frameCommitted(_ link: CADisplayLink) {
            let milliseconds = (link.timestamp - startedAt) * 1_000
            link.invalidate()
            displayLink = nil
            onFirstFrame?(milliseconds)
        }
    }
}
#endif


@MainActor
final class ConversationViewportMeasurement {
    private final class WeakAnchor {
        weak var view: UIView?
        init(_ view: UIView) { self.view = view }
    }

    private var anchors: [String: WeakAnchor] = [:]
    private(set) var requestID: UUID?
    private(set) var itemID: String?
    private(set) var viewportY: CGFloat?
    private(set) var appliedRequestID: UUID?

#if DEBUG
    var activeAnchorCount: Int { anchors.values.filter { $0.view?.window != nil }.count }
    var registeredAnchorCount: Int { anchors.count }
#endif

    func register(_ view: UIView, itemID: String) {
        anchors[itemID] = WeakAnchor(view)
    }

    func unregister(_ view: UIView, itemID: String) {
        if anchors[itemID]?.view === view { anchors.removeValue(forKey: itemID) }
    }

    func begin(requestID: UUID, itemID: String?, topSpacing: CGFloat) {
        anchors = anchors.filter { $0.value.view != nil }
        self.requestID = requestID
        self.itemID = itemID
        viewportY = nil
        appliedRequestID = nil
        guard let itemID, let view = anchors[itemID]?.view,
              view.window != nil, let scrollView = view.enclosingScrollView else { return }
        let contentMinY = ConversationViewportGeometry.pagingContentMinY(
            anchorMinY: view.convert(view.bounds, to: scrollView).minY,
            topSpacing: topSpacing
        )
        viewportY = ConversationViewportGeometry.viewportMinY(
            contentMinY: contentMinY,
            contentOffsetY: scrollView.contentOffset.y
        )
    }

    func markApplied(_ requestID: UUID) {
        guard self.requestID == requestID else { return }
        appliedRequestID = requestID
    }

    func cancel() {
        requestID = nil
        itemID = nil
        viewportY = nil
        appliedRequestID = nil
    }
}

/// SwiftUI's item-level `ScrollViewReader.scrollTo`/`scrollPosition` can keep the
/// previous offset when session content is swapped in place. This anchor applies
/// the restore directly to the enclosing UIScrollView, then the measured frame is
/// used by `ConversationScreen` to confirm success.
private struct ReadingRestoreAnchor: UIViewRepresentable {
    private static let historySettlePasses = 8

    let itemID: String
    let targetID: String?
    let requestID: Int
    let historyAnchorID: String?
    let historyTopSpacing: CGFloat
    let historyRequestID: UUID?
    let viewportMeasurement: ConversationViewportMeasurement
    let onUserInteraction: () -> Void

    final class Coordinator {
        var itemID: String?
        var viewportMeasurement: ConversationViewportMeasurement?
        var appliedRequestID = 0
        var historyRequestID: UUID?
        var historyTopSpacing: CGFloat = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if context.coordinator.itemID != itemID,
           let oldItemID = context.coordinator.itemID {
            viewportMeasurement.unregister(uiView, itemID: oldItemID)
        }
        context.coordinator.itemID = itemID
        context.coordinator.viewportMeasurement = viewportMeasurement
        viewportMeasurement.register(uiView, itemID: itemID)
        if targetID != itemID { context.coordinator.appliedRequestID = 0 }
        if historyAnchorID != itemID { context.coordinator.historyRequestID = nil }
        context.coordinator.historyTopSpacing = historyTopSpacing
        updateHistoryPosition(uiView, coordinator: context.coordinator)
        guard targetID == itemID,
              requestID > 0,
              context.coordinator.appliedRequestID != requestID
        else { return }
        context.coordinator.appliedRequestID = requestID
        let expectedRequestID = requestID

        DispatchQueue.main.async {
            guard context.coordinator.appliedRequestID == expectedRequestID else { return }
            guard uiView.window != nil,
                  let scrollView = uiView.enclosingScrollView
            else {
                context.coordinator.appliedRequestID = 0
                return
            }
            guard !scrollView.isDragging,
                  !scrollView.isTracking,
                  !scrollView.isDecelerating
            else {
                onUserInteraction()
                return
            }
            scrollView.layoutIfNeeded()
            let current = uiView.convert(uiView.bounds, to: scrollView)
            let inset = scrollView.adjustedContentInset
            // Both restore confirmation and this correction use the same
            // canonical viewport top: visual top minus the adjusted top inset.
            let desiredY = ConversationViewportGeometry.restoreContentOffsetY(
                anchorContentMinY: current.minY,
                adjustedTopInset: inset.top
            )
            let minimumY = -inset.top
            let maximumY = max(
                minimumY,
                scrollView.contentSize.height - scrollView.bounds.height + inset.bottom
            )
            scrollView.setContentOffset(
                CGPoint(
                    x: scrollView.contentOffset.x,
                    y: min(max(desiredY, minimumY), maximumY)
                ),
                animated: false
            )
        }
    }

    private func updateHistoryPosition(_ uiView: UIView, coordinator: Coordinator) {
        guard let historyRequestID, historyAnchorID == itemID,
              viewportMeasurement.requestID == historyRequestID,
              viewportMeasurement.appliedRequestID != historyRequestID,
              let viewportY = viewportMeasurement.viewportY else {
            coordinator.historyRequestID = nil
            return
        }
        guard coordinator.historyRequestID != historyRequestID else { return }
        coordinator.historyRequestID = historyRequestID
        settleHistoryPosition(
            uiView,
            coordinator: coordinator,
            requestID: historyRequestID,
            viewportY: viewportY,
            pass: 0
        )
    }

    /// Hold the pre-page viewport origin across a few layout passes. A single
    /// correction can run before the load control / merged row finishes laying
    /// out, which leaves the original item a few points off even though the
    /// first offset was correct. Any user drag aborts this immediately.
    private func settleHistoryPosition(
        _ uiView: UIView,
        coordinator: Coordinator,
        requestID: UUID,
        viewportY: CGFloat,
        pass: Int
    ) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
            guard coordinator.historyRequestID == requestID,
                  viewportMeasurement.requestID == requestID,
                  viewportMeasurement.appliedRequestID != requestID else { return }
            guard uiView.window != nil,
                  let scrollView = uiView.enclosingScrollView else {
                coordinator.historyRequestID = nil
                return
            }
            guard !scrollView.isDragging, !scrollView.isTracking, !scrollView.isDecelerating else {
                onUserInteraction()
                return
            }
            scrollView.layoutIfNeeded()
            let inset = scrollView.adjustedContentInset
            let minimumY = -inset.top
            let maximumY = max(minimumY, scrollView.contentSize.height - scrollView.bounds.height + inset.bottom)
            let anchorMinY = uiView.convert(uiView.bounds, to: scrollView).minY
            let contentMinY = ConversationViewportGeometry.pagingContentMinY(
                anchorMinY: anchorMinY,
                topSpacing: coordinator.historyTopSpacing
            )
            let targetY = min(max(contentMinY - viewportY, minimumY), maximumY)
            if abs(scrollView.contentOffset.y - targetY) > 0.5 {
                scrollView.setContentOffset(
                    CGPoint(x: scrollView.contentOffset.x, y: targetY),
                    animated: false
                )
            }
            if pass + 1 >= ReadingRestoreAnchor.historySettlePasses {
                viewportMeasurement.markApplied(requestID)
            } else {
                settleHistoryPosition(
                    uiView,
                    coordinator: coordinator,
                    requestID: requestID,
                    viewportY: viewportY,
                    pass: pass + 1
                )
            }
        }
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.appliedRequestID = 0
        coordinator.historyRequestID = nil
        guard let itemID = coordinator.itemID,
              let viewportMeasurement = coordinator.viewportMeasurement else { return }
        viewportMeasurement.unregister(uiView, itemID: itemID)
    }

}

private extension UIView {
    var enclosingScrollView: UIScrollView? {
        var candidate = superview
        while let view = candidate {
            if let scrollView = view as? UIScrollView { return scrollView }
            candidate = view.superview
        }
        return nil
    }
}
