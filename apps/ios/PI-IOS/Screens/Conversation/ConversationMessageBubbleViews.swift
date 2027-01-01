import SwiftUI
import UIKit
import PIiOSCore

struct ConversationRowContentView: View, Equatable {
    let row: ConversationRow

    var body: some View {
        switch row {
        case let .item(item):
            itemRow(item)
        case let .toolGroup(group):
            ToolRunCard(group: group)
        }
    }

    @ViewBuilder
    private func itemRow(_ item: RACPItem) -> some View {
        if item.isCompactionItem {
            CompactionCard(item: item)
        } else if item.isToolItem {
            ToolItemCard(item: item)
        } else if item.role == "user" {
            // 用户消息右对齐，短文本自然贴合宽度。
            HStack(alignment: .top, spacing: 0) {
                Spacer(minLength: 48)
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    if !item.attachments.isEmpty {
                        VStack(alignment: .leading, spacing: PISpacing.s8) {
                            ForEach(item.attachments, id: \.id) { attachment in
                                AttachmentThumbnailView(attachment: attachment)
                            }
                        }
                    }
                    SelectableUserMessage(item: item)
                        .fixedSize(horizontal: false, vertical: true)
                    if let status = item.status {
                        Text(status).piMetadata(PIColor.text3)
                    }
                }
                .piRowInsets(vertical: 10)
                .background(PIColor.accentSoft, in: RoundedRectangle(cornerRadius: PIRadius.card, style: .continuous))
            }
        } else {
            // Agent / 系统消息：直接排在页面上，无气泡、无头像、无角色标签。
            HStack(alignment: .top, spacing: 0) {
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    if !item.attachments.isEmpty {
                        VStack(alignment: .leading, spacing: PISpacing.s8) {
                            ForEach(item.attachments, id: \.id) { attachment in
                                AttachmentThumbnailView(attachment: attachment)
                            }
                        }
                    }
                    // Agent 输出几乎都是 Markdown（表格、围栏代码块、粗体、列表），
                    // 纯 Text 会把标记原样画出来；用户气泡保持纯文本，避免把用户输入的
                    // `*`、`_` 当成语法解释。
                    ConversationAssistantMarkdown(item: item)
                    if let status = item.status {
                        Text(status).piMetadata(PIColor.text3)
                    }
                }
                Spacer(minLength: 0)
            }
            .modifier(MessageActions(item: item))
        }
    }
}

struct ConversationHistoryTextLoaderKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (RACPItem) async -> String?)? = nil
}

struct QuoteMessageKey: EnvironmentKey {
    static let defaultValue: (@MainActor @Sendable (String) -> Void)? = nil
}

extension EnvironmentValues {
    var conversationHistoryTextLoader: (@MainActor @Sendable (RACPItem) async -> String?)? {
        get { self[ConversationHistoryTextLoaderKey.self] }
        set { self[ConversationHistoryTextLoaderKey.self] = newValue }
    }

    var quoteMessage: (@MainActor @Sendable (String) -> Void)? {
        get { self[QuoteMessageKey.self] }
        set { self[QuoteMessageKey.self] = newValue }
    }
}

private struct SelectableUserMessage: UIViewRepresentable {
    let item: RACPItem
    @Environment(\.branchConversation) private var branch
    @Environment(\.conversationHistoryTextLoader) private var loadHistoryText
    @Environment(\.quoteMessage) private var quoteMessage

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.backgroundColor = .clear
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.adjustsFontForContentSizeCategory = true
        view.font = .preferredFont(forTextStyle: .callout)
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.message = self
        view.accessibilityIdentifier = "conversation.userMessage.\(item.id)"
        view.textColor = UIColor(PIColor.text)
        let text = item.text ?? item.kind ?? "条目"
        if view.text != text { view.text = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let maxWidth = proposal.width, maxWidth > 0 else { return nil }
        let text = uiView.text ?? ""
        let fontSize = uiView.font?.pointSize ?? 0
        if let cached = context.coordinator.cachedSize,
           context.coordinator.cachedText == text,
           context.coordinator.cachedWidth == maxWidth,
           context.coordinator.cachedFontSize == fontSize {
            return cached
        }
        let unconstrained = uiView.sizeThatFits(
            CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        )
        let targetWidth = min(ceil(unconstrained.width) + 1, maxWidth)
        let fitted = uiView.sizeThatFits(CGSize(width: targetWidth, height: .greatestFiniteMagnitude))
        let size = CGSize(width: min(ceil(fitted.width), targetWidth), height: ceil(fitted.height))
        context.coordinator.cachedText = text
        context.coordinator.cachedWidth = maxWidth
        context.coordinator.cachedFontSize = fontSize
        context.coordinator.cachedSize = size
        return size
    }

