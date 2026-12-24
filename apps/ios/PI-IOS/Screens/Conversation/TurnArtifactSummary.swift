import Foundation
import PIiOSCore

/// 从现有工具调用条目中自动提炼本轮结构化产物摘要（文件变更、命令次数、错误与耗时），零服务端改动。
struct TurnArtifactSummary: Equatable, Sendable {
    let editedFiles: [String]
    let readFiles: [String]
    let commandCount: Int
    let totalToolCalls: Int
    let errorCount: Int
    let totalDurationMs: Int?

    var hasStructuredMetrics: Bool {
        !editedFiles.isEmpty || commandCount > 0 || errorCount > 0 || totalDurationMs != nil
    }

    /// 极简一行摘要，例如："改 2 文件 · 3 条命令 · 4.2s"
    var compactLine: String {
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

    var durationText: String? {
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

    static func summarize(_ items: [RACPItem]) -> TurnArtifactSummary {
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

    static func extractDurationMs(from payload: JSONValue) -> Int? {
        payload.value(at: ["durationMs"])?.intValue
            ?? payload.value(at: ["content", "durationMs"])?.intValue
            ?? payload.value(at: ["content", "result", "durationMs"])?.intValue
    }

    static func extractPath(from payload: JSONValue) -> String? {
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

    static func shortFileName(_ path: String) -> String {
        let components = path.split(separator: "/").map(String.init)
        guard let last = components.last, !last.isEmpty else { return path }
        return last
    }
}

/// 轻量 Diff 行分类器：仅用于展开工具输出时的原生语法着色，无复杂解析开销。
enum ToolOutputDiffLineKind: Equatable, Sendable {
    case header
    case hunk
    case addition
    case deletion
    case context

    static func classify(_ line: String) -> ToolOutputDiffLineKind {
        if line.hasPrefix("@@") { return .hunk }
        if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff --git ") { return .header }
        if line.hasPrefix("+") { return .addition }
        if line.hasPrefix("-") { return .deletion }
        return .context
    }

    static func looksLikeDiff(_ text: String) -> Bool {
        var hits = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).prefix(60) {
            if line.hasPrefix("@@ ") || line.hasPrefix("diff --git ") || line.hasPrefix("+++ ") || line.hasPrefix("--- ") {
                hits += 2
            } else if (line.hasPrefix("+") && !line.hasPrefix("+++")) || (line.hasPrefix("-") && !line.hasPrefix("---")) {
                hits += 1
            }
            if hits >= 3 { return true }
        }
        return false
    }
}
