import SwiftUI
import PIiOSCore

struct TurnBudgetDraft {
    struct Limit {
        enum Mode { case automatic, fixed, unlimited }
        var mode: Mode
        var text: String

        init(_ amount: Int?) {
            mode = amount == nil ? .automatic : amount == 0 ? .unlimited : .fixed
            text = amount.flatMap { $0 > 0 ? String($0) : nil } ?? ""
        }

        func value(persistent: Bool) -> Int? {
            if persistent {
                if mode == .automatic { return nil }
                if mode == .unlimited { return 0 }
            } else if text.isEmpty { return nil }
            // A missing, zero or malformed custom value must never disable the limit.
            guard let number = Int(text), number > 0 else { return -1 }
            return number
        }
    }

    var seconds: Limit
    var tokens: Limit
    var requests: Limit

    init(_ budget: RACPTurnBudget?) {
        seconds = Limit(budget?.maxSeconds)
        tokens = Limit(budget?.maxTokens)
        requests = Limit(budget?.maxRequests)
    }

    func budget(persistent: Bool) -> RACPTurnBudget? {
        let value = RACPTurnBudget(maxRequests: requests.value(persistent: persistent),
                                   maxTokens: tokens.value(persistent: persistent),
                                   maxSeconds: seconds.value(persistent: persistent))
        return value == RACPTurnBudget() ? nil : value
    }
}

struct TurnBudgetFields: View {
    @Binding var draft: TurnBudgetDraft
    let persistent: Bool
    let allowsUnlimited: Bool

    private var noDefaultRequestCap: Bool { draft.seconds.mode == .unlimited && draft.tokens.mode == .unlimited }

    private var allUnlimited: Bool { noDefaultRequestCap && draft.requests.mode != .fixed }

    @ViewBuilder var body: some View {
        if persistent {
            VStack(alignment: .leading, spacing: PISpacing.s4) {
                HStack(spacing: PISpacing.s8) {
                    PersistentSectionHelp(title: "本轮预算", identifier: "budget.help") {
                        Text("运行时间包含等待、审批和重试，不含排队。")
                        Text("模型返回后才结算 Token，单次请求可能超额。达到上限后停止，已执行的操作不会撤回。")
                        if allowsUnlimited {
                            Text("时间和 Token 都不限时，默认请求次数也不限。你仍可单独设置请求上限。")
                        }
                    }
                    Spacer(minLength: 0)
                    toggleAll
                }
                PIGroup {
                    limit("运行时间", id: "seconds", unit: "秒", fallback: "2 小时", range: "1–86400", value: $draft.seconds)
                    limit("Token 预算", id: "tokens", unit: "Token", fallback: "100 万", range: "1–100000000", value: $draft.tokens)
                    limit("模型请求次数", id: "requests", unit: "次", fallback: noDefaultRequestCap ? "不限" : "100 次",
                          range: "1–1000", value: $draft.requests, last: true)
                }
                if !allowsUnlimited {
                    PIInlineMessage(kind: .info, text: "此服务器暂不支持不限预算。请更新 PI-adaptor 后重新连接。")
                } else if draft.budget(persistent: true)?.hasUnlimitedLimit == true {
                    PIInlineMessage(kind: .warning, text: "取消上限可能增加费用，持续无进展时仍会停止。")
                        .accessibilityIdentifier("budget.unlimitedWarning")
                }
            }
        } else {
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                PIGroup("仅下一次发送 · 留空表示不限") {
                    input("模型请求次数", id: "requests", range: "1–1000", text: $draft.requests.text, showsDivider: true)
                    input("总 Token", id: "tokens", range: "1–100000000", text: $draft.tokens.text, showsDivider: true)
                    input("执行秒数", id: "seconds", range: "1–86400", text: $draft.seconds.text, showsDivider: false)
                }
                PIInlineMessage(
                    kind: .info,
                    text: "运行时间包含等待、审批和重试，不含排队。Token 在模型返回后核算，单次请求可能超额。达到上限后停止，不撤回已执行的操作。"
                )
            }
        }
    }

    private var toggleAll: some View {
        Button {
            PIHaptics.selection()
            let mode: TurnBudgetDraft.Limit.Mode = allUnlimited ? .automatic : .unlimited
            draft.seconds.mode = mode
            draft.tokens.mode = mode
            draft.requests.mode = mode
        } label: {
            Label(allUnlimited ? "恢复默认预算" : "全部设为不限", systemImage: allUnlimited ? "arrow.uturn.backward" : "infinity")
                .font(PIFont.captionStrong)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(allowsUnlimited || allUnlimited ? PIColor.accent : PIColor.text2)
                .padding(.horizontal, PISpacing.s8)
                .frame(minHeight: PIMetrics.minHitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(PIPressableButtonStyle())
        .disabled(!allowsUnlimited && !allUnlimited)
        .accessibilityIdentifier("budget.toggleAll")
    }

    @ViewBuilder private func limit(_ label: String, id: String, unit: String, fallback: String, range: String,
                                    value: Binding<TurnBudgetDraft.Limit>, last: Bool = false) -> some View {
        let fixed = value.wrappedValue.mode == .fixed
        let display: String = switch value.wrappedValue.mode {
        case .automatic: "默认（\(fallback)）"
        case .fixed: "自定义"
        case .unlimited: "不限"
        }
        PIPickerRow(
            title: label,
            selection: value.mode,
            displayValue: display,
            showsDivider: !last || fixed,
            identifier: "budget.\(id).mode"
        ) {
            Text("默认（\(fallback)）").tag(TurnBudgetDraft.Limit.Mode.automatic)
            Text("自定义").tag(TurnBudgetDraft.Limit.Mode.fixed)
            Text("不限").tag(TurnBudgetDraft.Limit.Mode.unlimited).disabled(!allowsUnlimited)
        }
        if fixed {
            input("上限（\(unit)）", id: id, range: range, text: value.text, showsDivider: !last)
        }
    }

    private func input(_ title: String, id: String, range: String, text: Binding<String>, showsDivider: Bool) -> some View {
        PIControlRow(title: title, showsDivider: showsDivider) {
            TextField(range, text: text)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .font(PIFont.body.monospacedDigit())
                .foregroundStyle(PIColor.text)
                .frame(minWidth: 96, maxWidth: 148, minHeight: 34)
                .padding(.horizontal, PISpacing.s12)
                .piGlassInputSurface(inset: true)
                .accessibilityIdentifier("budget.\(id)")
        }
    }
}

/// 说明只在点按标题旁的图标时显示，风险提示和校验错误留在表单内。
struct PersistentSectionHelp<Content: View>: View {
    let title: String
    let identifier: String
    @ViewBuilder let content: () -> Content
    @State private var presented = false

    var body: some View {
        Button { presented = true } label: {
            HStack(spacing: PISpacing.s4) {
                Text(title).font(PIFont.section)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "info.circle").font(PIFont.caption)
            }
            .foregroundStyle(PIColor.text2)
            .padding(.horizontal, PISpacing.s8)
            .frame(minHeight: PIMetrics.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(PIPressableButtonStyle())
        .accessibilityLabel(title + "说明")
        .accessibilityIdentifier(identifier)
        .popover(isPresented: $presented) {
            VStack(alignment: .leading, spacing: PISpacing.s8, content: content)
                .font(PIFont.caption)
                .foregroundStyle(PIColor.text)
                .frame(width: 260, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(PISpacing.s16)
                .presentationCompactAdaptation(.popover)
        }
    }
}
