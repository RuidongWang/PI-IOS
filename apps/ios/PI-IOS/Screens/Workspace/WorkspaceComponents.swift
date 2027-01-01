import SwiftUI
import PIiOSCore

// MARK: - 工作空间通用容器与视觉组件（quiet-v2）

typealias WorkspacePage<Content: View> = PIPage<Content>
typealias WorkspaceKeyValueRow = PIKeyValueRow

struct WorkspaceSectionAction: View {
    let title: String
    let actionTitle: String
    var identifier: String? = nil
    let action: () -> Void

    var body: some View {
        HStack(spacing: PISpacing.s8) {
            PISectionHeader(text: title)
                .lineLimit(1)
            Spacer(minLength: PISpacing.s4)
            Button(action: action) {
                Text(actionTitle).piCaptionStrong(PIColor.accent)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, PISpacing.s8)
                    .frame(minHeight: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PIPressableButtonStyle())
            .piOptionalIdentifier(identifier)
        }
    }
}

struct WorkspaceLink<Label: View>: View {
    let route: WorkspaceRoute
    var minHeight: CGFloat? = 60
    @ViewBuilder let label: () -> Label

    var body: some View {
        NavigationLink(value: route) {
            HStack(spacing: PISpacing.s12) {
                label()
                PIRowChevron()
            }
            .piRowInsets()
            .frame(minHeight: minHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(PIPressableButtonStyle())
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

    static func forIndex(_ index: Int, memberCount: Int) -> WorkspaceRoleKind {
        if memberCount == 2 {
            return index == 0 ? .coordinator : .reviewer
        }
        return forIndex(index)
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

    private final class CachedGlyph: NSObject, Sendable {
        let symbol: String
        let tone: PIPillTone
        init(symbol: String, tone: PIPillTone) {
            self.symbol = symbol
            self.tone = tone
        }
    }

    private final class GlyphCache: @unchecked Sendable {
        private let storage: NSCache<NSString, CachedGlyph> = {
            let cache = NSCache<NSString, CachedGlyph>()
            cache.countLimit = 256
            return cache
        }()

        func object(forKey key: NSString) -> CachedGlyph? {
            storage.object(forKey: key)
        }

        func setObject(_ obj: CachedGlyph, forKey key: NSString) {
            storage.setObject(obj, forKey: key)
        }
    }

    private static let cache = GlyphCache()

    static func resolve(name: String, prompt: String = "", id: String = "", overrideTone: PIPillTone? = nil) -> WorkspaceBotGlyph {
        func pick(_ symbol: String, _ defaultTone: PIPillTone) -> WorkspaceBotGlyph {
            WorkspaceBotGlyph(symbol: symbol, tone: overrideTone ?? defaultTone)
        }

        // 先按名称精准匹配，避免长提示词里的泛词盖掉角色主职责。
        if id == "pi-chief" { return pick("sparkles", .accent) }
        let cacheKey = "\(id)\u{0}\(name)\u{0}\(prompt)" as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return pick(cached.symbol, cached.tone)
        }

        let resolved: (symbol: String, tone: PIPillTone)
        if let matched = match(in: name.lowercased()) ?? match(in: (name + " " + prompt).lowercased()) {
            resolved = matched
        } else {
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
            resolved = (chosen.0, chosen.1)
        }
        cache.setObject(CachedGlyph(symbol: resolved.symbol, tone: resolved.tone), forKey: cacheKey)
        return pick(resolved.symbol, resolved.tone)
    }

    private static let rules: [(keywords: [String], symbol: String, tone: PIPillTone)] = [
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

    private static func match(in text: String) -> (symbol: String, tone: PIPillTone)? {
        guard let match = rules.first(where: { rule in rule.keywords.contains { text.contains($0) } }) else { return nil }
        return (match.symbol, match.tone)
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

/// 首席保留 π 标识，其他身份共用单层圆角图标。
struct WorkspaceBotIcon: View {
    let name: String
    var prompt: String = ""
    var id: String = ""
    var overrideTone: PIPillTone? = nil
    var size: CGFloat = 36

    private var glyph: WorkspaceBotGlyph {
        WorkspaceBotGlyph.resolve(name: name, prompt: prompt, id: id, overrideTone: overrideTone)
    }

    var body: some View {
        if id == "pi-chief" {
            Text(verbatim: "π")
                .font(.system(size: size * 0.74, weight: .bold, design: .rounded))
                .foregroundStyle(PIColor.onAccent)
                .offset(y: -size * 0.06)
                .frame(width: size, height: size)
                .background(PIColor.accent, in: RoundedRectangle(cornerRadius: max(7, size * 0.28), style: .continuous))
                .accessibilityHidden(true)
        } else {
            let resolved = glyph
            WorkspaceSymbol(symbol: resolved.symbol, tone: resolved.tone, size: size, ratio: 0.44)
        }
    }
}

private struct WorkspaceSymbol: View {
    let symbol: String
    let tone: PIPillTone
    let size: CGFloat
    let ratio: CGFloat

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * ratio, weight: .semibold))
            .foregroundStyle(tone.foreground)
            .frame(width: size, height: size)
            .background(tone.background, in: RoundedRectangle(cornerRadius: max(7, size * 0.28), style: .continuous))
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

    var body: some View {
        switch style {
        case .bot(let name, let prompt, let id, let overrideTone):
            WorkspaceBotIcon(name: name, prompt: prompt, id: id, overrideTone: overrideTone, size: size)
        case .team:
            WorkspaceSymbol(symbol: "person.3.fill", tone: .accent, size: size, ratio: 0.36)
        case .privateChat:
            WorkspaceSymbol(symbol: "person.fill", tone: .neutral, size: size, ratio: 0.40)
        case .groupChat:
            WorkspaceSymbol(symbol: "bubble.left.and.bubble.right.fill", tone: .accent, size: size, ratio: 0.36)
        case .icon(let name, let tone):
            WorkspaceSymbol(symbol: name, tone: tone, size: size, ratio: 0.40)
        }
    }
}

// MARK: - 任务状态与阶段进度

extension PIPillTone {
    static func taskStatus(_ status: String) -> Self {
        switch status {
        case "completed", "accepted": return .success
        case "failed": return .danger
        case "canceled": return .neutral
        case "running", "planning": return .accent
        default: return .warning
        }
    }
}

extension WorkspaceBoard.Run {
    var statusTone: PIPillTone { .taskStatus(status) }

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

    static func repairs(_ limit: Int, unlimited: Bool) -> String {
        if unlimited { return "返工不限" }
        return limit == 0 ? "不返工" : "最多返工 \(limit) 次"
    }

    static func limits(requests: Int, tokens: Int, seconds: Int, repairs: Int, unlimitedRepairs: Bool) -> String {
        [Self.requests(requests), WorkspaceTokenBudget.limit(tokens), duration(seconds), Self.repairs(repairs, unlimited: unlimitedRepairs)]
            .joined(separator: "，")
    }
}

extension WorkspaceBoard.Run {
    var requestUsage: String { requests.formatted() + "/" + (maxRequests == 0 ? "不限" : maxRequests.formatted()) }
    var durationUsage: String {
        let used = (elapsed / 1000).formatted() + " 秒"
        return used + " / " + (maxSeconds == 0 ? "不限" : maxSeconds.formatted() + " 秒")
    }
    var compactDurationUsage: String {
        let usedSec = max(0, elapsed / 1000)
        let usedText: String = {
            if usedSec >= 60 {
                let mins = usedSec / 60
                let rem = usedSec % 60
                return rem == 0 ? "\(mins)m" : "\(mins)m\(rem)s"
            }
            return "\(usedSec)s"
        }()
        if maxSeconds > 0 && Double(usedSec) / Double(maxSeconds) >= 0.8 {
            let capText = maxSeconds >= 60 && maxSeconds % 60 == 0 ? "\(maxSeconds / 60)m" : "\(maxSeconds)s"
            return "\(usedText)/\(capText)"
        }
        return usedText
    }
    var repairUsage: String {
        if unlimitedRepairs == true { return "\(repairs.formatted())/不限" }
        if maxRepairs > 0 { return "\(repairs)/\(maxRepairs)" }
        return repairs == 0 ? "关闭" : "\(repairs) 次 · 已关闭"
    }
}

struct WorkspaceBudgetBar: View {
    let run: WorkspaceBoard.Run

    private var anyNearLimit: Bool {
        (run.maxRequests > 0 && Double(run.requests) / Double(run.maxRequests) >= 0.85) ||
        (run.maxTokens > 0 && Double(run.tokens) / Double(run.maxTokens) >= 0.85) ||
        (run.maxSeconds > 0 && Double(run.elapsed / 1000) / Double(run.maxSeconds) >= 0.85)
    }

    private var requestAndTokenLine: String {
        "请求 \(run.requestUsage) · Token \(WorkspaceTokenBudget.usage(run.tokens, limit: run.maxTokens, compact: true))"
    }

    private var timeAndRepairLine: String {
        "\(run.compactDurationUsage) · 返工 \(run.repairUsage)"
    }

    private var summaryLine: String {
        requestAndTokenLine + " · " + timeAndRepairLine
    }

    var body: some View {
        let tint = anyNearLimit ? PIColor.warning : PIColor.text3
        ViewThatFits(in: .horizontal) {
            Text(summaryLine)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(requestAndTokenLine)
                    .fixedSize(horizontal: false, vertical: true)
                Text(timeAndRepairLine)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(PIFont.metaSmall)
        .monospacedDigit()
        .foregroundStyle(tint)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(run.budgetSummary)
    }
}

/// 团队任务流水线：规划 → 实现 → [验证] → 审查 → 交付（2 人团队跳过验证）。
struct WorkspaceStagePipeline: View {
    let run: WorkspaceBoard.Run

    private var hasVerifier: Bool {
        if run.dispatch == "direct" { return false }
        if let assignment = run.assignment { return !assignment.testerId.isEmpty }
        return run.members.count != 2
    }

    private var labels: [String] {
        if run.dispatch == "direct" { return ["规划", "撰写", "人工验收"] }
        let start = run.dispatch == "chief" ? "分工" : "规划"
        return hasVerifier ? [start, "实现", "验证", "审查", "交付"] : [start, "实现", "审查", "交付"]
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
            case "test": return hasVerifier ? 2 : 1
            case "review": return hasVerifier ? 3 : 2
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
        let stages = labels
        let current = currentIndex
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PISpacing.s4) {
                ForEach(stages.indices, id: \.self) { index in
                    let done = index < current
                    let active = index == current
                    HStack(spacing: 3) {
                        if done {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(PIColor.text2)
                        } else if active {
                            Circle().fill(activeTint).frame(width: 6, height: 6)
                        }
                        Text(stages[index])
                            .fontWeight(active ? .semibold : .regular)
                            .foregroundStyle(active ? PIColor.text : (done ? PIColor.text2 : PIColor.text3))
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    if index < stages.count - 1 {
                        Rectangle()
                            .fill(index < current ? PIColor.text3.opacity(0.45) : PIColor.separator)
                            .frame(minWidth: 6)
                            .frame(height: PIMetrics.hairline)
                    }
                }
            }
            .font(PIFont.metaSmall)
            Text(stages.enumerated().map { index, stage in
                (index < current ? "✓ " : index == current ? "● " : "") + stage
            }.joined(separator: " → ")).piCaption()
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("任务阶段，" + stages.joined(separator: "，"))
        .accessibilityValue(run.stateTitle)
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
        PIFormRow(showsDivider: showsDivider) {
            HStack(alignment: .firstTextBaseline, spacing: PISpacing.s12) {
                PIStatusPill(text: info.badge, tone: info.tone)
                Text(info.value.isEmpty ? raw : info.value).piBody()
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
    }
}

// MARK: - 分组内表单行原语（替代裸 SwiftUI Form）

struct WorkspaceToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    var showsDivider: Bool = true

    var body: some View {
        PIFormRow(showsDivider: showsDivider, minHeight: PIMetrics.listRowMinHeight) {
            Toggle(isOn: $isOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).piRowTitle()
                        .fixedSize(horizontal: false, vertical: true)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle).piCaption()
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .tint(PIColor.accent)
        }
    }
}

struct WorkspaceNumberRow: View {
    let title: String
    var unit: String? = nil
    @Binding var value: Int
    var showsDivider: Bool = true

    var body: some View {
        PIControlRow(title: title, showsDivider: showsDivider) {
            HStack(spacing: 6) {
                TextField(title, value: $value, format: .number.grouping(.never))
                    .keyboardType(.numberPad)
                    .multilineTextAlignment(.trailing)
                    .font(PIFont.body.monospacedDigit())
                    .foregroundStyle(PIColor.text)
                    .frame(minWidth: 72, maxWidth: 116)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .piGlassInputSurface(inset: true)
                    .accessibilityLabel(title)
                if let unit {
                    Text(unit).piCaption(PIColor.text3)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
        }
    }
}

/// 局部模型选择状态：用于闲时复盘、消息转发等独立场景，
/// 避免修改局部模型时污染项目级 `WorkspaceStore.providerID` / `modelID`。
struct WorkspaceLocalModelSelection: Equatable, Sendable {
    var providerID = ""
    var modelID = ""
    private(set) var initialized = false

    mutating func syncInitial(providerID: String, modelID: String, providers: [RACPV2Provider]) {
        guard !initialized else {
            reconcile(with: providers)
            return
        }
        guard !providers.isEmpty else { return }
        if !providerID.isEmpty,
           let service = providers.first(where: { $0.id == providerID }),
           service.models.contains(where: { $0.id == modelID }) {
            self.providerID = service.id
            self.modelID = modelID
        } else if let fallback = providers.first(where: \.isDefault) ?? providers.first {
            self.providerID = fallback.id
            self.modelID = fallback.models.first?.id ?? ""
        }
        initialized = true
    }

    mutating func reconcile(with providers: [RACPV2Provider]) {
        guard initialized else { return }
        guard let service = providers.first(where: { $0.id == providerID }) else {
            providerID = ""
            modelID = ""
            return
        }
        if !service.models.contains(where: { $0.id == modelID }) {
            modelID = ""
        }
    }

    func provider(in providers: [RACPV2Provider]) -> RACPV2Provider? {
        providers.first { $0.id == providerID }
    }

    func isValid(in providers: [RACPV2Provider]) -> Bool {
        provider(in: providers)?.models.contains(where: { $0.id == modelID }) == true
    }

    func chatModel(for bot: WorkspaceBoard.Bot, in providers: [RACPV2Provider]) -> WorkspaceTaskModel {
        WorkspaceTaskModel(bot, providerId: providerID, baseUrl: provider(in: providers)?.baseUrl ?? "", modelId: modelID)
    }

    func configure(_ command: inout WorkspaceCommand, for bot: WorkspaceBoard.Bot? = nil, providers: [RACPV2Provider]) {
        if let bot {
            let route = chatModel(for: bot, in: providers).binding
            command.providerId = route.providerId
            command.modelId = route.modelId
            command.baseUrl = route.baseUrl
        } else {
            command.providerId = providerID
            command.modelId = modelID
            command.baseUrl = provider(in: providers)?.baseUrl
        }
    }
}

/// 统一的模型服务选择组（支持项目默认绑定或局部 Binding，替代原裸 Form Section）。
struct WorkspaceModelPickerGroup: View {
    @Environment(WorkspaceStore.self) private var store
    let title: String
    private let externalProviderID: Binding<String>?
    private let externalModelID: Binding<String>?

    init(title: String = "模型服务") {
        self.title = title
        self.externalProviderID = nil
        self.externalModelID = nil
    }

    init(title: String = "模型服务", providerID: Binding<String>, modelID: Binding<String>) {
        self.title = title
        self.externalProviderID = providerID
        self.externalModelID = modelID
    }

    private var activeProviderID: String {
        externalProviderID?.wrappedValue ?? store.providerID
    }

    private var activeModelID: String {
        externalModelID?.wrappedValue ?? store.modelID
    }

    private var activeProvider: RACPV2Provider? {
        store.providers.first { $0.id == activeProviderID }
    }

    private var providerSelection: Binding<String> {
        if let externalProviderID, let externalModelID {
            return Binding(
                get: { externalProviderID.wrappedValue },
                set: { nextID in
                    externalProviderID.wrappedValue = nextID
                    let nextProvider = store.providers.first { $0.id == nextID }
                    externalModelID.wrappedValue = nextProvider?.models.first?.id ?? ""
                }
            )
        }
        return Binding(get: { store.providerID }, set: { store.select($0) })
    }

    private var modelSelection: Binding<String> {
        if let externalModelID {
            return externalModelID
        }
        return Binding(get: { store.modelID }, set: { store.selectModel($0) })
    }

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
                let providerDisplay = activeProvider?.name ?? "请重新选择服务"
                let modelDisplay = activeProvider?.models.first(where: { $0.id == activeModelID })?.displayName ?? "请选择模型"
                PIPickerRow(
                    title: "服务",
                    selection: providerSelection,
                    displayValue: providerDisplay,
                    showsDivider: true
                ) {
                    if activeProviderID.isEmpty { Text("请重新选择服务").tag("") }
                    ForEach(store.providers) { Text($0.name).tag($0.id) }
                }
                PIPickerRow(
                    title: externalModelID == nil ? "默认模型" : "模型",
                    selection: modelSelection,
                    displayValue: modelDisplay,
                    truncationMode: .middle,
                    showsDivider: false
                ) {
                    if activeModelID.isEmpty { Text("请选择模型").tag("") }
                    ForEach(activeProvider?.models ?? [], id: \.id) { Text($0.displayName).tag($0.id) }
                }
            }
        }
    }
}

/// 统一的危险删除组（替代裸 Button）。
struct WorkspaceDeleteGroup: View {
    @Environment(WorkspaceStore.self) private var store
    let name: String
    let id: String
    let target: String
    var detail: String = "删除后无法恢复。"
    @State private var pendingDelete: PIDestructiveRequest?

    var body: some View {
        PIGroup {
            PIDangerRow(title: "删除\(name)", isEnabled: !store.blocked) {
                pendingDelete = PIDestructiveRequest(
                    id: "workspace.delete.\(target)",
                    title: "删除\(name)？",
                    consequence: detail
                )
            }
        }
        .piDestructiveConfirmation(request: $pendingDelete) { _ in
            Task { if await store.remove(id, from: target) { store.back() } }
        }
    }
}
