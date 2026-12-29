import Foundation

/// 触发 systemd 状态刷新的组合键：host 或在线状态任一变化都要重查（DEF-R4-001）。
///
/// 设置根的摘要区与服务器页都要用它，两者共用同一个触发条件，
/// 免得两处各判一次导致「一处刷新了另一处没刷」。
struct AdaptorUnitRefreshTrigger: Equatable {
    let hostID: UUID?
    let isOnline: Bool
}

/// 设置域的分层路由。
///
/// 设置根直达所有一级管理页（服务器、模型服务、全局 Skill、会话默认设置、
/// Token 活动、本机偏好、运行日志）；二级子页各自声明直接父级，压栈与深链恢复
/// 统一由父链推导，避免调用点手工拼接或返回绕路。
enum SettingsRoute: Hashable {
    // MARK: 设置根的一级目录

    /// 服务器管理（主机列表 + 当前连接控制）。
    case servers
    /// 模型服务：本机为当前服务器维护的模型接入配置。
    case models
    /// 全局 Skill：服务器上的技能目录。
    case skills
    /// 当前服务器上新会话使用的本机默认设置。
    case sessionDefaults
    /// 当前服务器的 Token 活动统计。
    case tokenActivity(UUID)
    /// 本机偏好（外观 / 离线缓存上限 / 任务提醒）。
    case preferences
    /// 运行日志。
    case logs

    // MARK: 服务器之下

    /// 新增服务器（详情页的新增态）。
    case addServer
    /// 编辑某台服务器（详情页的编辑态）。
    case editServer(UUID)
    /// 安装或重装 PI-adaptor。
    case installAdaptor(UUID, directEndpoint: String? = nil)

    // MARK: 模型服务之下

    /// 模型元数据：models.dev 目录的本机副本。
    case modelsCatalog
    /// 模型服务器记录：PI-adaptor 上的 provider 副本。
    case adaptorProviders

    // MARK: 本机偏好之下

    /// 外观单选。
    case appearance
    /// 离线缓存上限单选。
    case cacheLimit
    /// 任务提醒开关。
    case updateReminders

    /// 这个路由的直接父级。`nil` 表示它是设置根的一级目录。
    var parent: SettingsRoute? {
        switch self {
        case .servers, .models, .skills, .sessionDefaults, .tokenActivity, .preferences, .logs:
            return nil
        case .addServer, .editServer, .installAdaptor:
            return .servers
        case .modelsCatalog, .adaptorProviders:
            return .models
        case .appearance, .cacheLimit, .updateReminders:
            return .preferences
        }
    }

    /// 从设置根到本路由的完整父链（含自身）。
    ///
    /// 契约 §2 要求深链按父链恢复合法路径，不能靠每个调用点自己拼。
    var chain: [SettingsRoute] {
        var result: [SettingsRoute] = []
        var current: SettingsRoute? = self
        while let route = current {
            result.insert(route, at: 0)
            current = route.parent
        }
        return result
    }

    /// 这个路由对应的界面 ID（契约 §1 的登记口径）。
    var interfaceID: String {
        switch self {
        case .servers: return "servers"
        case .preferences: return "preferences"
        case .logs: return "logs"
        case .addServer, .editServer: return "server-form"
        case .installAdaptor: return "install"
        case .models: return "models"
        case .modelsCatalog: return "model-catalog"
        case .adaptorProviders: return "model-server-records"
        case .skills: return "skills"
        case .appearance: return "appearance"
        case .cacheLimit: return "cache-limit"
        case .updateReminders: return "update-reminders"
        case .sessionDefaults: return "session-defaults"
        case .tokenActivity: return "token-activity"
        }
    }
}

/// 一次待交付的导航意图（契约 §2「路由与意图交付」）。
///
/// 现状的问题：`showSettings(route)` 先发布意图再切根，而设置页同时从 `.task` 与
/// `.onChange` 接收——`.onChange` 那条**忽略读取结果**、直接 append 回调捕获的旧值。
/// 两条路径并存时，同一目标可能被压栈两次，错误根也可能抢先清槽。
///
/// 这里把意图收敛成**唯一待交付槽**：
/// - 唯一 ID 用于去重与「只清除同一个 ID」；
/// - 完整父链用于恢复合法路径，调用点不必自己拼；
/// - 新的显式意图**取代**槽中尚未消费的旧意图，延迟到达的异步回调不得覆盖较新的意图。
struct SettingsNavigationIntent: Identifiable, Equatable {
    let id: UUID
    /// 目标路由。
    let destination: SettingsRoute
    /// 来源浮层是否已经关闭。浮层未关闭时不得压栈，否则新页会被浮层盖住。
    let sourceDismissed: Bool

    init(
        id: UUID = UUID(),
        destination: SettingsRoute,
        sourceDismissed: Bool = true
    ) {
        self.id = id
        self.destination = destination
        self.sourceDismissed = sourceDismissed
    }

    /// 目标在栈顶时保持现状；在祖先时回退到该目标。
    /// 都不满足时压入完整父链。
    func path(applyingTo current: [SettingsRoute]) -> [SettingsRoute] {
        let chain = destination.chain
        if let top = current.last, top == destination { return current }
        if let index = current.firstIndex(of: destination) {
            return Array(current[..<index]) + [destination]
        }
        // 已经是某个祖先的子级时，只补差的那一段，避免重复推入祖先。
        let shared = zip(current, chain).prefix { $0 == $1 }.count
        return current + Array(chain.dropFirst(shared))
    }
}
