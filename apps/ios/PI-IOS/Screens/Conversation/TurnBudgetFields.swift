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

    var body: some View {
        Section {
            if persistent {
                limit("运行时间", id: "seconds", unit: "秒", fallback: "2 小时", range: "1–86400", value: $draft.seconds)
                limit("Token 预算", id: "tokens", unit: "Token", fallback: "100 万", range: "1–100000000", value: $draft.tokens)
                limit("模型请求次数", id: "requests", unit: "次", fallback: noDefaultRequestCap ? "不限" : "100 次",
                      range: "1–1000", value: $draft.requests)
                let allUnlimited = noDefaultRequestCap && draft.requests.mode != .fixed
                Button(allUnlimited ? "恢复默认预算" : "全部设为不限") {
                    let mode: TurnBudgetDraft.Limit.Mode = allUnlimited ? .automatic : .unlimited
                    draft.seconds.mode = mode
                    draft.tokens.mode = mode
                    draft.requests.mode = mode
                }
                .disabled(!allowsUnlimited && !allUnlimited)
                .accessibilityIdentifier("budget.toggleAll")
            } else {
                input("模型请求次数", id: "requests", range: "1–1000", text: $draft.requests.text)
                input("总 Token", id: "tokens", range: "1–100000000", text: $draft.tokens.text)
                input("执行秒数", id: "seconds", range: "1–86400", text: $draft.seconds.text)
            }
        } header: {
            Text(persistent ? "本轮预算" : "仅下一次发送 · 留空表示不限")
        } footer: {
            if persistent {
                Text(allowsUnlimited
                     ? "时间和 Token 都不限时，请求次数默认也不限。持续运行会产生费用，无进展时仍会停止。"
                     : "此服务器暂不支持不限预算。请更新 PI-adaptor 后重新连接。")
            }
            Text("运行时间包含等待、审批和重试，不含排队。Token 在模型返回后核算，单次请求可能超额。达到上限后停止，不撤回已执行的操作。")
        }
    }

    @ViewBuilder private func limit(_ label: String, id: String, unit: String, fallback: String, range: String,
                                    value: Binding<TurnBudgetDraft.Limit>) -> some View {
        Picker(label, selection: value.mode) {
            Text("默认（\(fallback)）").tag(TurnBudgetDraft.Limit.Mode.automatic)
            Text("自定义").tag(TurnBudgetDraft.Limit.Mode.fixed)
            Text("不限").tag(TurnBudgetDraft.Limit.Mode.unlimited).disabled(!allowsUnlimited)
        }
        .accessibilityIdentifier("budget.\(id).mode")
        if value.wrappedValue.mode == .fixed {
            input("上限（\(unit)）", id: id, range: range, text: value.text)
        }
    }

    private func input(_ title: String, id: String, range: String, text: Binding<String>) -> some View {
        LabeledContent(title) {
            TextField(range, text: text)
                .keyboardType(.numberPad)
                .multilineTextAlignment(.trailing)
                .accessibilityIdentifier("budget.\(id)")
        }
    }
}
