import Foundation
import SwiftUI
import PIiOSCore

/// 工具审批风险等级：帮助手机端 1 秒识别只读查询、常规变更与高危破坏性操作。
enum ApprovalRiskLevel: String, Equatable, Sendable {
    case readOnly
    case standard
    case highRisk

    var label: String {
        switch self {
        case .readOnly: "只读"
        case .standard: "变更"
        case .highRisk: "高危"
        }
    }

    var icon: String {
        switch self {
        case .readOnly: "eye"
        case .standard: "wrench.and.screwdriver"
        case .highRisk: "exclamationmark.shield.fill"
        }
    }

    var tint: Color {
        switch self {
        case .readOnly: PIColor.accent
        case .standard: PIColor.warning
        case .highRisk: PIColor.danger
        }
    }

    var softTint: Color {
        switch self {
        case .readOnly: PIColor.accentSoft
        case .standard: PIColor.warningSoft
        case .highRisk: PIColor.dangerSoft
        }
    }

    var pillTone: PIPillTone {
        switch self {
        case .readOnly: .accent
        case .standard: .warning
        case .highRisk: .danger
        }
    }
}

struct ApprovalRiskAssessment: Equatable, Sendable {
    let level: ApprovalRiskLevel
    let summaryLine: String
}

enum ApprovalRiskClassifier {
    private static let readOnlyTools: Set<String> = [
        "read", "read_file", "view_file", "ls", "list_dir", "find",
        "find_by_name", "grep", "grep_search", "glob", "search", "stat"
    ]

    private static let highRiskPatterns: [String] = [
        "rm -rf", "rm -fr", "rm -r ", "sudo ", "chmod ", "chown ",
        "mkfs", "dd if=", "shutdown", "reboot", "kill -9", "killall ",
        "git push --force", "git push -f", "git reset --hard", "git clean -f",
        "drop table", "drop database", "truncate table", "delete from ",
        "| sh", "| bash", "| zsh", "curl -s", "wget -q", "> /dev/"
    ]

    private static let readOnlyCommandPrefixes: [String] = [
        "ls", "cat ", "head ", "tail ", "pwd", "whoami", "uname", "df ",
        "du ", "ps ", "which ", "env", "printenv", "echo ",
        "git status", "git log", "git diff", "git branch", "git show",
        "rg ", "grep ", "find ", "wc ", "stat ", "file "
    ]

    static func assess(
        toolName: String?,
        commandOrPreview: String,
        isContract: Bool = false
    ) -> ApprovalRiskAssessment {
        if isContract {
            return ApprovalRiskAssessment(level: .standard, summaryLine: "确认执行计划后继续")
        }
        let normalizedTool = (toolName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let preview = commandOrPreview.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = preview.hasPrefix("$ ") ? String(preview.dropFirst(2)) : preview
        let lowered = stripped.lowercased()

        if highRiskPatterns.contains(where: { lowered.contains($0) }) {
            return ApprovalRiskAssessment(level: .highRisk, summaryLine: highRiskReason(for: lowered))
        }

        if readOnlyTools.contains(normalizedTool) {
            return ApprovalRiskAssessment(level: .readOnly, summaryLine: "读取工作区信息")
        }

        if normalizedTool == "bash" || normalizedTool == "shell" || normalizedTool == "exec" || normalizedTool == "run_command" {
            let hasShellMutation = lowered.contains(" >") || lowered.contains(">>") || lowered.contains("&&") || lowered.contains(";") || lowered.contains("|")
            if !hasShellMutation, readOnlyCommandPrefixes.contains(where: { lowered == $0.trimmingCharacters(in: .whitespaces) || lowered.hasPrefix($0) }) {
                return ApprovalRiskAssessment(level: .readOnly, summaryLine: "终端查询")
            }
            return ApprovalRiskAssessment(level: .standard, summaryLine: "终端命令")
        }

        if normalizedTool.contains("write") || normalizedTool.contains("edit") || normalizedTool.contains("patch") {
            return ApprovalRiskAssessment(level: .standard, summaryLine: "修改项目文件")
        }

        return ApprovalRiskAssessment(level: .standard, summaryLine: "调用外部工具")
    }

    private static func highRiskReason(for lowered: String) -> String {
        if lowered.contains("rm -") { return "包含递归或强制删除操作" }
        if lowered.contains("sudo ") { return "请求提权执行" }
        if lowered.contains("git push") || lowered.contains("git reset") || lowered.contains("git clean") {
            return "可能改写远端或丢弃本地改动"
        }
        if lowered.contains("drop ") || lowered.contains("truncate ") || lowered.contains("delete from") {
            return "包含数据库破坏性操作"
        }
        if lowered.contains("| sh") || lowered.contains("| bash") || lowered.contains("| zsh") {
            return "从管道直接执行脚本"
        }
        return "包含高风险系统命令"
    }
}
