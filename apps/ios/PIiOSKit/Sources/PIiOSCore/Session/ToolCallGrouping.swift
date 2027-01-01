import Foundation

/// 从现有工具调用条目中自动提炼本轮结构化产物摘要（文件变更、命令次数、错误与耗时），零服务端改动。
public struct TurnArtifactSummary: Equatable, Sendable {
    public let editedFiles: [String]
    public let readFiles: [String]
    public let commandCount: Int
    public let totalToolCalls: Int
    public let errorCount: Int
    public let totalDurationMs: Int?

    public init(
        editedFiles: [String],
        readFiles: [String],
        commandCount: Int,
        totalToolCalls: Int,
        errorCount: Int,
        totalDurationMs: Int?
    ) {
        self.editedFiles = editedFiles
        self.readFiles = readFiles
        self.commandCount = commandCount
        self.totalToolCalls = totalToolCalls
        self.errorCount = errorCount
        self.totalDurationMs = totalDurationMs
    }

    public var hasStructuredMetrics: Bool {
        !editedFiles.isEmpty || commandCount > 0 || errorCount > 0 || totalDurationMs != nil
    }

    /// 极简一行摘要，例如："改 2 文件 · 3 条命令 · 4.2s"
    public var compactLine: String {
        var parts: [String] = []
        if !editedFiles.isEmpty {
            parts.append("改 \(editedFiles.count) 文件")
        }
        if commandCount > 0 {
            parts.append("\(commandCount) 条命令")
        }
        if parts.isEmpty {
            if !readFiles.isEmpty {
                parts.append("读 \(readFiles.count) 文件")
            } else {
                parts.append("\(totalToolCalls) 次调用")
            }
        }
        if errorCount > 0 {
            parts.append("\(errorCount) 失败")
        }
        if let durationText {
            parts.append(durationText)
        }
        return parts.joined(separator: " · ")
    }

    public var durationText: String? {
        guard let ms = totalDurationMs, ms > 0 else { return nil }
        if ms < 1_000 { return "\(ms)ms" }
        let seconds = Double(ms) / 1_000
        if seconds < 60 {
            return seconds.formatted(.number.precision(.fractionLength(0...1))) + "s"
        }
        let mins = Int(seconds) / 60
        let rem = Int(seconds) % 60
        return "\(mins)m\(rem)s"
    }