    func makeCoordinator() -> Coordinator { Coordinator(message: self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var message: SelectableUserMessage
        var cachedText: String?
        var cachedWidth: CGFloat?
        var cachedFontSize: CGFloat?
        var cachedSize: CGSize?

        init(message: SelectableUserMessage) { self.message = message }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            let target = message
            var actions: [UIMenuElement] = [UIAction(title: "复制消息") { _ in
                PIHaptics.light()
                Task { await copyOriginal(target.item, loader: target.loadHistoryText) }
            }]
            if let quote = target.quoteMessage {
                let selectedText: String? = {
                    guard range.length > 0, let swiftRange = Range(range, in: textView.text ?? "") else {
                        return target.item.text
                    }
                    return String((textView.text ?? "")[swiftRange])
                }()
                if let selectedText, !selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    actions.append(UIAction(title: "引用追问") { _ in quote(selectedText) })
                }
            }
            if let branch = target.branch, let entryID = target.item.branchEntryID {
                actions.append(UIAction(title: "从这里创建分支") { _ in
                    PIHaptics.light()
                    branch(entryID)
                })
            }
            return UIMenu(children: actions + suggestedActions)
        }
    }
}

@MainActor
func copyOriginal(_ item: RACPItem, loader: (@MainActor (RACPItem) async -> String?)?) async {
    if item.historyTextByteLength != nil {
        if let text = await loader?(item) { UIPasteboard.general.string = text }
    } else {
        UIPasteboard.general.string = item.text ?? ""
    }
}

struct MessageActions: ViewModifier {
    let item: RACPItem
    @Environment(\.branchConversation) private var branch
    @Environment(\.conversationHistoryTextLoader) private var loadHistoryText
    @Environment(\.quoteMessage) private var quoteMessage
    @State private var isLoading = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .contextMenu {
                Button("复制消息", systemImage: "doc.on.doc", action: copy)
                    .disabled(isLoading)
                    .accessibilityIdentifier("conversation.copyMessage.\(item.id)")
                if let quoteMessage, let text = item.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("引用追问", systemImage: "quote.bubble") { quoteMessage(text) }
                        .accessibilityIdentifier("conversation.quote.\(item.id)")
                }
                if let branch, let entryID = item.branchEntryID {
                    Button("从这里创建分支", systemImage: "arrow.triangle.branch") {
                        PIHaptics.light()
                        branch(entryID)
                    }
                    .accessibilityIdentifier("conversation.branch.\(item.id)")
                }
            }
            .accessibilityActions {
                Button("复制消息", action: copy)
                if let quoteMessage, let text = item.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("引用追问") { quoteMessage(text) }
                }
                if let branch, let entryID = item.branchEntryID {
                    Button("从这里创建分支") { branch(entryID) }
                }
            }
    }

    private func copy() {
        guard !isLoading else { return }
        PIHaptics.light()
        isLoading = true
        Task { @MainActor in
            defer { isLoading = false }
            await copyOriginal(item, loader: loadHistoryText)
        }
    }
}

/// Pi compaction is a transcript event, not a regular assistant reply. Keep the
/// summary collapsed by default so a long compaction does not push the current
/// turn off screen, but make the event and its token count unmistakably visible.
struct CompactionCard: View {
    let item: RACPItem
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ToolRowHeader(
                icon: statusFailed ? "exclamationmark.triangle" : "rectangle.compress.vertical",
                iconTint: statusFailed ? PIColor.danger : PIColor.text2,
                title: statusFailed ? "上下文压缩失败" : "上下文已压缩",
                statusText: tokenText,
                // token 数是普通元数据，失败已由标题与图标表达，不再重复染色。
                statusTint: PIColor.text2,
                summary: statusFailed ? "未生成可用摘要" : "历史已折叠为摘要",
                isExpanded: expanded,
                titleIdentifier: "compaction.\(item.id).title",
                statusIdentifier: tokenText == nil ? nil : "compaction.\(item.id).tokens"
            )
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.22)) {
                    expanded.toggle()
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("compaction.\(item.id).toggle")
            .accessibilityValue(expanded ? "expanded" : "collapsed")
            .accessibilityAddTraits(.isButton)

            if expanded {
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    PIRowDivider(leadingInset: 0)
                    if let summary = summaryText {
                        PIMarkdownView(
                            text: summary,
                            identifier: "compaction.\(item.id).summary"
                        )
                        .textSelection(.enabled)
                    } else {
                        Text("服务器没有提供压缩摘要正文。").piCaption()
                            .accessibilityIdentifier("compaction.\(item.id).emptySummary")
                    }
                }
                .modifier(MessageActions(item: item))
                .padding(.top, PISpacing.s4)
                .padding(.bottom, PISpacing.s8)
                .transition(.opacity)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("compaction.\(item.id).body")
            }
        }
        .padding(.horizontal, PISpacing.s12)
        .accessibilityElement(children: .contain)
        .piContentSurface(cornerRadius: PIRadius.innerHighlight)
        .animation(.easeInOut(duration: 0.22), value: expanded)
    }

    private var statusFailed: Bool {
        item.status?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "failed"
    }

    private var summaryText: String? {
        let value = item.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return value.isEmpty ? nil : item.text
    }

    private var tokenText: String? {
        item.compactionTokensBefore.map { "压缩前 \(PIFormat.compactTokens($0)) tokens" }
    }
}
