import Foundation
import PIiOSCore
import PIiOSNet

/// 认证方式：密码或 OpenSSH 私钥（spec E6）。
enum AuthKind: String, Codable, CaseIterable, Identifiable {
    case password
    case privateKey = "private_key"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .password: return "密码"
        case .privateKey: return "私钥"
        }
    }
}

/// 安装回执里记录的版本来源；旧状态文件没有这个字段时按未知处理。
enum AdaptorInstallReleaseSource: String, Codable, Equatable, Hashable {
    case latest
    case fallback
}

/// Non-secret marker for the last successful bootstrap. The authoritative
/// download/install receipt remains on the server; this local copy only avoids
/// presenting an unknown state after relaunch.
struct AdaptorInstallReceipt: Codable, Equatable, Hashable {
    var version: String
    var hostPort: Int
    var attemptId: String
    var completedAt: Date
    var releaseSource: AdaptorInstallReleaseSource? = nil
    var directListenerPortOverride: Int? = nil
}

/// Persistent-mode defaults for a Host. Missing fields keep the server default;
/// `budget` uses 0 for an explicitly unlimited limit, matching `RACPTurnBudget`.
struct PersistentDefaults: Codable, Equatable, Hashable {
    var budget: RACPTurnBudget? = nil
    var plannerModelId: String? = nil
    var review: Bool? = nil
    var reviewModelId: String? = nil
    var textOnly: Bool? = nil
    var nativeReasoning: Bool? = nil
    var adaptiveThinking: Bool? = nil
    var acceptanceCriteria: [String]? = nil
    var requiredText: [String]? = nil

    var options: RACPPersistentOptions {
        var value = RACPPersistentOptions()
        value.plannerModelId = plannerModelId
        value.review = review
        value.reviewModelId = reviewModelId
        value.textOnly = textOnly
        value.nativeReasoning = nativeReasoning
        value.adaptiveThinking = adaptiveThinking
        value.acceptanceCriteria = acceptanceCriteria
        value.requiredText = requiredText
        return value
    }

    /// Drops values that equal the server defaults so an untouched Host stores nothing.
    func normalized() -> PersistentDefaults {
        func text(_ value: String?) -> String? {
            guard let value else { return nil }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        func list(_ value: [String]?) -> [String]? {
            guard let value else { return nil }
            let items = value.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            return items.isEmpty ? nil : items
        }
        var value = self
        value.budget = budget == RACPTurnBudget() || budget?.isValid(persistent: true) == false ? nil : budget
        value.plannerModelId = text(plannerModelId)
        value.review = review == false ? false : nil
        value.reviewModelId = value.review == false ? nil : text(reviewModelId)
        value.textOnly = textOnly == true ? true : nil
        value.nativeReasoning = nativeReasoning == true ? true : nil
        value.adaptiveThinking = adaptiveThinking == false ? false : nil
        value.acceptanceCriteria = list(acceptanceCriteria)
        value.requiredText = list(requiredText)
        return value
    }

    var isEmpty: Bool {
        let value = normalized()
        return value.budget == nil && value.plannerModelId == nil && value.review == nil
            && value.reviewModelId == nil && value.textOnly == nil && value.nativeReasoning == nil
            && value.adaptiveThinking == nil && value.acceptanceCriteria == nil && value.requiredText == nil
    }
}

/// 一台服务器的**本机记录**。
///
/// 凭证（密码 / 私钥）不在此结构中，也不写入 `state-v1.json`：
/// 本增量未接入 Keychain，因此不持久化凭证（见 spec §6 安全与 AC-18.4）。
struct HostRecord: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var host: String
    var port: Int
    var username: String
    var authKind: AuthKind
    var createdAt: Date
    var isCurrent: Bool
    /// 本机与 PI-adaptor 完成 RACP 配对的时间；设备令牌本身只存 Keychain。
    var pairedAt: Date?
    /// 上一次隧道建立成功的时间；`nil` 表示本机没成功连过。
    var tunnelUpAt: Date?
    /// PI-adaptor 在服务器回环上的 RACP 端口（`direct-tcpip` 目标端口）。
    /// 属于客户端本地配置：契约只冻结 `127.0.0.1:<port>` 与路径，没有固定端口值。
    var hostPort: Int?
    /// 上次选择的私钥**文件名**（仅用于界面回显；私钥内容只在 Keychain，不进本文件）。
    var keyFileName: String?
    /// 最近一次 bootstrap 成功回执（不含配对令牌或设备令牌）。
    var installReceipt: AdaptorInstallReceipt? = nil
    /// 缺省 sshOnly；只有完整 direct 验证后才能由 ConnectionModel 切到 directPreferred。
    var connectionPreference: ConnectionPreference = .sshOnly
    /// 手工配置的 canonical wss URL，不从 initialize 或重定向自动填充。
    var directEndpoint: String? = nil
    /// 可信 SSH 上认证 ping 取得的 adaptor 身份，与本机 HostRecord.id 不同。
    var adaptorHostId: String? = nil
    /// Local preference for new sessions on this Host; existing sessions keep their setting.
    var defaultSessionPermission: RACPPermissionMode? = nil
    /// Local defaults applied each time persistent mode is enabled on this Host.
    /// Running and already queued tasks keep their own configuration.
    var persistentDefaults: PersistentDefaults? = nil

