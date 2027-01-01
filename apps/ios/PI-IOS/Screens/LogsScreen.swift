import SwiftUI
import UIKit
import PIiOSCore

/// 设置 → 运行日志（AC-L1/L2/L3/L5/L6/L7）。
///
/// quiet-v2：页面只承担四件事——开关与等级、时间格式、保留记录列表、导出与清空。
/// 每个控件都直接写进 `AppModel` 的配置，不做「编辑后保存」的第二层状态。
struct LogsScreen: View {
    @Environment(AppModel.self) private var model

    /// 日志列表：磁盘快照 + 本次运行内存记录合并后的全部可读结果（旧→新）。
    /// 不能只用内存：重启后内存只有新记录、关闭日志后内存为空，都会把磁盘历史从预览里抹掉。
    @State private var records: [PILogRecord] = []
    /// 进页时读到的磁盘历史；每秒刷新时参与合并，清空日志时一并重置。
    @State private var storedSnapshot: [PILogRecord] = []
    @State private var hasLoadedStoredSnapshot = false
    /// 清空会使首屏异步磁盘读取失效，避免迟到的旧快照在清空后回写。
    @State private var previewGeneration = 0
    @State private var isExporting = false
    @State private var exportFile: LogExportFile?
    @State private var showingFullLogs = false
    /// 契约 §4：破坏性确认统一请求。
    @State private var pendingClearRequest: PIDestructiveRequest?

    private static let inlinePreviewLimit = 20

    var body: some View {
        SettingsPage(title: "运行日志") {
            statusSection
            levelSection
            timeFormatSection
            recentSection
            exportSection
            clearSection
        }
        // 进页先取一次完整磁盘快照（重启后内存缓冲为空的情况），之后每秒用
        // 「磁盘快照 + 内存记录」合并出列表；页面消失 `.task` 自动取消，不在主线程读盘。
        .task {
            if !hasLoadedStoredSnapshot {
                hasLoadedStoredSnapshot = true
                let generation = previewGeneration
                let stored = await model.loadStoredLogRecords()
                if generation == previewGeneration {
                    storedSnapshot = stored
                }
            }
            await refreshPreviewLoop()
        }
        .sheet(item: $exportFile) { file in
            LogShareSheet(fileURL: file.url)
        }
        .sheet(isPresented: $showingFullLogs) {
            fullLogsSheet
        }
        // 契约 §4：八类破坏性确认统一为同一种系统 alert。
        .piDestructiveConfirmation(request: $pendingClearRequest) { _ in
            // 清空是同步磁盘 API：等后台任务删完再重置页面快照，避免主线程做 IO。
            Task { @MainActor in
                previewGeneration += 1
                await model.clearLogs()
                // 磁盘与内存都被清空：快照必须一起重置，否则下一次合并又把旧记录带回来。
                storedSnapshot = []
                records = []
                hasLoadedStoredSnapshot = true
            }
        }
    }

    // MARK: - 日志状态

