import SwiftUI
import PIiOSCore

private let reviewColumnWidth: CGFloat = 68

/// A bot and a team may share an ID. Always keep the target kind with the ID.
enum WorkspaceReviewTarget: Identifiable {
    case bot(WorkspaceBoard.Bot)
    case team(WorkspaceBoard.Team)

    var id: String {
        switch self {
        case .bot(let bot): bot.id
        case .team(let team): team.id
        }
    }
    var name: String {
        switch self {
        case .bot(let bot): bot.name
        case .team(let team): team.name
        }
    }
    var kind: String {
        switch self {
        case .bot: "bot"
        case .team: "team"
        }
    }
    var avatar: WorkspaceAvatar.Style {
        switch self {
        case .bot(let bot): .bot(name: bot.name, prompt: bot.prompt, id: bot.id)
        case .team: .team
        }
    }
    func preference(in board: WorkspaceBoard) -> WorkspaceBoard.ReviewPreference? {
        switch self {
        case .bot: board.reviewSettings?.bots[id]
        case .team: board.reviewSettings?.teams[id]
        }
    }
    func command(scope: String, enabled: Bool, board: WorkspaceBoard) -> WorkspaceCommand {
        var command = WorkspaceCommand(.reviewSetting, id: id)
        command.target = kind
        command.scope = scope
        command.enabled = enabled
        command.grantId = board.idleReview?.id
        return command
    }
}

struct WorkspaceReviewScopeList: View {
    let board: WorkspaceBoard
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if board.reviewSettings != nil {
            VStack(alignment: .leading, spacing: PISpacing.s16) {
                group("助手", targets: board.bots.map(WorkspaceReviewTarget.bot))
                group("群组", targets: board.teams.map(WorkspaceReviewTarget.team))
                WorkspaceFieldNote(text: "个人任务跟随助手，未指定群组的首席分工跟随项目首席。群内任务统一跟随群组，包括单独指派。关闭复盘会暂停进化，保留偏好和记录。")
            }
        }
    }

    @ViewBuilder
    private func group(_ title: String, targets: [WorkspaceReviewTarget]) -> some View {
        if !targets.isEmpty {
            let enabled = targets.filter { $0.preference(in: board)?.review == true }.count
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                HStack(spacing: PISpacing.s8) {
                    Text("\(title) · \(enabled)/\(targets.count)")
                        .monospacedDigit()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel("\(title)，已选择 \(enabled) 个复盘对象，共 \(targets.count) 个")
                    if typeSize < .xxLarge {
                        Text("闲时复盘").frame(width: reviewColumnWidth).accessibilityHidden(true)
                        Text("持续进化").frame(width: reviewColumnWidth).accessibilityHidden(true)
                    }
                }
                .font(PIFont.captionStrong)
                .foregroundStyle(PIColor.text2)
                .padding(.horizontal, PISpacing.s12)
                .accessibilityAddTraits(.isHeader)
                PIGroup {
                    ForEach(targets) { target in
                        WorkspaceReviewSwitches(target: target, inList: true)
                        if target.id != targets.last?.id { PIRowDivider() }
                    }
                }
            }
        }
    }
}

