import Foundation

// MARK: - 隧道与服务器投影值类型（纯值类型，无传输层依赖）

/// 隧道 + 会话层状态（设置页与项目页都直接展示这里的状态，绝不伪造在线）。
public enum RACPTunnelState: Equatable, Sendable {
    /// 未连接；`reason` 为上次失败原因。
    case offline(reason: String?)
    case updateBacklog
    case connecting
    /// 正在等用户核对主机指纹（S-04「核对指纹」）。
    case verifyingHostKey(fingerprint: String, status: HostKeyTrustStatus)
    case authenticating
    case handshaking
    case online
    /// 退避重连中（契约 §7 `AGENT_UNAVAILABLE`）。
    case reconnecting(attempt: Int, delay: TimeInterval, reason: String)

    public var displayText: String {
        switch self {
        case .offline, .updateBacklog: return "未连接"
        case .connecting: return "连接中"
        case .verifyingHostKey: return "等待核对指纹"
        case .authenticating: return "认证中"
        case .handshaking: return "握手中"
        case .online: return "在线"
        case .reconnecting: return "重连中"
        }
    }

    public var isOnline: Bool { self == .online }
}

public struct RACPServerInfo: Equatable, Sendable {
    public var protocolVersion: String
    public var serverName: String
    public var serverVersion: String
    public var hostId: String?
    public var connectionId: String
    public var roles: [String]
    /// `policy.remoteMaxPermissionMode`：权限展示的唯一依据（契约 §2.2）。
    public var remoteMaxPermissionMode: String?
    /// `policy.applyCeilingToPairedDevices`
    public var applyCeilingToPairedDevices: Bool?
    /// `capabilities` 原始值：入口可用性按它裁剪（契约 §2.2 / §8）。
    public var capabilities: JSONValue?

    public func supports(_ capability: RACPServerCapability) -> Bool {
        capabilities?.value(at: [capability.rawValue])?.boolValue == true
    }

    /// `server.piVersion`：PI-adaptor 自带并返回的 Pi 版本。
    public var piVersion: String?
    public var allowedPermissionModes: [RACPPermissionMode] = [.ask]
    public var allowedSessionModes: [RACPSessionMode] = [.agent]

    public init(
        protocolVersion: String,
        serverName: String,
        serverVersion: String,
        hostId: String?,
        connectionId: String,
        roles: [String],
        remoteMaxPermissionMode: String? = nil,
        applyCeilingToPairedDevices: Bool? = nil,
        capabilities: JSONValue? = nil,
        piVersion: String? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.serverName = serverName
        self.serverVersion = serverVersion
        self.hostId = hostId
        self.connectionId = connectionId
        self.roles = roles
        self.remoteMaxPermissionMode = remoteMaxPermissionMode
        self.applyCeilingToPairedDevices = applyCeilingToPairedDevices
        self.capabilities = capabilities
        self.piVersion = piVersion
    }
}

public struct RACPDeviceIdentity: Equatable, Sendable {
    public var serverInfo: RACPServerInfo
    public var adaptorHostId: String

    public init(serverInfo: RACPServerInfo, adaptorHostId: String) {
        self.serverInfo = serverInfo
        self.adaptorHostId = adaptorHostId
    }
}

public struct RACPRecoveryContext: Equatable, Sendable {
    public var hostCursor: RACPCursor?
    public var sessionId: String?
    public var sessionSummary: RACPSessionSummary?
    public var snapshot: RACPSnapshot?
    public var replayComplete: Bool

    public init(
        hostCursor: RACPCursor?,
        sessionId: String?,
        sessionSummary: RACPSessionSummary?,
        snapshot: RACPSnapshot?,
        replayComplete: Bool
    ) {
        self.hostCursor = hostCursor
        self.sessionId = sessionId
        self.sessionSummary = sessionSummary
        self.snapshot = snapshot
        self.replayComplete = replayComplete
    }
}

public enum RACPCatalogLoadStage: String, Sendable {
    case projects = "project/list"
    case sessions = "session/list"
}

