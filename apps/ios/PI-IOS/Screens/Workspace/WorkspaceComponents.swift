import SwiftUI
import PIiOSCore

// MARK: - 工作空间通用容器与视觉组件（quiet-v2）

struct WorkspacePage<Content: View>: View {
    var spacing: CGFloat = PISpacing.s24
    var topPadding: CGFloat = PISpacing.s12
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) {
                content()
            }
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.top, topPadding)
            .padding(.bottom, PISpacing.s32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(.interactively)
        .piDismissKeyboardOnTap()
        .piPageBackground()
    }
}

enum WorkspaceRoleKind {
    case coordinator
    case verifier
    case reviewer
    case drafter
    case member

    static func forIndex(_ index: Int) -> WorkspaceRoleKind {
        switch index {
        case 0: return .coordinator
        case 1: return .verifier
        case 2: return .reviewer
        default: return .drafter
        }
    }

    var title: String {
        switch self {
        case .coordinator: return "协调与实现"
        case .verifier: return "独立验证"
        case .reviewer: return "只读审查"
        case .drafter: return "并行撰稿"
        case .member: return "助手"
        }
    }

    var tone: PIPillTone {
        switch self {
        case .coordinator: return .accent
        case .verifier: return .success
        case .reviewer: return .warning
        case .drafter, .member: return .neutral
        }
    }
}

/// 助手专属图标解析：根据角色名称与职责语义匹配清晰可辨的 SF Symbol，
/// 兜底按稳定哈希分配技术向图标，确保同一助手在全 App 内保持一致的视觉识别。
struct WorkspaceBotGlyph: Equatable {
    let symbol: String
    let tone: PIPillTone

    static func resolve(name: String, prompt: String = "", id: String = "", overrideTone: PIPillTone? = nil) -> WorkspaceBotGlyph {
        let lowerName = name.lowercased()
        let combined = (name + " " + prompt).lowercased()

        func pick(_ symbol: String, _ defaultTone: PIPillTone) -> WorkspaceBotGlyph {
            WorkspaceBotGlyph(symbol: symbol, tone: overrideTone ?? defaultTone)
        }

        // 先按名称精准匹配，避免长提示词里的泛词盖掉角色主职责。
        if id == "pi-chief" { return pick("sparkles", .accent) }
        if let matched = match(in: lowerName) {
            return pick(matched.symbol, matched.tone)
        }
        if let matched = match(in: combined) {
            return pick(matched.symbol, matched.tone)
        }

        let fallbackPool: [(String, PIPillTone)] = [
            ("cpu.fill", .accent),
            ("sparkles", .accent),
            ("lightbulb.fill", .warning),
            ("cube.fill", .neutral),
            ("books.vertical.fill", .neutral),
            ("puzzlepiece.extension.fill", .success),
            ("atom", .accent),
            ("wand.and.stars", .neutral),
        ]
        let key = id.isEmpty ? name : id
        let hash = fnv1a(key)
        let chosen = fallbackPool[Int(hash % UInt64(fallbackPool.count))]
        return pick(chosen.0, chosen.1)
    }

