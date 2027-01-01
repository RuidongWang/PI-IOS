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
    let session: SessionController
    @Environment(ConnectionModel.self) private var connection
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
            PIPage {
                Text(question.text).piBody()
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                if !question.choices.isEmpty {
                    PIGroup("选择方案") {
                        ForEach(question.choices) { choice in
                            PIOptionRow(
                                title: "\(choice.id). \(choice.text)",
                                isSelected: selected == choice,
                                showsDivider: choice.id != question.choices.last?.id
                            ) {
                                PIHaptics.selection()
                                selected = selected == choice ? nil : choice
                            }
                            .accessibilityIdentifier("persistent.choice.\(choice.id)")
                        }
                    }
                }

                PIGroup(selected == nil ? "你的回复" : "补充说明（可选）") {
                    TextField("输入你的决定或补充要求", text: $supplement, axis: .vertical)
                        .font(PIFont.body)
                        .foregroundStyle(PIColor.text)
                        .lineLimit(2...6)
                        .piRowInsets()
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
            .piDetailNavBar(question.choices.isEmpty ? "补充信息" : "选择下一步")
            .piKeyboardDoneToolbar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("稍后处理") { dismiss() }
                        .accessibilityIdentifier("persistent.dismissInput")
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                PIBottomActionBar {
                    if current {
                        Text("发送后接着原任务执行，保留目标和验收条件。工具授权仍需单独处理。").piCaption()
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
                            .lineLimit(1)
                            .minimumScaleFactor(0.84)
                    }
                    .buttonStyle(PIFilledButtonStyle())
                    .disabled(!canConfirm)
                    .accessibilityIdentifier("persistent.confirmInput")
                }
            }
        }
    }
}
