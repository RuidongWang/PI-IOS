import Foundation
@_exported import PIiOSCore

enum RACPEventRoute: Equatable {
    case session(RACPEvent)
    case host(RACPEvent)
    case ignored
}

/// 会话事件只能归约到当前 attach 的会话；PI-adaptor 事件走独立通道。
enum RACPEventRouter {
    static func route(_ event: RACPEvent, currentSessionID: String?) -> RACPEventRoute {
        switch event.scope {
        case .host:
            return .host(event)
        case .session:
            guard let currentSessionID else { return .ignored }
            if let eventSessionID = event.sessionId, eventSessionID != currentSessionID {
                return .ignored
            }
            return .session(event)
        case nil:
            // 兼容未携带 scope 的旧会话帧；无 item 的未知帧不能污染会话归约器。
            guard let currentSessionID else { return .ignored }
            if let eventSessionID = event.sessionId, eventSessionID != currentSessionID {
                return .ignored
            }
            return event.item == nil ? .ignored : .session(event)
        }
    }
}

struct RACPHostEventObservation: Equatable {
    var change: RACPHostChange
    var requiresCatalogRefresh: Bool
}

/// PI-adaptor 订阅跨重连保留“最后已处理游标”，但每次连接都重建 subscription id。
struct RACPHostSubscriptionTracker: Equatable, Sendable {
    static let catalogKinds: Set<String> = [
        "session.created",
        "session.changed",
        "session.archived",
        "session.deleted",
        "host.changed",
    ]

    private(set) var subscriptionID: String?
    private(set) var cursor: RACPCursor?

    mutating func prepareForReconnect() {
        subscriptionID = nil
    }

    mutating func resetAfterCursorExpired() {
        subscriptionID = nil
        cursor = nil
    }

    mutating func restoreCursor(_ cursor: RACPCursor) {
        self.cursor = cursor
    }

    mutating func install(subscriptionID: String, starting: RACPCursor?) {
        self.subscriptionID = subscriptionID
        guard let starting, cursor?.epoch != starting.epoch else { return }
        cursor = RACPCursor(
            epoch: starting.epoch,
            sequence: max(0, starting.sequence - 1)
        )
    }

    mutating func observe(_ event: RACPEvent) -> RACPHostEventObservation? {
        guard event.scope?.rawValue == RACPSubscriptionScope.host.rawValue else { return nil }
        let kind = event.kind

        if kind == "resync.required" {
            let epoch = event.epoch ?? cursor?.epoch ?? "unknown"
            let sequence = event.durableSequence ?? event.afterSequence ?? cursor?.sequence ?? 0
            let next = RACPCursor(epoch: epoch, sequence: sequence)
            if event.isDurable {
                self.cursor = next
            }
            return observation(
                for: event,
                cursor: next,
                reason: .resyncRequired,
                requiresRefresh: true
            )
        }

        guard let sequence = event.durableSequence else { return nil }

        if let epoch = event.epoch,
           let cursor,
           cursor.epoch != epoch {
            let next = RACPCursor(epoch: epoch, sequence: sequence)
            self.cursor = next
            return observation(
                for: event,
                cursor: next,
                reason: .epochChanged,
                requiresRefresh: true
            )
        }

        if let cursor,
           (event.epoch == nil || event.epoch == cursor.epoch),
           sequence <= cursor.sequence {
            return nil
        }

        let epoch = event.epoch ?? cursor?.epoch ?? "unknown"
        let next = RACPCursor(epoch: epoch, sequence: sequence)
        cursor = next
        // 不要用序号连续性判定缺口：`sequence` 是 PI-adaptor 的**全局**序号（契约 §3.2），
        // host 订阅只收到 host 事件，会话事件会穿插占用序号，因此「相邻 host 事件
        // 序号不连续」是常态。真正的重同步信号是 epoch 变化、`resync.required`
        // 以及服务端 `CURSOR_EXPIRED`。
        if kind == "session.activity.changed" {
            return observation(for: event, cursor: next, reason: .sessionActivityChanged, requiresRefresh: false)
        }
        if let kind, Self.catalogKinds.contains(kind) {
            return observation(
                for: event,
                cursor: next,
                reason: .catalogChanged,
                requiresRefresh: true
            )
        }
        return observation(
            for: event,
            cursor: next,
            reason: .catalogChanged,
            requiresRefresh: false
        )
    }

