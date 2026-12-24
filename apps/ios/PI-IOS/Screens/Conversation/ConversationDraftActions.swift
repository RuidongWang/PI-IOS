import SwiftUI
import PIiOSCore

struct EnhancedComposerDraft: Identifiable {
    let id = UUID()
    let intent: SendIntent
    let original: String
    let text: String
}

extension ConversationScreen {
    var supportsPromptEnhancement: Bool {
        connection.info?.capabilities?.value(at: ["promptEnhancement"])?.boolValue == true
    }

    var canRequestEnhancement: Bool {
        supportsPromptEnhancement && session.isOnline && session.openingSessionID == nil
            && session.attachedSessionId != nil && session.selectedProviderId != nil && session.selectedModelId != nil
            && !session.trimmedDraft.isEmpty && session.trimmedDraft.utf8.count <= SessionController.composerActionMaxBytes
            && !session.isBusy && !isSubmitting && enhancementID == nil
    }

    var canSteerCurrentDraft: Bool {
        connection.info?.capabilities?.value(at: ["turnSteering"])?.boolValue == true
            && session.openingSessionID == nil
            && session.isOnline
            && session.runningTurnId != nil
            && session.view.activeTurn?.compact != true
            && !session.trimmedDraft.isEmpty
            && session.canSteerDraft
            && !isSubmitting
            && !isReadingPhotos
            && !photoReadNeedsConfirmation
    }

    func triggerSteerCurrentDraft() {
        guard canSteerCurrentDraft, let intent = session.makeSendIntent(), let turnID = session.runningTurnId else { return }
        cancelPromptEnhancement()
        voiceInput.cancel()
        Task { await session.steerDraft(expected: intent, turnID: turnID) }
    }

    var composerActions: some View {
        Menu {
            Button("添加图片", systemImage: "photo") { showingPhotos = true }
                .disabled(isReadingPhotos || session.pendingAttachments.count >= 10)
                .accessibilityIdentifier("composer.addPhoto")
            if !session.trimmedDraft.isEmpty {
                Button("语音追加", systemImage: "mic") {
                    voiceInput.toggle { spoken in
                        let existing = session.draftText.trimmingCharacters(in: .whitespacesAndNewlines)
                        session.draftText = existing.isEmpty ? spoken : "\(session.draftText) \(spoken)"
                    }
                }
                .accessibilityIdentifier("composer.voiceAppend")
            }
            if supportsProjectFiles {
                Button("引用项目文件", systemImage: "at") { openFilePicker() }
                    .accessibilityIdentifier("composer.referenceFile")
            }
            if supports("turnBudget") {
                Button("设置任务预算", systemImage: "gauge.with.dots.needle.50percent") {
                    dismissKeyboard()
                    showingBudget = true
                }
                .disabled(session.isBusy || isSubmitting)
                .accessibilityIdentifier("conversation.setBudget")
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(PIColor.text)
                .frame(width: 34, height: 34)
                .background(PIColor.surface2, in: Circle())
                .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                .contentShape(Rectangle())
        }
        .disabled(!session.sendAdmission.isAllowed || session.attachedSessionId == nil)
        .accessibilityLabel("添加与更多操作")
        .accessibilityIdentifier("composer.actions")
    }

    @ViewBuilder
    var steeringAction: some View {
        if connection.info?.capabilities?.value(at: ["turnSteering"])?.boolValue == true,
           session.openingSessionID == nil, session.isOnline, session.runningTurnId != nil, session.view.activeTurn?.compact != true,
           !session.trimmedDraft.isEmpty {
            let canSteer = session.canSteerDraft && !isSubmitting && !isReadingPhotos && !photoReadNeedsConfirmation
            Divider()
            Button(session.pendingAttachments.isEmpty ? "补充当前任务" : "补充当前任务（仅文字）", systemImage: "arrow.turn.down.right") {
                guard canSteer, let intent = session.makeSendIntent(), let turnID = session.runningTurnId else { return }
                cancelPromptEnhancement()
                Task { await session.steerDraft(expected: intent, turnID: turnID) }
            }
            .disabled(!canSteer)
            .accessibilityIdentifier("conversation.steerTurn")
        }
    }

    func requestPromptEnhancement() {
        guard canRequestEnhancement, let intent = session.makeSendIntent() else { return }
        let original = session.draftText
        let operation = UUID()
        enhancementID = operation
        session.clearError()
        dismissKeyboard()
        enhancementTask = Task {
            defer {
                if enhancementID == operation {
                    enhancementID = nil
                    enhancementTask = nil
                }
            }
            do {
                guard let text = try await session.enhanceDraft(expected: intent, original: original),
                      enhancementID == operation, !Task.isCancelled else { return }
                if text.utf8.elementsEqual(intent.draftText.utf8) {
                    session.notice = "当前草稿已经清楚，无需替换"
                } else {
                    enhancedDraft = EnhancedComposerDraft(intent: intent, original: original, text: text)
                }
            } catch {
                guard enhancementID == operation, !Task.isCancelled,
                      session.matchesComposerDraft(intent, original: original) else { return }
                session.lastError = "提示词增强未完成，原草稿已保留。\(ConnectionErrorText.describe(error))"
            }
        }
    }

    func cancelPromptEnhancement() {
        enhancementTask?.cancel()
        enhancementTask = nil
        enhancementID = nil
        enhancedDraft = nil
    }

    func enhancementPreview(_ suggestion: EnhancedComposerDraft) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PISpacing.s16) {
                    Text("采用后只替换输入框里的文字，不会发送，附件保持不变。")
                        .font(PIFont.meta)
                        .foregroundStyle(PIColor.text2)
                    Text(suggestion.text)
                        .font(PIFont.body)
                        .foregroundStyle(PIColor.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("conversation.enhancedDraft")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(PIMetrics.pageMargin)
            }
            .safeAreaInset(edge: .bottom) {
                PIPrimaryButton(title: "替换草稿", identifier: "conversation.applyEnhancedDraft") {
                    guard session.matchesComposerDraft(suggestion.intent, original: suggestion.original) else {
                        enhancedDraft = nil
                        return
                    }
                    session.draftText = suggestion.text
                    enhancedDraft = nil
                }
                .padding(PIMetrics.pageMargin)
            }
            .piPageBackground()
            .navigationTitle("提示词增强")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("保留原文") { enhancedDraft = nil }
                        .accessibilityIdentifier("conversation.keepOriginalDraft")
                }
            }
        }
    }
}
