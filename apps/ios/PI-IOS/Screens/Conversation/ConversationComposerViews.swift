import SwiftUI
import UIKit
import QuartzCore
import PhotosUI
import CoreTransferable
import ImageIO
import PIiOSCore
import PIiOSNet

extension ConversationScreen {
    // MARK: - 输入栏

    var composer: some View {
        VStack(alignment: .leading, spacing: PISpacing.s4) {
            if session.pendingApprovals.isEmpty && !session.isTurnRunning { composerModelAvailabilityNotice }
            if let review = session.submissionReview, review.intent == session.makeSendIntent() {
                Button("已核对记录，允许下次作为新指令发送") {
                    Task { await session.confirmReviewedSubmission(review) }
                }
                .font(PIFont.meta)
                .disabled(session.isBusy || !session.sendAdmission.isAllowed)
                .accessibilityIdentifier("composer.reviewSubmission")
            }
            if enhancementID != nil {
                HStack(spacing: PISpacing.s8) {
                    ProgressView().controlSize(.small)
                    Text("正在优化提示词…")
                        .font(PIFont.caption)
                        .foregroundStyle(PIColor.text2)
                }
                .padding(.horizontal, PISpacing.s4)
            }
            if let quoted = quotedSnippet {
                quotedReplyStrip(quoted)
            }
            if voiceInput.state.isListening {
                voiceListeningStrip
            } else if case .error(let message) = voiceInput.state {
                HStack(spacing: PISpacing.s8) {
                    Image(systemName: "mic.slash")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PIColor.warning)
                    Text(message)
                        .font(PIFont.meta)
                        .foregroundStyle(PIColor.text2)
                    Spacer(minLength: 0)
                    Button("知道了") { voiceInput.dismissError() }
                        .font(PIFont.metaSmall.weight(.semibold))
                        .foregroundStyle(PIColor.accent)
                }
                .padding(.horizontal, PISpacing.s12)
                .padding(.vertical, 6)
                .background(PIColor.warningSoft, in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous))
            }
            if canSteerCurrentDraft {
                runningSteerStrip
            }
            referenceAndBudgetBar
            if isReadingPhotos {
                ProgressView("正在处理图片 \(photoReadCompletedCount)/\(photoReadTotalCount)",
                             value: Double(photoReadCompletedCount), total: Double(max(1, photoReadTotalCount)))
                    .font(PIFont.meta)
                    .accessibilityIdentifier("composer.photoReadProgress")
            }
            if let notice = photoReadFailureNotice {
                HStack(alignment: .top, spacing: PISpacing.s8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(PIFont.meta)
                        .foregroundStyle(PIColor.warning)
                        .accessibilityHidden(true)
                    Text(notice)
                        .font(PIFont.meta)
                        .foregroundStyle(PIColor.text2)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("composer.photoReadFailure")
                    Spacer(minLength: PISpacing.s4)
                    if photoReadNeedsConfirmation {
                        // U16：部分失败时不允许无提示发送子集，必须显式确认。
                        Button("仍要发送已读取的图片") {
                            photoReadAcknowledged = true
                        }
                        .font(PIFont.metaSmall.weight(.semibold))
                        .foregroundStyle(PIColor.accent)
                        .accessibilityIdentifier("composer.confirmPartialPhotos")
                    } else if photoReadSucceededCount == 0 {
                        // 全部失败：给出明确的关闭入口，保留“失败可见”而不是静默跳过。
                        Button("知道了") {
                            photoReadFailureCount = 0
                        }
                        .font(PIFont.metaSmall.weight(.semibold))
                        .foregroundStyle(PIColor.text2)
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
                                Text(attachment.fileName)
                                    .lineLimit(1)
                                Button {
                                    session.removeAttachment(id: attachment.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("移除附件")
                                .accessibilityIdentifier("composer.removeAttachment.\(attachment.id)")
                            }
                            .font(PIFont.meta)
                            .padding(.horizontal, PISpacing.s8)
                            .padding(.vertical, PISpacing.s4)
                            .background(PIColor.surface2, in: Capsule())
                        }
                    }
                }
            }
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
                    .frame(minHeight: PIMetrics.minHitTarget)
                    .disabled(!session.sendAdmission.isAllowed || session.attachedSessionId == nil)
                    .accessibilityLabel("输入任务")
                    .accessibilityHint(supportsProjectFiles ? "输入 @ 引用项目文件" : "")
                    .accessibilityIdentifier("conversation.composer")
                if showsSmartEnhancementSlot {
                    promptEnhancementButton
                        .transition(.opacity.combined(with: .scale(scale: 0.88)))
                } else {
                    voiceButton
                        .transition(.opacity.combined(with: .scale(scale: 0.88)))
                }
                Button {
                    if showsAbortButton {
                        PIHaptics.medium()
                        Task { await session.interrupt() }
                    } else {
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
                        voiceInput.cancel()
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
                } label: {
                    Group {
                        if isSubmitting {
                            ProgressView().tint(PIColor.onAccent)
                        } else if showsQueueButton {
                            Text("排队").font(PIFont.captionStrong).lineLimit(1)
                        } else {
                            Image(systemName: showsAbortButton ? "stop.fill" : "arrow.up")
                                .font(.system(size: 15, weight: .bold))
                        }
                    }
                        .foregroundStyle(sendButtonEnabled ? PIColor.onAccent : PIColor.text3)
                        .frame(minWidth: 36, minHeight: 36)
                        .padding(.horizontal, showsQueueButton ? PISpacing.s8 : 0)
                        .background(
                            (sendButtonEnabled || isSubmitting)
                                ? (showsAbortButton ? PIColor.danger : PIColor.accent)
                                : PIColor.surface3,
                            in: Capsule()
                        )
                        .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                        .contentShape(Rectangle())
                }
                .disabled(!sendButtonEnabled)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityIdentifier(showsAbortButton ? "conversation.interrupt" : "conversation.send")
                .accessibilityLabel(isSubmitting ? "正在提交" : showsAbortButton ? "中止" : showsQueueButton ? "排入下一轮" : "发送")
                .accessibilityHint(!showsAbortButton && session.isTurnRunning ? "排入下一轮，不会修改当前任务" : "")
            }
            .padding(.leading, 5)
            .padding(.trailing, 5)
            .padding(.vertical, 5)
            .accessibilityElement(children: .contain)
            .piGlassSurface(
                cornerRadius: 26,
                style: .regular,
                fallback: AnyShapeStyle(PIColor.surface),
                hairline: PIColor.separator
            )
            .shadow(color: PIColor.floatingShadow, radius: 14, y: 4)
            // 模型入口压在输入框下面：输入区是这一屏的操作焦点，
            // 会话模型只是补充信息，排在最后一行，不抢输入框上方的位置。
            if session.pendingApprovals.isEmpty { composerConfiguration }
        }
        .padding(.horizontal, PIMetrics.pageMargin)
        .padding(.top, PISpacing.s4)
        // 外层 VStack 已忽略底部容器安全区（键盘仍正常避让）：
        // 显示模型 chip 时，chip 靠右与正中 home indicator 错开，留 4pt 呼吸；
        // 审批期间隐藏 chip 时多留底边距，避免输入胶囊贴上 home indicator。
        .padding(.bottom, session.pendingApprovals.isEmpty ? PISpacing.s4 : PISpacing.s16)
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
        !isSubmitting && (showsAbortButton
            ? session.canInterrupt && !session.isBusy
            : canTapSend)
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

    var composerConfiguration: some View {
        let level = selectedModelDeclaresThinking ? session.thinkingLevel?.rawValue : nil
        let label = [composerModelLabel, level, session.permissionMode == .auto ? "全自动" : nil].compactMap { $0 }.joined(separator: " · ")
        let levels = selectedModelThinkingLevels
        return HStack(spacing: PISpacing.s8) {
            Spacer(minLength: 0)
            if !levels.isEmpty {
                Menu {
                    ForEach(levels, id: \.self) { raw in
                        Button {
                            guard let parsed = RACPThinkingLevel(rawValue: raw) else { return }
                            PIHaptics.selection()
                            Task { await session.configure(thinkingLevel: parsed) }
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
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(PIColor.accent)
                            .accessibilityHidden(true)
                        Text(session.thinkingLevel?.rawValue ?? "思考")
                            .font(PIFont.metaSmall.weight(.semibold))
                            .foregroundStyle(PIColor.text2)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(PIColor.surface2.opacity(0.75), in: Capsule())
                    .frame(minHeight: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
                }
                .disabled(session.isTurnRunning || session.isBusy || !session.isOnline)
                .accessibilityIdentifier("composer.thinkingQuickMenu")
                .accessibilityLabel("切换思考档位")
            }

            Button {
                PIHaptics.selection()
                showingConfig = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(PIColor.text3)
                        .accessibilityHidden(true)
                    Text(label).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(PIColor.text3)
                        .accessibilityHidden(true)
                }
                .font(PIFont.captionStrong)
                .foregroundStyle(PIColor.text2)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(PIColor.surface2.opacity(0.75), in: Capsule())
                .frame(minHeight: PIMetrics.minHitTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(PIPressableButtonStyle())
            .disabled(session.isTurnRunning || session.isBusy || !session.isOnline)
            .accessibilityIdentifier("composer.modelChip")
            .accessibilityLabel(label)
            .accessibilityHint("打开会话配置")
        }
    }

    var selectedModelThinkingLevels: [String] {
        guard let providerID = session.selectedProviderId,
              let modelID = session.selectedModelId
        else { return [] }
        for group in model.currentModelGroups where group.providerId == providerID {
            if let record = group.models.first(where: { $0.modelId.utf8.elementsEqual(modelID.utf8) }) {
                return record.thinkingLevels
            }
        }
        return []
    }

    /// 方案 A：发送键左侧单槽智能切换——空草稿（或录音中）显示语音键，输入文字后切换为 ✦ 提示词强化。
    var showsSmartEnhancementSlot: Bool {
        supportsPromptEnhancement
            && !voiceInput.state.isListening
            && (!session.trimmedDraft.isEmpty || enhancementID != nil)
    }

    /// 提示词增强快捷按钮：有草稿时自动占据发送键左侧黄金位，零常驻拥挤感。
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
            .frame(width: 34, height: 34)
            .background(
                canRequestEnhancement ? PIColor.accentSoft : Color.clear,
                in: Circle()
            )
            .frame(minWidth: 36, minHeight: PIMetrics.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(PIPressableButtonStyle())
        .disabled(!canRequestEnhancement)
        .accessibilityLabel("优化提示词")
        .accessibilityHint("预览改写结果，不会直接发送")
        .accessibilityIdentifier("conversation.enhancePrompt")
    }

    /// 原生端侧语音输入按钮（零第三方接口）。
    var voiceButton: some View {
        let listening = voiceInput.state.isListening
        return Button {
            voiceInput.toggle { spoken in
                let existing = session.draftText.trimmingCharacters(in: .whitespacesAndNewlines)
                session.draftText = existing.isEmpty ? spoken : "\(session.draftText) \(spoken)"
            }
        } label: {
            Image(systemName: listening ? "waveform.circle.fill" : "mic")
                .font(.system(size: listening ? 18 : 15, weight: .semibold))
                .foregroundStyle(listening ? PIColor.danger : PIColor.text2)
                .frame(width: 32, height: 34)
                .frame(minHeight: PIMetrics.minHitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(PIPressableButtonStyle())
        .disabled(!session.sendAdmission.isAllowed || session.attachedSessionId == nil)
        .accessibilityLabel(listening ? "完成语音输入" : "语音输入")
        .accessibilityIdentifier("conversation.voiceInput")
    }

    var voiceListeningStrip: some View {
        HStack(spacing: PISpacing.s8) {
            HStack(spacing: 3) {
                ForEach(Array(voiceInput.levels.enumerated()), id: \.offset) { _, level in
                    Capsule()
                        .fill(PIColor.danger)
                        .frame(width: 3, height: max(6, level * 18))
                }
            }
            .frame(height: 18)
            .accessibilityHidden(true)

            Text(voiceInput.transcript.isEmpty ? "请说出指令…" : voiceInput.transcript)
                .font(PIFont.caption)
                .foregroundStyle(PIColor.text)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button("取消") {
                PIHaptics.selection()
                voiceInput.cancel()
            }
            .font(PIFont.metaSmall.weight(.semibold))
            .foregroundStyle(PIColor.text2)

            Button("填入") {
                voiceInput.finish { spoken in
                    let existing = session.draftText.trimmingCharacters(in: .whitespacesAndNewlines)
                    session.draftText = existing.isEmpty ? spoken : "\(session.draftText) \(spoken)"
                }
            }
            .font(PIFont.metaSmall.weight(.semibold))
            .foregroundStyle(PIColor.accent)
        }
        .padding(.horizontal, PISpacing.s12)
        .padding(.vertical, 8)
        .piGlassSurface(
            cornerRadius: PIRadius.control,
            tint: PIColor.dangerSoft.opacity(0.6),
            fallback: AnyShapeStyle(PIColor.surface),
            hairline: PIColor.danger.opacity(0.25)
        )
        .accessibilityIdentifier("composer.voiceStrip")
    }

    func quotedReplyStrip(_ excerpt: String) -> some View {
        HStack(spacing: PISpacing.s8) {
            Rectangle()
                .fill(PIColor.accent)
                .frame(width: 2.5, height: 18)
                .clipShape(Capsule())
                .accessibilityHidden(true)
            Text(excerpt)
                .font(PIFont.meta)
                .foregroundStyle(PIColor.text2)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                PIHaptics.selection()
                quotedSnippet = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(PIColor.text3)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("取消引用")
        }
        .padding(.horizontal, PISpacing.s12)
        .padding(.vertical, 6)
        .background(PIColor.surface2, in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous))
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
                .foregroundStyle(PIColor.accent)
                .padding(.horizontal, PISpacing.s12)
                .padding(.vertical, 7)
                .piGlassCapsule(
                    isInteractive: true,
                    tint: PIColor.accentSoft,
                    fallback: AnyShapeStyle(PIColor.accentSoft),
                    hairline: PIColor.accent.opacity(0.28)
                )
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
            HStack(spacing: PISpacing.s8) {
                Image(systemName: "square.and.pencil")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PIColor.text3)
                    .frame(width: 30, height: 30)
                    .accessibilityHidden(true)
                TextField("离线暂存草稿，联网后自动带入…", text: $offlineDraftText, axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.plain)
                    .font(PIFont.body)
                    .foregroundStyle(PIColor.text)
                    .frame(minHeight: PIMetrics.minHitTarget)
                    .accessibilityLabel("离线暂存草稿")
                    .accessibilityIdentifier("conversation.offlineDraftComposer")
                if !offlineDraftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("已暂存")
                        .font(PIFont.metaSmall.weight(.semibold))
                        .foregroundStyle(PIColor.accent)
                        .padding(.horizontal, PISpacing.s8)
                        .padding(.vertical, 4)
                        .background(PIColor.accentSoft, in: Capsule())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .piGlassSurface(
                cornerRadius: 24,
                style: .regular,
                fallback: AnyShapeStyle(PIColor.surface),
                hairline: PIColor.separator
            )
        }
        .padding(.horizontal, PIMetrics.pageMargin)
        .padding(.top, PISpacing.s4)
        .padding(.bottom, PISpacing.s16)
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

    var selectedModelDeclaresThinking: Bool {
        guard let providerID = session.selectedProviderId,
              let modelID = session.selectedModelId
        else { return false }
        for group in model.currentModelGroups where group.providerId == providerID {
            if let record = group.models.first(where: { $0.modelId.utf8.elementsEqual(modelID.utf8) }) {
                return !record.thinkingLevels.isEmpty
            }
        }
        return false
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
            let credential = session.providerCredential?(providerID)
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
    @EnvironmentObject private var connection: ConnectionModel
    @EnvironmentObject private var model: AppModel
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
                    Text("图片加载失败")
                        .font(PIFont.meta)
                        .foregroundStyle(PIColor.text2)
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
    @ObservedObject var session: SessionController
    @EnvironmentObject private var connection: ConnectionModel
    @EnvironmentObject private var model: AppModel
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
            VStack {
                if let content {
                    let image = Image(uiImage: UIImage(cgImage: content.bitmap.image))
                    image.resizable().scaledToFit().padding()
                        .accessibilityIdentifier("conversation.attachment.detailImage")
                        .accessibilityLabel("原图")
#if DEBUG
                    Text(verbatim: "width=\(content.bitmap.image.width),height=\(content.bitmap.image.height),bytes=\(content.original.count)")
                        .font(.system(size: 1)).frame(width: 1, height: 1).clipped()
                        .accessibilityIdentifier("conversation.attachment.debugDetailContent")
#endif
                    shareLink(for: content, previewImage: image)
                        .buttonStyle(.borderedProminent)
                        .padding()
                        .accessibilityIdentifier("conversation.attachment.shareOriginal")
                } else if failed {
                    Label("图片加载失败", systemImage: "exclamationmark.triangle")
                } else {
                    ProgressView("正在读取原图…")
                }
            }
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
    }
}