    private func observation(
        for event: RACPEvent,
        cursor: RACPCursor,
        reason: RACPHostChangeReason,
        requiresRefresh: Bool
    ) -> RACPHostEventObservation {
        RACPHostEventObservation(
            change: RACPHostChange(
                reason: reason,
                kind: event.kind,
                sessionId: event.sessionId,
                revision: event.revision,
                cursor: cursor,
                payload: event.payload
            ),
            requiresCatalogRefresh: requiresRefresh
        )
    }
}

// MARK: - 配置

public struct RACPConfiguration: Sendable {
    public var ssh: SSHConnectionRequest?
    /// PI-adaptor 在服务器回环上的端口（`direct-tcpip` 目标端口）。direct 不读取它。
    public var hostPort: Int?
    /// 设备令牌（契约 §2.3，走 `Authorization: Bearer`）。
    public var deviceToken: String?
    public var clientVersion: String
    public var connectionPreference: ConnectionPreference
    public var direct: DirectRACPConfiguration?
    public var pairedHostID: String?

    public init(
        ssh: SSHConnectionRequest?,
        hostPort: Int?,
        deviceToken: String?,
        clientVersion: String = PIAdaptorRelease.clientReleaseVersion,
        connectionPreference: ConnectionPreference = .sshOnly,
        direct: DirectRACPConfiguration? = nil,
        pairedHostID: String? = nil
    ) {
        self.ssh = ssh
        self.hostPort = hostPort
        self.deviceToken = deviceToken
        self.clientVersion = clientVersion
        self.connectionPreference = connectionPreference
        self.direct = direct
        self.pairedHostID = pairedHostID
    }
}

/// The host key was already checked when the bootstrap SSH transport was
/// opened. This confirmer is never consulted on the supplied-transport path;
/// rejecting is the safe fallback if that invariant is ever broken.
struct SuppliedTransportHostKeyConfirmer: HostKeyConfirming {
    func confirmHostKey(
        _ key: SSHHostKey,
        status: HostKeyTrustStatus
    ) async -> HostKeyConfirmation {
        .reject
    }
}

// MARK: - 客户端

enum SnapshotRebuildOutcome: Equatable {
    case rebuilt
    case inProgress
    case superseded
    case failed
}


// MARK: - 帧与结果形状

/// 入站帧：响应（带 `id`）或通知/事件（带 `method` + `params` 有效载荷）。
struct RACPInboundEnvelope: Decodable {
    var id: RACPIdentifier?
    var method: String?
    var result: JSONValue?
    var error: RACPErrorBody?
    var params: JSONValue?
}

/// Lightweight top-level header probe that avoids building a `JSONValue` tree for
/// RPC `result` payloads when the caller will decode directly into a typed model.
struct RACPInboundHeader: Decodable {
    var id: RACPIdentifier?
    var method: String?
    var error: RACPErrorBody?
}

struct RACPResultEnvelope<ResultType: Decodable>: Decodable {
    var result: ResultType?
}

struct RACPClosedNoticeEnvelope: Decodable {
    var params: RACPSubscriptionClosedNotice?
    var result: RACPSubscriptionClosedNotice?
}

struct RACPNotificationPayloadEnvelope: Decodable {
    var params: JSONValue?
    var result: JSONValue?
}

/// `events/closed` 通知体。
///
/// v2 契约（`docs/api/pi-adaptor.md`）冻结为扁平 `{ "subscriptionId": …, "code": "UNAUTHORIZED" }`；
/// 早期 v1 形状把错误包在 `error` 对象里。两种都接受，否则严格按 v2 发来的终态码
/// （如设备被撤销的 `UNAUTHORIZED`）会被当成 `error == nil` 的可恢复关闭，导致无限重订阅而非进入终态。
struct RACPSubscriptionClosedNotice: Decodable, Equatable {
    var subscriptionId: String
    var error: RACPErrorBody?
    var lastSafeCursor: RACPCursor?

