import SwiftUI
import PIiOSCore

/// Oversized replies have a small inline preview so that opening a conversation
/// does not download its entire body. Open the full Markdown only on request.
struct ConversationAssistantMarkdown: View {
    let item: RACPItem
    @Environment(\.conversationHistoryTextLoader) private var loadHistoryText
    @State private var showingFullReply = false

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PIMarkdownView(text: PersistentQuestion.reason(in: item.text) ?? item.text ?? item.kind ?? "条目",
                           identifier: "conversation.agentMessage.\(item.id)")
            if item.historyTextByteLength != nil, let loadHistoryText {
                Button("查看完整回复") { showingFullReply = true }
                    .font(PIFont.captionStrong)
                    .foregroundStyle(PIColor.accent)
                    .frame(minHeight: PIMetrics.minHitTarget, alignment: .leading)
                    .accessibilityIdentifier("conversation.fullReply.\(item.id)")
                    .sheet(isPresented: $showingFullReply) {
                        FullReplySheet { await loadHistoryText(item) }
                    }
            }
        }
    }
}

private struct FullReplySheet: View {
    let load: @MainActor () async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var text: String?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: PISpacing.s16) {
                    if let text {
                        PIMarkdownView(text: PersistentQuestion.reason(in: text) ?? text, identifier: "conversation.fullReply.body")
                    } else if failed {
                        PIInlineMessage(kind: .warning, text: "未能读取完整回复。请确认服务器在线后重试。")
                        Button("重试") { attempt += 1 }
                    } else {
                        ProgressView("正在读取完整回复…")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(PIMetrics.pageMargin)
            }
            .piPageBackground()
            .navigationTitle("完整回复")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .task(id: attempt) {
                failed = false
                let body = await load()
                guard !Task.isCancelled else { return }
                text = body
                failed = body == nil
            }
        }
    }
}