    var address: String { "\(username)@\(host):\(port)" }

    /// 配对状态由本机记录中的 `pairedAt` 派生。
    var pairingText: String { pairedAt == nil ? "未配对" : "已配对" }

    /// 连接状态由 `ConnectionModel` 实时给出，这里不缓存「在线」，避免离线时看起来是连着的。
    var statusText: String { pairingText }
}

extension HostRecord {
    private enum CodingKeys: String, CodingKey {
        case id, name, host, port, username, authKind, createdAt, isCurrent
        case pairedAt, tunnelUpAt, hostPort, keyFileName, installReceipt
        case connectionPreference, directEndpoint, adaptorHostId, defaultSessionPermission, persistentDefaults
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        host = try container.decode(String.self, forKey: .host)
        port = try container.decode(Int.self, forKey: .port)
        username = try container.decode(String.self, forKey: .username)
        authKind = try container.decode(AuthKind.self, forKey: .authKind)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        isCurrent = try container.decode(Bool.self, forKey: .isCurrent)
        pairedAt = try container.decodeIfPresent(Date.self, forKey: .pairedAt)
        tunnelUpAt = try container.decodeIfPresent(Date.self, forKey: .tunnelUpAt)
        hostPort = try container.decodeIfPresent(Int.self, forKey: .hostPort)
        keyFileName = try container.decodeIfPresent(String.self, forKey: .keyFileName)
        installReceipt = try container.decodeIfPresent(AdaptorInstallReceipt.self, forKey: .installReceipt)
        connectionPreference = try container.decodeIfPresent(
            ConnectionPreference.self,
            forKey: .connectionPreference
        ) ?? .sshOnly
        directEndpoint = try container.decodeIfPresent(String.self, forKey: .directEndpoint)
        adaptorHostId = try container.decodeIfPresent(String.self, forKey: .adaptorHostId)
        defaultSessionPermission = try container.decodeIfPresent(String.self, forKey: .defaultSessionPermission)
            .flatMap(RACPPermissionMode.init(rawValue:))
        persistentDefaults = try container.decodeIfPresent(PersistentDefaults.self, forKey: .persistentDefaults)
    }
}

/// 单个会话的阅读位置。条目用 RACP item id 记录，避免消息数变化后落到错误位置。
struct ConversationReadingPosition: Codable, Equatable {
    var lastVisibleItemID: String?
    var isNearBottom: Bool
}

