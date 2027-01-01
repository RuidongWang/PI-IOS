import SwiftUI
import UIKit
import PIiOSCore

/// 会话里 Agent 消息的 Markdown 渲染。
///
/// `MarkdownParser` 切块并保护 LaTeX，`AttributedString(markdown:)` 处理其余行内语法。
/// 模型在终端场景里几乎必然返回表格与围栏代码块，纯 `Text` 只会把 `|`、`**`、`` ` `` 原样显示。
struct PIMarkdownView: View {
    let text: String
    /// 稳定的无障碍标识（`域.对象`）。测试按它定位消息块，不再依赖正文文案。
    var identifier: String? = nil

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let blocks = PIMarkdownBlockCache.shared.blocks(for: text)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(blocks.indices, id: \.self) { index in
                block(blocks[index])
                    .padding(.top, topPadding(for: blocks, at: index))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        .modifier(PIMarkdownIdentifier(identifier: identifier))
    }

    private func topPadding(for blocks: [MarkdownBlock], at index: Int) -> CGFloat {
        guard index > 0 else { return 0 }
        if case .heading(let level, _) = blocks[index] {
            return level <= 2 ? 20 : PISpacing.s16
        }
        if case .heading(_, _) = blocks[index - 1] {
            return PISpacing.s8
        }
        return PISpacing.s12
    }

    @ViewBuilder
    private func block(_ block: MarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            PIMarkdownInline(text, role: .heading(level: level), dynamicTypeSize: dynamicTypeSize)
                .fixedSize(horizontal: false, vertical: true)

        case .paragraph(let text):
            PIMarkdownInline(text, role: .body, dynamicTypeSize: dynamicTypeSize)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)

        case .list(let items):
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                ForEach(items.indices, id: \.self) { index in
                    listRow(items[index])
                }
            }

        case .codeBlock(let language, let code):
            codeBlock(language: language, code: code)

        case .math(let formula):
            PIMarkdownDisplayMath(
                formula: formula,
                fontSize: PIMarkdownTypography.uiFont(role: .body, dynamicTypeSize: dynamicTypeSize).pointSize
            )

        case .quote(let text):
            HStack(alignment: .top, spacing: 10) {
                Capsule()
                    .fill(PIColor.separatorStrong.opacity(0.65))
                    .frame(width: 3)
                PIMarkdownInline(text, role: .quote, dynamicTypeSize: dynamicTypeSize)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, PISpacing.s12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                PIColor.surface2,
                in: RoundedRectangle(cornerRadius: PIRadius.inset, style: .continuous)
            )
            .fixedSize(horizontal: false, vertical: true)

        case .table(let header, let rows):
            tableView(header: header, rows: rows)

        case .thematicBreak:
            PIRowDivider(leadingInset: 0, trailingInset: 0)
                .padding(.vertical, PISpacing.s4)
        }
    }

    private func listRow(_ item: MarkdownListItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: PISpacing.s8) {
            marker(item.marker)
            PIMarkdownInline(item.text, role: .list, dynamicTypeSize: dynamicTypeSize)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, CGFloat(item.indent) * 14)
    }

    @ViewBuilder
    private func marker(_ marker: MarkdownListItem.Marker) -> some View {
        switch marker {
        case .bullet:
            Text("•")
                .font(PIMarkdownTypography.font(role: .list, dynamicTypeSize: dynamicTypeSize))
                .foregroundStyle(PIColor.text2)
                .frame(minWidth: 10, alignment: .leading)
        case .ordered(let number):
            Text("\(number).")
                .font(PIMarkdownTypography.font(role: .list, dynamicTypeSize: dynamicTypeSize))
                .foregroundStyle(PIColor.text2)
                .frame(minWidth: 18, alignment: .trailing)
        case .task(let checked):
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .font(PIMarkdownTypography.font(role: .list, dynamicTypeSize: dynamicTypeSize))
                // 勾选是状态，不是可交互元素：不上 accent。
                .foregroundStyle(checked ? PIColor.text2 : PIColor.text3)
                .frame(minWidth: 10, alignment: .leading)
        }
    }

    private func codeBlock(language: String?, code: String) -> some View {
        PIMarkdownCodeBlock(
            language: language,
            code: code.trimmingCharacters(in: .newlines),
            dynamicTypeSize: dynamicTypeSize
        )
    }

    private func tableView(header: [String], rows: [[String]]) -> some View {
        PIMarkdownTableView(header: header, rows: rows, dynamicTypeSize: dynamicTypeSize)
            .equatable()
    }
}

