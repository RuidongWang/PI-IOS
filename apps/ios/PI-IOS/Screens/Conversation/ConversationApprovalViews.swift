import SwiftUI
import PIiOSCore

/// 两处审批使用同一按钮顺序和手势反馈。允许与拒绝可独立禁用，防止跳过参数审阅。
struct ApprovalDecisions: View {
    let isContract: Bool
    let canDeny: Bool
    let canAllow: Bool
    var identifier: String? = nil
    let deny: () -> Void
    let allow: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: PISpacing.s8))
            : AnyLayout(HStackLayout(spacing: PISpacing.s8))
        layout {
            PIDecisionButton(kind: .danger, title: isContract ? "驳回" : "拒绝", isEnabled: canDeny) {
                PIHaptics.medium()
                deny()
            }
            .piOptionalIdentifier(identifier.map { $0 + (isContract ? ".reject" : ".deny") })
            PIDecisionButton(kind: .primary, title: isContract ? "批准" : "允许一次", isEnabled: canAllow) {
                PIHaptics.medium()
                allow()
            }
            .piOptionalIdentifier(identifier.map { $0 + (isContract ? ".approve" : ".allowOnce") })
        }
    }
}

extension ConversationScreen {
    // MARK: - 审批（AC-10 / AC-12）

    @ViewBuilder
    var approvalSection: some View {
        let cards = orderedApprovals
        if let card = cards.first(where: { $0.id == connection.tasks.focusApprovalID }) ?? cards.first {
            let availability = session.availability(for: card.id)
            let isContract = SessionController.isContract(card)
            let canDecide = connection.state.isOnline && !session.decidingApprovalIDs.contains(card.id)
            let reviewedDigest = reviewedApprovalDigests[card.id].flatMap { $0.revision == card.revision ? $0.digest : nil }
            let canAllow = canDecide && (card.inputByteLength == nil || reviewedDigest != nil)
            let full = ApprovalInputPreview.fullText(from: card.payload)
            let reviewRequired = card.inputByteLength != nil
            let showDetails = reviewRequired || (full != nil && (approvalPreviewHeight > approvalPreviewMaxHeight || (card.payload.value(at: ["input"])?.objectValue?.count ?? 0) > 1))
            let previewText = summary(of: card)
            let assessment = ApprovalRiskClassifier.assess(
                toolName: card.toolName,
                commandOrPreview: previewText,
                isContract: isContract
            )
            let currentIdx = cards.firstIndex(of: card) ?? 0
            PICard(contentPadding: PISpacing.s16) {
                VStack(alignment: .leading, spacing: PISpacing.s12) {
                    if cards.count > 1 {
                        HStack(spacing: PISpacing.s8) {
                            Text("待处理审批 · 共 \(cards.count) 项")
                                .font(PIFont.metaSmall.weight(.semibold))
                                .foregroundStyle(PIColor.text2)
                                .lineLimit(1)
                            Spacer(minLength: PISpacing.s4)
                            HStack(spacing: 0) {
                                Button {
                                    PIHaptics.selection()
                                    let prev = (currentIdx - 1 + cards.count) % cards.count
                                    connection.tasks.focusApprovalID = cards[prev].id
                                } label: {
                                    Image(systemName: "chevron.left")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(PIColor.text2)
                                        .frame(minWidth: 36, minHeight: 36)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("上一项审批")

                                Menu {
                                    ForEach(Array(cards.enumerated()), id: \.element.id) { position, option in
                                        Button("\(position + 1) · \(option.toolName ?? "请求")") {
                                            PIHaptics.selection()
                                            connection.tasks.focusApprovalID = option.id
                                        }
                                    }
                                } label: {
                                    Text("\(currentIdx + 1)/\(cards.count)")
                                        .font(PIFont.metaSmall.weight(.semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(PIColor.text)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .frame(minWidth: 36, minHeight: 36)
                                        .contentShape(Rectangle())
                                }
                                .accessibilityHint("切换审批请求")

                                Button {
                                    PIHaptics.selection()
                                    let next = (currentIdx + 1) % cards.count
                                    connection.tasks.focusApprovalID = cards[next].id
                                } label: {
                                    Image(systemName: "chevron.right")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(PIColor.text2)
                                        .frame(minWidth: 36, minHeight: 36)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("下一项审批")
                            }
                            .background(PIColor.surface2, in: Capsule())
                        }
                        PIRowDivider(leadingInset: 0, trailingInset: 0)
                    }
                    HStack(spacing: PISpacing.s8) {
                        Image(systemName: isContract ? "doc.text.magnifyingglass" : assessment.level.icon)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(assessment.level.tint)
                            .frame(width: 22)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(isContract ? "审核计划" : "请求执行 · \(card.toolName ?? "工具")").piCaptionStrong(PIColor.text)
                                    .lineLimit(1)
                                    .accessibilityIdentifier("conversation.approval.\(card.id).kind")
                                if !isContract {
                                    PIStatusPill(text: assessment.level.label, tone: assessment.level.pillTone)
                                        .accessibilityIdentifier("conversation.approval.\(card.id).risk")
                                }
                            }
                            Text(assessment.summaryLine)
                                .font(PIFont.metaSmall)
                                .foregroundStyle(PIColor.text2)
                                .lineLimit(1)
                        }
                        Spacer(minLength: PISpacing.s4)
                        if let status = availability.statusText {
                            // 状态由图标表达，文案走中性色（quiet-v2：状态色不染正文）。
                            HStack(spacing: PISpacing.s4) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(PIColor.warning)
                                    .accessibilityHidden(true)
                                Text(status).piMetadata()
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                        if (full != nil && !showDetails) || (availability.isActionable && !isContract) {
                            Menu {
                                if let full, !showDetails {
                                    Button("查看完整参数", systemImage: "doc.text") {
                                        approvalFullInput = ApprovalFullInput(id: card.id, title: card.toolName ?? "审批参数", text: full)
                                    }
                                    .accessibilityIdentifier("conversation.approval.\(card.id).showFullInput")
                                }
                                if availability.isActionable, !isContract {
                                    Button("本会话允许", systemImage: "checkmark.shield") { sessionGrant = card }
                                        .disabled(!canAllow || card.toolName?.isEmpty != false)
                                        .accessibilityIdentifier("conversation.approval.\(card.id).allowSession")
                                }
                            } label: {
                                Image(systemName: "ellipsis")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(PIColor.text2)
                                    .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("更多审批操作")
                            .accessibilityIdentifier("conversation.approval.\(card.id).more")
                        }
                    }
                    ScrollView {
                        Text(previewText)
                            .font(isContract ? PIFont.body : PIFont.codeMono)
                            .foregroundStyle(PIColor.text)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { approvalPreviewHeight = $0 }
                    }
                    .id("\(card.id):\(card.revision ?? -1)")
                    .frame(height: min(approvalPreviewMaxHeight, max(24, approvalPreviewHeight)))
                    .onChange(of: "\(card.id):\(card.revision ?? -1)") { _, _ in
                        approvalPreviewHeight = 24
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .padding(.horizontal, PISpacing.s12)
                    .padding(.vertical, 10)
                    .background(
                        PIColor.surface2,
                        in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous)
                    )
                    if showDetails {
                        Button(reviewedDigest == nil ? "查看完整参数" : "已审阅 · 再次查看") {
                            approvalFullInput = ApprovalFullInput(id: card.id, title: card.toolName ?? "审批参数", text: reviewRequired ? nil : full,
                                                                  revision: card.revision, card: reviewRequired ? card : nil)
                        }
                        .font(PIFont.captionStrong)
                        .frame(minHeight: PIMetrics.minHitTarget)
                        .accessibilityIdentifier("conversation.approval.\(card.id).showFullInput")
                    }
                    if availability.isActionable {
                        ApprovalDecisions(
                            isContract: isContract, canDeny: canDecide, canAllow: isContract ? canDecide : canAllow,
                            identifier: "conversation.approval.\(card.id)",
                            deny: {
                                if isContract {
                                    Task { await session.decideContract(approvalId: card.id, decision: .reject, displayed: card) }
                                } else {
                                    Task { await session.decide(approvalId: card.id, decision: .deny, displayed: card) }
                                }
                            },
                            allow: {
                                if isContract {
                                    Task { await session.decideContract(approvalId: card.id, decision: .approve, displayed: card) }
                                } else {
                                    Task { await session.decide(approvalId: card.id, decision: .allowOnce, reviewedInputDigest: reviewedDigest, displayed: card) }
                                }
                            }
                        )
                    }
                }
            }
            .onAppear {
                if assessment.level == .highRisk {
                    PIHaptics.warning()
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("conversation.approval.\(card.id)")
        }
    }

    /// 可提交的卡片排在最前：审批卡片区在滚动内容最前面，用户被带过去时第一眼就该能处理它；
    /// 已失效（不在快照里）的卡片沉到后面——AC-14.5 只要求标失效，没有要求保留到达顺序。
    var orderedApprovals: [RACPApprovalRequest] {
        session.pendingApprovals.enumerated()
            .sorted { lhs, rhs in
                let left = session.availability(for: lhs.element.id).isActionable
                let right = session.availability(for: rhs.element.id).isActionable
                if left != right { return left }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    func summary(of card: RACPApprovalRequest) -> String {
        if let preview = ApprovalInputPreview.text(from: card.payload) { return preview }
        if let text = card.payload.value(at: ["summary"])?.stringValue { return text }
        if let text = card.payload.value(at: ["detail"])?.stringValue { return text }
        return "服务器没有给出摘要"
    }

    // MARK: - 排队（AC-13）

    @ViewBuilder
    var queueSection: some View {
        if !session.queuedTurns.isEmpty {
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                // 总数由常驻状态条表达，这里只标识待发送内容，不重复计数。
                PISectionHeader(text: "待发送")
                    .accessibilityIdentifier("conversation.queueHeader")
                PIGroup {
                    ForEach(session.queuedTurns) { turn in
                        HStack(spacing: PISpacing.s8) {
                            // 优先显示正文；服务端快照缺正文时显示附件数/排队提示，不显示裸 id。
                            Text(turn.displayText).piBody()
                                .lineLimit(2)
                                .accessibilityIdentifier("conversation.queuedTurnText.\(turn.id)")
                            Spacer(minLength: PISpacing.s8)
                            if let task = turn.persistentTurn, task.sessionId == session.attachedSessionId {
                                let editDisabled = session.isBusy || isSubmitting || !session.isOnline
                                Button(supports(.persistentEditing) && session.view.summary?.readOnlyReason == nil ? "编辑" : "查看") {
                                    persistentTarget = PersistentEditTarget(task)
                                }
                                .font(PIFont.captionStrong)
                                .foregroundStyle(editDisabled ? PIColor.text3 : PIColor.accent)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                                .disabled(editDisabled)
                                .accessibilityIdentifier("persistent.queued.\(task.id)")
                            }
                            // 取消是危险动作：danger 文字，不加装饰底色；热区补足 44pt。
                            let cancelDisabled = session.cancellingTurnIDs.contains(turn.id) || session.isAttaching || !connection.state.isOnline
                            Button(role: .destructive) {
                                Task { await session.cancelQueued(turnId: turn.id) }
                            } label: {
                                Text("取消")
                                    .font(PIFont.captionStrong)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    // 禁用态用中性 token（quiet-v2），不让 danger 继续吆喝。
                                    .foregroundStyle(cancelDisabled ? PIColor.text3 : PIColor.danger)
                                    .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(PIPressableButtonStyle())
                            .disabled(cancelDisabled)
                            .accessibilityIdentifier("conversation.cancelQueued.\(turn.id)")
                        }
                        .piRowInsets(vertical: PISpacing.s4)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("conversation.queuedTurn.\(turn.id)")
                        .id("queued-\(turn.id)")
                        if turn.id != session.queuedTurns.last?.id { PIRowDivider() }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("conversation.queueSection")
        }
    }


    // MARK: - 恢复路径（模型不可用）

    /// 模型不可用的唯一恢复出口：直达「模型服务」子页（不是设置根页）。
    ///
    /// 上一轮删掉「重新检查」时的理由是「打开模型配置就会重新检查」——那是错的：
    /// 检查只在会话 ID / 模型绑定变化时触发，于是模型服务恢复后横幅会一直挂着，
    /// 而唯一的动作只是把用户丢到设置根页，让他自己再找一次。
    /// 现在点一下就落到 `SettingsRoute.models`，修完回到会话页会自动重查。
    ///
    /// 横幅挂在会话页本身、不在浮层里，所以这里**不**调用 `dismiss()`——那会把会话页
    /// 自己关掉。浮层里的同一入口（会话配置的「模型服务」行）由浮层自己先 `dismiss()`。
    /// 兜底：若配置浮层正开着，先关掉再切根，避免设置页被压在半屏浮层底下。
    func openModelServices() {
        if showingConfig { showingConfig = false }
        model.showSettings(.models)
    }

    /// 恢复路径的有界重查：只在「明确不可用 / 状态未知」时补一次。
    ///
    /// 排除两种状态，避免把一次廉价检查变成服务器压力：
    /// - `.available`：已有可信结论。否则每次开关配置浮层、每次回到会话页都会打一次服务器，
    ///   还会闪一次「正在检查模型可用性」。
    /// - `.checking`：上一次检查还没回来。叠第二次会 `modelAvailabilityGeneration` 自增，
    ///   让先发起的那次返回 `superseded`——并发两次互相覆盖，结论反而更不可信。
    ///
    /// 关闭配置浮层时补查一次，处理模型服务已修复而会话绑定没变的情况。
    func recheckModelAvailabilityIfNeeded() {
        switch session.modelAvailability {
        case .unavailable, .unknown:
            Task { await refreshModelAvailability() }
        case .available, .checking:
            return
        }
    }

    /// 检查当前会话模型的可用性，并返回显式结果（U11）：`superseded` 表示检查期间
    /// 会话/服务器/模型绑定已经被更新的检查取代，发送方必须放弃这次点击而不是继续发送。
    @discardableResult
    func refreshModelAvailability(reuseRecent: Bool = false) async -> ModelAvailabilityCheckResult {
        guard !Task.isCancelled, let context = connection.modelAvailabilityContextKey,
              let sessionID = session.attachedSessionId, let hostID = model.currentHost?.id else { return .superseded }
        if reuseRecent, session.hasRecentModelAvailability() { return .available }
        modelAvailabilityGeneration &+= 1
        let generation = modelAvailabilityGeneration
        func isCurrentCheck() -> Bool {
            !Task.isCancelled && generation == modelAvailabilityGeneration
                && connection.modelAvailabilityContextKey == context && model.currentHost?.id == hostID
        }
        session.markModelAvailabilityChecking()
        do {
            let status = try await connection.adaptorV2BindingStatus(sessionId: sessionID)
            guard isCurrentCheck() else { return .superseded }
            session.applyModelAvailability(status)
            return Self.availabilityCheckResult(session.modelAvailability)
        } catch {
            guard isCurrentCheck() else { return .superseded }
            let message = ConnectionErrorText.describe(error)
            session.markModelAvailabilityUnknown(message)
            return .failed(reason: message)
        }
    }

    static func availabilityCheckResult(
        _ availability: SessionModelAvailability
    ) -> ModelAvailabilityCheckResult {
        switch availability {
        case .available:
            return .available
        case .checking:
            return .skipped(reason: "正在检查模型可用性")
        case .unavailable(let reason):
            return .unavailable(reason: reason)
        case .unknown(let reason):
            return .failed(reason: reason)
        }
    }

    var selectedModelLabel: String {
        guard let providerID = session.selectedProviderId,
              let modelID = session.selectedModelId
        else { return "模型未绑定" }
        for group in model.currentModelGroups where group.providerId == providerID {
            if let record = group.models.first(where: { $0.modelId.utf8.elementsEqual(modelID.utf8) }) {
                return record.displayName
            }
        }
        return modelID
    }
}

/// 模型可用性检查的显式结果（U11）。发送按钮在等待检查后必须能区分
/// 「仍可用」「不可用/失败」与「检查结果已被更新的会话/绑定取代」。
enum ModelAvailabilityCheckResult: Equatable {
    case available
    case unavailable(reason: String)
    case failed(reason: String)
    case skipped(reason: String)
    /// 检查期间会话/服务器/模型绑定已变化，本次结果不再适用于点击时的意图。
    case superseded
}



/// 审批卡“查看完整参数”弹层内容。
struct ApprovalFullInput: Identifiable {
    let id: String
    let title: String
    var text: String? = nil
    var revision: Int? = nil
    var card: RACPApprovalRequest? = nil
}

struct ApprovalInputSheet: View {
    let item: ApprovalFullInput
    let load: (RACPApprovalRequest) async throws -> (text: String, digest: String)
    let finish: (String?) -> Void
    @State private var loaded: (pages: [Substring], fullText: String, digest: String)?
    @State private var failure: String?
    @State private var copied = false

    private var copyableText: String? {
        item.text ?? loaded?.fullText
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let text = item.text {
                    Text(text)
                        .font(PIFont.codeMono)
                        .foregroundStyle(PIColor.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(PISpacing.s16)
                        .accessibilityIdentifier("conversation.approval.fullInput")
                } else if let loaded {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(loaded.pages.indices, id: \.self) { index in
                            Text(loaded.pages[index])
                                .font(PIFont.codeMono)
                                .foregroundStyle(PIColor.text)
                                .textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(PISpacing.s16)
                    .accessibilityIdentifier("conversation.approval.fullInput")
                } else if let failure {
                    PIInlineMessage(kind: .danger, text: failure).padding(PISpacing.s16)
                } else {
                    ProgressView("正在读取完整参数…").padding(PISpacing.s16)
                }
            }
            .piPageBackground()
            .piDetailNavBar(item.title)
            .toolbar {
                if let text = copyableText, !text.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            UIPasteboard.general.string = text
                            PIHaptics.selection()
                            copied = true
                            Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                copied = false
                            }
                        } label: {
                            Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                    }
                }
                if let loaded {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("已审阅") { finish(loaded.digest) }
                    }
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button(item.card == nil ? "完成" : "关闭") { finish(nil) }
                }
            }
        }
        .task {
            guard let card = item.card else { return }
            do {
                let result = try await load(card)
                var pages: [Substring] = []
                var start = result.text.startIndex
                while start < result.text.endIndex {
                    let targetEnd = result.text.index(start, offsetBy: 4_096, limitedBy: result.text.endIndex) ?? result.text.endIndex
                    let end: String.Index
                    if targetEnd < result.text.endIndex,
                       let newline = result.text[start..<targetEnd].lastIndex(of: "\n") {
                        end = result.text.index(after: newline)
                    } else {
                        end = targetEnd
                    }
                    pages.append(result.text[start..<end])
                    start = end
                }
                loaded = (pages, result.text, result.digest)
            }
            catch { failure = ConnectionErrorText.describe(error) }
        }
    }
}
