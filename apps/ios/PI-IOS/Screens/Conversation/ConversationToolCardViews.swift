import SwiftUI
import UIKit
import QuartzCore
import PIiOSCore

struct ToolItemCard: View {
    enum Style {
        /// 线程里单独出现的一条工具调用。
        case standalone
        /// 分组展开后的子条目：底色更浅、层级更紧凑。
        case nested
    }

    let item: RACPItem
    var style: Style = .standalone
    var showsStatus: Bool = true
    private let presentation: ToolResultPresentation
    @State private var expanded = false
    @State private var renderStartedAt: TimeInterval?
    @State private var renderMilliseconds: Double?
    @State private var firstFrameMilliseconds: Double?
    private let measuresRender: Bool
    @State private var showingFullOutput = false

    /// 超过这个体积时在内嵌卡中只渲染有界预览，并提供全屏查看（避免嵌套竖向 ScrollView 抢手势）。
    private static let inlineBodyByteLimit = 1_200
    private static let inlinePreviewLineLimit = 12

    init(item: RACPItem, style: Style = .standalone, showsStatus: Bool = true) {
        self.item = item
        self.style = style
        self.showsStatus = showsStatus
        presentation = ToolResultPresentation(text: item.text ?? "")
#if DEBUG
        measuresRender = ProcessInfo.processInfo.environment["PI_IOS_MEASURE_TOOL_RENDER"] == "1"
#else
        measuresRender = false
#endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ToolRowHeader(
                icon: ToolVisuals.icon(for: item.status),
                iconTint: ToolVisuals.iconTint(for: item.status),
                title: toolTitle,
                statusText: toolStatusText,
                statusTint: ToolVisuals.statusTint(for: item.status),
                summary: collapsedSummary,
                isExpanded: expanded,
                titleIdentifier: "toolCard.\(item.id).title",
                statusIdentifier: showsStatus ? "toolCard.\(item.id).status" : nil
            )
            .contentShape(Rectangle())
            .onTapGesture { toggleExpansion() }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("toolCard.\(item.id).toggle")
            .accessibilityValue(renderMeasurementValue)
            .accessibilityAddTraits(.isButton)

