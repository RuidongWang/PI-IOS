import Foundation
import PIiOSCore

/// 展示层共享格式化：模型 token 数与会话状态文案。
/// 多个页面共用同一份实现，避免同一规则出现多份可漂移的副本。
enum PIFormat {
    /// 整百万/整千缩写为 M/K，其余原样十进制。
    static func compactTokens(_ value: Int) -> String {
        if value >= 1_000_000, value % 1_000_000 == 0 { return "\(value / 1_000_000)M" }
        if value >= 1_000, value % 1_000 == 0 { return "\(value / 1_000)K" }
        return String(value)
    }
}

/// 侧栏、项目列表、详情统计共用同一份状态含义。
enum SessionStatusDisplay: Equatable {
    case idle, running, pending, queued, offline

    init(summary: RACPSessionSummary) {
        switch summary.status?.lowercased() {
        case "running", "working", "in_progress": self = .running
        case "waiting", "approval", "input", "pending", "waiting_approval", "waiting_input": self = .pending
        case "queued": self = .queued
        case "idle", "completed", "failed", "interrupted", "canceled", "cancelled", "archived": self = .idle
        default: self = summary.activeTurnId?.isEmpty == false ? .running : .idle
        }
    }

    var text: String {
        switch self {
        case .idle: "空闲"
        case .running: "运行中"
        case .pending: "待处理"
        case .queued: "排队中"
        case .offline: "状态未同步"
        }
    }
}