    private enum CodingKeys: String, CodingKey {
        case subscriptionId, error, lastSafeCursor, code, message
    }

    init(subscriptionId: String, error: RACPErrorBody?, lastSafeCursor: RACPCursor?) {
        self.subscriptionId = subscriptionId
        self.error = error
        self.lastSafeCursor = lastSafeCursor
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.subscriptionId = try container.decode(String.self, forKey: .subscriptionId)
        self.lastSafeCursor = try container.decodeIfPresent(RACPCursor.self, forKey: .lastSafeCursor)
        if let nested = try container.decodeIfPresent(RACPErrorBody.self, forKey: .error) {
            self.error = nested
        } else if let code = try container.decodeIfPresent(String.self, forKey: .code) {
            let message = try container.decodeIfPresent(String.self, forKey: .message)
            self.error = RACPErrorBody(code: code, message: message)
        } else {
            self.error = nil
        }
    }
}

/// `session/attach` 的参数与返回（契约 §3.1 / §3.2）。
struct RACPSessionAttachParams: Encodable, Sendable {
    var sessionId: String
    var includeSnapshot = true
    var role: String?
    var after: RACPCursor?

    enum CodingKeys: String, CodingKey {
        case sessionId, includeSnapshot, role, after
    }
}

struct RACPSessionAttachResult: Decodable {
    var session: RACPSessionSummary
    var role: String?
    var replayComplete: Bool?
    var snapshot: RACPSnapshot?
}

struct RACPInitializeResult: Decodable {
    struct Server: Decodable {
        var name: String?
        var version: String?
        var hostId: String?
        var piVersion: String?
    }

    struct Principal: Decodable {
        var subject: String?
        var roles: [String]?
    }

    struct Policy: Decodable {
        var allowedPermissionModes: [String]?
        var allowedSessionModes: [String]?
        var remoteMaxPermissionMode: String?
        var applyCeilingToPairedDevices: Bool?
    }

    var protocolVersion: String
    var server: Server?
    var connectionId: String?
    var roles: [String]?
    var principal: Principal?
    var policy: Policy?
    var capabilities: JSONValue?

    func serverInfo() -> RACPServerInfo {
        let trimmedPiVersion = server?.piVersion?.trimmingCharacters(in: .whitespacesAndNewlines)
        var info = RACPServerInfo(
            protocolVersion: protocolVersion,
            serverName: server?.name ?? "",
            serverVersion: server?.version ?? "",
            hostId: server?.hostId,
            connectionId: connectionId ?? "",
            roles: roles ?? principal?.roles ?? [],
            remoteMaxPermissionMode: policy?.remoteMaxPermissionMode,
            applyCeilingToPairedDevices: policy?.applyCeilingToPairedDevices,
            capabilities: capabilities,
            piVersion: trimmedPiVersion?.isEmpty == false ? trimmedPiVersion : nil
        )
        info.allowedPermissionModes = policy?.allowedPermissionModes?.compactMap(RACPPermissionMode.init(rawValue:)) ?? [.ask]
        info.allowedSessionModes = policy?.allowedSessionModes?.compactMap(RACPSessionMode.init(rawValue:)) ?? [.agent]
        return info
    }
}

struct RACPV2AttachmentCreateResult: Decodable {
    var attachmentId: String
    var chunkSize: Int
    var expiresAt: String
}

struct RACPV2AttachmentChunkResult: Decodable {
    var receivedBytes: Int
}

struct RACPV2AttachmentEnvelope: Decodable {
    var attachment: RACPV2Attachment
}

/// `connection/ping` 的返回（`{ok, serverTime}`）。
struct RACPJSONObject: Decodable, Sendable {
    var ok: Bool?
    var serverTime: String?
}