    private static func match(in text: String) -> (symbol: String, tone: PIPillTone)? {
        let rules: [(keywords: [String], symbol: String, tone: PIPillTone)] = [
            (["投研主笔"], "briefcase.fill", .accent),
            (["财务核验"], "checkmark.seal.fill", .success),
            (["风险审查"], "shield.lefthalf.filled", .warning),
            (["行业研究"], "chart.pie.fill", .neutral),
            (["股票研究", "个股研究"], "building.2.fill", .accent),
            (["财报分析"], "doc.text.fill", .neutral),
            (["技术面分析", "量价分析"], "chart.line.uptrend.xyaxis", .success),
            (["风险评估"], "exclamationmark.triangle.fill", .warning),
            (["安全", "security", "secops", "隐私", "合规", "风控"], "lock.shield.fill", .warning),
            (["审查", "评审", "审计", "review", "audit", "inspector", "校对"], "doc.text.magnifyingglass", .warning),
            (["测试", "验证", "质检", "qa", "test", "verify", "quality"], "checkmark.shield.fill", .success),
            (["架构", "architect", "系统设计"], "square.stack.3d.up.fill", .accent),
            (["ui", "ux", "界面", "视觉", "设计师", "设计", "design", "figma"], "paintbrush.pointed.fill", .accent),
            (["前端", "frontend", "ios", "android", "客户端", "web", "swift"], "macwindow", .accent),
            (["后端", "服务端", "数据库", "运维", "部署", "backend", "server", "devops", "infra", "sre"], "server.rack", .neutral),
            (["全栈", "开发", "编程", "工程", "代码", "程序员", "fullstack", "dev", "coder", "engineer", "implement"], "chevron.left.forwardslash.chevron.right", .accent),
            (["调试", "排查", "排障", "修复", "debug", "troubleshoot", "bugfix"], "wrench.and.screwdriver.fill", .warning),
            (["数据", "分析", "量化", "统计", "指标", "财务", "data", "analyst", "metric", "finance", "quant"], "chart.xyaxis.line", .success),
            (["研究", "调研", "检索", "情报", "research", "investigat", "scholar"], "magnifyingglass", .neutral),
            (["产品", "规划", "需求", "协调", "项目经理", "pm", "product", "plan", "coordinator", "manager"], "list.bullet.clipboard.fill", .accent),
            (["翻译", "译者", "多语言", "translate", "localiz"], "character.book.closed.fill", .neutral),
            (["文档", "写作", "文案", "撰稿", "编辑", "说明", "手册", "doc", "write", "writer", "copy", "editor", "author"], "doc.richtext.fill", .neutral),
        ]
        for rule in rules {
            if rule.keywords.contains(where: { text.contains($0) }) {
                return (rule.symbol, rule.tone)
            }
        }
        return nil
    }

    private static func fnv1a(_ text: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
    }
}

/// 助手专属图标徽章：连续圆角方形底 + 细发丝内描边 + 语义色 SF Symbol。
struct WorkspaceBotIcon: View {
    let name: String
    var prompt: String = ""
    var id: String = ""
    var overrideTone: PIPillTone? = nil
    var size: CGFloat = 36

    private var glyph: WorkspaceBotGlyph {
        WorkspaceBotGlyph.resolve(name: name, prompt: prompt, id: id, overrideTone: overrideTone)
    }

    private var cornerRadius: CGFloat {
        max(7, size * 0.28)
    }

    var body: some View {
        let resolved = glyph
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(resolved.tone.background)
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    resolved.tone == .neutral
                        ? PIColor.separator.opacity(0.8)
                        : resolved.tone.foreground.opacity(0.18),
                    lineWidth: PIMetrics.hairline
                )
            if id == "pi-chief" {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(PIColor.accent.gradient)
                Text(verbatim: "π")
                    .font(.system(size: size * 0.74, weight: .bold, design: .rounded))
                    .foregroundStyle(PIColor.onAccent)
                    .offset(y: -size * 0.06)
            } else {
                Image(systemName: resolved.symbol)
                    .font(.system(size: size * 0.44, weight: .semibold))
                    .foregroundStyle(resolved.tone.foreground)
                    .symbolRenderingMode(.hierarchical)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// 团队成员图标叠排预览：用于团队列表与卡片，直观展示成员构成。
struct WorkspaceTeamIconStack: View {
    let bots: [WorkspaceBoard.Bot]
    var fallbackNames: [String] = []
    var iconSize: CGFloat = 24

    var body: some View {
        let items: [(id: String, name: String, prompt: String)] = bots.isEmpty
            ? fallbackNames.prefix(3).enumerated().map { ("f-\($0.offset)", $0.element, "") }
            : bots.prefix(3).map { ($0.id, $0.name, $0.prompt) }

        if items.isEmpty {
            WorkspaceAvatar(style: .team, size: 36)
        } else {
            HStack(spacing: -(iconSize * 0.26)) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    WorkspaceBotIcon(
                        name: item.name,
                        prompt: item.prompt,
                        id: item.id,
                        size: iconSize
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: max(7, iconSize * 0.28), style: .continuous)
                            .strokeBorder(PIColor.surface, lineWidth: 1.5)
                    )
                    .zIndex(Double(items.count - index))
                }
            }
            .accessibilityHidden(true)
        }
    }
}

