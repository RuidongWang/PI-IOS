import SwiftUI
import PIiOSCore
import PIiOSNet

struct ProjectFilePickerTarget: Identifiable {
    let id = UUID()
    let intent: SendIntent
    let draft: String
    let mention: ProjectFileMention?
    var previewPath: String?

    @MainActor func valid(for session: SessionController) -> Bool {
        session.matchesComposerDraft(intent, original: draft)
    }

    @MainActor func insert(_ path: String, into session: SessionController) {
        guard valid(for: session), !session.isBusy else { return }
        let prefix = draft.isEmpty || draft.last?.isWhitespace == true ? draft : draft + " "
        guard let token = mention ?? ProjectFileMention(draft: prefix + "@") else { return }
        session.draftText = token.inserting(path)
    }
}

extension ConversationScreen {
    var supportsProjectFiles: Bool {
        supports(.projectFiles) && session.isOnline && session.attachedSummary?.projectId != nil
            && session.openingSessionID == nil && session.sendAdmission.isAllowed && !isSubmitting
    }

    var fileTarget: ProjectFilePickerTarget? {
        guard let intent = session.makeSendIntent() else { return nil }
        return ProjectFilePickerTarget(intent: intent, draft: session.draftText, mention: ProjectFileMention(draft: session.draftText))
    }

    func openFilePicker(path: String? = nil) {
        guard supportsProjectFiles, var target = fileTarget else { return }
        dismissKeyboard()
        target.previewPath = path
        filePicker = target
    }
}

struct ProjectFileSuggestions: View {
    @ObservedObject var session: SessionController
    let target: ProjectFilePickerTarget
    let query: String
    let preview: (String?) -> Void

    var body: some View {
        HStack(spacing: PISpacing.s8) {
            ProjectMatches(session: session, target: target, query: query, inline: true) { path in
                Button { preview(path) } label: {
                    Label(path, systemImage: "doc.text")
                        .font(PIFont.metaSmall.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityLabel("预览 \(path)")
                .accessibilityIdentifier("composer.previewFile")
            }
            Spacer(minLength: 0)
            Button("全部文件") { preview(nil) }
                .font(PIFont.metaSmall.weight(.semibold))
        }
        .foregroundStyle(PIColor.accent)
        .padding(.horizontal, PISpacing.s12)
        .padding(.vertical, 8)
        .piGlassSurface(
            cornerRadius: PIRadius.control,
            isInteractive: true,
            tint: PIColor.accentSoft,
            fallback: AnyShapeStyle(PIColor.accentSoft),
            hairline: PIColor.accent.opacity(0.28)
        )
    }
}

private struct ProjectMatches<Row: View>: View {
    @ObservedObject var session: SessionController
    let target: ProjectFilePickerTarget
    let query: String
    let inline: Bool
    @ViewBuilder var row: (String) -> Row
    @State private var matches: RACPProjectFiles?
    @State private var loadedKey: SearchKey?
    @State private var error: String?

    private var searchKey: SearchKey {
        SearchKey(intent: target.intent, query: Data(query.utf8), draft: Data(target.draft.utf8))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            if loadedKey != searchKey {
                ProgressView().controlSize(.small)
            } else if let error {
                Text(error).font(PIFont.caption).foregroundStyle(PIColor.text2)
            } else if let matches {
                if matches.paths.isEmpty {
                    Text("没有匹配的项目文件").font(PIFont.caption).foregroundStyle(PIColor.text2)
                } else {
                    ForEach(Array(matches.paths.prefix(inline ? 1 : 40).enumerated()), id: \.offset) { _, path in row(path) }
                }
                if matches.truncated && !inline {
                    Text("仅显示部分结果，请缩小搜索范围。")
                        .font(PIFont.meta).foregroundStyle(PIColor.text2)
                }
            }
        }
        .task(id: searchKey) {
            matches = nil
            error = nil
            guard target.valid(for: session) else { return }
            do {
                try await Task.sleep(for: .milliseconds(280))
                let result = try await session.projectFiles(sessionID: target.intent.sessionID, query: query)
                guard !Task.isCancelled, target.valid(for: session) else { return }
                matches = result
                loadedKey = searchKey
            } catch {
                guard !Task.isCancelled, target.valid(for: session) else { return }
                self.error = "文件搜索失败，请稍后重试"
                loadedKey = searchKey
            }
        }
    }

    private struct SearchKey: Equatable {
        let intent: SendIntent
        let query: Data
        let draft: Data
    }
}

struct ProjectFilePicker: View {
    @ObservedObject var session: SessionController
    let target: ProjectFilePickerTarget
    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var paths: [String]

    init(session: SessionController, target: ProjectFilePickerTarget) {
        self.session = session
        self.target = target
        _query = State(initialValue: target.mention?.query ?? "")
        _paths = State(initialValue: target.previewPath.map { [$0] } ?? [])
    }

    var body: some View {
        NavigationStack(path: $paths) {
            List {
                Section {
                    ProjectMatches(session: session, target: target, query: query, inline: false) { path in
                        Button { paths.append(path) } label: {
                            Label(path, systemImage: "doc.text").font(PIFont.body)
                                .frame(maxWidth: .infinity, minHeight: PIMetrics.minHitTarget, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } footer: {
                    Text("点开可预览。引用只会把相对路径插入草稿；Agent 读取文件时仍遵循会话权限。")
                }
            }
            .scrollContentBackground(.hidden)
            .piPageBackground()
            .searchable(text: $query, prompt: "搜索文件名或相对路径")
            .navigationTitle("项目文件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .navigationDestination(for: String.self) { path in
                FilePreview(session: session, target: target, path: path) {
                    target.insert(path, into: session)
                    dismiss()
                }
            }
        }
        .onChange(of: target.valid(for: session)) { _, valid in if !valid { dismiss() } }
    }
}

private struct FilePreview: View {
    @ObservedObject var session: SessionController
    let target: ProjectFilePickerTarget
    let path: String
    let insert: () -> Void
    @State private var preview: RACPProjectPreview?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            Text(verbatim: path).font(PIFont.captionStrong).padding(.horizontal)
            if let preview {
                if preview.truncated {
                    Text("仅预览前 64 KiB").font(PIFont.caption).foregroundStyle(PIColor.text2).padding(.horizontal)
                }
                ScrollView([.horizontal, .vertical]) {
                    Text(verbatim: preview.text.isEmpty ? "（空文件）" : preview.text)
                        .font(PIFont.metaMono).textSelection(.enabled).padding()
                }
            } else if failed {
                VStack(spacing: PISpacing.s12) {
                    PIEmptyState(title: "无法预览", icon: "doc.questionmark")
                    WorkspaceFieldNote(text: "只支持项目内可读取的 UTF-8 文本文件。")
                }
                .padding(.horizontal, PIMetrics.pageMargin)
                .padding(.top, PISpacing.s24)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .piPageBackground()
        .navigationTitle("文件预览")
        .toolbar {
            Button("引用", action: insert).disabled(!target.valid(for: session) || session.isBusy)
                .accessibilityIdentifier("composer.insertFile")
        }
        .task(id: path) {
            guard target.valid(for: session) else { return }
            do {
                let result = try await session.projectPreview(sessionID: target.intent.sessionID, path: path)
                if !Task.isCancelled && target.valid(for: session) { preview = result }
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}