/// 落盘的本机状态（`Application Support/PIiOS/state-v1.json`）。
struct PersistedState: Codable, Equatable {
    /// 当前版本能安全读写的 schema 版本。读取到更高版本时必须拒绝覆盖，
    /// 否则旧版 App 会把新版本字段静默丢弃。
    static let supportedVersion = 1
    /// 单会话离线缓存完整轮次数的默认值；持久字段名保持不变（AC-15.1 / spec §9.1）。
    static let defaultOfflineCacheLimit = 200
    /// 允许选择的完整轮次上限（spec §9.1「设置中可调」）。
    static let offlineCacheLimitOptions = [100, 200, 500, 1000]
    /// 单设备最多缓存的会话数（spec §9.1）。
    static let maxCachedConversations = 20

    var version: Int
    var pendingHostCredentialCleanup: [UUID: String]?
    var hosts: [HostRecord]
    /// 每会话保留的完整轮次数；字段名仅为旧状态文件兼容，不表示 item 条数。
    var offlineCacheLimit: Int
    /// Non-secret local records used to build the model picker. API keys remain
    /// on the pi-host after import.
    var modelProviders: [StoredModelProvider]
    /// 上次打开的会话与项目：切换 host 或重启后用来恢复上下文（AC-18.6）。
    var lastSessionId: String?
    var lastProjectId: String?
    /// Local names and selected paths keyed by a project id.
    var projectBindings: [StoredProjectBinding]
    var sessionBindings: [StoredSessionBinding]
    /// Per-host navigation context. Keys are host UUID strings.
    var lastSessionByHost: [String: String]
    var lastProjectByHost: [String: String]
    var collapsedProjectGroups: [String]
    /// Last browsed directory per host, keyed by the host UUID string.
    var projectBrowserPaths: [String: String]
    /// 会话阅读位置：第一层是 host UUID，第二层是 session id。
    var readingPositionsByHost: [String: [String: ConversationReadingPosition]]
    /// 运行日志配置（设置 → 日志）。旧状态文件缺该字段时用 `.default`。
    var logConfiguration: PILogConfiguration

    static let empty = PersistedState()

    init(
        version: Int = 1,
        hosts: [HostRecord] = [],
        offlineCacheLimit: Int = PersistedState.defaultOfflineCacheLimit,
        modelProviders: [StoredModelProvider] = [],
        lastSessionId: String? = nil,
        lastProjectId: String? = nil,
        projectBindings: [StoredProjectBinding] = [],
        sessionBindings: [StoredSessionBinding] = [],
        lastSessionByHost: [String: String] = [:],
        lastProjectByHost: [String: String] = [:],
        collapsedProjectGroups: [String] = [],
        projectBrowserPaths: [String: String] = [:],
        readingPositionsByHost: [String: [String: ConversationReadingPosition]] = [:],
        logConfiguration: PILogConfiguration = .default
    ) {
        self.version = version
        self.hosts = hosts
        self.offlineCacheLimit = PersistedState.clampOfflineCacheLimit(offlineCacheLimit)
        self.modelProviders = modelProviders
        self.lastSessionId = lastSessionId
        self.lastProjectId = lastProjectId
        self.projectBindings = projectBindings
        self.sessionBindings = sessionBindings
        self.lastSessionByHost = lastSessionByHost
        self.lastProjectByHost = lastProjectByHost
        self.collapsedProjectGroups = collapsedProjectGroups
        self.projectBrowserPaths = projectBrowserPaths
        self.readingPositionsByHost = readingPositionsByHost
        self.logConfiguration = logConfiguration
    }

    enum CodingKeys: String, CodingKey {
        case version, pendingHostCredentialCleanup
        case hosts
        case offlineCacheLimit
        case modelProviders
        case lastSessionId
        case lastProjectId
        case projectBindings
        case sessionBindings
        case lastSessionByHost
        case lastProjectByHost
        case collapsedProjectGroups
        case projectBrowserPaths
        case readingPositionsByHost
        case logConfiguration
    }