/// 克制的通用身份头像：用于团队、群聊、状态或指定助手。
struct WorkspaceAvatar: View {
    enum Style {
        case bot(name: String, prompt: String = "", id: String = "", tone: PIPillTone? = nil)
        case team
        case privateChat
        case groupChat
        case icon(String, tone: PIPillTone = .neutral)
    }

    let style: Style
    var size: CGFloat = 34

    private var tone: PIPillTone {
        switch style {
        case .bot(let name, let prompt, let id, let overrideTone):
            return WorkspaceBotGlyph.resolve(name: name, prompt: prompt, id: id, overrideTone: overrideTone).tone
        case .team, .groupChat: return .accent
        case .privateChat: return .neutral
        case .icon(_, let tone): return tone
        }
    }

    var body: some View {
        switch style {
        case .bot(let name, let prompt, let id, let overrideTone):
            WorkspaceBotIcon(name: name, prompt: prompt, id: id, overrideTone: overrideTone, size: size)
        case .team:
            badge(symbol: "person.3.fill", tone: .accent, ratio: 0.36)
        case .privateChat:
            badge(symbol: "person.fill", tone: .neutral, ratio: 0.40)
        case .groupChat:
            badge(symbol: "bubble.left.and.bubble.right.fill", tone: .accent, ratio: 0.36)
        case .icon(let name, let tone):
            badge(symbol: name, tone: tone, ratio: 0.40)
        }
    }

