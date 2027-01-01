import SwiftUI
import UIKit
import PhotosUI
import CoreTransferable
import ImageIO
import PIiOSCore
import PIiOSNet

extension ConversationScreen {
    // MARK: - 输入栏

    var composer: some View {
        let supportsPersistent = supports(.persistentMode)
        let persistentTurn = supportsPersistent && session.openingSessionID == nil ? connection.tasks.persistentTurn(for: session) : nil
        return VStack(alignment: .leading, spacing: PISpacing.s4) {
            if session.pendingApprovals.isEmpty && !session.isTurnRunning { composerModelAvailabilityNotice }
            if let review = session.submissionReview, review.intent == session.makeSendIntent() {
                Button {
                    Task { await session.confirmReviewedSubmission(review) }
                } label: {
                    Text("已核对记录，允许下次作为新指令发送")
                        .font(PIFont.meta)
                        .foregroundStyle(PIColor.accent)
                        .frame(minHeight: PIMetrics.minHitTarget, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(session.isBusy || !session.sendAdmission.isAllowed)
                .accessibilityIdentifier("composer.reviewSubmission")
            }
            if enhancementID != nil {
                HStack(spacing: PISpacing.s8) {
                    ProgressView().controlSize(.small)
                    Text("正在优化提示词…").piCaption()
                }
                .padding(.horizontal, PISpacing.s4)
            }
            if let quoted = quotedSnippet {
                quotedReplyStrip(quoted)
            }
            if canSteerCurrentDraft {
                runningSteerStrip
            }
            if supportsPersistent {
                PersistentStatus(session: session, isSubmitting: isSubmitting, showingPersistent: $showingPersistent,
                                 persistentTarget: $persistentTarget, answer: { openPersistentInput(for: $0, fromSend: false) },
                                 persistentTurn: persistentTurn)
                    .id(session.attachmentSelectionGeneration)
            }
            referenceAndBudgetBar
            if isReadingPhotos {
                ProgressView("正在处理图片 \(photoReadCompletedCount)/\(photoReadTotalCount)",
                             value: Double(photoReadCompletedCount), total: Double(max(1, photoReadTotalCount)))
                    .font(PIFont.meta)
                    .accessibilityIdentifier("composer.photoReadProgress")
            }
            if let notice = photoReadFailureNotice {
                HStack(alignment: .center, spacing: PISpacing.s8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(PIFont.meta)
                        .foregroundStyle(PIColor.warning)
                        .accessibilityHidden(true)
                    Text(notice).piMetadata()
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("composer.photoReadFailure")
                    Spacer(minLength: PISpacing.s4)
                    if photoReadNeedsConfirmation {
                        // U16：部分失败时不允许无提示发送子集，必须显式确认。
                        Button {
                            photoReadAcknowledged = true
                        } label: {
                            Text("仍要发送已读取的图片")
                                .font(PIFont.metaSmall.weight(.semibold))
                                .foregroundStyle(PIColor.accent)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, PISpacing.s8)
                                .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("composer.confirmPartialPhotos")
                    } else if photoReadSucceededCount == 0 {
                        // 全部失败：给出明确的关闭入口，保留“失败可见”而不是静默跳过。
                        Button {
                            photoReadFailureCount = 0
                        } label: {
                            Text("知道了")
                                .font(PIFont.metaSmall.weight(.semibold))
                                .foregroundStyle(PIColor.text2)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, PISpacing.s8)
                                .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("composer.dismissPhotoReadFailure")
                    }
                }
            }
            if !session.pendingAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: PISpacing.s8) {
                        ForEach(session.pendingAttachments, id: \.id) { attachment in
                            HStack(spacing: PISpacing.s4) {
                                Image(systemName: "photo")
                                    .accessibilityHidden(true)
                                Text(attachment.fileName)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .frame(maxWidth: 160, alignment: .leading)
                                Button {
                                    session.removeAttachment(id: attachment.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("移除附件")
                                .accessibilityIdentifier("composer.removeAttachment.\(attachment.id)")
                            }
                            .font(PIFont.meta)
                            .foregroundStyle(PIColor.text)
                            .padding(.leading, PISpacing.s12)
                            .padding(.trailing, PISpacing.s4)
                            .piGlassCapsule()
                        }
                    }
                }
            }
            PIComposerContainer(horizontalPadding: 5, verticalPadding: 5) {
                HStack(alignment: .bottom, spacing: PISpacing.s4) {
                composerActions
                    .photosPicker(isPresented: $showingPhotos, selection: $selectedPhotos,
                                  maxSelectionCount: max(1, 10 - session.pendingAttachments.count), matching: .images)
                .onChange(of: selectedPhotos) { _, items in
                    guard !items.isEmpty, let destination = session.imageDestination else { return }
                    photoReadTask?.cancel()
                    let photoSelection = UUID()
                    photoSelectionID = photoSelection
                    photoReadFailureCount = 0
                    photoReadSucceededCount = 0
                    photoReadAcknowledged = false
                    isReadingPhotos = true
                    photoReadCompletedCount = 0
                    photoReadTotalCount = items.count
                    photoReadTask = Task { @MainActor in
                        var failed = 0
                        var succeeded = 0
                        for item in items {
                            guard !Task.isCancelled, destination == session.imageDestination,
                                  photoSelectionID == photoSelection else { break }
                            // U16：读取失败不再静默跳过；计数后在输入栏上方明确呈现，
                            defer {
                                if photoSelectionID == photoSelection { photoReadCompletedCount += 1 }
                            }
                            // 部分失败必须确认后才能发送已读取的子集。
                            let data: Data
                            do {
                                guard let loaded = try await item.loadTransferable(type: Data.self) else {
                                    failed += 1
                                    continue
                                }
                                data = loaded
                            } catch {
                                failed += 1
                                continue
                            }
                            guard !Task.isCancelled, photoSelectionID == photoSelection,
                                  destination == session.imageDestination else { break }
                            guard let mime = imageMimeType(data) else {
                                // 不支持解码的格式（例如 HEIC）不能直接标成 JPEG。
                                failed += 1
                                continue
                            }
                            let ext = mime == "image/png" ? "png" : (mime == "image/webp" ? "webp" : "jpg")
                            let added = await session.addImage(
                                data: data,
                                mimeType: mime,
                                fileName: "photo-\(UUID().uuidString).\(ext)", to: destination
                            )
                            if added { succeeded += 1 } else { failed += 1 }
                        }
                        guard !Task.isCancelled, destination == session.imageDestination,
                              photoSelectionID == photoSelection else {
                            if photoSelectionID == photoSelection { cancelPhotoRead() }
                            return
                        }
                        isReadingPhotos = false
                        photoReadTask = nil
                        photoReadFailureCount = failed
                        photoReadSucceededCount = succeeded
                        photoReadAcknowledged = false
                        selectedPhotos = []
                    }
                }
                TextField("输入任务…", text: $session.draftText, axis: .vertical)
                    .lineLimit(1...(session.draftText.isEmpty ? 1 : 5))
                    .textFieldStyle(.plain)
                    .font(PIFont.body)
                    .foregroundStyle(PIColor.text)
                    .padding(.vertical, 8)
                    .frame(minHeight: PIMetrics.minHitTarget)
                    .disabled(!session.sendAdmission.isAllowed || session.attachedSessionId == nil)
                    .accessibilityLabel("输入任务")
                    .accessibilityHint(supportsProjectFiles ? "输入 @ 引用项目文件" : "")
                    .accessibilityIdentifier("conversation.composer")
                if supportsPromptEnhancement && (!session.trimmedDraft.isEmpty || enhancementID != nil) {
                    promptEnhancementButton
                        .transition(.opacity.combined(with: .scale(scale: 0.88)))
                }
                if showsQueueButton {
                    Button { Task { await session.interrupt() } } label: {
                        Image(systemName: "stop.fill").foregroundStyle(PIColor.danger)
                            .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                    }
                    .disabled(!session.canInterrupt)
                    .accessibilityIdentifier("conversation.interrupt")
                    .accessibilityLabel("中止")
                }
                Button {
                    if showsAbortButton {
                        PIHaptics.medium()
                        Task { await session.interrupt() }
                    } else {
                        if let target = pendingPersistentInput, session.nextPersistent == nil {
                            openPersistentInput(for: target, fromSend: true)
                        } else {
                            sendComposerDraft()
                        }
                    }
                } label: {
                    Group {
                        if isSubmitting && !showsAbortButton {
                            ProgressView().tint(PIColor.onAccent)
                        } else if showsQueueButton {
                            Text("排队")
                                .font(PIFont.captionStrong)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        } else {
                            Image(systemName: showsAbortButton ? "stop.fill" : "arrow.up")
                                .font(.subheadline.weight(.bold))
                        }
                    }
                        .foregroundStyle(sendButtonEnabled ? PIColor.onAccent : PIColor.text3)
                        .frame(minWidth: 36, minHeight: 36)
                        .padding(.horizontal, showsQueueButton ? PISpacing.s12 : 0)
                        .background(
                            (sendButtonEnabled || isSubmitting)
                                ? (showsAbortButton ? PIColor.danger : PIColor.accent)
                                : PIColor.surface3,
                            in: Capsule()
                        )
                        .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                        .contentShape(Rectangle())
                }
                .layoutPriority(1)
                .disabled(!sendButtonEnabled)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityIdentifier(showsAbortButton ? "conversation.interrupt" : "conversation.send")
                .accessibilityLabel(showsAbortButton ? "中止" : isSubmitting ? "正在提交" : showsQueueButton ? "排入下一轮" : "发送")
                .accessibilityHint(!showsAbortButton && session.isTurnRunning ? "排入下一轮，不会修改当前任务" : "")
                }
            }
            // 模型入口压在输入框下面：输入区是这一屏的操作焦点，
            // 会话模型只是补充信息，排在最后一行，不抢输入框上方的位置。
            if session.pendingApprovals.isEmpty {
                // 运行中的持续任务只在上方状态栏显示，普通任务仍可配置下一轮。
                composerConfiguration(showPersistentToggle: supportsPersistent && !(session.isTurnRunning && persistentTurn != nil))
            }
        }
        .padding(.horizontal, PIMetrics.pageMargin)
        .padding(.top, PISpacing.s4)
        .padding(.bottom, PISpacing.s8)
        .background(PIColor.page)
    }

    func cancelPhotoRead() {
        photoReadTask?.cancel()
        photoReadTask = nil
        photoSelectionID = UUID()
        selectedPhotos = []
        isReadingPhotos = false
        photoReadFailureCount = 0
        photoReadSucceededCount = 0
        photoReadAcknowledged = false
    }

    /// 用 ImageIO 判定真实格式，不能按扩展名或「非 PNG 即 JPEG」猜测。
    /// 只接受上传协议支持的 JPEG/PNG/WebP；HEIC 等返回 nil 由调用方明确拒绝。
    func imageMimeType(_ data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String? else { return nil }
        switch type {
        case "public.jpeg", "public.jpeg-2000": return "image/jpeg"
        case "public.png": return "image/png"
        case "org.webmproject.webp": return "image/webp"
        default: return nil
        }
    }

    @ViewBuilder
    var composerModelAvailabilityNotice: some View {
        if connection.state.isOnline, session.attachedSessionId != nil {
            switch session.modelAvailability {
            case .available:
                EmptyView()
            case .checking:
                PIStatusBanner(kind: .info, text: "正在检查模型可用性")
            case .unavailable(let reason), .unknown(let reason):
                PIStatusBanner(
                    kind: .warning,
                    text: "模型暂不可用",
                    detail: reason,
                    actionTitle: "选择其他模型",
                    action: { openModelServices() }
                )
                .accessibilityIdentifier("composer.modelAvailabilityWarning")
            }
        }
    }

    func sendComposerDraft() {
        guard canTapSend else { return }
        if let quoted = quotedSnippet {
            let prefix = "> \(quoted)\n\n"
            if !session.draftText.hasPrefix("> ") {
                session.draftText = prefix + session.draftText
            }
            quotedSnippet = nil
        }
        guard !isSubmitting, let intent = session.makeSendIntent() else { return }
        PIHaptics.light()
        cancelPromptEnhancement()
        let submission = UUID()
        submissionID = submission
        scrollToBottomRequest &+= 1
        // U11：点击瞬间冻结发送意图；模型可用性检查可能等待网络，
        // 期间切换会话/模型或继续编辑都由 send(expected:) 拒绝，不会误发。
        let instruction = session.trimmedDraft
        let isFirstInstruction = session.view.items.isEmpty
        // Freeze the title target at click time. Reading it after the
        // send await could generate a title for a newly switched session.
        let titleSessionID = session.attachedSessionId
        let titleHostID = model.currentHost?.id
        let titleGeneration = connection.currentConnectionGeneration
        Task {
            defer {
                if submissionID == submission { submissionID = nil }
            }
            let check = await refreshModelAvailability(reuseRecent: true)
            guard check != .superseded else { return }
            await session.send(expected: intent)
            if submissionID == submission { submissionID = nil }
            // 新建会话不再预填标题：首条指令成功发出后由 AI 生成。
            if isFirstInstruction, session.trimmedDraft.isEmpty,
               let titleSessionID, let titleHostID {
                await generateTitleIfNeeded(
                    instruction: instruction,
                    hostID: titleHostID,
                    sessionID: titleSessionID,
                    connectionGeneration: titleGeneration
                )
            }
        }
    }

    /// 发送按钮可用性：附件部分读取失败且未确认时禁止发送（U16）。
    var canTapSend: Bool {
        session.canSend && !session.isBusy && !isSubmitting && !isReadingPhotos && !photoReadNeedsConfirmation
            && (session.submissionReview == nil || session.submissionReview?.intent != session.makeSendIntent())
    }

    /// 输入框为空且会话有任务正在执行时，发送按钮切换成中止按钮；
    /// 一旦输入了内容（文字或附件），仍然保留发送按钮，点击即排队。
    var showsAbortButton: Bool {
        session.isTurnRunning
            && session.trimmedDraft.isEmpty
            && session.pendingAttachments.isEmpty
    }

    var sendButtonEnabled: Bool {
        showsAbortButton ? session.canInterrupt : canTapSend
    }

    var showsQueueButton: Bool { session.isTurnRunning && !showsAbortButton }

    /// 最近一次选图的读取失败提示；`nil` 表示没有失败。
    var photoReadFailureNotice: String? {
        guard photoReadFailureCount > 0 else { return nil }
        if photoReadSucceededCount > 0 {
            return "\(photoReadFailureCount) 张图片读取失败，已读取 \(photoReadSucceededCount) 张"
        }
        return "全部图片读取失败（\(photoReadFailureCount) 张），请重新选择图片。"
    }

    /// 部分失败且未确认：必须显式确认才能发送已读取的子集。
    var photoReadNeedsConfirmation: Bool {
        photoReadFailureCount > 0 && photoReadSucceededCount > 0 && !photoReadAcknowledged
    }

    /// 保留异常时直接打开会话模型配置的入口；无绑定文案只改成中性名称，不复述错误。
    var composerModelLabel: String {
        if selectedModelLabel == "模型未绑定" {
            switch session.modelAvailability {
            case .unavailable, .unknown:
                return "会话模型"
            default:
                break
            }
        }
        return selectedModelLabel
    }

    func composerConfiguration(showPersistentToggle: Bool) -> some View {
        let record = selectedModelRecord
        let levels = record?.thinkingLevels ?? []
        let hasQuickThinking = !levels.isEmpty
        let thinkingText = session.thinkingLevel?.rawValue ?? "思考"
        // 左侧已有独立思考档位快捷调节时，右侧模型胶囊不再重复拼接思考档位。
        let label = [composerModelLabel, session.permissionMode == .auto ? "全自动" : nil]
            .compactMap { $0 }
            .joined(separator: " · ")

        return HStack(spacing: PISpacing.s8) {
            if showPersistentToggle { PersistentToggle(session: session, model: model, isSubmitting: isSubmitting) }
            Spacer(minLength: 0)
            if hasQuickThinking, let record, let providerId = record.providerId {
                let declaredLevels = levels.compactMap(RACPThinkingLevel.init(rawValue:))
                let support = ThinkingLevelSupport(
                    declared: declaredLevels,
                    defaultLevel: record.defaultThinkingLevel.flatMap(RACPThinkingLevel.init(rawValue:))
                )
                let thinkingDisabled = session.isTurnRunning || session.isBusy || !session.isOnline
                Menu {
                    ForEach(levels, id: \.self) { raw in
                        Button {
                            guard let parsed = RACPThinkingLevel(rawValue: raw) else { return }
                            PIHaptics.selection()
                            Task {
                                await session.configure(
                                    providerId: providerId,
                                    modelId: record.modelId,
                                    thinkingLevel: parsed,
                                    thinkingSupport: support
                                )
                            }
                        } label: {
                            if session.thinkingLevel?.rawValue == raw {
                                Label(raw, systemImage: "checkmark")
                            } else {
                                Text(raw)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "brain")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(thinkingDisabled ? PIColor.text3 : PIColor.accent)
                            .accessibilityHidden(true)
                        Text(thinkingText)
                            .font(PIFont.captionStrong)
                            .foregroundStyle(thinkingDisabled ? PIColor.text3 : PIColor.text2)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(PIColor.text3)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, PISpacing.s8)
                    .frame(minHeight: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
                }
                .disabled(thinkingDisabled)
                .accessibilityIdentifier("composer.thinkingQuickMenu")
                .accessibilityLabel("思考档位 · \(thinkingText)")
            }

            PIComposerModelChip(
                title: label,
                usesGlassCapsule: false,
                isEnabled: !(session.isTurnRunning || session.isBusy || !session.isOnline),
                accessibilityLabelText: label,
                accessibilityHintText: "打开会话配置",
                identifier: "composer.modelChip"
            ) {
                showingConfig = true
            }
        }
    }

    var selectedModelRecord: ModelRecord? {
        guard let providerID = session.selectedProviderId,
              let modelID = session.selectedModelId
        else { return nil }
        for group in model.currentModelGroups where group.providerId == providerID {
            if let record = group.models.first(where: { $0.modelId.utf8.elementsEqual(modelID.utf8) }) {
                return record
            }
        }
        return nil
    }

    /// 提示词增强快捷按钮：有草稿时自动出现在发送键左侧，零常驻拥挤感。
    var promptEnhancementButton: some View {
        Button {
            PIHaptics.light()
            requestPromptEnhancement()
        } label: {
            Group {
                if enhancementID != nil {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "sparkles")
                        .font(.system(size: 15, weight: .semibold))
                }
            }
            .foregroundStyle(canRequestEnhancement ? PIColor.accent : PIColor.text3)
            .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(PIPressableButtonStyle())
        .disabled(!canRequestEnhancement)
        .accessibilityLabel("优化提示词")
        .accessibilityHint("预览改写结果，不会直接发送")
        .accessibilityIdentifier("conversation.enhancePrompt")
    }

    func quotedReplyStrip(_ excerpt: String) -> some View {
        HStack(spacing: PISpacing.s8) {
            Rectangle()
                .fill(PIColor.accent)
                .frame(width: 2.5, height: 18)
                .clipShape(Capsule())
                .accessibilityHidden(true)
            Text(excerpt).piMetadata()
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                PIHaptics.selection()
                quotedSnippet = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(PIColor.text3)
                    .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("取消引用")
        }
        .padding(.leading, PISpacing.s12)
        .piContentSurface(cornerRadius: PIRadius.control)
        .accessibilityIdentifier("composer.quotedReply")
    }

    var runningSteerStrip: some View {
        HStack(spacing: PISpacing.s8) {
            Button {
                PIHaptics.medium()
                triggerSteerCurrentDraft()
            } label: {
                Label(
                    session.pendingAttachments.isEmpty ? "引导当前任务" : "引导当前任务（仅文字）",
                    systemImage: "arrow.turn.down.right"
                )
                .font(PIFont.captionStrong)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(PIColor.accent)
                .padding(.horizontal, PISpacing.s12)
                .padding(.vertical, 7)
                .piGlassCapsule(isInteractive: true, accented: true)
            }
            .buttonStyle(PIPressableButtonStyle())
            .accessibilityIdentifier("conversation.steerTurn")

            Text("或点右侧「排队」进入下一轮")
                .font(PIFont.metaSmall)
                .foregroundStyle(PIColor.text3)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }

    /// 离线草稿暂存栏：离线查看缓存会话时允许随时记下思路，联网附着后自动带入输入栏。
    func offlineDraftComposer(hostID: UUID, sessionID: String) -> some View {
        let key = "\(hostID.uuidString):\(sessionID)"
        return VStack(alignment: .leading, spacing: PISpacing.s4) {
            PIComposerContainer(horizontalPadding: 10, verticalPadding: 4) {
                HStack(alignment: .bottom, spacing: PISpacing.s8) {
                    Image(systemName: "square.and.pencil")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(PIColor.text3)
                        .frame(width: 30, height: PIMetrics.minHitTarget)
                        .accessibilityHidden(true)
                    TextField("离线暂存草稿，联网后自动带入…", text: $offlineDraftText, axis: .vertical)
                        .lineLimit(1...4)
                        .textFieldStyle(.plain)
                        .font(PIFont.body)
                        .foregroundStyle(PIColor.text)
                        .padding(.vertical, 8)
                        .frame(minHeight: PIMetrics.minHitTarget)
                        .accessibilityLabel("离线暂存草稿")
                        .accessibilityIdentifier("conversation.offlineDraftComposer")
                    if !offlineDraftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        PIStatusPill(text: "已暂存", tone: .accent)
                            .padding(.bottom, 10)
                    }
                }
            }
        }
        .padding(.horizontal, PIMetrics.pageMargin)
        .padding(.top, PISpacing.s4)
        .padding(.bottom, PISpacing.s8)
        .background(PIColor.page)
        .onAppear {
            if offlineDraftSessionKey != key {
                offlineDraftSessionKey = key
                offlineDraftText = model.offlineDraft(hostID: hostID, sessionID: sessionID)
            }
        }
        .onChange(of: key) { _, newKey in
            offlineDraftSessionKey = newKey
            offlineDraftText = model.offlineDraft(hostID: hostID, sessionID: sessionID)
        }
        .onChange(of: offlineDraftText) { _, newValue in
            guard offlineDraftSessionKey == key else { return }
            model.setOfflineDraft(newValue, hostID: hostID, sessionID: sessionID)
        }
    }

    /// 收起键盘：输入框没有 `@FocusState`，直接让当前第一响应者 resign。
    func dismissKeyboard() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }

    /// 新建会话的首条指令发出后，让服务器用当前模型生成一个短标题。
    ///
    /// 已经是用户命名 / 已生成过标题的会话不会再调用；旧版 PI-adaptor 没有
    /// `session/suggest-title` 时会退回指令首行，避免会话一直叫「New session」。
    func generateTitleIfNeeded(
        instruction: String,
        hostID: UUID,
        sessionID: String,
        connectionGeneration: Int
    ) async {
        guard model.currentHost?.id == hostID,
              session.attachedSessionId == sessionID,
              connection.currentConnectionGeneration == connectionGeneration
        else { return }
        let current = model.sessionDisplayTitle(
            hostID: hostID,
            sessionID: sessionID,
            fallback: session.attachedSummary?.title ?? ""
        )
        let normalizedCurrent = current.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedCurrent.isEmpty
            || normalizedCurrent == "New session"
            || normalizedCurrent == "新会话"
        else { return }

        // 没有绑定的 provider/model 时不调用服务器：直接用指令首行兜底，
        // 不让新会话一直停留在「新会话」。
        var title: String?
        if let providerID = session.selectedProviderId,
           let modelID = session.selectedModelId {
            let credential = await session.providerCredential?(providerID)
            let binding = credential?.baseURL.flatMap { baseURL in
                baseURL.isEmpty ? nil : RACPProviderKeyBinding(providerId: providerID, baseUrl: baseURL)
            }
            do {
                title = try await connection.suggestSessionTitle(
                    sessionId: sessionID,
                    instruction: instruction,
                    providerId: providerID,
                    modelId: modelID,
                    apiKey: binding == nil ? nil : credential?.value,
                    providerBinding: binding,
                    thinkingLevel: session.thinkingLevel?.rawValue
                )
            } catch {
                title = nil
            }
        }
        let cleaned = sanitizedTitle(title) ?? localFallbackTitle(instruction)
        guard !cleaned.isEmpty else { return }
        // The user may have renamed the session or switched away while the
        // suggestion was in flight; never overwrite a manual title.
        guard model.currentHost?.id == hostID,
              session.attachedSessionId == sessionID,
              connection.currentConnectionGeneration == connectionGeneration
        else { return }
        let latest = model.sessionDisplayTitle(
            hostID: hostID,
            sessionID: sessionID,
            fallback: session.attachedSummary?.title ?? ""
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard latest.isEmpty || latest == "New session" || latest == "新会话" else { return }
        guard model.renameSession(hostID: hostID, sessionID: sessionID, title: cleaned) else { return }
        // 本机标题先生效；服务器写入失败不回滚本机名称，下次打开仍能看到。
        await model.syncSessionTitle(hostID: hostID, sessionID: sessionID, title: cleaned)
    }

    func sanitizedTitle(_ raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”‘’。.，,：:；;"))
        value = value.replacingOccurrences(of: "\n", with: " ")
        let collapsed = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        return collapsed.count <= 30 ? collapsed : String(collapsed.prefix(30)) + "…"
    }

    func localFallbackTitle(_ instruction: String) -> String {
        let firstLine = instruction.split(whereSeparator: \.isNewline).first.map(String.init) ?? instruction
        let collapsed = firstLine.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty else { return "" }
        return collapsed.count <= 24 ? collapsed : String(collapsed.prefix(24)) + "…"
    }

}

private struct AttachmentReadSource {
    let key: AttachmentImageKey
    let read: AttachmentImageLoader.Read

    static func current(attachment: RACPV2Attachment, hostID: UUID?, client: RACPClient?) -> Self? {
        guard let hostID else { return nil }
        if let client {
            return Self(
                key: AttachmentImageKey(hostID: hostID, connectionID: ObjectIdentifier(client), attachment: attachment),
                read: { offset, length in
                    try await client.readImageAttachment(attachmentId: attachment.id, offset: offset, length: length)
                }
            )
        }
#if DEBUG
        if let fixture = UITestFixture.stabilityImageSource(attachment: attachment, hostID: hostID) {
            return Self(key: fixture.key, read: fixture.read)
        }
#endif
        return nil
    }
}

struct AttachmentThumbnailView: View {
    let attachment: RACPV2Attachment
    @Environment(ConnectionModel.self) private var connection
    @Environment(AppModel.self) private var model
    @State private var uiImage: UIImage?
    @State private var isLoading = false
    @State private var loadFailed = false
    @State private var showingDetail = false
    @State private var loadID = UUID()

    private var source: AttachmentReadSource? {
        AttachmentReadSource.current(attachment: attachment, hostID: model.currentHost?.id, client: connection.activeClient)
    }

    private var key: AttachmentImageKey? { source?.key }

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s4) {
            if let uiImage {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 200)
                    .cornerRadius(PIRadius.control)
                    .onTapGesture { showingDetail = true }
                    .accessibilityLabel("查看图片")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("conversation.attachment.\(attachment.id)")
            } else if isLoading {
                ProgressView().frame(height: 100)
            } else if loadFailed {
                // 只有图标带状态色，文案走中性色（quiet-v2：状态色不染正文）。
                HStack(spacing: PISpacing.s8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PIColor.danger)
                        .accessibilityHidden(true)
                    Text("图片加载失败").piMetadata()
                }
                    .accessibilityIdentifier("conversation.attachment.\(attachment.id).error")
            } else {
                Label(attachment.fileName, systemImage: "photo")
                    .font(PIFont.meta)
                    .padding(PISpacing.s8)
                    .background(PIColor.surface2, in: RoundedRectangle(cornerRadius: PIRadius.control))
            }
        }
        .task(id: key) { await loadImage() }
        .onChange(of: key) { _, newKey in
            if newKey == nil {
                showingDetail = false
            }
        }
        .onDisappear {
            loadID = UUID()
            uiImage = nil
            isLoading = false
            showingDetail = false
        }
        .sheet(isPresented: $showingDetail) {
            if let source {
                AttachmentImageDetail(attachment: attachment, key: source.key, read: source.read, session: connection.session)
            } else {
                Color.clear
                    .onAppear { showingDetail = false }
            }
        }
    }

    private func loadImage() async {
        let requestID = UUID()
        loadID = requestID
        uiImage = nil
        loadFailed = false
        isLoading = false
        guard let source else { return }
        let key = source.key
        isLoading = true
        defer { if loadID == requestID { isLoading = false } }
        do {
            let bitmap = try await AttachmentImageLoader.shared.thumbnail(key: key, attachment: attachment, read: source.read)
            guard !Task.isCancelled, loadID == requestID, self.key == key else { return }
            uiImage = UIImage(cgImage: bitmap.image)
        } catch is CancellationError {
            // A disappearing row has no failure to present.
        } catch {
            guard !Task.isCancelled, loadID == requestID, self.key == key else { return }
            loadFailed = true
        }
    }
}