struct RACPAuthenticatedPingResult: Decodable, Sendable {
    var ok: Bool?
    var serverTime: String?
    var pong: Bool?
    var hostId: String?
}

// MARK: - 辅助

let racpResponseProgressCeiling: TimeInterval = 120
let racpHeartbeatProgressCeiling: TimeInterval = 60

/// Bounded write for messages without a JSON-RPC response (for example
/// `notifications/initialized`). A stalled NIO write must not hang the caller,
/// and abandoning it requires closing the original socket generation.
func sendRACPMessageWithDeadline(
    _ text: String,
    to socket: any RACPSocket,
    timeout: TimeInterval,
    phase: String
) async throws {
    do {
        try await withNetworkDeadline(
            seconds: timeout,
            timeoutError: { RACPClientError.timedOut(phase) }
        ) {
            try await socket.send(text: text)
        }
    } catch {
        Task { await socket.abort(.transportAborted) }
        throw error
    }
}

/// 一次请求-响应的等待者：按 JSON-RPC `id` 关联，不按到达顺序（契约 §3 请求-响应关联）。
final class PendingRequest: @unchecked Sendable {
    enum Payload: Sendable {
        case jsonValue(JSONValue)
        case rawEnvelopeData(Data)
    }

    let method: String
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Payload, Error>?
    private var settled: Result<Payload, Error>?
    private var tasks: [Task<Void, Never>] = []
    private var sending = false
    private var sentAt: ContinuousClock.Instant?
    private var sentBytes: UInt64?
    private var abandonSend: (@Sendable () -> Void)?

    init(method: String) {
        self.method = method
    }

#if DEBUG
    static func testing(method: String) -> PendingRequest {
        PendingRequest(method: method)
    }
#endif

    func resolve(_ result: Result<JSONValue, Error>) {
        finish(result.map(Payload.jsonValue), abandonIfSending: false)
    }

    func resolveRawEnvelope(_ data: Data) {
        finish(.success(.rawEnvelopeData(data)), abandonIfSending: false)
    }

    private func finish(_ result: Result<Payload, Error>, abandonIfSending: Bool) {
        let completion = lock.withLock { () -> (CheckedContinuation<Payload, Error>?, [Task<Void, Never>], (@Sendable () -> Void)?)? in
            guard settled == nil else { return nil }
            settled = result
            let close = abandonIfSending && sending ? abandonSend : nil
            let completion = (continuation, tasks, close)
            continuation = nil
            tasks = []
            abandonSend = nil
            return completion
        }
        guard let (continuation, tasks, close) = completion else { return }
        tasks.forEach { $0.cancel() }
        // Start physical close before waking the caller, without joining cleanup
        // from the inbound reader that may have won the response race.
        close?()
        continuation?.resume(with: result)
    }

    private func didSend(progress: RACPReceiveProgress?) {
        lock.withLock {
            sending = false
            sentAt = .now
            sentBytes = progress?.snapshot().bytes
        }
    }

    /// The timer is armed before the independent sender starts. The send phase
    /// has a fixed deadline, even when unrelated bytes are arriving. Only the
    /// existing read/heartbeat whitelist can extend response idle time; its
    /// absolute ceiling always starts at the original request instant.
    func wait(
        timeout: TimeInterval,
        method: String,
        receiveProgress: RACPReceiveProgress? = nil,
        maximumDuration: TimeInterval = 120,
        send: (@Sendable () async throws -> Void)? = nil,
        abandonSend: (@Sendable () -> Void)? = nil
    ) async throws -> JSONValue {
        let payload = try await waitPayload(
            timeout: timeout,
            method: method,
            receiveProgress: receiveProgress,
            maximumDuration: maximumDuration,
            send: send,
            abandonSend: abandonSend
        )
        switch payload {
        case .jsonValue(let value):
            return value
        case .rawEnvelopeData(let data):
            let envelope = try JSONDecoder().decode(RACPResultEnvelope<JSONValue>.self, from: data)
            return envelope.result ?? .null
        }
    }