    private func badge(symbol: String, tone: PIPillTone, ratio: CGFloat) -> some View {
        let radius = max(7, size * 0.28)
        return ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(tone.background)
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(
                    tone == .neutral ? PIColor.separator.opacity(0.75) : tone.foreground.opacity(0.16),
                    lineWidth: PIMetrics.hairline
                )
            Image(systemName: symbol)
                .font(.system(size: size * ratio, weight: .semibold))
                .foregroundStyle(tone.foreground)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - 任务状态与阶段进度

extension WorkspaceBoard.Run {
    var statusTone: PIPillTone {
        switch status {
        case "completed", "accepted": return .success
        case "failed": return .danger
        case "canceled": return .neutral
        default: return active ? .accent : .warning
        }
    }

    var statusIcon: String {
        switch status {
        case "completed", "accepted": return "checkmark.seal.fill"
        case "approval": return "checkmark.circle.fill"
        case "planned": return "list.bullet.clipboard"
        case "draft": return "doc.text"
        case "paused": return "pause.circle.fill"
        case "budget": return "gauge.with.dots.needle.100percent"
        case "conflict", "uncertain": return "exclamationmark.triangle.fill"
        case "failed": return "xmark.octagon.fill"
        case "canceled": return "slash.circle"
        default: return "bolt.fill"
        }
    }
}

struct WorkspaceRunStatusPill: View {
    let run: WorkspaceBoard.Run

    var body: some View {
        PIStatusPill(
            text: run.stateTitle,
            icon: run.active ? nil : run.statusIcon,
            tone: run.statusTone,
            showsSpinner: run.active
        )
    }
}

enum WorkspaceTokenBudget {
    static func limit(_ maxTokens: Int) -> String {
        maxTokens == 0 ? "Token 不限" : "最多 \(maxTokens.formatted()) Token"
    }

    static func usage(_ tokens: Int, limit: Int, compact: Bool = false) -> String {
        let used = compact ? PIFormat.compactTokens(tokens) : tokens.formatted()
        let maximum = limit == 0 ? "不限" : (compact ? PIFormat.compactTokens(limit) : limit.formatted())
        return used + (compact ? "/" : " / ") + maximum
    }
}

enum WorkspaceBudgetText {
    static func requests(_ limit: Int) -> String {
        limit == 0 ? "请求不限" : "最多 \(limit) 次请求"
    }

    static func duration(_ limit: Int) -> String {
        limit == 0 ? "时长不限" : "最长 \(limit.formatted()) 秒"
    }

    static func repairs(_ limit: Int) -> String {
        limit == 0 ? "不返工" : "最多返工 \(limit) 次"
    }

    static func limits(requests: Int, tokens: Int, seconds: Int, repairs: Int) -> String {
        [Self.requests(requests), WorkspaceTokenBudget.limit(tokens), duration(seconds), Self.repairs(repairs)]
            .joined(separator: "，")
    }
}

extension WorkspaceBoard.Run {
    var requestUsage: String { requests.formatted() + "/" + (maxRequests == 0 ? "不限" : maxRequests.formatted()) }
    var durationUsage: String {
        let used = (elapsed / 1000).formatted() + " 秒"
        return used + " / " + (maxSeconds == 0 ? "不限" : maxSeconds.formatted() + " 秒")
    }
    var repairUsage: String {
        if maxRepairs > 0 { return "\(repairs)/\(maxRepairs)" }
        return repairs == 0 ? "关闭" : "\(repairs) 次 · 已关闭"
    }
}

struct WorkspaceBudgetBar: View {
    let run: WorkspaceBoard.Run

    private var fraction: Double {
        guard run.maxRequests > 0 else { return 0 }
        return min(1, max(0, Double(run.requests) / Double(run.maxRequests)))
    }

    private var fillColor: Color {
        if fraction >= 0.9 && run.statusTone != .success { return PIColor.warning }
        return run.statusTone == .neutral ? PIColor.text2 : run.statusTone.foreground
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            if run.maxRequests > 0 {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(PIColor.surface3)
                        Capsule().fill(fillColor)
                            .frame(width: max(fraction > 0 ? 6 : 0, proxy.size.width * fraction))
                    }
                }
                .frame(height: 5)
                .accessibilityHidden(true)
            }
            ViewThatFits(in: .horizontal) {
                Grid(alignment: .leading, horizontalSpacing: PISpacing.s24, verticalSpacing: PISpacing.s8) {
                    GridRow {
                        requestMetric
                        tokenMetric
                    }
                    GridRow {
                        durationMetric
                        repairMetric
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    requestMetric
                    tokenMetric
                    durationMetric
                    repairMetric
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(run.budgetSummary)
    }

    private var requestMetric: some View { metricLabel("请求", value: run.requestUsage) }
    private var tokenMetric: some View {
        metricLabel("Token", value: WorkspaceTokenBudget.usage(run.tokens, limit: run.maxTokens, compact: true))
    }
    private var durationMetric: some View { metricLabel("已结算时长", value: run.durationUsage) }
    private var repairMetric: some View { metricLabel("返工", value: run.repairUsage) }

    private func metricLabel(_ title: String, value: String) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(PIFont.metaSmall)
                .foregroundStyle(PIColor.text3)
            Text(value)
                .font(PIFont.metaSmall.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(PIColor.text2)
        }
    }
}

/// 团队任务五阶段流水线：规划 → 实现 → 验证 → 审查 → 交付。
struct WorkspaceStagePipeline: View {
    let run: WorkspaceBoard.Run

    private var labels: [String] {
        if run.dispatch == "direct" { return ["规划", "撰写", "人工验收"] }
        return [run.dispatch == "chief" ? "分工" : "规划", "实现", "验证", "审查", "交付"]
    }

    private var currentIndex: Int {
        switch run.status {
        case "completed", "accepted": return labels.count
        case "approval": return labels.count - 1
        case "draft": return 0
        case "planned": return 1
        default:
            switch run.stage {
            case "plan": return 0
            case "write", "merge": return 1
            case "test": return 2
            case "review": return 3
            default: return run.plan.isEmpty ? 0 : 1
            }
        }
    }

    private var activeTint: Color {
        switch run.status {
        case "failed": return PIColor.danger
        case "paused", "conflict", "budget", "uncertain", "approval", "planned": return PIColor.warning
        case "canceled": return PIColor.text3
        default: return PIColor.accent
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(labels.enumerated()), id: \.offset) { index, label in
                let isDone = index < currentIndex
                let isCurrent = index == currentIndex && currentIndex < labels.count
                VStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .fill(isDone ? PIColor.successSoft : (isCurrent ? activeTint.opacity(0.16) : PIColor.surface2))
                            .frame(width: 22, height: 22)
                        if isDone {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(PIColor.success)
                        } else if isCurrent {
                            Circle()
                                .fill(activeTint)
                                .frame(width: 8, height: 8)
                        } else {
                            Circle()
                                .fill(PIColor.separatorStrong.opacity(0.5))
                                .frame(width: 6, height: 6)
                        }
                    }
                    Text(label)
                        .font(.system(size: 11, weight: isCurrent ? .semibold : .medium))
                        .foregroundStyle(isCurrent ? PIColor.text : (isDone ? PIColor.text2 : PIColor.text3))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)

                if index < labels.count - 1 {
                    Rectangle()
                        .fill(index < currentIndex ? PIColor.success.opacity(0.55) : PIColor.separator)
                        .frame(height: 1.5)
                        .frame(maxWidth: 24)
                        .padding(.bottom, 18)
                }
            }
        }
        .padding(.vertical, PISpacing.s4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("当前阶段：\(run.stateTitle)")
    }
}

