import SwiftUI
import PIiOSCore

/// Freeze the comparison while progress events keep arriving behind the sheet.
struct PersistentEditTarget: Identifiable {
    let turn: RACPTurnRef
    let state: RACPPersistentState
    let base: RACPPersistentConfiguration
    var id: String { turn.id }
    var running: Bool { !turn.isFinished && turn.status != "queued" }

    init?(_ turn: RACPTurnRef) {
        guard let state = turn.persistent else { return nil }
        self.turn = turn
        self.state = state
        base = state.configuration(budget: turn.budget)
    }
}

struct PersistentConfigurationSummary: View {
    let value: RACPPersistentConfiguration
    var before: RACPPersistentConfiguration?

    private struct Row: Identifiable {
        let id: String
        let text: String
        let previous: String?
    }

    private var rows: [Row] {
        var rows: [Row] = []
        func add(_ title: String, _ render: (RACPPersistentConfiguration) -> String) {
            let text = render(value)
            let previous = before.map(render)
            if previous?.utf8.elementsEqual(text.utf8) != true {
                rows.append(Row(id: title, text: text, previous: previous))
            }
        }
        func lines(_ values: [String]?) -> String {
            guard let values, !values.isEmpty else { return "无" }
            return values.joined(separator: "\n")
        }
        func limit(_ number: Int?, _ unit: String, _ fallback: String) -> String {
            guard let number else { return "默认（\(fallback)）" }
            return number == 0 ? "不限" : "\(number) \(unit)"
        }
        add("目标") { $0.goal }
        add("验收条件") { lines($0.options.acceptanceCriteria) }
        add("回答必须包含") { lines($0.options.requiredText) }
        add("规划模型") { $0.options.plannerModelId ?? "当前模型" }
        add("独立审查结果") { $0.options.review == false ? "关" : "开" }
        add("审查模型") { $0.options.review == false ? "不使用" : $0.options.reviewModelId ?? "当前模型" }
        add("纯文本模式") { $0.options.textOnly == true ? "开" : "关" }
        add("原生持续推理") { $0.options.nativeReasoning == true ? "开" : "关" }
        add("自动调节思考档位") { $0.options.adaptiveThinking == false ? "关" : "开" }
        add("运行时间") { limit($0.budget.maxSeconds, "秒", "2 小时") }
        add("Token 预算") { limit($0.budget.maxTokens, "Token", "100 万") }
        add("模型请求次数") {
            limit($0.budget.maxRequests, "次", $0.budget.maxSeconds == 0 && $0.budget.maxTokens == 0 ? "不限" : "100 次")
        }
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    Text(row.id)
                        .font(PIFont.captionStrong)
                        .foregroundStyle(PIColor.text2)
                    if let previous = row.previous {
                        VStack(alignment: .leading, spacing: 6) {
                            PIStatusPill(text: "修改前", tone: .neutral)
                            Text(previous)
                                .font(PIFont.body)
                                .foregroundStyle(PIColor.text2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .padding(PISpacing.s12)
                        .background(PIColor.surface2, in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous))

                        VStack(alignment: .leading, spacing: 6) {
                            PIStatusPill(text: "修改后", tone: .accent)
                            Text(row.text)
                                .font(PIFont.body)
                                .foregroundStyle(PIColor.text)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .padding(PISpacing.s12)
                        .background(PIColor.accentSoft, in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous))
                    } else {
                        Text(row.text)
                            .font(PIFont.body)
                            .foregroundStyle(PIColor.text)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, PISpacing.s12)
                if index < rows.count - 1 {
                    PIRowDivider(leadingInset: 0, trailingInset: 0)
                }
            }
        }
    }
}