/// 横向滚动容器不提供有限宽度。测量和放置都要传入同一组最终列宽，
/// 高度则始终由 Text 决定，不能把单行高度或上一轮流式布局的高度传回去。
private struct PIMarkdownTableRowLayout: Layout {
    let widths: [CGFloat]

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        var height: CGFloat = 0
        for (cell, width) in zip(subviews, widths) {
            let size = cell.sizeThatFits(ProposedViewSize(width: width, height: nil))
            height = max(height, size.height)
        }
        return CGSize(width: widths.reduce(0, +), height: height.rounded(.up))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (cell, width) in zip(subviews, widths) {
            cell.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                       proposal: ProposedViewSize(width: width, height: nil))
            x += width
        }
    }
}

private final class TableColumnWidthsBox: Sendable {
    let widths: [CGFloat]
    init(_ widths: [CGFloat]) { self.widths = widths }
}

private final class PIMarkdownTableWidthsCache: @unchecked Sendable {
    static let shared = PIMarkdownTableWidthsCache()
    private let cache = NSCache<NSString, TableColumnWidthsBox>()

    private init() {
        cache.countLimit = 128
    }

    func widths(forKey key: NSString) -> [CGFloat]? {
        cache.object(forKey: key)?.widths
    }

    func setWidths(_ widths: [CGFloat], forKey key: NSString) {
        cache.setObject(TableColumnWidthsBox(widths), forKey: key)
    }
}

private struct PIMarkdownTableView: View, Equatable {
    let rawHeader: [String]
    let rawRows: [[String]]
    let dynamicTypeSize: DynamicTypeSize

    @State private var availableWidth: CGFloat = 0
    @Environment(\.displayScale) private var displayScale

    private static let cellHorizontalPadding: CGFloat = PISpacing.s12
    private static let cellVerticalPadding: CGFloat = PISpacing.s12
    private static let cellLineSpacing: CGFloat = 4

    init(header: [String], rows: [[String]], dynamicTypeSize: DynamicTypeSize) {
        self.rawHeader = header
        self.rawRows = rows
        self.dynamicTypeSize = dynamicTypeSize
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.dynamicTypeSize == rhs.dynamicTypeSize
            && lhs.rawHeader == rhs.rawHeader
            && lhs.rawRows == rhs.rawRows
    }

