import Foundation
import PIiOSCore

// `TurnArtifactSummary` lives in `PIiOSCore` (`ToolCallGrouping.swift`) so
// `ToolCallGroup` precomputes structured turn metrics once when building rows.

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