private struct AttachmentImageDetail: View {
    let attachment: RACPV2Attachment
    let key: AttachmentImageKey
    let read: AttachmentImageLoader.Read
    let session: SessionController
    @Environment(ConnectionModel.self) private var connection
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var content: AttachmentImageContent?
    @State private var failed = false

    private var isCurrent: Bool {
        session.attachedSessionId == key.sessionID
            && AttachmentReadSource.current(attachment: attachment, hostID: model.currentHost?.id,
                                            client: connection.activeClient)?.key == key
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: PISpacing.s16) {
                if let content {
                    let image = Image(uiImage: UIImage(cgImage: content.bitmap.image))
                    image.resizable().scaledToFit()
                        .padding(PIMetrics.pageMargin)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("conversation.attachment.detailImage")
                        .accessibilityLabel("原图")
#if DEBUG
                    Text(verbatim: "width=\(content.bitmap.image.width),height=\(content.bitmap.image.height),bytes=\(content.original.count)")
                        .font(.system(size: 1)).frame(width: 1, height: 1).clipped()
                        .accessibilityIdentifier("conversation.attachment.debugDetailContent")
#endif
                    shareLink(for: content, previewImage: image)
                        .buttonStyle(PIFilledButtonStyle())
                        .padding(.horizontal, PIMetrics.pageMargin)
                        .padding(.bottom, PISpacing.s16)
                        .accessibilityIdentifier("conversation.attachment.shareOriginal")
                } else if failed {
                    PIEmptyState(title: "图片加载失败", icon: "exclamationmark.triangle")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView("正在读取原图…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .piPageBackground()
            .navigationTitle(attachment.fileName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("关闭") { dismiss() }
                    .accessibilityIdentifier("conversation.attachment.closeDetail")
            }
        }
        .task(id: isCurrent) {
            guard isCurrent else { content = nil; dismiss(); return }
            do {
                let loaded = try await AttachmentImageLoader.shared.detail(attachment: attachment, read: read)
                guard !Task.isCancelled, isCurrent else { return }
                content = loaded
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled, isCurrent { failed = true }
            }
        }
        .onDisappear { content = nil }
    }

    @ViewBuilder
    private func shareLink(
        for content: AttachmentImageContent,
        previewImage: Image
    ) -> some View {
        let format = AttachmentShareFormat(
            mimeType: attachment.mimeType,
            fileName: attachment.fileName
        )
        let fileName = format.normalizedFileName(attachment.fileName)
        let preview = SharePreview(fileName, image: previewImage)
        switch format {
        case .png:
            ShareLink(
                item: AttachmentOriginal<PNGOriginalContentType>(
                    data: content.original,
                    fileName: fileName
                ),
                preview: preview
            ) {
                shareLabel
            }
        case .jpeg:
            ShareLink(
                item: AttachmentOriginal<JPEGOriginalContentType>(
                    data: content.original,
                    fileName: fileName
                ),
                preview: preview
            ) {
                shareLabel
            }
        case .webp:
            ShareLink(
                item: AttachmentOriginal<WebPOriginalContentType>(
                    data: content.original,
                    fileName: fileName
                ),
                preview: preview
            ) {
                shareLabel
            }
        }
    }

    private var shareLabel: some View {
        Label("保存或分享图片", systemImage: "square.and.arrow.up")
            .font(PIFont.button)
    }
}

