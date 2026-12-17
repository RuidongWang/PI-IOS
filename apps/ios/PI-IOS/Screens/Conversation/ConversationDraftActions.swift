import SwiftUI
import PIiOSCore

struct EnhancedComposerDraft: Identifiable {
    let id = UUID()
    let intent: SendIntent
    let original: String
    let text: String
}

extension ConversationScreen {
    private var supportsPromptEnhancement: Bool {
        connection.info?.capabilities?.value(at: ["promptEnhancement"])?.boolValue == true
    }

    private var canRequestEnhancement: Bool {
        supportsPromptEnhancement && session.isOnline && session.openingSessionID == nil
            && session.attachedSessionId != nil && session.selectedProviderId != nil && session.selectedModelId != nil
            && !session.trimmedDraft.isEmpty && session.trimmedDraft.utf8.count <= SessionController.composerActionMaxBytes
            && !session.isBusy && !isSubmitting && enhancementID == nil
    }

    var promptEnhancementButton: some View {
        Button(action: requestPromptEnhancement) {
            Group {
                if enhancementID != nil {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "sparkles")
                        .font(.system(size: 17, weight: .medium))
                }
            }
            .foregroundStyle(canRequestEnhancement ? PIColor.accent : PIColor.text3)
            .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!canRequestEnhancement)
        .accessibilityLabel(enhancementID == nil ? "提示词增强" : "正在增强提示词")
        .accessibilityHint(supportsPromptEnhancement ? "用当前模型改写草稿；预览后可替换，不会发送" : "需要支持提示词增强的 PI-adaptor")
        .accessibilityIdentifier("conversation.enhancePrompt")
    }

    @ViewBuilder
    var steeringAction: some View {
        if connection.info?.capabilities?.value(at: ["turnSteering"])?.boolValue == true,
           session.openingSessionID == nil, session.isOnline, session.runningTurnId != nil, session.view.activeTurn?.compact != true,
           !session.trimmedDraft.isEmpty {
            let canSteer = session.canSteerDraft && !isSubmitting && !isReadingPhotos && !photoReadNeedsConfirmation
            HStack(spacing: PISpacing.s8) {
                Button {
                    guard canSteer, let intent = session.makeSendIntent(), let turnID = session.runningTurnId else { return }
                    cancelPromptEnhancement()
                    Task { await session.steerDraft(expected: intent, turnID: turnID) }
                } label: {
                    Label("引导当前任务", systemImage: "arrow.turn.down.right")
                        .font(PIFont.captionStrong)
                        .foregroundStyle(canSteer ? PIColor.accent : PIColor.text3)
                        .frame(minHeight: PIMetrics.minHitTarget)
                }
                .buttonStyle(.plain)
                .disabled(!canSteer)
                .accessibilityIdentifier("conversation.steerTurn")
                Text(!session.pendingAttachments.isEmpty ? "引导仅支持文字" : "发送会排入下一轮")
                    .font(PIFont.metaSmall)
                    .foregroundStyle(PIColor.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func requestPromptEnhancement() {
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