    var body: some View {
        let headerCells = rawHeader.map { PIMarkdownInline($0, role: .tableHeader, dynamicTypeSize: dynamicTypeSize) }
        let bodyRows = rawRows.map { row in
            row.map { PIMarkdownInline($0, role: .tableCell, dynamicTypeSize: dynamicTypeSize) }
        }
        let widths = columnWidths(header: headerCells, rows: bodyRows)
        let isWide = availableWidth > 0 && widths.reduce(0, +) > availableWidth + 1
        return VStack(alignment: .leading, spacing: PISpacing.s4) {
            if isWide {
                Label("左右滑动查看完整表格", systemImage: "arrow.left.and.right")
                    .font(PIFont.metaSmall)
                    .foregroundStyle(PIColor.text2)
            }
            ScrollView(.horizontal) {
                VStack(alignment: .leading, spacing: 0) {
                    tableRow(headerCells, widths: widths, isHeader: true, showsDivider: !bodyRows.isEmpty)
                    ForEach(bodyRows.indices, id: \.self) { row in
                        tableRow(bodyRows[row], widths: widths, isHeader: false, showsDivider: row < bodyRows.count - 1)
                    }
                }
                .fixedSize(horizontal: true, vertical: true)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PIColor.surface)
            .clipShape(RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous)
                    .strokeBorder(PIColor.separator.opacity(0.85), lineWidth: 1 / max(displayScale, 1))
                    .allowsHitTesting(false)
            )
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                updateAvailableWidth(width)
            }
        }
    }

    private func tableRow(_ cells: [PIMarkdownInline], widths: [CGFloat], isHeader: Bool, showsDivider: Bool) -> some View {
        PIMarkdownTableRowLayout(widths: widths) {
            ForEach(widths.indices, id: \.self) { column in
                tableCell(column < cells.count ? cells[column].text : Text(verbatim: ""))
            }
        }
        .background(isHeader ? PIColor.surface2 : Color.clear)
        .overlay(alignment: .bottom) {
            if showsDivider {
                Rectangle().fill(PIColor.separator).frame(height: 1 / max(displayScale, 1))
            }
        }
    }

    /// 内容较窄时均分剩余宽度；内容较宽时保留固有列宽，仅由内部 ScrollView 横滚。
    private func columnWidths(header: [PIMarkdownInline], rows: [[PIMarkdownInline]]) -> [CGFloat] {
        let base = baseColumnWidths(header: header, rows: rows)
        let remaining = availableWidth - base.reduce(0, +)
        guard remaining > 0 else { return base }
        let expansion = remaining / CGFloat(base.count)
        return base.map { $0 + expansion }
    }

    private func baseColumnWidths(header: [PIMarkdownInline], rows: [[PIMarkdownInline]]) -> [CGFloat] {
        let sizeCategory = dynamicTypeSize.piMarkdownContentSizeCategory.rawValue
        let key = Self.cacheKey(sizeCategory: sizeCategory, header: rawHeader, rows: rawRows)
        if let cached = PIMarkdownTableWidthsCache.shared.widths(forKey: key) {
            return cached
        }
        let headerFont = PIMarkdownTypography.uiFont(role: .tableHeader, dynamicTypeSize: dynamicTypeSize)
        let cellFont = PIMarkdownTypography.uiFont(role: .tableCell, dynamicTypeSize: dynamicTypeSize)
        let columnCount = max(header.count, rows.map(\.count).max() ?? 0, 1)
        var base = Array(repeating: CGFloat(56), count: columnCount)
        for (column, cell) in header.enumerated() {
            base[column] = max(base[column], measuredWidth(of: cell, font: headerFont))
        }
        for row in rows {
            for (column, cell) in row.enumerated() {
                base[column] = max(base[column], measuredWidth(of: cell, font: cellFont))
            }
        }
        PIMarkdownTableWidthsCache.shared.setWidths(base, forKey: key)
        return base
    }

    private static func cacheKey(sizeCategory: String, header: [String], rows: [[String]]) -> NSString {
        var key = sizeCategory
        key.append("\u{1E}")
        for cell in header {
            key.append(cell)
            key.append("\u{1F}")
        }
        key.append("\u{1E}")
        for row in rows {
            for cell in row {
                key.append(cell)
                key.append("\u{1F}")
            }
            key.append("\u{1D}")
        }
        return key as NSString
    }

    /// UIFont 测量与 Text 使用同一 Dynamic Type 档位，切换字号后由 body 重新计算。
    private func measuredWidth(of cell: PIMarkdownInline, font: UIFont) -> CGFloat {
        let plain = cell.source
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "~~", with: "")
            .replacingOccurrences(of: "`", with: "")
        // 多行单元格由最宽的一行决定列宽，不把换行前后的内容合并测量。
        let textWidth = plain.split(separator: "\n").reduce(CGFloat.zero) { width, line in
            max(width, (String(line) as NSString).size(withAttributes: [.font: font]).width)
        }
        let padding = Self.cellHorizontalPadding * 2
        let maxWidth = max(220, font.pointSize * 13)
        return max(min(ceil(textWidth) + padding, maxWidth), cell.widestFormula + padding)
    }

    private func updateAvailableWidth(_ width: CGFloat) {
        guard width > 0, abs(width - availableWidth) > 0.5 else { return }
        availableWidth = width
    }

    private func tableCell(_ text: Text) -> some View {
        text
            .lineLimit(nil)
            .lineSpacing(Self.cellLineSpacing)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Self.cellHorizontalPadding)
            .padding(.vertical, Self.cellVerticalPadding)
    }
}

// MARK: - 文本角色