    /// 容错解码：缺字段时使用默认值，避免旧文件或手改文件导致整体读取失败。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        pendingHostCredentialCleanup = try container.decodeIfPresent([UUID: String].self, forKey: .pendingHostCredentialCleanup)
        hosts = try container.decodeIfPresent([HostRecord].self, forKey: .hosts) ?? []
        let limit = try container.decodeIfPresent(Int.self, forKey: .offlineCacheLimit)
            ?? PersistedState.defaultOfflineCacheLimit
        offlineCacheLimit = PersistedState.clampOfflineCacheLimit(limit)
        modelProviders = try container.decodeIfPresent([StoredModelProvider].self, forKey: .modelProviders) ?? []
        lastSessionId = try container.decodeIfPresent(String.self, forKey: .lastSessionId)
        lastProjectId = try container.decodeIfPresent(String.self, forKey: .lastProjectId)
        projectBindings = try container.decodeIfPresent(
            [StoredProjectBinding].self,
            forKey: .projectBindings
        ) ?? []
        sessionBindings = try container.decodeIfPresent(
            [StoredSessionBinding].self,
            forKey: .sessionBindings
        ) ?? []
        lastSessionByHost = try container.decodeIfPresent(
            [String: String].self,
            forKey: .lastSessionByHost
        ) ?? [:]
        lastProjectByHost = try container.decodeIfPresent(
            [String: String].self,
            forKey: .lastProjectByHost
        ) ?? [:]
        collapsedProjectGroups = try container.decodeIfPresent(
            [String].self,
            forKey: .collapsedProjectGroups
        ) ?? []
        projectBrowserPaths = try container.decodeIfPresent(
            [String: String].self,
            forKey: .projectBrowserPaths
        ) ?? [:]
        readingPositionsByHost = try container.decodeIfPresent(
            [String: [String: ConversationReadingPosition]].self,
            forKey: .readingPositionsByHost
        ) ?? [:]
        // 顶层形状也可能被手改成非对象（"on"/1/[]）；此时只回落默认值，
        // 不能让整个状态文件解码失败而丢 hosts/providers。
        logConfiguration = (try? container.decodeIfPresent(
            PILogConfiguration.self,
            forKey: .logConfiguration
        )) ?? .default
    }

    static func clampOfflineCacheLimit(_ value: Int) -> Int {
        let lower = 20
        let upper = 5000
        return min(max(value, lower), upper)
    }

    func sealingTitles() throws -> PersistedState {
        var copy = self
        for index in sessionBindings.indices {
            guard let title = sessionBindings[index].titleOverride else { continue }
            copy.sessionBindings[index].sealedTitle = try OfflineCacheCipher.seal(title)
            copy.sessionBindings[index].titleOverride = nil
        }
        return copy
    }

    mutating func restoreTitles() -> Bool {
        var complete = true
        for index in sessionBindings.indices {
            guard let sealed = sessionBindings[index].sealedTitle else { continue }
            guard sealed.hasPrefix("enc:v1:"), let title = OfflineCacheCipher.openOrNil(sealed) else {
                complete = false
                continue
            }
            sessionBindings[index].titleOverride = title
            sessionBindings[index].sealedTitle = nil
        }
        return complete
    }

    mutating func removeHostDerivedData(_ id: UUID, wasCurrent: Bool) {
        let key = id.uuidString
        modelProviders.removeAll { $0.hostID == id }
        projectBindings.removeAll { $0.hostID == id }
        sessionBindings.removeAll { $0.hostID == id }
        lastProjectByHost.removeValue(forKey: key)
        lastSessionByHost.removeValue(forKey: key)
        collapsedProjectGroups.removeAll { $0.hasPrefix("\(key):") }
        projectBrowserPaths.removeValue(forKey: key)
        readingPositionsByHost.removeValue(forKey: key)
        if wasCurrent {
            lastProjectId = nil
            lastSessionId = nil
        }
    }
}