public enum RACPClientUpdate: Sendable {
    case state(RACPTunnelState)
    case ready(RACPServerInfo)
    /// 会话视图（items / 快照）已变化。
    case sessionChanged
    /// PI-adaptor 级事件表明会话目录或某个会话的 revision 已变化，需要刷新列表。
    case hostChanged(RACPHostChange)
    case hostCatalogLoading(RACPCatalogLoadStage)
    /// replayComplete=false 后取得的完整目录；必须先于 online 应用。
    case hostSnapshot(projects: [RACPProjectSummary], sessions: [RACPSessionSummary])
    /// 收到一条事件（已按契约 §3.2 归约）。
    case event(RACPEvent)
    /// Host 订阅收到的 Bots 2.0 实时流事件（`workspace.*`）。
    case workspaceEvent(WorkspaceStreamEvent)
    case error(code: RACPErrorCode, message: String?)
}

public enum RACPHostChangeReason: String, Equatable, Sendable {
    /// `session.created` / `session.changed` / `session.archived` / `host.changed`。
    case catalogChanged
    /// A lightweight operation-state delta; no project/session catalog scan is needed.
    case sessionActivityChanged
    /// PI-adaptor 无可重放事件；客户端必须拉取完整目录。
    case replayIncomplete
    /// PI-adaptor 明确要求重新同步。
    case resyncRequired
    /// PI-adaptor 事件流的 epoch 已变化。
    case epochChanged
    /// durable sequence 不连续，说明中间有事件丢失。
    case eventGap
}

/// PI-adaptor 级变更的最小投影。原始载荷仍保留在事件的 `payload` 中。
public struct RACPHostChange: Equatable, Sendable {
    public var reason: RACPHostChangeReason
    public var kind: String?
    public var sessionId: String?
    public var revision: Int?
    public var cursor: RACPCursor?
    public var payload: JSONValue

    public var changedEntities: Set<String> {
        guard kind == "host.changed", let entities = payload.value(at: ["payload", "entities"])?.arrayValue else { return [] }
        return Set(entities.compactMap(\.stringValue))
    }

    public var changedProjectId: String? {
        payload.value(at: ["payload", "projectId"])?.stringValue
    }

    public init(reason: RACPHostChangeReason, cursor: RACPCursor? = nil) {
        self.init(reason: reason, kind: nil, sessionId: nil, revision: nil, cursor: cursor, payload: .null)
    }

    public init(
        reason: RACPHostChangeReason,
        kind: String?,
        sessionId: String?,
        revision: Int?,
        cursor: RACPCursor?,
        payload: JSONValue
    ) {
        self.reason = reason
        self.kind = kind
        self.sessionId = sessionId
        self.revision = revision
        self.cursor = cursor
        self.payload = payload
    }
}

/// 事件帧只冻结了 `{epoch, sequence}` 与 `payload`；PI-adaptor 订阅需要的分类字段从原始载荷读取。
extension RACPEvent {
    public var scope: RACPSubscriptionScope? {
        guard let raw = payload.value(at: ["scope"])?.stringValue else { return nil }
        return RACPSubscriptionScope(rawValue: raw)
    }

    public var kind: String? {
        payload.value(at: ["kind"])?.stringValue
    }

    public var sessionId: String? {
        payload.value(at: ["sessionId"])?.stringValue
    }

    public var revision: Int? {
        payload.value(at: ["revision"])?.intValue
    }
}

/// 会话视图的对外快照（`SessionViewModel` 只在客户端内部持有）。
public struct RACPSessionView: Equatable, Sendable {
    public var sessionId: String?
    public var summary: RACPSessionSummary?
    public var items: [RACPItem]
    /// 正在运行中的条目（快照 `activeItems`）；非空即视为有 turn 在跑。
    public var activeItems: [RACPItem]
    /// 排队中的补充指令（AC-13.1）；元素形状未冻结，只解析出可用于取消的 id。
    public var queuedTurns: [QueuedTurn]
    public var lastTurnFailure: RACPTurnFailure?
    public var activeTurn: RACPTurnRef?
    public var lastTurn: RACPTurnRef?
    public var pendingApprovals: [RACPApprovalRequest]
    /// 曾出现、但已不在快照里的审批卡（AC-14.5：显示为失效且不可点击）。
    public var expiredApprovalIds: Set<String>
    public var cursor: RACPCursor?
    public var revision: Int
    public var replayComplete: Bool
    public var hasMoreHistory: Bool
    /// 正在运行的 turn id；`nil` 表示没有可中止的 turn。
    public var runningTurnId: String?
    /// Monotonic revision from `SessionViewModel` for O(1) items change detection.
    public var itemsRevision: UInt64
    /// Structural/non-tail items revision; unchanged across tail-only streaming deltas.
    public var itemsPrefixRevision: UInt64
    /// Reducer snapshot lineage ID preventing revision collisions across reconnects/snapshots.
    public var itemsSourceID: UUID?
    /// True when the latest `items` update mutated only `items.last` in place.
    public var tailOnlyMutated: Bool
    /// Identifier of the single item mutated by the latest revision, when applicable.
    public var lastChangedItemID: String?

