import SwiftUI
import PIiOSCore

extension ConversationScreen {
    struct InputCheckpoint: Equatable {
        let turnID: String
        let revision: Int?
    }

    var pendingPersistentInput: RACPTurnRef? {
        guard supports(.persistentMode), !session.isTurnRunning,
              let turn = connection.tasks.persistentTurn(for: session),
              turn.persistent?.phase == "needs_input" else { return nil }
        return turn
    }

    // Avoid racing another sheet or taking focus from a tool approval. Closing
    // the picker leaves it available from the status card and the send button.
    var automaticInput: InputCheckpoint? {
        guard persistentInput == nil, session.nextPersistent == nil, session.isOnline,
              !session.isBusy, !session.isAttaching, !isSubmitting, !isReadingPhotos,
              session.pendingApprovals.isEmpty, session.sendAdmission.isAllowed,
              !showingConfig, !showingBudget, !showingPersistent, persistentTarget == nil,
              !showingUsage, !showingRename, !showingPhotos, filePicker == nil, sessionGrant == nil,
              approvalFullInput == nil, compactionIntent == nil, model.navigation.taskSheet == nil,
              enhancementID == nil, enhancedDraft == nil, session.submissionReview == nil,
              let target = pendingPersistentInput else { return nil }
        return InputCheckpoint(turnID: target.id, revision: target.persistent?.revision)
    }

    func openPersistentInput(for turn: RACPTurnRef, fromSend: Bool) {
        guard persistentInput == nil, !isSubmitting, !isReadingPhotos,
              let request = PersistentInputRequest(session: session, turn: turn, fromSend: fromSend),
              request.isCurrent(session: session, tasks: connection.tasks) else { return }
        dismissKeyboard()
        cancelPromptEnhancement()
        shownInput = InputCheckpoint(turnID: request.turnID, revision: request.revision)
        persistentInput = request
    }
}

/// Filling in a response is deliberately separate from submitting a turn.
/// This sheet never sends an approval decision or silently picks a recommendation.
struct PersistentInputSheet: View {
    let request: PersistentInputRequest
    @ObservedObject var session: SessionController
    @EnvironmentObject private var connection: ConnectionModel
    let sendSeparately: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: PersistentQuestion.Choice?
    @State private var supplement: String

    init(request: PersistentInputRequest, session: SessionController, sendSeparately: @escaping () -> Void) {
        self.request = request
        self.session = session
        self.sendSeparately = sendSeparately
        _supplement = State(initialValue: request.original)
    }

    var body: some View {
        let question = request.question
        let current = request.isCurrent(session: session, tasks: connection.tasks)
        let reply = request.reply(selecting: selected, supplement: supplement)
        let canConfirm = current && !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PISpacing.s16) {
                    PICard(contentPadding: PISpacing.s16) {
                        VStack(alignment: .leading, spacing: PISpacing.s12) {
                            PIStatusPill(text: "持续执行 · 等待补充信息", icon: "infinity", tone: .accent)
                            Text(question.text)
                                .font(PIFont.body)
                                .foregroundStyle(PIColor.text)
                                .lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }

                    if !question.choices.isEmpty {
                        VStack(alignment: .leading, spacing: PISpacing.s8) {
                            PISectionHeader(text: "选择方案")
                            VStack(spacing: PISpacing.s8) {
                                ForEach(question.choices) { choice in
                                    option(choice)
                                }
                            }
                        }
                    }

                    PIGroup(selected == nil ? "你的回复" : "补充说明（可选）") {
                        TextField("输入你的决定或补充要求", text: $supplement, axis: .vertical)
                            .font(PIFont.body)
                            .foregroundStyle(PIColor.text)
                            .lineLimit(2...6)
                            .padding(.horizontal, PISpacing.s16)
                            .padding(.vertical, 14)
                            .frame(minHeight: 72, alignment: .topLeading)
                            .accessibilityIdentifier("persistent.inputText")
                    }

                    if request.fromSend {
                        PISecondaryButton(
                            title: "不恢复，单独发送原草稿",
                            isEnabled: current && selected == nil && supplement.utf8.elementsEqual(request.original.utf8)
                        ) {
                            guard request.isCurrent(session: session, tasks: connection.tasks) else { return }
                            dismiss()
                            sendSeparately()
                        }
                        .accessibilityIdentifier("persistent.sendSeparately")
                    }
                }
                .padding(.horizontal, PIMetrics.pageMargin)
                .padding(.top, PISpacing.s12)
                .padding(.bottom, PISpacing.s24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollDismissesKeyboard(.interactively)
            .piDismissKeyboardOnTap()
            .piPageBackground()
            .navigationTitle(question.choices.isEmpty ? "补充信息" : "选择下一步")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("稍后处理") { dismiss() }
                        .accessibilityIdentifier("persistent.dismissInput")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                PIBottomActionBar {
                    if current {
                        Text("发送后接着原任务执行，保留目标和验收条件。工具授权仍需单独处理。")
                            .font(PIFont.caption)
                            .foregroundStyle(PIColor.text2)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        PIInlineMessage(kind: .warning, text: "会话、任务或草稿已变化，请关闭后重新打开。")
                    }
                    Button {
                        PIHaptics.medium()
                        guard request.prepare(reply: reply, session: session, tasks: connection.tasks) else { return }
                        dismiss()
                    } label: {
                        Label("填入回复，准备恢复", systemImage: "infinity")
                            .font(PIFont.button)
                    }
                    .buttonStyle(PIFilledButtonStyle())
                    .disabled(!canConfirm)
                    .accessibilityIdentifier("persistent.confirmInput")
                }
            }
        }
    }

    private func option(_ choice: PersistentQuestion.Choice) -> some View {
        let checked = selected == choice
        return Button {
            PIHaptics.selection()
            withAnimation(PIMotion.quick) {
                selected = checked ? nil : choice
            }
        } label: {
            HStack(alignment: .center, spacing: PISpacing.s12) {
                Text(choice.id)
                    .font(PIFont.captionStrong)
                    .frame(width: 28, height: 28)
                    .foregroundStyle(checked ? PIColor.onAccent : PIColor.accent)
                    .background(checked ? PIColor.accent : PIColor.accentSoft, in: Circle())
                    .accessibilityHidden(true)
                Text(choice.text)
                    .font(PIFont.body)
                    .foregroundStyle(PIColor.text)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 19))
                    .foregroundStyle(checked ? PIColor.accent : PIColor.text3.opacity(0.65))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, PISpacing.s16)
            .padding(.vertical, 14)
            .frame(minHeight: 54)
            .accessibilityElement(children: .combine)
            .piGlassSurface(
                cornerRadius: PIRadius.card,
                isInteractive: true,
                tint: checked ? PIColor.accentSoft : nil,
                fallback: AnyShapeStyle(checked ? PIColor.accentSoft : PIColor.surface),
                hairline: checked ? PIColor.accent : PIColor.separator
            )
            .overlay {
                if checked {
                    RoundedRectangle(cornerRadius: PIRadius.card, style: .continuous)
                        .strokeBorder(PIColor.accent.opacity(0.7), lineWidth: 1.5)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PIPressableButtonStyle())
        .accessibilityAddTraits(checked ? .isSelected : [])
        .accessibilityIdentifier("persistent.choice.\(choice.id)")
    }
}