enum PIMarkdownTextRole {
    case body
    case heading(level: Int)
    case list
    case quote
    case tableHeader
    case tableCell
    case code
    case language

    /// Large 基准：H1 22 / H2 19 / H3 17 / 正文 16 / 表格与代码 13，标题与加粗正文清晰分层。
    var size: CGFloat {
        switch self {
        case .body, .list, .quote:
            return 16
        case .heading(let level):
            switch level {
            case 1: return 22
            case 2: return 19
            case 3: return 17
            default: return 16
            }
        case .tableHeader, .tableCell, .code:
            return 13
        case .language:
            return 12
        }
    }

    var weight: UIFont.Weight {
        switch self {
        case .heading(let level):
            return level == 1 ? .bold : .semibold
        case .tableHeader:
            return .semibold
        default:
            return .regular
        }
    }

    var textStyle: UIFont.TextStyle {
        switch self {
        case .heading(let level):
            switch level {
            case 1: return .title2
            case 2: return .title3
            default: return .headline
            }
        case .body, .list, .quote:
            return .callout
        case .tableHeader, .tableCell, .code:
            return .footnote
        case .language:
            return .caption1
        }
    }

    var color: Color {
        switch self {
        case .quote, .language:
            return PIColor.text2
        default:
            return PIColor.text
        }
    }

    var cacheKey: String {
        switch self {
        case .body: return "body"
        case .heading(let level): return "h\(level)"
        case .list: return "list"
        case .quote: return "quote"
        case .tableHeader: return "th"
        case .tableCell: return "td"
        case .code: return "code"
        case .language: return "language"
        }
    }
}

private enum PIMarkdownTypography {
    static func font(
        role: PIMarkdownTextRole,
        dynamicTypeSize: DynamicTypeSize,
        weight: UIFont.Weight? = nil,
        monospaced: Bool = false,
        sizeAdjustment: CGFloat = 0
    ) -> Font {
        Font(uiFont(
            role: role,
            dynamicTypeSize: dynamicTypeSize,
            weight: weight,
            monospaced: monospaced,
            sizeAdjustment: sizeAdjustment
        ))
    }

    static func uiFont(
        role: PIMarkdownTextRole,
        dynamicTypeSize: DynamicTypeSize,
        weight: UIFont.Weight? = nil,
        monospaced: Bool = false,
        sizeAdjustment: CGFloat = 0
    ) -> UIFont {
        let size = max(role.size + sizeAdjustment, 1)
        let weight = weight ?? role.weight
        let base = monospaced
            ? UIFont.monospacedSystemFont(ofSize: size, weight: weight)
            : UIFont.systemFont(ofSize: size, weight: weight)
        let traits = UITraitCollection(
            preferredContentSizeCategory: dynamicTypeSize.piMarkdownContentSizeCategory
        )
        return UIFontMetrics(forTextStyle: role.textStyle)
            .scaledFont(for: base, compatibleWith: traits)
    }
}

private extension DynamicTypeSize {
    var piMarkdownContentSizeCategory: UIContentSizeCategory {
        switch self {
        case .xSmall: return .extraSmall
        case .small: return .small
        case .medium: return .medium
        case .large: return .large
        case .xLarge: return .extraLarge
        case .xxLarge: return .extraExtraLarge
        case .xxxLarge: return .extraExtraExtraLarge
        case .accessibility1: return .accessibilityMedium
        case .accessibility2: return .accessibilityLarge
        case .accessibility3: return .accessibilityExtraLarge
        case .accessibility4: return .accessibilityExtraExtraLarge
        case .accessibility5: return .accessibilityExtraExtraExtraLarge
        default: return .large
        }
    }
}

// MARK: - 行内语法

struct PIMarkdownInline: View {
    let source: String
    let text: Text
    let widestFormula: CGFloat