            if expanded {
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    if let text = item.text, !text.isEmpty {
                        let isOversized = presentation.preview.utf8.count > Self.inlineBodyByteLimit
                        resultText(
                            excerpt: isOversized ? Self.boundedExcerpt(presentation.preview) : presentation.preview,
                            lineLimit: isOversized ? Self.inlinePreviewLineLimit : nil
                        )
                        if isOversized {
                            Button {
                                PIHaptics.selection()
                                showingFullOutput = true
                            } label: {
                                Label("全屏查看", systemImage: "arrow.up.left.and.arrow.down.right")
                                    .font(PIFont.captionStrong)
                                    .foregroundStyle(PIColor.accent)
                                    .frame(minHeight: PIMetrics.minHitTarget, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(PIPressableButtonStyle())
                            .accessibilityIdentifier("toolCard.\(item.id).fullScreen")
                        }
                        if let notice = presentation.truncationNotice {
                            Text(notice).piMetadata()
                                .accessibilityIdentifier("toolCard.\(item.id).truncation")
                        }
                    }
                    if let emptyBodyNotice {
                        Text(emptyBodyNotice).piCaption()
                            .accessibilityIdentifier("toolCard.\(item.id).emptyBody")
                    }
                }
                .modifier(MessageActions(item: item))
                .padding(PISpacing.s12)
                // 结果区用 `surface2`（数据槽）跟操作标题分开，留足四周内边距让输出清晰易读。
                .background(
                    PIColor.surface2,
                    in: RoundedRectangle(cornerRadius: PIRadius.inset, style: .continuous)
                )
                .padding(.top, PISpacing.s4)
                .padding(.bottom, PISpacing.s12)
                .transition(.opacity)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("toolCard.\(item.id).body")
                .sheet(isPresented: $showingFullOutput) {
                    ToolOutputFullScreenSheet(
                        title: toolTitle,
                        text: presentation.preview,
                        truncationNotice: presentation.truncationNotice
                    )
                }
            }
        }
        .padding(.horizontal, style == .nested ? 0 : PISpacing.s12)
        .modifier(ToolCardSurfaceModifier(isStandalone: style == .standalone))
        .animation(.easeInOut(duration: 0.22), value: expanded)
    }

    private func resultText(excerpt: String, lineLimit: Int?) -> some View {
        Group {
            if ToolOutputDiffLineKind.looksLikeDiff(excerpt) {
                DiffColoredOutputView(text: excerpt, lineLimit: lineLimit)
                    .equatable()
            } else {
                Text(excerpt)
                    .font(PIFont.codeMono)
                    .foregroundStyle(PIColor.text)
                    .lineLimit(lineLimit)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityIdentifier("toolCard.\(item.id).preview")
        .onAppear { finishRenderMeasurement() }
        .background {
#if DEBUG
            if measuresRender, let renderStartedAt {
                ToolFirstFrameProbe(startedAt: renderStartedAt) { milliseconds in
                    guard firstFrameMilliseconds == nil else { return }
                    firstFrameMilliseconds = milliseconds
                }
            }
#endif
        }
    }

    private static func boundedExcerpt(_ text: String) -> String {
        let lines = text.split(separator: "\n", maxSplits: inlinePreviewLineLimit, omittingEmptySubsequences: false)
        let head: Substring
        if lines.count > inlinePreviewLineLimit {
            head = Substring(lines.prefix(inlinePreviewLineLimit).joined(separator: "\n"))
        } else {
            head = text[...]
        }
        if head.utf8.count <= inlineBodyByteLimit {
            return String(head)
        }
        var end = head.startIndex
        var bytes = 0
        for index in head.indices {
            let next = head.index(after: index)
            let step = head[index..<next].utf8.count
            if bytes + step > inlineBodyByteLimit { break }
            bytes += step
            end = next
        }
        return String(head[..<end]) + "…"
    }

    /// 无输出时把提示移到展开区，让长按复制有可命中的目标。
    private var collapsedSummary: String? {
        if let summary = presentation.summary() { return summary }
        if expanded || ToolStatusPresentation.isRunning(item.status) { return nil }
        return "无输出"
    }

    private func toggleExpansion() {
        if !expanded {
            renderStartedAt = CACurrentMediaTime()
            renderMilliseconds = nil
            firstFrameMilliseconds = nil
        }
        withAnimation(.easeInOut(duration: 0.22)) {
            expanded.toggle()
        }
    }

    private func finishRenderMeasurement() {
        guard measuresRender,
              renderMilliseconds == nil,
              let started = renderStartedAt
        else { return }
        renderMilliseconds = (CACurrentMediaTime() - started) * 1_000
    }

    private var renderMeasurementValue: String {
        guard let renderMilliseconds, let firstFrameMilliseconds else { return "" }
        return String(
            format: "renderMs=%.3f;firstFrameMs=%.3f",
            renderMilliseconds,
            firstFrameMilliseconds
        )
    }

    /// 工具名就是标题：图标已经说明这是工具调用，不再加「工具 · 」前缀。
    private var toolStatusText: String? {
        let status = showsStatus ? ToolStatusPresentation.label(for: item.status) ?? "状态未知" : nil
        guard let milliseconds = item.toolDurationMs else { return status }
        let duration = milliseconds < 1000 ? "\(milliseconds) ms" : String(format: "%.1f s", Double(milliseconds) / 1000)
        return [status, duration].compactMap { $0 }.joined(separator: " · ")
    }

    private var toolTitle: String {
        let name = item.toolName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? "工具调用" : name
    }

    private var emptyBodyNotice: String? {
        if item.status == nil || ToolStatusPresentation.isRunning(item.status) {
            return "执行中"
        }
        return (item.text ?? "").isEmpty ? "无输出" : nil
    }
}

/// 一轮对话的中间过程分组：默认折叠成一行「N 次工具调用 + 工具名汇总 + 状态」，
/// 展开后逐条显示紧凑的工具行与工具之间的过渡消息；工具行仍可再展开查看完整结果。
struct ToolRunCard: View {
    let group: ToolCallGroup
    @State private var expanded = false

    var body: some View {
        let summary = group.artifactSummary
        VStack(alignment: .leading, spacing: 0) {
            ToolRowHeader(
                icon: "wrench.and.screwdriver",
                iconTint: group.hasFailure ? PIColor.danger : PIColor.text2,
                title: group.title,
                statusText: group.statusSummary,
                statusTint: PIColor.text3,
                summary: summary.hasStructuredMetrics ? summary.compactLine : group.toolSummary,
                isExpanded: expanded,
                titleIdentifier: "toolGroup.\(group.items.first?.id ?? group.id).title",
                statusIdentifier: "toolGroup.\(group.items.first?.id ?? group.id).status"
            )
            .contentShape(Rectangle())
            .onTapGesture {
                PIHaptics.selection()
                withAnimation(.easeInOut(duration: 0.22)) {
                    expanded.toggle()
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("toolGroup.\(group.items.first?.id ?? group.id).toggle")
            .accessibilityValue(expanded ? "expanded" : "collapsed")
            .accessibilityAddTraits(.isButton)

            if expanded {
                VStack(alignment: .leading, spacing: 0) {
                    if !summary.editedFiles.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(summary.editedFiles, id: \.self) { fileName in
                                    HStack(spacing: 4) {
                                        Image(systemName: "doc.badge.gearshape")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(PIColor.accent)
                                        Text(fileName)
                                            .font(PIFont.metaMono)
                                            .foregroundStyle(PIColor.text)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(PIColor.surface2, in: Capsule())
                                }
                            }
                            .padding(.vertical, 6)
                        }
                    }
                    PIRowDivider(leadingInset: 0)
                        .padding(.top, PISpacing.s4)
                    ForEach(Array(group.items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { PIRowDivider(leadingInset: 0) }
                        if item.isToolItem {
                            ToolItemCard(
                                item: item,
                                style: .nested,
                                showsStatus: !group.allItemsCompleted
                            )
                        } else {
                            ToolRunMessage(item: item)
                        }
                    }
                }
                .padding(.bottom, PISpacing.s8)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, PISpacing.s12)
        .piContentSurface(cornerRadius: PIRadius.innerHighlight)
        .animation(.easeInOut(duration: 0.22), value: expanded)
    }
}

private final class DiffAttributedBox: Sendable {
    let value: AttributedString
    init(_ value: AttributedString) { self.value = value }
}

final class DiffOutputCache: @unchecked Sendable {
    static let shared = DiffOutputCache()
    private let cache = NSCache<NSString, DiffAttributedBox>()

    private init() {
        cache.countLimit = 128
        cache.totalCostLimit = 4 * 1024 * 1024
    }

    func value(forKey key: NSString) -> AttributedString? {
        cache.object(forKey: key)?.value
    }

    func setValue(_ value: AttributedString, forKey key: NSString, cost: Int) {
        cache.setObject(DiffAttributedBox(value), forKey: key, cost: cost)
    }
}

/// 轻量原生 Diff 着色视图：单 Text + AttributedString 实现，避免在外部 LazyVStack 内再嵌套 LazyVStack，
/// 同时完整保留跨行文本选择与原生性能。
struct DiffColoredOutputView: View, Equatable {
    let text: String
    var lineLimit: Int? = nil
    @Environment(\.colorScheme) private var colorScheme

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.lineLimit == rhs.lineLimit
    }

    var body: some View {
        let theme = PIColorThemeStore.shared.current
        Text(Self.attributedDiff(from: text, colorScheme: colorScheme, theme: theme))
            .font(PIFont.codeMono)
            .lineLimit(lineLimit)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func attributedDiff(
        from text: String,
        colorScheme: ColorScheme,
        theme: PIColorTheme
    ) -> AttributedString {
        let schemeKey = colorScheme == .dark ? "dark" : "light"
        let cacheKey = "\(schemeKey)|\(theme.rawValue)|\(text)" as NSString
        if let cached = DiffOutputCache.shared.value(forKey: cacheKey) {
            return cached
        }
        var result = AttributedString()
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, rawLine) in lines.enumerated() {
            let line = String(rawLine)
            let kind = ToolOutputDiffLineKind.classify(line)
            var chunk = AttributedString(index < lines.count - 1 ? line + "\n" : line)
            chunk[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = foreground(for: kind)
            if let bg = background(for: kind) {
                chunk[AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute.self] = bg
            }
            result.append(chunk)
        }
        DiffOutputCache.shared.setValue(result, forKey: cacheKey, cost: text.utf8.count)
        return result
    }

    private static func foreground(for kind: ToolOutputDiffLineKind) -> Color {
        switch kind {
        case .addition: PIColor.success
        case .deletion: PIColor.danger
        case .hunk: PIColor.accent
        case .header: PIColor.text2
        case .context: PIColor.text
        }
    }

    private static func background(for kind: ToolOutputDiffLineKind) -> Color? {
        switch kind {
        case .addition: PIColor.successSoft
        case .deletion: PIColor.dangerSoft
        case .hunk: PIColor.accentSoft
        case .header, .context: nil
        }
    }
}

struct ToolOutputFullScreenSheet: View {
    let title: String
    let text: String
    let truncationNotice: String?
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PISpacing.s12) {
                    if let truncationNotice {
                        PIInlineMessage(kind: .info, text: truncationNotice)
                    }
                    if ToolOutputDiffLineKind.looksLikeDiff(text) {
                        DiffColoredOutputView(text: text)
                    } else {
                        Text(text)
                            .font(PIFont.codeMono)
                            .foregroundStyle(PIColor.text)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(PIMetrics.pageMargin)
            }
            .piPageBackground()
            .piDetailNavBar(title)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        UIPasteboard.general.string = text
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copied = false
                        }
                    } label: {
                        Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

/// 分组内的中间过程消息：工具调用之间的过渡说明，展开分组后按正文样式展示。
private struct ToolRunMessage: View {
    let item: RACPItem

    var body: some View {
        PIMarkdownView(text: item.text ?? item.kind ?? "条目")
            .padding(.horizontal, PISpacing.s8)
            .padding(.vertical, PISpacing.s4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("toolGroup.message.\(item.id)")
            .modifier(MessageActions(item: item))
    }
}

private struct ToolCardSurfaceModifier: ViewModifier {
    let isStandalone: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isStandalone {
            content
                .accessibilityElement(children: .contain)
                .piContentSurface(cornerRadius: PIRadius.innerHighlight)
        } else {
            content
        }
    }
}

/// 工具行标题，窄屏与辅助字号下将结果摘要放到下一行。
struct ToolRowHeader: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let icon: String
    let iconTint: Color
    let title: String
    let statusText: String?
    let statusTint: Color
    let summary: String?
    let isExpanded: Bool
    var titleIdentifier: String? = nil
    var statusIdentifier: String? = nil

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            stackedBody
        } else if let summary, !summary.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: PISpacing.s8) {
                    leadingContent
                    Text(summary)
                        .font(PIFont.metaMono)
                        .foregroundStyle(PIColor.text2)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: PISpacing.s4)
                    if let statusText, !statusText.isEmpty {
                        statusView(statusText)
                    }
                    chevron
                }
                .frame(minHeight: PIMetrics.minHitTarget)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: PISpacing.s8) {
                        leadingContent
                        Spacer(minLength: PISpacing.s4)
                        if let statusText, !statusText.isEmpty {
                            statusView(statusText)
                        }
                        chevron
                    }
                    Text(summary)
                        .font(PIFont.metaMono)
                        .foregroundStyle(PIColor.text2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .padding(.leading, 26)
                }
                .padding(.vertical, 8)
                .frame(minHeight: PIMetrics.minHitTarget, alignment: .leading)
            }
        } else {
            HStack(spacing: PISpacing.s8) {
                leadingContent
                Spacer(minLength: PISpacing.s4)
                if let statusText, !statusText.isEmpty {
                    statusView(statusText)
                }
                chevron
            }
            .frame(minHeight: PIMetrics.minHitTarget)
        }
    }

    private var stackedBody: some View {
        VStack(alignment: .leading, spacing: PISpacing.s4) {
            HStack(spacing: PISpacing.s8) {
                leadingContent
                Spacer(minLength: PISpacing.s4)
                chevron
            }
            summaryContent
                .padding(.leading, 26)
        }
        .padding(.vertical, PISpacing.s4)
        .frame(minHeight: PIMetrics.minHitTarget, alignment: .leading)
    }

    private func statusView(_ text: String) -> some View {
        Text(text)
            .font(PIFont.metaSmall.weight(.medium))
            .monospacedDigit()
            .foregroundStyle(statusTint)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
            .piOptionalIdentifier(statusIdentifier)
    }

    private var leadingContent: some View {
        HStack(spacing: PISpacing.s8) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(iconTint)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(title).piCaptionStrong(PIColor.text)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
                .layoutPriority(2)
                .piOptionalIdentifier(titleIdentifier)
            if dynamicTypeSize.isAccessibilitySize, let statusText, !statusText.isEmpty {
                Text(statusText)
                    .font(PIFont.metaSmall.weight(.semibold))
                    .foregroundStyle(statusTint)
                    .lineLimit(1)
                    .layoutPriority(1)
                    .piOptionalIdentifier(statusIdentifier)
            }
        }
    }

    @ViewBuilder
    private var summaryContent: some View {
        if let summary, !summary.isEmpty {
            Text(summary)
                .font(PIFont.metaMono)
                .foregroundStyle(PIColor.text2)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if !dynamicTypeSize.isAccessibilitySize {
            Spacer(minLength: 0)
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(PIColor.text3)
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
            .accessibilityHidden(true)
    }
}

private enum ToolVisuals {
    static func icon(for status: String?) -> String {
        if ToolStatusPresentation.isFailure(status) { return "exclamationmark.triangle" }
        if ToolStatusPresentation.isRunning(status) { return "clock" }
        if ToolStatusPresentation.isCancelled(status) { return "xmark.circle" }
        return "wrench.and.screwdriver"
    }

    static func iconTint(for status: String?) -> Color {
        if ToolStatusPresentation.isFailure(status) { return PIColor.danger }
        if ToolStatusPresentation.isRunning(status) { return PIColor.text2 }
        return PIColor.text2
    }

    static func statusTint(for status: String?) -> Color {
        // 状态文案本身已说明「已完成 / 运行中 / 失败 / 已取消」，
        // 颜色只是重复表达（quiet-v2：状态色给图标，文案用文本色）。
        // 图标那一列已经带了失败/完成的语义色。
        return PIColor.text3
    }
}

#if DEBUG
private struct ToolFirstFrameProbe: UIViewRepresentable {
    let startedAt: TimeInterval
    let onFirstFrame: (Double) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.startedAt = startedAt
        view.onFirstFrame = onFirstFrame
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.startedAt = startedAt
        uiView.onFirstFrame = onFirstFrame
    }

    final class ProbeView: UIView {
        var startedAt: TimeInterval = 0
        var onFirstFrame: ((Double) -> Void)?
        private var displayLink: CADisplayLink?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil {
                displayLink?.invalidate()
                displayLink = nil
                return
            }
            guard displayLink == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(frameCommitted(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        @objc private func frameCommitted(_ link: CADisplayLink) {
            let milliseconds = (link.timestamp - startedAt) * 1_000
            link.invalidate()
            displayLink = nil
            onFirstFrame?(milliseconds)
        }
    }
}
#endif
