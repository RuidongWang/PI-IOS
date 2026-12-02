import Foundation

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

/// 服务器下发的是英文状态码，只在展示层翻译一次。
enum SessionStatusDisplay {
    static func text(_ status: String?) -> String {
        guard let status else { return "空闲" }
        let value = status.lowercased()
        if value.contains("running") || value.contains("working") { return "运行中" }
        if value.contains("waiting") || value.contains("approval")
            || value.contains("input") || value.contains("pending") { return "待处理" }
        if value == "idle" { return "空闲" }
        return status
    }

    static func isRunning(_ status: String?) -> Bool {
        let value = status?.lowercased() ?? ""
        return value.contains("running") || value.contains("working")
    }

    static func isPending(_ status: String?) -> Bool {
        let value = status?.lowercased() ?? ""
        return value.contains("waiting") || value.contains("approval")
            || value.contains("input") || value.contains("pending")
    }
}