    init(_ source: String, role: PIMarkdownTextRole, dynamicTypeSize: DynamicTypeSize) {
        self.source = source
        let marker: Character = "\u{E000}"
        let (markdown, formulas) = MarkdownParser.inlineMath(in: source, placeholder: marker)
        let value = Self.attributed(markdown, role: role, dynamicTypeSize: dynamicTypeSize)
        guard !formulas.isEmpty else {
            text = Text(value)
            widestFormula = 0
            return
        }

        let indices = value.characters.indices.filter { value.characters[$0] == marker }
        guard indices.count == formulas.count else {
            text = Text(Self.attributed(source, role: role, dynamicTypeSize: dynamicTypeSize))
            widestFormula = 0
            return
        }
        let size = PIMarkdownTypography.uiFont(role: role, dynamicTypeSize: dynamicTypeSize).pointSize
        var output = LocalizedStringKey.StringInterpolation(literalCapacity: 0, interpolationCount: indices.count * 2 + 1)
        var start = value.startIndex
        var width: CGFloat = 0
        for (index, formula) in zip(indices, formulas) {
            if start < index { output.appendInterpolation(Text(AttributedString(value[start..<index]))) }
            start = value.characters.index(after: index)
            let attributes = value[index..<start]
            let part: Text
            if let math = PIMarkdownMath.render(formula, fontSize: size) {
                width = max(width, math.image.size.width)
                part = Text(Image(uiImage: math.image).renderingMode(.template))
                    .baselineOffset(-math.descent)
                    .foregroundColor(attributes[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] ?? role.color)
                    .accessibilityLabel(Text(verbatim: formula.latex))
            } else {
                part = Text(verbatim: formula.source).font(attributes[AttributeScopes.SwiftUIAttributes.FontAttribute.self]).foregroundColor(role.color)
            }
            output.appendInterpolation(part)
        }
        if start < value.endIndex { output.appendInterpolation(Text(AttributedString(value[start...]))) }
        text = Text(LocalizedStringKey(stringInterpolation: output))
        widestFormula = ceil(width)
    }

    var body: some View {
        if widestFormula > 0 {
            ViewThatFits(in: .horizontal) {
                text.frame(idealWidth: widestFormula, alignment: .leading)
                PIMarkdownMathOverflow(content: text.frame(width: widestFormula, alignment: .leading))
            }
        } else {
            text
        }
    }

    static func attributed(
        _ text: String,
        role: PIMarkdownTextRole,
        dynamicTypeSize: DynamicTypeSize
    ) -> AttributedString {
        let contentSizeCategory = dynamicTypeSize.piMarkdownContentSizeCategory.rawValue
        // 缓存的富文本包含正文色和链接色，命中时也要观察当前配色方案。
        let theme = PIColorThemeStore.shared.current
        let key = "\(theme.rawValue)|\(role.cacheKey)|\(contentSizeCategory)|\(text)" as NSString
        if let cached = PIMarkdownInlineCache.shared.value(forKey: key) {
            return cached
        }

        var value: AttributedString
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace,
            failurePolicy: .returnPartiallyParsedIfPossible
        )
        if let parsed = try? AttributedString(markdown: text, options: options) {
            value = parsed
        } else {
            value = AttributedString(text)
        }

        // Explicit attribute keys avoid non-Sendable dynamic-member key paths in optimized builds.
        typealias UI = AttributeScopes.SwiftUIAttributes
        value[UI.FontAttribute.self] = PIMarkdownTypography.font(role: role, dynamicTypeSize: dynamicTypeSize)
        value[UI.ForegroundColorAttribute.self] = role.color

        for run in value.runs {
            let intent = run[AttributeScopes.FoundationAttributes.InlinePresentationIntentAttribute.self]
            let isStrong = intent?.contains(.stronglyEmphasized) == true
            let isEmphasized = intent?.contains(.emphasized) == true
            let isCode = intent?.contains(.code) == true
            if isStrong || isEmphasized || isCode {
                let weight = isStrong ? (role.weight == .regular ? .semibold : .bold) : role.weight
                var font = PIMarkdownTypography.font(
                    role: role,
                    dynamicTypeSize: dynamicTypeSize,
                    weight: weight,
                    monospaced: isCode,
                    sizeAdjustment: isCode ? -1.0 : 0
                )
                if isEmphasized {
                    font = font.italic()
                }
                value[run.range][UI.FontAttribute.self] = font
                if isCode {
                    value[run.range][UI.BackgroundColorAttribute.self] = PIColor.surface2
                }
            }
            if run[AttributeScopes.FoundationAttributes.LinkAttribute.self] != nil {
                value[run.range][UI.ForegroundColorAttribute.self] = PIColor.accent
            }
        }

