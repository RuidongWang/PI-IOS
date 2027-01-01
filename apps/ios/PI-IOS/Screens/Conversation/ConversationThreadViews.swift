import SwiftUI
import UIKit
import PIiOSCore

extension ConversationScreen {
    // MARK: - 线程

    func threadSection(proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            if session.view.hasMoreHistory || session.historyError != nil {
                let loadEarlierDisabled = !session.isOnline || session.isAttaching || session.isLoadingEarlierHistory || historyPagingID != nil || isRestoringReadingPosition
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    Button {
                        Task { await loadEarlierHistoryPreservingPosition(proxy: proxy) }
                    } label: {
                        HStack(spacing: PISpacing.s8) {
                            if session.isLoadingEarlierHistory {
                                ProgressView().controlSize(.small)
                                Text("正在加载更早消息…").lineLimit(1)
                            } else {
                                Label("加载更早消息", systemImage: "clock.arrow.circlepath")
                                    .lineLimit(1)
                            }
                        }
                        .font(PIFont.captionStrong)
                        .foregroundStyle(loadEarlierDisabled ? PIColor.text3 : PIColor.text2)
                        .padding(.horizontal, PISpacing.s16)
                        .frame(maxWidth: .infinity, minHeight: PIMetrics.minHitTarget)
                        .piGlassSurface(in: Capsule(), isInteractive: !loadEarlierDisabled, fallback: AnyShapeStyle(PIColor.surface2))
                    }
                    .buttonStyle(PIPressableButtonStyle())
                    .disabled(loadEarlierDisabled)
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
                    }
                }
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
            .equatable()
    }

    func handleMeasuredFrames(_ frames: [String: CGRect], viewportHeight: CGFloat) {
        guard let context = liveReadingContext else { return }
        if frameSnapshot.contextKey == context, frameSnapshot.frames == frames {
            return
        }
        frameSnapshot.contextKey = context
        frameSnapshot.frames = frames
        let visibleItemID = ConversationViewportGeometry.firstVisibleItemID(
            frames: frames, viewportBottom: viewportHeight
        )
        if lastMeasuredTopItemID != visibleItemID {
            lastMeasuredTopItemID = visibleItemID
        }
#if DEBUG
        let nextTopY = visibleItemID.flatMap { frames[$0]?.minY } ?? 0
        if abs(measuredTopY - nextTopY) > 0.25 {
            measuredTopY = nextTopY
        }
        let nextActiveCount = viewportMeasurement.activeAnchorCount
        if activeAnchorCount != nextActiveCount {
            activeAnchorCount = nextActiveCount
        }
        let nextLastRowFrame: String
        if let lastID = session.view.items.last?.id {
            let anchor = rowIndex.anchorItemID(for: lastID)
            let frame = frames[anchor].map { "minY=\($0.minY),maxY=\($0.maxY)" } ?? "missing"
            nextLastRowFrame = "last=\(lastID),anchor=\(anchor),frame=\(frame)"
        } else {
            nextLastRowFrame = "empty"
        }
        if debugLastRowFrame != nextLastRowFrame {
            debugLastRowFrame = nextLastRowFrame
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
        if abs(debugBottomDistance - distance) > 0.25 {
            debugBottomDistance = distance
        }
#endif
        frameSnapshot.layout = layout
        viewportMeasurement.scheduleMeasurement()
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

    func cancelReadingPositionRestore() {
        readingRestoreGeneration &+= 1
        readingRestoreRequestID &+= 1
        readingRestoreTargetItemID = nil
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
            // Arm the target before the scroll so immediate alignment confirms cleanly.
            readingRestoreTargetItemID = itemID
            readingRestoreRequestID &+= 1
            if let measured = viewportMeasurement.measureCurrentFrames() {
                handleMeasuredFrames(measured.frames, viewportHeight: measured.viewportHeight)
            }
            let confirmed = !isRestoringReadingPosition
                || (frameSnapshot.contextKey == contextKey && confirmReadingRestoreIfAligned(in: frameSnapshot.frames))
            if !confirmed {
                proxy.scrollTo(anchorID, anchor: .top)
                let retries = [100, 150, 250, 500, 1_000, 1_000]
                for (attempt, delay) in retries.enumerated() {
                    try? await Task.sleep(for: .milliseconds(delay))
                    guard !Task.isCancelled, readingRestoreGeneration == generation,
                          liveReadingContext == contextKey, isRestoringReadingPosition,
                          readingRestoreTargetItemID == itemID else { return }
                    if let measured = viewportMeasurement.measureCurrentFrames() {
                        handleMeasuredFrames(measured.frames, viewportHeight: measured.viewportHeight)
                        guard isRestoringReadingPosition, readingRestoreTargetItemID == itemID else { return }
                    }
                    if attempt == retries.count - 1 { break }
                    let currentAnchor = rowIndex.anchorItemID(for: itemID)
                    if frameSnapshot.contextKey == contextKey, frameSnapshot.frames[currentAnchor] != nil {
                        readingRestoreRequestID &+= 1
                        continue
                    }
                    // The lazy stack's content height grows as rows realize. Re-arm
                    // the target so ScrollViewReader resolves it against the new
                    // layout instead of keeping the first clamped offset.
                    await Task.yield()
                    guard !Task.isCancelled, readingRestoreGeneration == generation,
                          liveReadingContext == contextKey,
                          isRestoringReadingPosition else { return }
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
            viewportMeasurement.scheduleMeasurement()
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
                _ = try await connection.archiveSession(sessionId: sessionID, archived: true)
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

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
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
                PIStatusBanner(
                    kind: .danger, text: lastError ?? "会话尚未同步",
                    actionTitle: "重试同步", action: onRetry,
                    actionIdentifier: "conversation.retrySessionOpen", textIdentifier: "conversation.sessionOpenError"
                )
            }
            if !rows.isEmpty {
                Text("本机历史 · 同步完成后更新").piMetadata()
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
                .equatable()
        } else {
            ConversationRowContentView(row: row)
                .equatable()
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

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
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
                        Text("未发送草稿").piCaptionStrong()
                        Text(draft.text).piBody()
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
                                Text(presentation.preview).piBody()
                                    .fixedSize(horizontal: false, vertical: true)
                                    .textSelection(.enabled)
                                    .accessibilityIdentifier("conversation.offlineMessage.\(entry.id)")
                                if let notice = presentation.truncationNotice {
                                    Text(notice).piMetadata()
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
                    Text(contract ? "计划契约" : "权限请求").piCaptionStrong()
                    Spacer()
                    // 状态由图标表达，文案走中性色（quiet-v2：状态色不染正文）。
                    HStack(spacing: PISpacing.s4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(PIColor.warning)
                            .accessibilityHidden(true)
                        Text(approval.offlineStatusText).piMetadata()
                    }
                }
                Text(cachedApprovalSummary(approval)).piBody()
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

/// Tracks currently mounted `LazyVStack` row anchors and observes the enclosing
/// `UIScrollView` directly via UIKit KVO (`contentOffset`/`contentSize`/`bounds`),
/// eliminating per-row SwiftUI `GeometryReader` + `PreferenceKey` dictionary merges.
@MainActor
final class ConversationViewportMeasurement {
    private final class WeakAnchor {
        weak var view: UIView?
        init(_ view: UIView) { self.view = view }
    }

    private var anchors: [String: WeakAnchor] = [:]
    private weak var observedScrollView: UIScrollView?
    private var offsetObservation: NSKeyValueObservation?
    private var contentSizeObservation: NSKeyValueObservation?
    private var boundsObservation: NSKeyValueObservation?
    private var measurementScheduled = false

    var viewportHeight: CGFloat = 0
    var onMeasure: (([String: CGRect], CGFloat) -> Void)?

    private(set) var requestID: UUID?
    private(set) var itemID: String?
    private(set) var viewportY: CGFloat?
    private(set) var appliedRequestID: UUID?

#if DEBUG
    var activeAnchorCount: Int {
        guard let scrollView = observedScrollView else {
            return anchors.values.filter { $0.view?.window != nil }.count
        }
        return anchors.values.filter {
            $0.view?.window != nil && $0.view?.enclosingScrollView === scrollView
        }.count
    }
    var registeredAnchorCount: Int { anchors.count }
#endif

    func register(_ view: UIView, itemID: String) {
        anchors[itemID] = WeakAnchor(view)
        attachScrollViewIfNeeded(from: view)
        scheduleMeasurement()
    }

    func unregister(_ view: UIView, itemID: String) {
        if anchors[itemID]?.view === view {
            anchors.removeValue(forKey: itemID)
            scheduleMeasurement()
        }
    }

    func attachScrollViewIfNeeded(from view: UIView) {
        guard view.window != nil, let scrollView = view.enclosingScrollView else { return }
        guard observedScrollView !== scrollView else { return }
        detachScrollView()
        observedScrollView = scrollView
        let notify: @Sendable () -> Void = { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.scheduleMeasurement()
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.scheduleMeasurement()
                }
            }
        }
        offsetObservation = scrollView.observe(\.contentOffset, options: [.new]) { _, _ in notify() }
        contentSizeObservation = scrollView.observe(\.contentSize, options: [.new]) { _, _ in notify() }
        boundsObservation = scrollView.observe(\.bounds, options: [.new]) { _, _ in notify() }
        scheduleMeasurement()
    }

    private func detachScrollView() {
        offsetObservation?.invalidate()
        offsetObservation = nil
        contentSizeObservation?.invalidate()
        contentSizeObservation = nil
        boundsObservation?.invalidate()
        boundsObservation = nil
        observedScrollView = nil
    }

    func scheduleMeasurement() {
        guard !measurementScheduled else { return }
        measurementScheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.measurementScheduled = false
                self.measureAndNotify()
            }
        }
    }

    func measureCurrentFrames() -> (frames: [String: CGRect], viewportHeight: CGFloat)? {
        if observedScrollView == nil || observedScrollView?.window == nil {
            for anchor in anchors.values {
                if let view = anchor.view, view.window != nil {
                    attachScrollViewIfNeeded(from: view)
                    if observedScrollView != nil { break }
                }
            }
        }
        guard let scrollView = observedScrollView, scrollView.window != nil else { return nil }
        let inset = scrollView.adjustedContentInset
        let originX = scrollView.contentOffset.x + inset.left
        let originY = scrollView.contentOffset.y + inset.top
        let height = viewportHeight > 0
            ? viewportHeight
            : max(0, scrollView.bounds.height - inset.top - inset.bottom)
        guard height > 0 else { return nil }

        var frames: [String: CGRect] = [:]
        frames.reserveCapacity(anchors.count)
        var staleIDs: [String] = []
        for (itemID, anchor) in anchors {
            guard let view = anchor.view else {
                staleIDs.append(itemID)
                continue
            }
            guard view.window != nil, view.enclosingScrollView === scrollView else { continue }
            let contentRect = view.convert(view.bounds, to: scrollView)
            guard contentRect.height > 0 || contentRect.width > 0 else { continue }
            frames[itemID] = contentRect.offsetBy(dx: -originX, dy: -originY)
        }
        for id in staleIDs {
            anchors.removeValue(forKey: id)
        }
        return (frames, height)
    }

    private func measureAndNotify() {
        guard let measured = measureCurrentFrames() else { return }
        onMeasure?(measured.frames, measured.viewportHeight)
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

/// SwiftUI's item-level `ScrollViewReader.scrollTo` can keep the
/// previous offset when session content is swapped in place. This anchor applies
/// the restore directly to the enclosing UIScrollView and registers the mounted
/// row with `ConversationViewportMeasurement` for UIKit-driven visibility probes.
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

    final class AnchorView: UIView {
        var onHierarchyChange: ((AnchorView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onHierarchyChange?(self)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            onHierarchyChange?(self)
        }
    }

    final class Coordinator {
        var itemID: String?
        var viewportMeasurement: ConversationViewportMeasurement?
        var appliedRequestID = 0
        var historyRequestID: UUID?
        var historyTopSpacing: CGFloat = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView(frame: .zero)
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.onHierarchyChange = { [weak coordinator = context.coordinator] anchorView in
            guard let measurement = coordinator?.viewportMeasurement else { return }
            measurement.attachScrollViewIfNeeded(from: anchorView)
            measurement.scheduleMeasurement()
        }
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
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
            viewportMeasurement.attachScrollViewIfNeeded(from: uiView)
            viewportMeasurement.scheduleMeasurement()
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
            viewportMeasurement.scheduleMeasurement()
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

    static func dismantleUIView(_ uiView: AnchorView, coordinator: Coordinator) {
        uiView.onHierarchyChange = nil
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