    public init(
        sessionId: String?,
        summary: RACPSessionSummary?,
        items: [RACPItem],
        activeItems: [RACPItem],
        queuedTurns: [QueuedTurn],
        pendingApprovals: [RACPApprovalRequest],
        expiredApprovalIds: Set<String>,
        cursor: RACPCursor?,
        revision: Int,
        replayComplete: Bool,
        hasMoreHistory: Bool,
        runningTurnId: String?,
        lastTurnFailure: RACPTurnFailure? = nil,
        activeTurn: RACPTurnRef? = nil,
        lastTurn: RACPTurnRef? = nil,
        itemsRevision: UInt64 = 0,
        itemsPrefixRevision: UInt64 = 0,
        itemsSourceID: UUID? = nil,
        tailOnlyMutated: Bool = false,
        lastChangedItemID: String? = nil
    ) {
        self.sessionId = sessionId
        self.summary = summary
        self.items = items
        self.activeItems = activeItems
        self.queuedTurns = queuedTurns
        self.lastTurnFailure = lastTurnFailure
        self.activeTurn = activeTurn
        self.lastTurn = lastTurn
        self.pendingApprovals = pendingApprovals
        self.expiredApprovalIds = expiredApprovalIds
        self.cursor = cursor
        self.revision = revision
        self.replayComplete = replayComplete
        self.hasMoreHistory = hasMoreHistory
        self.runningTurnId = runningTurnId
        self.itemsRevision = itemsRevision
        self.itemsPrefixRevision = itemsPrefixRevision
        self.itemsSourceID = itemsSourceID
        self.tailOnlyMutated = tailOnlyMutated
        self.lastChangedItemID = lastChangedItemID
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.sessionId == rhs.sessionId
            && lhs.revision == rhs.revision
            && lhs.replayComplete == rhs.replayComplete
            && lhs.hasMoreHistory == rhs.hasMoreHistory
            && lhs.runningTurnId == rhs.runningTurnId
            && lhs.cursor == rhs.cursor
            && lhs.summary == rhs.summary
            && lhs.lastTurnFailure == rhs.lastTurnFailure
            && lhs.activeTurn == rhs.activeTurn
            && lhs.lastTurn == rhs.lastTurn
            && lhs.expiredApprovalIds == rhs.expiredApprovalIds
            && lhs.pendingApprovals == rhs.pendingApprovals
            && lhs.queuedTurns == rhs.queuedTurns
            && lhs.activeItems == rhs.activeItems
        else { return false }
        if let lhsSource = lhs.itemsSourceID,
           lhsSource == rhs.itemsSourceID,
           lhs.itemsRevision == rhs.itemsRevision,
           lhs.items.count == rhs.items.count {
            return true
        }
        return lhs.items == rhs.items
    }

    public static let empty = RACPSessionView(
        sessionId: nil, summary: nil, items: [], activeItems: [], queuedTurns: [],
        pendingApprovals: [], expiredApprovalIds: [],
        cursor: nil, revision: 0, replayComplete: false, hasMoreHistory: false, runningTurnId: nil
    )
}

public enum RACPSubmissionConflict: String, Error, Sendable, LocalizedError {
    case expired = "idempotency_key_expired"
    case unknown = "idempotency_outcome_unknown"

    public var errorDescription: String? {
        switch self {
        case .expired: return "上次提交的回执已过期，请先核对服务器记录，避免重复执行。"
        case .unknown: return "服务器未能确认上次提交结果，请先核对服务器记录，避免重复执行。"
        }
    }
}

public enum RACPClientError: Error, Equatable, Sendable, CustomStringConvertible {
    case notConnected
    case protocolMismatch(String)
    case server(code: RACPErrorCode, message: String?)
    case timedOut(String)
    case malformedFrame(String)

    public var description: String {
        switch self {
        case .notConnected:
            return "隧道未连接"
        case .protocolMismatch(let detail):
            return "PI-adaptor 版本不兼容：\(detail)"
        case .server(let code, let message):
            return message ?? "服务器返回错误：\(code)"
        case .timedOut(let phase):
            return "超时：\(phase)"
        case .malformedFrame(let detail):
            return "收到无法解析的帧：\(detail)"
        }
    }
}