        PIMarkdownInlineCache.shared.setValue(value, forKey: key, cost: text.utf8.count)
        return value
    }
}

/// 围栏代码块：独立语言顶栏 + 一键复制按钮 + 等宽滚动区。
private struct PIMarkdownCodeBlock: View {
    let language: String?
    let code: String
    let dynamicTypeSize: DynamicTypeSize

    @State private var copied = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let hairline = 1 / max(displayScale, 1)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: PISpacing.s8) {
                if let language, !language.isEmpty {
                    Text(language)
                        .font(PIMarkdownTypography.font(role: .language, dynamicTypeSize: dynamicTypeSize, monospaced: true))
                        .foregroundStyle(PIColor.text2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: PISpacing.s8)
                Button {
                    UIPasteboard.general.string = code
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.6))
                        copied = false
                    }
                } label: {
                    HStack(spacing: PISpacing.s4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.caption2.weight(.semibold))
                            .accessibilityHidden(true)
                        Text(copied ? "已复制" : "复制")
                            .font(PIFont.metaSmall.weight(.medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(copied ? PIColor.success : PIColor.text2)
                    .padding(.horizontal, PISpacing.s8)
                    .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PIPressableButtonStyle())
                .accessibilityLabel("复制代码")
            }
            .padding(.leading, PISpacing.s12)
            .padding(.trailing, PISpacing.s4)
            .background(PIColor.surface)

            Rectangle()
                .fill(PIColor.separator.opacity(0.75))
                .frame(height: hairline)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(PIMarkdownTypography.font(role: .code, dynamicTypeSize: dynamicTypeSize, monospaced: true))
                    .foregroundStyle(PIColor.text)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .padding(PISpacing.s12)
                    .fixedSize(horizontal: true, vertical: true)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PIColor.surface2)
        .clipShape(RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous)
                .strokeBorder(PIColor.separator.opacity(0.85), lineWidth: hairline)
        )
    }
}

// MARK: - 缓存

/// SwiftUI 在滚动时会反复求值整页 body；不缓存的话每条消息、每个段落都会重新解析。
private final class MarkdownBlockBox: Sendable {
    let blocks: [MarkdownBlock]
    init(_ blocks: [MarkdownBlock]) { self.blocks = blocks }
}

final class PIMarkdownBlockCache: @unchecked Sendable {
    static let shared = PIMarkdownBlockCache()

    private let cache = NSCache<NSString, MarkdownBlockBox>()

    private init() {
        cache.countLimit = 256
        cache.totalCostLimit = 4 * 1024 * 1024
    }

    func blocks(for text: String) -> [MarkdownBlock] {
        let key = text as NSString
        if let cached = cache.object(forKey: key) {
            return cached.blocks
        }
        let blocks = MarkdownParser.blocks(from: text)
        cache.setObject(MarkdownBlockBox(blocks), forKey: key, cost: text.utf8.count)
        return blocks
    }
}

private struct PIMarkdownIdentifier: ViewModifier {
    let identifier: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let identifier {
            // `.contain` 让容器成为真实的无障碍元素（否则 identifier 可能落不到节点上），
            // 子文本仍然逐段可读、可选中。
            content
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier(identifier)
        } else {
            content
        }
    }
}

private final class MarkdownAttributedBox: Sendable {
    let value: AttributedString
    init(_ value: AttributedString) { self.value = value }
}

private final class PIMarkdownInlineCache: @unchecked Sendable {
    static let shared = PIMarkdownInlineCache()

    private let cache = NSCache<NSString, MarkdownAttributedBox>()

    private init() {
        cache.countLimit = 1024
        cache.totalCostLimit = 8 * 1024 * 1024
    }

    func value(forKey key: NSString) -> AttributedString? {
        cache.object(forKey: key)?.value
    }

    func setValue(_ value: AttributedString, forKey key: NSString, cost: Int) {
        cache.setObject(MarkdownAttributedBox(value), forKey: key, cost: cost)
    }
}