    func waitPayload(
        timeout: TimeInterval,
        method: String,
        receiveProgress: RACPReceiveProgress? = nil,
        maximumDuration: TimeInterval = 120,
        send: (@Sendable () async throws -> Void)? = nil,
        abandonSend: (@Sendable () -> Void)? = nil
    ) async throws -> Payload {
        let started = ContinuousClock.now
        let interval = max(0, timeout)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let existing = lock.withLock { () -> Result<Payload, Error>? in
                    if let settled { return settled }
                    self.continuation = continuation
                    self.sending = send != nil
                    self.abandonSend = abandonSend
                    if send == nil {
                        sentAt = started
                        sentBytes = receiveProgress?.snapshot().bytes
                    }
                    return nil
                }
                if let existing {
                    continuation.resume(with: existing)
                    return
                }
                let timer = Task { [weak self] in
                    let sendDeadline = started + .seconds(interval)
                    let absoluteDeadline = started + .seconds(
                        receiveProgress == nil ? interval : max(interval, maximumDuration)
                    )
                    var lastProgressAt = started
                    var observedBytes: UInt64?
                    while !Task.isCancelled {
                        guard let self else { return }
                        let phase = self.lock.withLock { (self.sending, self.sentAt, self.sentBytes) }
                        if !phase.0, let sentAt = phase.1 {
                            // Discard all progress observed before send completed.
                            if observedBytes == nil {
                                observedBytes = phase.2
                                lastProgressAt = max(lastProgressAt, sentAt)
                            }
                            if let receiveProgress {
                                let progress = receiveProgress.snapshot()
                                if progress.bytes != observedBytes {
                                    observedBytes = progress.bytes
                                    lastProgressAt = max(sentAt, progress.lastReceivedAt ?? sentAt)
                                }
                            }
                        }
                        let deadline = phase.0 ? sendDeadline
                            : min(absoluteDeadline, lastProgressAt + .seconds(interval))
                        if ContinuousClock.now >= deadline {
                            self.finish(.failure(RACPClientError.timedOut(method)), abandonIfSending: true)
                            return
                        }
                        do { try await Task.sleep(until: deadline, clock: .continuous) }
                        catch { return }
                    }
                }
                var workers = [timer]
                if let send {
                    workers.append(Task { [self] in
                        guard !Task.isCancelled else { return }
                        do {
                            try await send()
                            didSend(progress: receiveProgress)
                        } catch {
                            finish(.failure(error), abandonIfSending: true)
                        }
                    })
                }
                let completed = lock.withLock { () -> Bool in
                    guard settled == nil else { return true }
                    tasks = workers
                    return false
                }
                if completed { workers.forEach { $0.cancel() } }
            }
        } onCancel: {
            self.finish(.failure(CancellationError()), abandonIfSending: true)
        }
    }
}

/// `turn/interrupt` / `turn/cancel` 按 `turnId` 寻址（契约 §3.1）。
/// v2 契约（`docs/api/pi-adaptor.md` §2）要求所有写操作携带 `context`，因此这里带上
/// `requestId`（每次唯一），与其它写操作一致，便于去重与链路追踪。
struct RACPTurnIDParams: Encodable, Sendable {
    var turnId: String
    var context: RACPContext
    var pause: Bool? = nil
}

// MARK: - 有界关闭

/// 只持有旧连接资源，负责在 1s 预算内尽力关闭。
///
/// 单独成类型是为了让 `boundedAsyncValue` 的 `@Sendable` 闭包只捕获这个
/// `@unchecked Sendable` 盒子，而不是把 actor 状态或非 Sendable 的 socket 带出去。
final class OldConnectionCloser: @unchecked Sendable {
    private let connection: RACPConnection?
    private let socket: (any RACPSocket)?
    private let transport: SSHTransport?

    init(connection: RACPConnection?, socket: (any RACPSocket)?, transport: SSHTransport?) {
        self.connection = connection
        self.socket = socket
        self.transport = transport
    }

    func close() async {
        if let connection {
            await connection.close()
        } else {
            await socket?.close()
            await transport?.close()
        }
    }
}