// MARK: - 验收条件结构化展示

struct WorkspaceCriterionRow: View {
    let raw: String
    var showsDivider: Bool = true

    private var parsed: (badge: String, tone: PIPillTone, value: String) {
        let prefixes: [(String, String)] = [
            ("contains:", "包含"),
            ("excludes:", "排除"),
            ("heading:", "标题"),
            ("jsonKey:", "字段"),
        ]
        for (prefix, label) in prefixes {
            if raw.hasPrefix(prefix) {
                return ("自动 · \(label)", .accent, String(raw.dropFirst(prefix.count)))
            }
        }
        return ("人工验收", .neutral, raw)
    }

    var body: some View {
        let info = parsed
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: PISpacing.s12) {
                PIStatusPill(text: info.badge, tone: info.tone)
                Text(info.value.isEmpty ? raw : info.value)
                    .font(PIFont.body)
                    .foregroundStyle(PIColor.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, PISpacing.s16)
            .padding(.vertical, PISpacing.s12)
            if showsDivider {
                PIRowDivider()
            }
        }
    }
}

// MARK: - 分组内表单行原语（替代裸 SwiftUI Form）

struct WorkspaceKeyValueRow: View {
    let title: String
    let value: String
    var isMonospaced: Bool = false
    var showsDivider: Bool = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: PISpacing.s12) {
                Text(title)
                    .font(PIFont.body)
                    .foregroundStyle(PIColor.text2)
                Spacer(minLength: PISpacing.s8)
                Text(value)
                    .font(isMonospaced ? PIFont.metaMono : PIFont.body)
                    .foregroundStyle(PIColor.text)
                    .multilineTextAlignment(.trailing)
                    .textSelection(.enabled)
            }
            .padding(.horizontal, PISpacing.s16)
            .padding(.vertical, PISpacing.s12)
            .frame(minHeight: PIMetrics.minHitTarget)
            if showsDivider {
                PIRowDivider()
            }
        }
    }
}

struct WorkspacePickerRow<SelectionValue: Hashable, Content: View>: View {
    let title: String
    @Binding var selection: SelectionValue
    var showsDivider: Bool = true
    @ViewBuilder let options: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: PISpacing.s12) {
                Text(title)
                    .font(PIFont.listTitle)
                    .foregroundStyle(PIColor.text)
                Spacer(minLength: PISpacing.s8)
                Picker(title, selection: $selection) {
                    options()
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .tint(PIColor.accent)
            }
            .padding(.horizontal, PISpacing.s16)
            .padding(.vertical, 6)
            .frame(minHeight: PIMetrics.listRowMinHeight)
            if showsDivider {
                PIRowDivider()
            }
        }
    }
}