    private var statusSection: some View {
        PIGroup {
            PIFormRow(showsDivider: false) {
                Toggle("启用日志", isOn: loggingEnabledBinding)
                    .font(PIFont.listTitle)
                    .tint(PIColor.accent)
                    .accessibilityIdentifier("logs.toggleEnabled")
            }
            if !model.logConfiguration.isEnabled {
                Text("已关闭：不再新增，已有记录保留且可导出").piCaption()
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, PISpacing.s16)
                    .padding(.bottom, PISpacing.s12)
                    .accessibilityIdentifier("logs.disabledNotice")
            }
        }
    }

    private var loggingEnabledBinding: Binding<Bool> {
        Binding(
            get: { model.logConfiguration.isEnabled },
            set: { model.setLoggingEnabled($0) }
        )
    }

    // MARK: - 日志等级

    private var levelSection: some View {
        PIGroup("日志等级") {
            ForEach(Array(PILogLevel.allCases.enumerated()), id: \.element.id) { index, level in
                PIOptionRow(
                    title: level.title,
                    subtitle: level.detail,
                    isSelected: model.logConfiguration.level == level,
                    showsDivider: index < PILogLevel.allCases.count - 1
                ) {
                    model.setLogLevel(level)
                }
                .accessibilityIdentifier("logs.level.\(level.rawValue)")
            }
        }
    }

    // MARK: - 时间格式

    private var timeFormatSection: some View {
        PIGroup("时间格式") {
            ForEach(Array(PILogTimeFormat.allCases.enumerated()), id: \.element.id) { index, format in
                PIOptionRow(
                    title: format.title,
                    isSelected: model.logConfiguration.timeFormat == format,
                    showsDivider: index < PILogTimeFormat.allCases.count - 1
                ) {
                    model.setLogTimeFormat(format)
                }
                .accessibilityIdentifier("logs.timeFormat.\(format.rawValue)")
            }
        }
    }

    // MARK: - 最近日志

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            HStack {
                PISectionHeader(text: "最近日志")
                Spacer()
                Text("\(records.count) 条").piCaption().monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.trailing, PISpacing.s8)
                    .accessibilityIdentifier("logs.countText")
            }
            Text("日志不按条数截断；较早记录可能因容量轮转被淘汰。").piCaption()
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, PISpacing.s8)
                .accessibilityIdentifier("logs.capacityNotice")
            previewContainer
        }
    }

    /// 内嵌预览直接渲染最近条目（无嵌套竖向 ScrollView 抢手势），更多记录提供全屏查看入口。
    private var previewContainer: some View {
        let recentRecords = Array(records.suffix(Self.inlinePreviewLimit))
        let hasMore = records.count > Self.inlinePreviewLimit
        return VStack(alignment: .leading, spacing: 0) {
            if records.isEmpty {
                Text("暂无日志").piCaption()
                    .frame(maxWidth: .infinity, minHeight: 120, alignment: .center)
                    .accessibilityIdentifier("logs.emptyState")
            } else {
                logLinesList(recentRecords)
                if hasMore {
                    PIRowDivider(leadingInset: 0)
                    PIListRow(
                        title: "查看全部 \(records.count) 条日志",
                        icon: "arrow.up.left.and.arrow.down.right",
                        iconTint: PIColor.accent,
                        showsChevron: true,
                        showsDivider: false
                    ) {
                        showingFullLogs = true
                    }
                    .accessibilityIdentifier("logs.viewAll")
                }
            }
        }
        .piContentSurface(cornerRadius: PIRadius.group)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("logs.preview")
    }

    private func logLinesList(_ items: [PILogRecord]) -> some View {
        LazyVStack(alignment: .leading, spacing: PISpacing.s4) {
            ForEach(items) { record in
                Text(attributedLine(record))
                    .font(PIFont.codeMono)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .contextMenu {
                        Button {
                            copySingleLine(record)
                        } label: {
                            Label("复制这一条", systemImage: "doc.on.doc")
                        }
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PISpacing.s12)
        .padding(.vertical, PISpacing.s12)
        // 长按可直接选中任意一段日志文本（含跨行选择），配合每行的「复制这一条」。
        .textSelection(.enabled)
    }

    private var fullLogsSheet: some View {
        NavigationStack {
            ScrollView {
                logLinesList(records)
            }
            .piPageBackground()
            .piDetailNavBar("全部日志（\(records.count) 条）")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showingFullLogs = false }
                }
            }
        }
    }

    /// 列表与复制共用同一份格式化口径（时间格式切换后旧记录同样重新渲染）。
    private func formattedLine(_ record: PILogRecord) -> String {
        PILogFormatter.line(record, timeFormat: model.logConfiguration.timeFormat)
    }

    /// 显示用的一行：正文用文本色，只有 `[WARN]` 级别标记带状态色。
    ///
    /// quiet-v2 禁止状态色直接染正文——整行染黄会让整屏日志都在喊。
    /// 这里保留 monospace 单行（跨行文本选择与复制格式都不受影响），
    /// 只把状态色收敛到级别标记上。级别本身另有 `[WARN]` 文字，非颜色线索也在。
    private func attributedLine(_ record: PILogRecord) -> AttributedString {
        var attributed = AttributedString(formattedLine(record))
        // 正文统一用次要文本色；级别标记用主文本色（更醒目），
        // 只有 WARN 再额外叠一层状态色。
        attributed[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = PIColor.text2
        let marker = "[\(record.level.label)]"
        if let range = attributed.range(of: marker) {
            attributed[range][AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = levelMarkerColor(record.level)
        }
        return attributed
    }

    /// 复制单行：只写格式化后的这一行，不带任何元信息。
    private func copySingleLine(_ record: PILogRecord) {
        UIPasteboard.general.string = formattedLine(record)
        model.showToast("已复制这一条")
    }

    /// 级别标记的颜色：只给 `[WARN]` / `[INFO]` / `[DEBUG]` 这段标记，
    /// 不再给整行正文染色。
    private func levelMarkerColor(_ level: PILogLevel) -> Color {
        switch level {
        case .debug: return PIColor.text
        case .info: return PIColor.text
        case .warn: return PIColor.warning
        }
    }

    // MARK: - 导出

    private var exportSection: some View {
        HStack(spacing: PISpacing.s12) {
            PISecondaryButton(title: "复制全部日志", isEnabled: !isExporting) {
                Task { await copyAllLogs() }
            }
            .accessibilityIdentifier("logs.copyAll")
            PIPrimaryButton(
                title: "导出日志",
                isEnabled: !isExporting,
                identifier: "logs.export"
            ) {
                Task { await exportLogs() }
            }
        }
    }

    @MainActor
    private func exportLogs() async {
        guard !isExporting else { return }
        isExporting = true
        defer { isExporting = false }
        let text = await model.exportLogText()
        // 导出文本可能到 MB 级：写盘同样放后台，不占用主线程。
        let result = await Task.detached(priority: .utility) {
            Result { try LogExportFileWriter.write(text) }
        }.value
        switch result {
        case .success(let url):
            exportFile = LogExportFile(url: url)
        case .failure(let error):
            model.showToast("导出失败：\(error.localizedDescription)")
        }
    }

    /// 复制全部日志：内容与导出的 txt 完全一致（含元信息头），直接写入系统剪贴板。
    @MainActor
    private func copyAllLogs() async {
        guard !isExporting else { return }
        isExporting = true
        defer { isExporting = false }
        let text = await model.exportLogText()
        UIPasteboard.general.string = text
        model.showToast("日志已复制")
    }

    // 写盘细节见文件底部 `LogExportFileWriter`（nonisolated，供后台线程调用）。

    // MARK: - 清空

    private var clearSection: some View {
        PIGroup {
            PIDangerRow(title: "清空日志") {
                pendingClearRequest = PIDestructiveRequest(
                    id: "logs.clear",
                    title: "清空日志？",
                    consequence: "将删除本机保存的全部日志记录，不可恢复。",
                    confirmTitle: "清空",
                    confirmIdentifier: "logs.clear.confirm",
                    cancelIdentifier: "logs.clear.cancel"
                )
            }
            .accessibilityIdentifier("logs.clear")
        }
    }

    // MARK: - 刷新

    @MainActor
    private func refreshPreviewLoop() async {
        while !Task.isCancelled {
            refreshPreview()
            do {
                try await Task.sleep(for: .seconds(1))
            } catch {
                return
            }
        }
    }

    @MainActor
    private func refreshPreview() {
        // 合并而不是覆盖：重启后内存只有新记录、关闭日志后内存为空，
        // 单独用内存会把磁盘历史从列表里抹掉。省略 limit，保留全部当前可读记录。
        let merged = PILogRecordMerge.merge(
            stored: storedSnapshot,
            recent: model.currentLogRecords()
        )
        // 每秒刷新但只有内容真的变了才重绘，避免无谓的视图更新。
        guard merged != records else { return }
        records = merged
    }
}

/// 导出 txt 的写盘工具。放在 View 外并标 nonisolated，才能安全地在 `Task.detached` 里调用。
enum LogExportFileWriter {
    private static let filePrefix = "piios-log-"

    /// 写临时 txt（UTF-8）。每次导出前清掉上一次留下的导出文件，避免 tmp 累积。
    static func write(_ text: String) throws -> URL {
        // DateFormatter 在后台线程本地构造：不跨线程共享非 Sendable 的静态值。
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "\(filePrefix)\(formatter.string(from: Date())).txt"
        let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        let directory = fileURL.deletingLastPathComponent()
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil
        )) ?? []
        for entry in entries where entry.lastPathComponent.hasPrefix(filePrefix)
            && entry.pathExtension == "txt"
            && entry != fileURL {
            try? FileManager.default.removeItem(at: entry)
        }
        try text.write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }
}

/// 待分享的导出文件；`sheet(item:)` 需要 Identifiable。
private struct LogExportFile: Identifiable {
    let id = UUID()
    let url: URL
}

/// 系统分享面板：导出 txt 时交给用户选择「文件」/AirDrop/邮件（契约 §6）。
private struct LogShareSheet: UIViewControllerRepresentable {
    let fileURL: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [fileURL], applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