    public static func summarize(_ items: [RACPItem]) -> TurnArtifactSummary {
        var edited: [String] = []
        var editedSeen: Set<String> = []
        var read: [String] = []
        var readSeen: Set<String> = []
        var commands = 0
        var tools = 0
        var errors = 0
        var durationSum = 0
        var hasDuration = false

        for item in items where item.isToolItem {
            tools += 1
            let name = (item.toolName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let isErrorFlag = item.payload.value(at: ["isError"])?.boolValue == true
                || item.payload.value(at: ["content", "isError"])?.boolValue == true
            if isErrorFlag || ToolStatusPresentation.isFailure(item.status) {
                errors += 1
            }
            if let ms = extractDurationMs(from: item.payload), ms > 0 {
                durationSum += ms
                hasDuration = true
            }
            if name == "bash" || name == "shell" || name == "exec" || name == "run_command" {
                commands += 1
            }
            if let path = extractPath(from: item.payload) {
                let display = shortFileName(path)
                if name.contains("edit") || name.contains("write") || name.contains("patch") || name.contains("create") {
                    if editedSeen.insert(display).inserted { edited.append(display) }
                } else if name.contains("read") || name.contains("view") {
                    if readSeen.insert(display).inserted { read.append(display) }
                }
            }
        }

        return TurnArtifactSummary(
            editedFiles: edited,
            readFiles: read,
            commandCount: commands,
            totalToolCalls: tools,
            errorCount: errors,
            totalDurationMs: hasDuration ? durationSum : nil
        )
    }

    public static func extractDurationMs(from payload: JSONValue) -> Int? {
        payload.value(at: ["durationMs"])?.intValue
            ?? payload.value(at: ["content", "durationMs"])?.intValue
            ?? payload.value(at: ["content", "result", "durationMs"])?.intValue
    }

    public static func extractPath(from payload: JSONValue) -> String? {
        let candidatePaths: [[String]] = [
            ["input", "path"],
            ["input", "file_path"],
            ["input", "filePath"],
            ["input", "target"],
            ["input", "Path"],
            ["content", "input", "path"],
            ["content", "input", "file_path"],
            ["content", "input", "filePath"],
            ["arguments", "path"],
            ["arguments", "file_path"],
            ["path"],
        ]
        for keys in candidatePaths {
            if let value = payload.value(at: keys)?.stringValue {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    public static func shortFileName(_ path: String) -> String {
        let components = path.split(separator: "/").map(String.init)
        guard let last = components.last, !last.isEmpty else { return path }
        return last
    }
}

/// 一轮对话里最终回复之前的中间过程分组。
///
/// 同一轮任务产生的工具调用（bash、grep、read…）以及工具之间的过渡说明都是
/// 「中间过程」，对用户的价值主要是知道发生过什么、是否成功。把它们合并成一条
/// 可折叠条目，默认只占一行摘要；单次工具调用同样成组，保证折叠入口一致。
public struct ToolCallGroup: Equatable, Sendable {
    public let id: String
    public let items: [RACPItem]
    public let artifactSummary: TurnArtifactSummary
    public let count: Int
    public let toolSummary: String
    public let statusSummary: String
    public let isRunning: Bool
    public let hasFailure: Bool
    public let allItemsCompleted: Bool

    public init(id: String, items: [RACPItem]) {
        precondition(!items.isEmpty, "工具调用分组不能为空")
        self.id = id
        self.items = items

        let tools = items.filter(\.isToolItem)
        self.count = tools.count
        self.artifactSummary = TurnArtifactSummary.summarize(tools)

        var order: [String] = []
        var counts: [String: Int] = [:]
        var running = false
        var failure = false
        var cancelled = false
        var allCompleted = !tools.isEmpty
        for item in tools {
            let trimmed = item.toolName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = trimmed.flatMap { $0.isEmpty ? nil : $0 } ?? "工具"
            if counts[name] == nil { order.append(name) }
            counts[name, default: 0] += 1
            let status = item.status
            if ToolStatusPresentation.isRunning(status) { running = true }
            if ToolStatusPresentation.isFailure(status) { failure = true }
            if ToolStatusPresentation.isCancelled(status) { cancelled = true }
            if !ToolStatusPresentation.isCompleted(status) { allCompleted = false }
        }
        let shown = order.prefix(3).map { name in
            let count = counts[name, default: 0]
            return count > 1 ? "\(name) ×\(count)" : name
        }
        var summaryText = shown.joined(separator: "、")
        if order.count > 3 { summaryText += " 等" }
        self.toolSummary = summaryText
        self.isRunning = running
        self.hasFailure = failure
        self.allItemsCompleted = allCompleted
        if running {
            self.statusSummary = "运行中"
        } else if failure {
            self.statusSummary = "有失败"
        } else if cancelled {
            self.statusSummary = "已取消"
        } else if allCompleted || tools.isEmpty {
            self.statusSummary = "已完成"
        } else {
            self.statusSummary = "已结束"
        }
    }

    /// 以首条 item 作为分组标识的旧入口，只用于没有用户消息锚点的历史片段。
    /// 有用户消息的轮次必须传轮次锚点 id，否则组内条目变化会改变视图身份。
    public init(items: [RACPItem]) {
        precondition(!items.isEmpty, "工具调用分组不能为空")
        self.init(id: "tool-group:\(items[0].id)", items: items)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.items == rhs.items
    }

    /// 组内的工具调用条目（中间过程可能还包含 Agent 的过渡消息）。
    public var toolItems: [RACPItem] { items.filter(\.isToolItem) }

    /// 组内过渡消息条数。
    public var messageCount: Int { items.count - count }

    public var title: String { "\(count) 次工具调用" }
}

/// 工具状态的展示映射。PI-adaptor 返回的是协议字符串（`completed` / `running`…），
/// 直接显示会让中文界面里出现英文，这里统一转成用户能读的文案。
public enum ToolStatusPresentation {
    public static func label(for raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        switch raw.lowercased() {
        case "completed", "complete", "success", "succeeded", "done", "ok":
            return "已完成"
        case "running", "streaming", "in_progress", "in-progress", "pending", "started":
            return "运行中"
        case "failed", "failure", "error":
            return "失败"
        case "cancelled", "canceled", "aborted", "interrupted":
            return "已取消"
        default:
            return raw
        }
    }

    public static func isRunning(_ raw: String?) -> Bool {
        guard let raw else { return false }
        switch raw.lowercased() {
        case "running", "streaming", "in_progress", "in-progress", "pending", "started":
            return true
        default:
            return false
        }
    }

    public static func isFailure(_ raw: String?) -> Bool {
        guard let raw else { return false }
        switch raw.lowercased() {
        case "failed", "failure", "error":
            return true
        default:
            return false
        }
    }

    public static func isCancelled(_ raw: String?) -> Bool {
        guard let raw else { return false }
        switch raw.lowercased() {
        case "cancelled", "canceled", "aborted", "interrupted":
            return true
        default:
            return false
        }
    }

    public static func isCompleted(_ raw: String?) -> Bool {
        guard let raw else { return false }
        switch raw.lowercased() {
        case "completed", "complete", "success", "succeeded", "done", "ok":
            return true
        default:
            return false
        }
    }
}

/// 会话线程的一行：普通条目，或合并后的工具调用组。
public enum ConversationRow: Equatable, Sendable {
    case item(RACPItem)
    case toolGroup(ToolCallGroup)

    public var id: String {
        switch self {
        case let .item(item): return item.id
        case let .toolGroup(group): return group.id
        }
    }

    /// 滚动定位 / 阅读位置恢复使用真实 item id；分组用首条 item 作为锚点。
    public var anchorItemID: String {
        switch self {
        case let .item(item): return item.id
        case let .toolGroup(group): return group.items.first?.id ?? group.id
        }
    }

    public var isToolLike: Bool {
        switch self {
        case .item(let item): return item.isToolItem
        case .toolGroup: return true
        }
    }
}

/// A complete row snapshot and its item lookup are replaced together. Building
/// visits each original item once; resolving a saved item never scans the rows.
public struct ConversationRowIndex: Equatable, Sendable {
    public private(set) var rows: [ConversationRow]
    public let anchors: [String: String]
    public let indexedItemCount: Int

    public init(items: [RACPItem]) {
        self.init(rows: ToolCallGroupingPolicy.rows(for: items))
    }

    public init(rows: [ConversationRow]) {
        self.rows = rows
        var anchors: [String: String] = [:]
        var visited = 0
        for row in rows {
            switch row {
            case .item(let item):
                visited += 1
                if anchors[item.id] == nil { anchors[item.id] = item.id }
            case .toolGroup(let group):
                let anchor = row.anchorItemID
                for item in group.items {
                    visited += 1
                    if anchors[item.id] == nil { anchors[item.id] = anchor }
                }
            }
        }
        self.anchors = anchors
        indexedItemCount = visited
    }

    public func anchorItemID(for itemID: String) -> String {
        anchors[itemID] ?? itemID
    }

    public func replacingLastReply(_ replacement: RACPItem) -> Self? {
        guard case .item(let last) = rows.last, last.role == "assistant", replacement.role == last.role,
              last.id.utf8.elementsEqual(replacement.id.utf8), !last.isToolItem, !replacement.isToolItem,
              !last.isCompactionItem, !replacement.isCompactionItem, !replacement.isBlankNonToolItem else { return nil }
        var updated = self
        updated.rows[rows.count - 1] = .item(replacement)
        return updated
    }
}

/// 线程行的折叠策略。
///
/// 一轮对话从用户消息开始，到该轮最后一条非工具回复结束。策略把「最终回复之前」
/// 的全部中间过程（工具调用 + 工具之间的过渡消息）合并成一条可折叠分组：
///
/// - 只产生一次工具调用也成组，折叠入口不因调用次数而消失；
/// - 分组以用户消息 id 作为稳定标识，流式追加条目、最终回复到达、再次发起工具
///   调用都不会更换视图身份，用户手动展开/收起的状态在整轮生命周期内保持一致；
/// - 没有工具调用的轮次（纯文本往来）不产生分组，避免把正常多轮对话折叠起来；
/// - 没有用户消息锚点的历史片段（分页截断等）沿用旧规则：连续工具调用达到
///   `minimumGroupCount` 且后面跟着非工具条目才合并。
public enum ToolCallGroupingPolicy {
    public static let minimumGroupCount = 2

    public static func rows(for items: [RACPItem]) -> [ConversationRow] {
        // 纯空白中间条目直接丢弃：Host 在一轮的纯工具步骤里会推一条正文为空（或只有
        // 空白/换行）的 assistant 条目，它渲染出来只有右侧复制按钮加一整块空白，
        // 在工具组里就是一条「空行」。
        let items = items.filter { !$0.isBlankNonToolItem }
        var rows: [ConversationRow] = []
        var segment: [RACPItem] = []
        var turnAnchorID: String?

        func flushSegment() {
            rows.append(contentsOf: segmentRows(segment, turnAnchorID: turnAnchorID))
            segment.removeAll(keepingCapacity: true)
        }

        for item in items {
            if item.isCompactionItem {
                flushSegment()
                rows.append(.item(item))
                turnAnchorID = nil
                continue
            }
            if item.role == "user", !item.isToolItem {
                flushSegment()
                rows.append(.item(item))
                turnAnchorID = item.id
            } else {
                segment.append(item)
            }
        }
        flushSegment()
        return rows
    }

    /// 一轮对话内部的排版：中间过程一组，最终回复单独展示。
    ///
    /// 末尾是工具调用时说明这一轮还没结束（可能仍在运行），此时没有最终回复，
    /// 已产生的条目都算中间过程；末尾是非工具条目时它就是最终回复。
    private static func segmentRows(
        _ items: [RACPItem],
        turnAnchorID: String?
    ) -> [ConversationRow] {
        guard !items.isEmpty else { return [] }
        guard let turnAnchorID else {
            return legacyRows(for: items)
        }

        let finalReply = items.last.flatMap { $0.isToolItem ? nil : $0 }
        let intermediateItems = finalReply == nil ? items : Array(items.dropLast())

        var rows: [ConversationRow] = []
        if intermediateItems.contains(where: \.isToolItem) {
            rows.append(.toolGroup(ToolCallGroup(
                id: "tool-group:turn:\(turnAnchorID)",
                items: intermediateItems
            )))
        } else {
            rows.append(contentsOf: intermediateItems.map(ConversationRow.item))
        }
        if let finalReply {
            rows.append(.item(finalReply))
        }
        return rows
    }

    /// 没有用户消息锚点的历史片段保持旧行为。
    private static func legacyRows(for items: [RACPItem]) -> [ConversationRow] {
        var rows: [ConversationRow] = []
        var run: [RACPItem] = []

        func flushRun(followedByNonTool: Bool) {
            guard !run.isEmpty else { return }
            if followedByNonTool, run.count >= minimumGroupCount {
                rows.append(.toolGroup(ToolCallGroup(items: run)))
            } else {
                rows.append(contentsOf: run.map(ConversationRow.item))
            }
            run.removeAll(keepingCapacity: true)
        }

        for item in items {
            if item.isToolItem {
                run.append(item)
            } else {
                flushRun(followedByNonTool: true)
                rows.append(.item(item))
            }
        }
        flushRun(followedByNonTool: false)
        return rows
    }

    /// 把任意 item id 映射到它所在行的锚点 id（分组内条目映射到组首条）。
    public static func anchorItemID(for itemID: String, in rows: [ConversationRow]) -> String {
        for row in rows {
            switch row {
            case let .item(item):
                if item.id == itemID { return item.id }
            case let .toolGroup(group):
                if group.items.contains(where: { $0.id == itemID }) {
                    return group.items[0].id
                }
            }
        }
        return itemID
    }
}

extension RACPItem {
    /// 纯空白中间条目：非工具、非用户、无附件，正文为空且类型缺省或为通用 message。
    ///
    /// 会话线程里这种条目没有任何可显示内容（`MarkdownParser` 对纯空白切不出块，
    /// 高度为 0），只剩右对齐的复制按钮占位，于是每条都变成一行空白。
    /// 用户消息、工具卡片、带附件的条目一律保留。
    public var isBlankNonToolItem: Bool {
        guard !isToolItem, role != "user", attachments.isEmpty else { return false }
        let trimmedText = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedKind = kind?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmedText.isEmpty && (trimmedKind.isEmpty || trimmedKind == "message")
    }
}
