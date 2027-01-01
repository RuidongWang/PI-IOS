import SwiftUI
import PIiOSCore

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
    let session: SessionController
    let target: ProjectFilePickerTarget
    let query: String
    let preview: (String?) -> Void

    var body: some View {
        HStack(spacing: PISpacing.s8) {
            ProjectMatches(session: session, target: target, query: query, inline: true) { path, _ in
                Button { preview(path) } label: {
                    Label(path, systemImage: "doc.text")
                        .font(PIFont.metaSmall.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, minHeight: PIMetrics.minHitTarget, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("预览 \(path)")
                .accessibilityIdentifier("composer.previewFile")
            }
            Spacer(minLength: 0)
            Button("全部文件") { preview(nil) }
                .font(PIFont.captionStrong)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minHeight: PIMetrics.minHitTarget)
        }
        .foregroundStyle(PIColor.accent)
        .padding(.horizontal, PISpacing.s12)
        .piContentSurface(cornerRadius: PIRadius.control)
    }
}

private struct ProjectMatches<Row: View>: View {
    let session: SessionController
    let target: ProjectFilePickerTarget
    let query: String
    let inline: Bool
    @ViewBuilder var row: (String, Bool) -> Row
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
                Text(error).piCaption()
            } else if let matches {
                if matches.paths.isEmpty {
                    Text("没有匹配的项目文件").piCaption()
                } else {
                    if inline, let first = matches.paths.first {
                        row(first, false)
                    } else {
                        PIGroup {
                            let paths = matches.paths.prefix(40)
                            ForEach(Array(paths.enumerated()), id: \.offset) { index, path in
                                row(path, index < paths.count - 1)
                            }
                        }
                    }
                }
                if matches.truncated && !inline {
                    Text("仅显示部分结果，请缩小搜索范围。").piMetadata()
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
    let session: SessionController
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
            PIPage(spacing: PISpacing.s8) {
                ProjectMatches(session: session, target: target, query: query, inline: false) { path, showsDivider in
                    let nsPath = path as NSString
                    let fileName = nsPath.lastPathComponent
                    let dirPath = nsPath.deletingLastPathComponent
                    PIListRow(
                        title: fileName.isEmpty ? path : fileName,
                        subtitle: dirPath.isEmpty ? nil : dirPath,
                        icon: "doc.text",
                        showsChevron: true,
                        showsDivider: showsDivider
                    ) {
                        paths.append(path)
                    }
                }
            }
            .searchable(text: $query, prompt: "搜索文件名或相对路径")
            .piDetailNavBar("项目文件")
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
    let session: SessionController
    let target: ProjectFilePickerTarget
    let path: String
    let insert: () -> Void
    @State private var preview: RACPProjectPreview?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            Text(verbatim: path)
                .font(PIFont.metaMono)
                .foregroundStyle(PIColor.text2)
                .lineLimit(2)
                .truncationMode(.middle)
                .padding(.horizontal, PIMetrics.pageMargin)
                .padding(.top, PISpacing.s8)
            if let preview {
                if preview.truncated {
                    Text("仅预览前 64 KiB").piCaption().padding(.horizontal, PIMetrics.pageMargin)
                }
                ScrollView([.horizontal, .vertical]) {
                    Text(verbatim: preview.text.isEmpty ? "（空文件）" : preview.text)
                        .font(PIFont.codeMono)
                        .foregroundStyle(PIColor.text)
                        .textSelection(.enabled)
                        .padding(PISpacing.s12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(PIColor.surface2, in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous))
                .padding(.horizontal, PIMetrics.pageMargin)
                .padding(.bottom, PISpacing.s12)
            } else if failed {
                PIEmptyState(title: "无法预览", detail: "只支持项目内可读取的 UTF-8 文本文件。", icon: "doc.questionmark")
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .piPageBackground()
        .piDetailNavBar("文件预览")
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