struct WorkspaceToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    var showsDivider: Bool = true

    var body: some View {
        VStack(spacing: 0) {
            Toggle(isOn: $isOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(PIFont.listTitle)
                        .foregroundStyle(PIColor.text)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(PIFont.caption)
                            .foregroundStyle(PIColor.text2)
                    }
                }
            }
            .tint(PIColor.accent)
            .padding(.horizontal, PISpacing.s16)
            .padding(.vertical, PISpacing.s12)
            .frame(minHeight: PIMetrics.listRowMinHeight)
            if showsDivider {
                PIRowDivider()
            }
        }
    }
}

struct WorkspaceNumberRow: View {
    let title: String
    var unit: String? = nil
    @Binding var value: Int
    var showsDivider: Bool = true

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: PISpacing.s12) {
                Text(title)
                    .font(PIFont.listTitle)
                    .foregroundStyle(PIColor.text)
                Spacer(minLength: PISpacing.s8)
                HStack(spacing: 6) {
                    TextField(title, value: $value, format: .number.grouping(.never))
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.trailing)
                        .font(PIFont.body.monospacedDigit())
                        .foregroundStyle(PIColor.text)
                        .frame(minWidth: 72, maxWidth: 116)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .piGlassInputSurface(
                            cornerRadius: PIRadius.control,
                            fallback: AnyShapeStyle(PIColor.surface2)
                        )
                        .accessibilityLabel(title)
                    if let unit {
                        Text(unit)
                            .font(PIFont.caption)
                            .foregroundStyle(PIColor.text3)
                    }
                }
            }
            .padding(.horizontal, PISpacing.s16)
            .padding(.vertical, 8)
            .frame(minHeight: PIMetrics.listRowMinHeight)
            if showsDivider {
                PIRowDivider()
            }
        }
    }
}

struct WorkspaceFieldNote: View {
    let text: String

    var body: some View {
        Text(text)
            .font(PIFont.caption)
            .foregroundStyle(PIColor.text3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, PISpacing.s8)
    }
}

/// 统一的模型服务选择组（替代原裸 Form Section）。
struct WorkspaceModelPickerGroup: View {
    @EnvironmentObject private var store: WorkspaceStore
    var title: String = "模型服务"

    var body: some View {
        PIGroup(title) {
            if store.providers.isEmpty {
                PIListRow(
                    title: "尚未配置模型服务",
                    subtitle: "请先在设置中添加模型服务，再下拉刷新",
                    icon: "cpu",
                    iconTint: PIColor.text3,
                    isReadOnly: true,
                    showsDivider: false
                )
            } else {
                WorkspacePickerRow(
                    title: "服务",
                    selection: Binding(get: { store.providerID }, set: store.select),
                    showsDivider: true
                ) {
                    if store.providerID.isEmpty { Text("请重新选择服务").tag("") }
                    ForEach(store.providers) { Text($0.name).tag($0.id) }
                }
                WorkspacePickerRow(
                    title: "默认模型",
                    selection: $store.modelID,
                    showsDivider: false
                ) {
                    if store.modelID.isEmpty { Text("请选择模型").tag("") }
                    ForEach(store.provider?.models ?? [], id: \.id) { Text($0.displayName).tag($0.id) }
                }
            }
        }
    }
}

/// 统一的危险删除组（替代裸 Button）。
struct WorkspaceDeleteGroup: View {
    @EnvironmentObject private var store: WorkspaceStore
    let name: String
    let id: String
    let target: String
    var detail: String = "删除后无法恢复。"
    @State private var showing = false

    var body: some View {
        PIGroup {
            PIDangerRow(title: "删除\(name)", isEnabled: !store.blocked) {
                showing = true
            }
        }
        .confirmationDialog("删除\(name)？", isPresented: $showing, titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                Task { if await store.remove(id, from: target) { store.back() } }
            }
        } message: {
            Text(detail)
        }
    }
}