struct WorkspaceReviewSwitches: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.dynamicTypeSize) private var typeSize
    let target: WorkspaceReviewTarget
    var inList = false

    private struct Change {
        let board: WorkspaceBoard
        let command: WorkspaceCommand
        let title: String
    }
    @State private var confirmation: Change?

    var body: some View {
        if let board = store.board, let preference = target.preference(in: board) {
            Group {
                if inList {
                    if typeSize >= .xxLarge {
                        VStack(spacing: 0) {
                            identity.padding(.horizontal, PISpacing.s16).padding(.top, PISpacing.s12)
                            controls(board, preference, compact: false)
                        }
                    } else {
                        HStack(spacing: PISpacing.s8) {
                            VStack(alignment: .leading, spacing: 2) {
                                identity
                                if !preference.review && preference.evolution {
                                    Text("进化已暂停")
                                        .font(PIFont.metaSmall)
                                        .foregroundStyle(PIColor.text2)
                                        .padding(.leading, 36)
                                }
                            }
                            controls(board, preference, compact: true)
                        }
                        .padding(.horizontal, PISpacing.s12)
                        .padding(.vertical, PISpacing.s4)
                    }
                } else {
                    VStack(alignment: .leading, spacing: PISpacing.s8) {
                        PIGroup("\(target.kind == "team" ? "群组" : "助手") · \(target.name)") {
                            controls(board, preference, compact: false)
                        }
                        WorkspaceFieldNote(text: detail(board))
                    }
                }
            }
            .disabled(store.blocked)
            .confirmationDialog(
                "为「\(target.name)」开启\(confirmation?.title ?? "")？",
                isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
                titleVisibility: .visible,
                presenting: confirmation
            ) { change in
                Button("确认开启") { submit(change) }
                Button("取消", role: .cancel) {}
            } message: { change in
                if change.command.scope == "evolution", !preference.review {
                    Text("闲时复盘目前已关闭。开启后会先保存进化偏好，恢复复盘后才可能使用剩余额度。")
                } else if change.board.idleReview?.unlimitedCount == true {
                    Text("当前授权不限次数。开启后，符合条件的历史和新增任务都可能持续产生费用。")
                } else {
                    Text("当前授权还剩 \(change.board.idleReview?.remaining ?? 0) 次。开启后，符合条件的历史任务和新任务可能使用剩余额度并产生费用。")
                }
            }
        }
    }

    private var identity: some View {
        HStack(spacing: PISpacing.s8) {
            WorkspaceAvatar(style: target.avatar, size: 28)
            Text(target.name)
                .font(PIFont.compactTitle)
                .foregroundStyle(PIColor.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detail(_ board: WorkspaceBoard) -> String {
        let scope: String
        switch target {
        case .team: scope = "适用于本群组所有话题，含群内单独指派。"
        case .bot where target.id == board.chiefId: scope = "适用于首席的个人任务及未指定群组的首席分工。"
        case .bot: scope = "适用于该助手的个人任务。群内单独指派跟随群组设置。"
        }
        return scope + (board.idleReview == nil
                        ? "开关单独保存，需在「管理 → 闲时复盘」授权后运行。"
                        : "开关立即生效，已有记录保留。")
    }

    @ViewBuilder
    private func controls(_ board: WorkspaceBoard, _ preference: WorkspaceBoard.ReviewPreference, compact: Bool) -> some View {
        control("闲时复盘", scope: "review", value: preference.review, board: board,
                subtitle: "空闲时分析已结束的任务，提出改进建议", compact: compact)
        control("持续进化", scope: "evolution", value: preference.evolution, board: board,
                subtitle: preference.review ? "复盘时提炼经验并按需生成改进稿" : "复盘已关闭，保留进化偏好，暂不运行", compact: compact)
    }

    @ViewBuilder
    private func control(_ title: String, scope: String, value: Bool, board: WorkspaceBoard, subtitle: String, compact: Bool) -> some View {
        let binding = Binding(get: { value }, set: { enabled in
            guard enabled != value, !store.blocked else { return }
            let change = Change(board: board, command: target.command(scope: scope, enabled: enabled, board: board), title: title)
            if enabled && board.idleReview != nil { confirmation = change }
            else { submit(change) }
        })
        Group {
            if compact {
                Toggle(title, isOn: binding)
                    .labelsHidden()
                    .tint(PIColor.accent)
                    .frame(width: reviewColumnWidth)
                    .frame(minHeight: PIMetrics.minHitTarget)
            } else {
                WorkspaceToggleRow(title: title, subtitle: subtitle, isOn: binding, showsDivider: scope == "review")
            }
        }
        .accessibilityLabel("\(target.name)，\(title)")
        .accessibilityHint(subtitle)
        .accessibilityIdentifier("workspace.review.\(target.kind).\(target.id).\(scope)")
    }

    private func submit(_ change: Change) {
        Task { await store.apply(change.command, snapshot: change.board) }
    }
}
