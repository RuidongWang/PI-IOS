import Foundation
import CryptoKit

// MARK: - Persistent request identity (AC-14.4)

public enum SessionRequestAction: Codable, Equatable, Sendable {
    case sessionCreate(RACPSessionCreateParams)
    case branch
    case compact(providerID: String, modelID: String)
    case turn(text: String)
    case turnAttachments(text: String, attachmentIds: [String])
    case steer(text: String)
    case updatePersistent(revision: Int, changes: [String: JSONValue])
    case approval(decision: RACPApprovalDecision, permissionMode: RACPPermissionMode?)
    case contract(decision: RACPContractDecision, permissionMode: RACPPermissionMode? = nil)

    public static func == (lhs: SessionRequestAction, rhs: SessionRequestAction) -> Bool {
        switch (lhs, rhs) {
        case (.branch, .branch): return true
        case let (.updatePersistent(lr, lc), .updatePersistent(rr, rc)):
            return lr == rr && lc == rc
        case let (.compact(leftProvider, leftModel), .compact(rightProvider, rightModel)):
            return equalUTF8(leftProvider, rightProvider) && equalUTF8(leftModel, rightModel)
        case let (.sessionCreate(left), .sessionCreate(right)):
            return equalUTF8(left.title, right.title)
                && equalUTF8(left.projectId, right.projectId)
                && left.mode == right.mode
                && equalUTF8(left.providerId, right.providerId)
                && equalUTF8(left.modelId, right.modelId)
                && left.thinkingLevel == right.thinkingLevel
                && left.permissionMode == right.permissionMode
                && equalUTF8(left.context?.requestId, right.context?.requestId)
                && equalUTF8(left.context?.idempotencyKey, right.context?.idempotencyKey)
                && left.context?.expectedRevision == right.context?.expectedRevision
                && equalUTF8(left.context?.traceparent, right.context?.traceparent)
        case let (.turn(left), .turn(right)), let (.steer(left), .steer(right)):
            // Same spelling under different operations still has a different identity.
            return equalUTF8(left, right)
        case let (.turnAttachments(left, leftIDs), .turnAttachments(right, rightIDs)):
            return equalUTF8(left, right) && equalOrderedUTF8(leftIDs, rightIDs)
        case let (.approval(left, leftMode), .approval(right, rightMode)):
            return left == right && leftMode == rightMode
        case let (.contract(left, leftMode), .contract(right, rightMode)):
            return left == right && leftMode == rightMode
        default:
            return false
        }
    }
}

public struct SessionRequestIdentity: Codable, Equatable, Sendable {
    public let hostID: String
    public let sessionID: String
    public let itemID: String?
    public let action: SessionRequestAction

    public init(hostID: String, sessionID: String, itemID: String? = nil, action: SessionRequestAction) {
        self.hostID = hostID
        self.sessionID = sessionID
        self.itemID = itemID
        self.action = action
    }

    // Equivalence follows the bytes hashed by the version-1 fingerprint.
    public static func == (lhs: SessionRequestIdentity, rhs: SessionRequestIdentity) -> Bool {
        equalUTF8(lhs.hostID, rhs.hostID) && equalUTF8(lhs.sessionID, rhs.sessionID)
            && equalUTF8(lhs.itemID, rhs.itemID) && lhs.action == rhs.action
    }

    fileprivate func fingerprint() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return SHA256.hash(data: try encoder.encode(self)).map { String(format: "%02x", $0) }.joined()
    }
}

public struct SessionRequestAttempt: Codable, Equatable, Sendable {
    public let fingerprint: String
    public let idempotencyKey: String
    // Admission is part of the wire payload: a timeout must not turn a start into a queue.
    public let admission: RACPTurnAdmission?
    public private(set) var budget: RACPTurnBudget?
    public private(set) var persistentDigest: String?

    init(fingerprint: String, idempotencyKey: String, admission: RACPTurnAdmission?, budget: RACPTurnBudget? = nil,
         persistentDigest: String? = nil) {
        self.fingerprint = fingerprint
        self.idempotencyKey = idempotencyKey
        self.admission = admission
        self.budget = budget
        self.persistentDigest = persistentDigest
    }
}

/// Stores only SHA-256 identities and random keys, never text, answers or credentials.
/// A failed read/write is fatal to preparation: an unpersisted key must never reach the network.
public final class SessionRequestKeyStore: Sendable {
    private struct Payload: Codable {
        var version = 1
        var pending: [String: SessionRequestAttempt] = [:]
    }

    public enum StoreError: Error {
        case unavailable
        case unsupportedVersion
        case invalidIdentity
        case corrupt
    }

    private static let lock = NSLock()
    private let fileURL: URL?
    private let setResourceValues: @Sendable (URL) throws -> Void
    private static let io = DispatchQueue(label: "dev.piios.submission-keys", qos: .userInitiated)

    public init(fileURL: URL?) {
        self.fileURL = fileURL
        self.setResourceValues = { try Self.excludeFromBackup($0) }
    }

    init(fileURL: URL?, setResourceValues: @escaping @Sendable (URL) throws -> Void) {
        self.fileURL = fileURL
        self.setResourceValues = setResourceValues
    }

    public func prepareAsync(
        _ identity: SessionRequestIdentity, admission: RACPTurnAdmission? = nil, budget: RACPTurnBudget? = nil,
        persistent: RACPPersistentOptions? = nil
    ) async throws -> (attempt: SessionRequestAttempt, isRetry: Bool) {
        try await withCheckedThrowingContinuation { continuation in
            Self.io.async { [self] in
                continuation.resume(with: Result { try prepareSubmission(identity, admission: admission, budget: budget, persistent: persistent) })
            }
        }
    }

    public func acknowledgeAsync(_ attempt: SessionRequestAttempt) async throws {
        try await withCheckedThrowingContinuation { continuation in
            Self.io.async { [self] in
                continuation.resume(with: Result { try acknowledge(attempt) })
            }
        }
    }

    public func prepare(
        _ identity: SessionRequestIdentity,
        admission: RACPTurnAdmission? = nil
    ) throws -> SessionRequestAttempt {
        try prepareSubmission(identity, admission: admission).attempt
    }

    /// Reports whether this submission reuses an attempt that may already have reached the Host.
    public func prepareSubmission(
        _ identity: SessionRequestIdentity,
        admission: RACPTurnAdmission? = nil,
        budget: RACPTurnBudget? = nil,
        persistent: RACPPersistentOptions? = nil
    ) throws -> (attempt: SessionRequestAttempt, isRetry: Bool) {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        guard !identity.hostID.isEmpty, !identity.sessionID.isEmpty,
              budget?.isValid(persistent: persistent != nil) != false else {
            throw StoreError.invalidIdentity
        }
        let fingerprint = try identity.fingerprint()
        var payload = try load()
        if let existing = payload.pending[fingerprint] {
            if let fileURL { try setResourceValues(fileURL) }
            return (existing, true)
        }
        let attempt = SessionRequestAttempt(
            fingerprint: fingerprint,
            idempotencyKey: "request_\(UUID().uuidString)",
            admission: admission,
            budget: budget,
            persistentDigest: try persistent?.digest()
        )
        payload.pending[fingerprint] = attempt
        try save(payload, requireResourceValues: true)
        return (attempt, false)
    }

    /// A late acknowledgement may retire only its own attempt, never a subsequent one.
    public func acknowledge(_ attempt: SessionRequestAttempt) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        var payload = try load()
        guard payload.pending[attempt.fingerprint]?.idempotencyKey == attempt.idempotencyKey else { return }
        payload.pending.removeValue(forKey: attempt.fingerprint)
        try save(payload, requireResourceValues: false)
    }

    private func load() throws -> Payload {
        guard let fileURL else { throw StoreError.unavailable }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return Payload()
        }
        try PersistentJSONValidation.rejectDuplicateKeys(in: data)
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard payload.version == 1 else { throw StoreError.unsupportedVersion }
        var keys: Set<String> = []
        for (fingerprint, attempt) in payload.pending {
            guard fingerprint.utf8.count == 64,
                  fingerprint.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  attempt.fingerprint == fingerprint,
                  attempt.budget?.isValid(persistent: attempt.persistentDigest != nil) != false,
                  !attempt.idempotencyKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  keys.insert(attempt.idempotencyKey).inserted
            else { throw StoreError.corrupt }
        }
        return payload
    }

    private func save(_ payload: Payload, requireResourceValues: Bool) throws {
        guard let fileURL else { throw StoreError.unavailable }
        try JSONEncoder().encode(payload).write(to: fileURL, options: ProtectedWrite.atomicOptions)
        // After retirement commits, metadata failure must not turn success into a resend.
        if requireResourceValues { try setResourceValues(fileURL) }
        else { try? setResourceValues(fileURL) }
    }

    private static func excludeFromBackup(_ fileURL: URL) throws {
        var url = fileURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
}

/// JSONDecoder otherwise silently chooses one value when an object repeats a key.
enum PersistentJSONValidation {
    enum ValidationError: Error { case duplicateKey }

    static func rejectDuplicateKeys(in data: Data) throws {
        let bytes = Array(data)
        var objects: [Set<String>] = []
        var index = 0
        while index < bytes.count {
            switch bytes[index] {
            case 123: objects.append([])
            case 125: if !objects.isEmpty { objects.removeLast() }
            case 34:
                let start = index
                index += 1
                while index < bytes.count {
                    if bytes[index] == 92 { index += 2; continue }
                    if bytes[index] == 34 { break }
                    index += 1
                }
                guard index < bytes.count else { break }
                var next = index + 1
                while next < bytes.count && [9, 10, 13, 32].contains(bytes[next]) { next += 1 }
                if next < bytes.count, bytes[next] == 58, !objects.isEmpty {
                    let key = try JSONDecoder().decode(String.self, from: Data(bytes[start...index]))
                    guard objects[objects.count - 1].insert(key).inserted else {
                        throw ValidationError.duplicateKey
                    }
                }
            default: break
            }
            index += 1
        }
    }
}

// MARK: - 事件帧

/// 一条入站事件（`events/subscribe` 之后推送的帧）。
///
/// 事件帧的**内部形状**在 FROZEN 契约里没有冻结（契约 §3.2 只规定游标 `{epoch, sequence}`、
/// 去重键 `item.id`、禁止用墙钟时间判断增量）。因此这里只提取归约必需的三项：
/// `sequence`（游标推进与过期判定）、`epoch`（变化即要求快照重建）、`item`（可渲染条目），
/// 其余字段整体保留在 `payload` 里，不臆造字段名。
public struct RACPEvent: Equatable, Sendable {
    /// Durable replay cursor. `nil` for ephemeral live frames.
    public let durableSequence: Int?
    /// Last durable sequence followed by an ephemeral frame.
    public let afterSequence: Int?
    /// Compatibility projection used by host-event acknowledgements/tests.
    public var sequence: Int { durableSequence ?? afterSequence ?? 0 }
    public var isDurable: Bool { durableSequence != nil }
    /// `nil` 表示该帧未携带 epoch（沿用当前游标 epoch）。
    public let epoch: String?
    public let item: RACPItem?
    /// 整帧原始 JSON。
    public let payload: JSONValue

    public init(sequence: Int, epoch: String? = nil, item: RACPItem? = nil, payload: JSONValue = .null) {
        durableSequence = sequence
        afterSequence = nil
        self.epoch = epoch
        self.item = item
        self.payload = payload
    }
}

extension RACPEvent: Codable {
    private enum CodingKeys: String, CodingKey {
        case sequence, afterSequence, epoch, item
    }

    public init(jsonValue payload: JSONValue) throws {
        try self.init(jsonObject: payload, codingPath: [])
    }

    public init(from decoder: Decoder) throws {
        let object = try JSONObjectPayload.decodeObject(from: decoder)
        try self.init(jsonObject: object, codingPath: decoder.codingPath)
    }

    private init(jsonObject payload: JSONValue, codingPath: [CodingKey]) throws {
        guard case .object = payload else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: codingPath,
                    debugDescription: "事件帧必须是 JSON 对象"
                )
            )
        }
        self.payload = payload
        let durableSequence = payload.value(at: ["sequence"])?.intValue
        let afterSequence = payload.value(at: ["afterSequence"])?.intValue
        guard durableSequence != nil || afterSequence != nil else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: codingPath,
                    debugDescription: "事件帧缺少 durable sequence 或 ephemeral afterSequence"
                )
            )
        }
        self.durableSequence = durableSequence
        self.afterSequence = afterSequence
        epoch = payload.value(at: ["epoch"])?.stringValue
        if let itemValue = payload.value(at: ["item"]) {
            item = try RACPItem(payload: itemValue)
        } else if let itemValue = payload.value(at: ["payload", "item"]) {
            // v2 contract: `item.completed` nests the canonical item under `payload.item`.
            item = try RACPItem(payload: itemValue)
        } else if let projected = Self.projectedItem(from: payload) {
            item = projected
        } else {
            item = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        if case .object = payload {
            try payload.encode(to: encoder)
            return
        }
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(durableSequence, forKey: .sequence)
        try container.encodeIfPresent(afterSequence, forKey: .afterSequence)
        try container.encodeIfPresent(epoch, forKey: .epoch)
        try container.encodeIfPresent(item, forKey: .item)
    }

    /// PI-adaptor event envelopes keep item identity in `payload.itemId`, canonical
    /// message/tool data either in `payload.event` (v1) or directly on the
    /// payload (v2); normalize both shapes to the snapshot projection.
    private static func projectedItem(from envelope: JSONValue) -> RACPItem? {
        guard let eventPayload = envelope.value(at: ["payload"]),
              let itemId = eventPayload.value(at: ["itemId"])?.stringValue,
              !itemId.isEmpty
        else { return nil }
        let kind = envelope.value(at: ["kind"])?.stringValue
        guard let itemType =
            eventPayload.value(at: ["itemType"])?.stringValue ?? inferredItemType(forKind: kind)
        else { return nil }
        let turnId = envelope.value(at: ["turnId"])?.stringValue
        let event = eventPayload.value(at: ["event"])
        var object: [String: JSONValue] = [
            "id": .string(itemId),
            "itemType": .string(itemType),
            "kind": .string(itemType),
        ]
        if let turnId { object["turnId"] = .string(turnId) }
        if let message = event?.value(at: ["message"])?.objectValue {
            object.merge(message) { _, new in new }
            object["id"] = .string(itemId)
            object["itemType"] = .string(itemType)
            object["kind"] = .string(itemType)
            object["content"] = .object(message)
        } else if let event {
            object["content"] = event
            if let toolName = event.value(at: ["toolName"])?.stringValue {
                object["toolName"] = .string(toolName)
            }
            if itemType == "tool" {
                object["role"] = .string("tool")
            }
        } else {
            // v2 contract: the payload itself carries the fields.
            object["content"] = eventPayload
            if let toolName = eventPayload.value(at: ["toolName"])?.stringValue {
                object["toolName"] = .string(toolName)
            }
            if itemType == "tool" {
                object["role"] = .string("tool")
            }
        }
        return try? RACPItem(payload: .object(object))
    }

    /// v2 event payloads omit `itemType`, so infer it from the event `kind`.
    private static func inferredItemType(forKind kind: String?) -> String? {
        switch kind {
        case "item.delta", "item.completed":
            return "message"
        case "tool.started", "tool.updated", "tool.completed":
            return "tool"
        default:
            return nil
        }
    }
}

// MARK: - 归约结果

/// 快照应用结果，供界面决定是否提示「已按服务器状态重建」。
public struct SessionSnapshotOutcome: Equatable, Sendable {
    /// 快照替换后的 `items` 数量。
    public let itemCount: Int
    /// 应用快照后应显示为「已过期」的审批卡 id：包含之前已过期、这次仍不在快照里的那些。
    public let newlyExpiredApprovalIds: [String]
}

/// 事件应用结果。
public enum SessionEventsOutcome: Equatable, Sendable {
    /// `appended` 新增条目数，`updated` 按 id 就地更新数，`ignored` 因重复/过期被忽略的条目数。
    case applied(appended: Int, updated: Int, ignored: Int)
    /// 必须重建视图（丢弃游标、按快照整体替换）。
    case requiresSnapshotRebuild(SessionRebuildReason)

    public var needsRebuild: Bool {
        if case .requiresSnapshotRebuild = self { return true }
        return false
    }
}

/// 需要快照重建的原因（契约 §3.2 规则 4：epoch 变化或游标越界）。
public enum SessionRebuildReason: Equatable, Sendable, CustomStringConvertible {
    case epochChanged(from: String, to: String)
    case cursorExpired
    case eventGap(expected: Int, actual: Int)

    public var description: String {
        switch self {
        case let .epochChanged(from, to):
            return "事件 epoch 由 \(from) 变为 \(to)，必须按快照整体重建"
        case .cursorExpired:
            return "游标已超出事件重放窗口，必须按快照整体重建"
        case let .eventGap(expected, actual):
            return "事件序号不连续（期望 \(expected)，收到 \(actual)），必须按快照整体重建"
        }
    }
}

// MARK: - 会话视图

public enum RACPTurnFailure: Equatable, Sendable {
    case execution(turnID: String)
    case queuedStart(turnID: String)
    case controlled(turnID: String, reason: String)
}

/// 单会话视图归约器（契约 §3.2、§6；spec AC-14.1 / AC-14.2 / AC-14.5 / AC-14.6）。
///
/// 三条硬规则：
/// 1. 快照是权威状态，`applySnapshot` **整体替换**且丢弃未完成草稿（不合并）；
/// 2. 事件按 `item.id` 去重，不按追加顺序合并（同 id 就地更新，不产生重复行）；
/// 3. 游标只由 `{epoch, sequence}` 推进，epoch 变化或重复/过期 sequence 都有明确处置。
public final class SessionViewModel {
    public private(set) var cursor: RACPCursor?
    public private(set) var revision: Int = 0
    public private(set) var items: [RACPItem] = []
    public private(set) var activeItems: [RACPItem] = []
    public private(set) var activeTurnId: String?
    public private(set) var activeTurn: RACPTurnRef?
    public private(set) var lastTurn: RACPTurnRef?
    private static let terminalTurnLimit: UInt64 = 128
    private var terminalTurnGenerations: [Data: UInt64] = [:]
    public private(set) var turnCompletionGeneration: UInt64 = 0
    public private(set) var queuedTurns: [JSONValue] = []
    public private(set) var lastTurnFailure: RACPTurnFailure?
    private var queuedTurnIDs: Set<Data> = []
    public private(set) var pendingApprovals: [RACPApprovalRequest] = []
    public private(set) var hasMoreHistory: Bool = false
    /// 快照/会话边界；历史页只能补入发起请求时的同一视图，不能穿过快照重建。
    public private(set) var historySnapshotGeneration: UInt64 = 0
    /// 最近一次快照/订阅是否声明重放已完成。
    public private(set) var lastReplayComplete: Bool = false
    /// 曾出现过、但已不在快照 `pendingApprovals` 中的审批卡：界面应显示为过期而非可点击（AC-14.5）。
    public private(set) var expiredApprovalIds: Set<String> = []
    private var explicitlyExpiredApprovals: [String: RACPApprovalRequest] = [:]
    /// 已被快照替换掉的旧 epoch：这些 epoch 的重放帧必须丢弃，不能当成「epoch 变化」触发重建
    /// （重建会丢弃用户未发送的草稿）。
    public private(set) var staleEpochs: Set<String> = []
    /// Monotonic counter incremented whenever `items` changes, enabling O(1)
    /// change detection across snapshots and timeline updates.
    public private(set) var itemsRevision: UInt64 = 0
    /// Monotonic counter incremented on structural or non-tail item changes;
    /// stays unchanged across consecutive tail-only in-place mutations.
    public private(set) var itemsPrefixRevision: UInt64 = 0
    /// Identifies the snapshot lineage of `items` so two reducers or snapshots
    /// never collide on revision numbers.
    public private(set) var itemsSourceID: UUID = UUID()
    /// True when the latest `items` mutation updated only `items.last` in place.
    public private(set) var tailOnlyMutated: Bool = false
    /// Item identifier changed by the latest mutation, if it targeted a single item.
    public private(set) var lastChangedItemID: String?

    private var itemIndexByID: [String: Int] = [:]

    public init() {}

    /// C1 export for candidate promotion. The reducer itself is never shared
    /// between generations; this value is applied as one staging snapshot.
    public var recoverySnapshot: RACPSnapshot? {
        guard let cursor else { return nil }
        return RACPSnapshot(
            cursor: cursor,
            revision: revision,
            items: items,
            activeItems: activeItems,
            activeTurn: activeTurn ?? activeTurnId.map { RACPTurnRef(id: $0) },
            lastTurn: lastTurn,
            queuedTurns: queuedTurns,
            pendingApprovals: pendingApprovals,
            hasMoreHistory: hasMoreHistory
        )
    }

    /// 切换会话前清空所有归约状态；新会话的快照不能继承旧会话的游标、
    /// 运行中 turn、审批失效集合或草稿。
    public func resetForSession() {
        historySnapshotGeneration &+= 1
        cursor = nil
        revision = 0
        items = []
        activeItems = []
        activeTurnId = nil
        activeTurn = nil
        lastTurn = nil
        terminalTurnGenerations = [:]
        turnCompletionGeneration &+= Self.terminalTurnLimit + 1
        queuedTurns = []
        queuedTurnIDs = []
        lastTurnFailure = nil
        pendingApprovals = []
        hasMoreHistory = false
        lastReplayComplete = false
        expiredApprovalIds = []
        explicitlyExpiredApprovals = [:]
        staleEpochs = []
        itemIndexByID = [:]
        markItemsReplaced()
    }

    private func markItemsReplaced() {
        itemsSourceID = UUID()
        itemsRevision &+= 1
        itemsPrefixRevision = itemsRevision
        tailOnlyMutated = false
        lastChangedItemID = nil
    }

    private func markItemsStructurallyChanged(changedItemID: String? = nil) {
        itemsRevision &+= 1
        itemsPrefixRevision = itemsRevision
        tailOnlyMutated = false
        lastChangedItemID = changedItemID
    }

    private func markItemUpdatedInPlace(at index: Int, id: String) {
        itemsRevision &+= 1
        if index == items.count - 1 {
            tailOnlyMutated = true
            lastChangedItemID = id
        } else {
            itemsPrefixRevision = itemsRevision
            tailOnlyMutated = false
            lastChangedItemID = id
        }
    }

    /// Keep the last good view visible while a CURSOR_EXPIRED rebuild is in flight,
    /// but never resubscribe from the expired cursor if the snapshot request fails.
    public func discardCursorForSnapshotRebuild() {
        historySnapshotGeneration &+= 1
        cursor = nil
        lastReplayComplete = false
        staleEpochs = []
    }

    // MARK: 快照

    /// 应用快照：**整体替换**本地视图，丢弃未完成草稿，不合并。
    ///
    /// `replayComplete` 只是上游对该快照覆盖范围的声明（契约 §3.2 规则 1 说明
    /// `replayComplete=false` 也必须整体替换），两种取值都执行替换；界面可据此显示同步态。
    @discardableResult
    public func applySnapshot(_ snapshot: RACPSnapshot, replayComplete: Bool) -> SessionSnapshotOutcome {
        historySnapshotGeneration &+= 1
        let previousApprovalIds = Set(pendingApprovals.map(\.id))
        let snapshotEpoch = snapshot.cursor.epoch
        if let previousEpoch = cursor?.epoch, previousEpoch != snapshotEpoch {
            staleEpochs.insert(previousEpoch)
        }
        staleEpochs.remove(snapshotEpoch)

        let finishedSnapshotTurnID: String? = (snapshot.activeTurn?.isFinished == true)
            ? Self.validTurnId(snapshot.activeTurn?.id)
            : nil
        if let finishedSnapshotTurnID {
            recordSettledTurn(id: finishedSnapshotTurnID, details: snapshot.activeTurn)
        }
        let snapshotTurnID: String? = finishedSnapshotTurnID != nil
            ? nil
            : (Self.validTurnId(snapshot.activeTurn?.id) ?? Self.inferredActiveTurnId(from: snapshot.activeItems))
        let settledSnapshotTurn = finishedSnapshotTurnID != nil || (snapshotTurnID.map(isSettledTurn) ?? false)
        activeItems = snapshot.activeItems.filter { item in
            item.turnId.map { !isSettledTurn($0) } ?? !settledSnapshotTurn
        }
        activeTurnId = settledSnapshotTurn ? Self.inferredActiveTurnId(from: activeItems) : snapshotTurnID
        if let incoming = snapshot.activeTurn, equalUTF8(activeTurnId, incoming.id) {
            if activeTurn?.hasNewerPersistentRevision(than: incoming) != true { activeTurn = incoming }
        } else { activeTurn = nil }
        if !settledSnapshotTurn {
            if let incoming = snapshot.lastTurn {
                if lastTurn?.hasNewerPersistentRevision(than: incoming) != true { lastTurn = incoming }
            } else { lastTurn = nil }
            if let lastTurn, lastTurn.status == "failed", activeTurnId == nil {
                lastTurnFailure = Self.turnFailure(id: lastTurn.id, reason: lastTurn.settledReason)
            }
        } else if lastTurn == nil, let snapshotLast = snapshot.lastTurn {
            lastTurn = snapshotLast
        }
        items = Self.mergingActiveItems(activeItems, into: Self.deduplicatedByID(snapshot.items))
        itemIndexByID = Self.indexByID(items)
        markItemsReplaced()
        let liveQueue = snapshot.queuedTurns.filter { turn in
            turn.value(at: ["id"])?.stringValue.map { !isSettledTurn($0) } ?? true
        }
        queuedTurns = Self.mergedQueuedTurns(liveQueue, preservingLocalFrom: queuedTurns)
        queuedTurnIDs = Set(queuedTurns.compactMap {
            $0.value(at: ["id"])?.stringValue.map { Data($0.utf8) }
        })
        pendingApprovals = snapshot.pendingApprovals
        hasMoreHistory = snapshot.hasMoreHistory
        revision = snapshot.revision
        cursor = snapshot.cursor
        lastReplayComplete = replayComplete

        // 过期集合 = (原有过期 ∪ 本次从快照里消失的) − 仍然出现在快照 pendingApprovals 里的：
        // Reappearing cards recover, except a revision explicitly rejected by the server.
        let newApprovalIds = Set(snapshot.pendingApprovals.map(\.id))
        explicitlyExpiredApprovals = explicitlyExpiredApprovals.filter { id, rejected in
            guard let current = snapshot.pendingApprovals.first(where: { $0.id == id }) else { return false }
            return current.revision == nil || current.revision == rejected.revision
        }
        let expired = expiredApprovalIds
            .union(previousApprovalIds.subtracting(newApprovalIds))
            .subtracting(newApprovalIds)
            .union(explicitlyExpiredApprovals.keys)
            .sorted()
        expiredApprovalIds = Set(expired)

        // 返回值只报「本次快照新消失的」卡片：累计过期集合用于把卡片置灰，
        // 不能每次重建都当成新失效上报，否则界面会反复提示同一张卡。
        let newlyExpired = previousApprovalIds.subtracting(newApprovalIds).sorted()

        return SessionSnapshotOutcome(
            itemCount: items.count,
            newlyExpiredApprovalIds: newlyExpired
        )
    }

    // MARK: 历史分页

    /// Hide the leading tail of a turn that began before the loaded window.
    /// The window can still be shown from the first user task onwards; omitted
    /// items stay reachable by explicit earlier-history loading. Returns the
    /// number of hidden items, or 0 when no user anchor exists.
    @discardableResult
    public func trimIncompleteLeadingTurn() -> Int {
        let count = ConversationTurnPolicy.incompleteLeadingPrefixCount(items)
        guard count > 0 else { return 0 }
        let removedIDs = Set(items.prefix(count).map(\.id))
        items.removeFirst(count)
        activeItems.removeAll { removedIDs.contains($0.id) }
        itemIndexByID = Self.indexByID(items)
        markItemsStructurallyChanged()
        return count
    }

    /// 只补入当前最早条目之前的历史，不覆盖已被实时事件更新的同 id 条目。
    /// 历史页不是快照：不触碰游标、revision、草稿、运行态或待审批状态。
    @discardableResult
    public func prependHistory(_ page: [RACPItem], hasMore: Bool) -> Int {
        var seen = Set(itemIndexByID.keys)
        let earlier = page.filter { seen.insert($0.id).inserted }
        if !earlier.isEmpty {
            items.insert(contentsOf: earlier, at: 0)
            itemIndexByID = Self.indexByID(items)
            markItemsStructurallyChanged()
        }
        hasMoreHistory = hasMore
        return earlier.count
    }

    // MARK: 事件

    /// 应用一批事件。
    ///
    /// - 已被快照替换掉的旧 epoch（`staleEpochs`）的重放帧 → 丢弃，不触发重建（保住未发送草稿）；
    /// - epoch 变化 → 返回 `.requiresSnapshotRebuild(.epochChanged)`，不应用该批事件；
    /// - sequence ≤ 当前游标 → 视为重复/过期，忽略；
    /// - 携带 `item` 的事件按 `item.id` 去重：已存在则就地更新，不存在则追加。
    @discardableResult
    public func applyEvents(_ events: [RACPEvent]) -> SessionEventsOutcome {
        guard !events.isEmpty else { return .applied(appended: 0, updated: 0, ignored: 0) }

        // 1) 陈旧 epoch 的重放帧先单独丢弃：它们属于已被快照替换掉的 epoch，
        //    按「epoch 变化」处理会触发重建并清空用户未发送的草稿。
        var ignored = 0
        var candidates: [RACPEvent] = []
        candidates.reserveCapacity(events.count)
        for event in events {
            if let epoch = event.epoch, staleEpochs.contains(epoch) {
                ignored += 1
                continue
            }
            candidates.append(event)
        }

        // 2) 再对本批事件做 epoch 判定：陈旧 epoch 已在上面丢弃，剩下的 epoch 变化都是真变化
        //    （新 epoch 的 sequence 可能回到 1，因此不能用 sequence 过滤掉这次判定）。
        if let currentCursor = cursor {
            for event in candidates {
                if let epoch = event.epoch, epoch != currentCursor.epoch {
                    return .requiresSnapshotRebuild(.epochChanged(from: currentCursor.epoch, to: epoch))
                }
            }
        }

        // 不对 sequence 连续性做判定。`sequence` 是 PI-adaptor 的**全局**持久游标
        // （契约 §3.2），同一订阅里只会收到本会话的事件，其它会话/主机事件的
        // 序号会自然穿插进来，因此「本会话序号不连续」是常态而非丢事件。
        // 真正的缺口由服务端以 `CURSOR_EXPIRED` / `replayComplete=false` 显式
        // 告知（契约 §3.2 规则 4），客户端据此重建，见 requiresCursorReset。

        var appended = 0
        var updated = 0

        for event in candidates {
            if let durableSequence = event.durableSequence {
                if let current = cursor, durableSequence <= current.sequence {
                    ignored += 1
                    continue
                }
                let epoch = event.epoch ?? cursor?.epoch ?? Self.unknownEpoch
                cursor = RACPCursor(epoch: epoch, sequence: durableSequence)
            }

            reduceTurnLifecycle(event)
            reduceApprovalLifecycle(event)
            guard let item = event.item else { continue }
            // PI-adaptor v1 events nest the delta under `payload.event.deltaText`; the
            // v2 contract flattens it to `payload.delta`. Accept both shapes.
            let deltaText =
                event.payload.value(at: ["payload", "event", "deltaText"])?.stringValue
                ?? event.payload.value(at: ["payload", "delta"])?.stringValue
            let kind = event.payload.value(at: ["kind"])?.stringValue
            // 契约 §7.2：`item.delta` 与 `tool.updated` 都是**追加**语义的增量帧
            // （工具卡片的 `delta` 同样只携带新到的片段）。两者必须走同一条累计
            // 路径，否则工具卡片的正文永远不会出现（回归：卡片只显示
            // 「服务器没有返回工具输出正文。」）。
            if (kind == "item.delta" || kind == "tool.updated"), let delta = deltaText {
                if let index = itemIndexByID[item.id] {
                    items[index].appendTextDelta(delta)
                    if !delta.isEmpty {
                        markItemUpdatedInPlace(at: index, id: item.id)
                    }
                    updated += 1
                } else {
                    var initialItem = item
                    initialItem.appendTextDelta(delta)
                    itemIndexByID[item.id] = items.count
                    items.append(initialItem)
                    markItemsStructurallyChanged(changedItemID: item.id)
                    appended += 1
                }
                continue
            }
            if let index = itemIndexByID[item.id] {
                // 后续帧（`tool.completed` 等）不重复携带 `tool.started` 的元数据，
                // 就地更新时保留工具名与已到达的正文，见 `RACPItem.mergingUpdate`。
                let merged = item.mergingUpdate(from: items[index])
                if items[index] == merged {
                    ignored += 1
                } else {
                    items[index] = merged
                    markItemUpdatedInPlace(at: index, id: item.id)
                    updated += 1
                }
            } else {
                itemIndexByID[item.id] = items.count
                items.append(item)
                markItemsStructurallyChanged(changedItemID: item.id)
                appended += 1
            }
        }

        return .applied(appended: appended, updated: updated, ignored: ignored)
    }

    // MARK: 查询

    public func item(id: String) -> RACPItem? {
        guard let index = itemIndexByID[id] else { return nil }
        return items[index]
    }

    public func approval(id: String) -> RACPApprovalRequest? {
        pendingApprovals.first { $0.id == id }
    }

    /// `approval/respond` 的 `context.expectedRevision`：只取快照里该卡自己的 revision
    /// （AC-14.6：重建后点同一条必须用快照里的 revision）。卡片不在快照里时返回 `nil`，
    /// 不拿会话 revision 顶替——那会让一个已失效的请求看起来还能提交。
    public func expectedRevisionForApproval(id: String) -> Int? {
        approval(id: id)?.revision
    }

    /// 用户确认过「已过期」提示后清空该集合（只清展示标记，不恢复卡片）。
    public func markSnapshotExpiredApprovalsCleared() {
        expiredApprovalIds = Set(explicitlyExpiredApprovals.keys)
    }

    /// Server explicitly rejected this card as stale/expired; block repeated submission.
    public func markApprovalExpired(id: String) {
        if let card = approval(id: id) { explicitlyExpiredApprovals[id] = card }
        expiredApprovalIds.insert(id)
    }

    public func removeResolvedApproval(id: String) {
        pendingApprovals.removeAll { $0.id == id }
        expiredApprovalIds.remove(id)
        explicitlyExpiredApprovals[id] = nil
    }

    // MARK: 内部

    /// Apply a turn lifecycle event only after its durable sequence has been
    /// accepted. A late terminal event for the previous turn must not clear a
    /// replacement turn that is already running.
    private func reduceTurnLifecycle(_ event: RACPEvent) {
        // v2 golden（`docs/api/pi-adaptor.golden.json`）把 turn id 放在 `payload.turn.id`，
        // 无顶层 `turnId`；现网 PI-adaptor 两者都带。优先顶层以兼容旧形态，缺失时回退到 `payload.turn.id`，
        // 否则严格按冻结契约实现的 PI-adaptor 会让 turn.completed/interrupted 无法清除运行态，
        // 会话永久停在「正在运行」。
        guard let kind = event.payload.value(at: ["kind"])?.stringValue,
              let turnId = Self.validTurnId(
                event.payload.value(at: ["turnId"])?.stringValue
                  ?? event.payload.value(at: ["payload", "turn", "id"])?.stringValue
                  ?? event.payload.value(at: ["turn", "id"])?.stringValue
                  ?? event.payload.value(at: ["payload", "turnId"])?.stringValue
              )
        else { return }
        func turnDetails() -> RACPTurnRef? {
            guard let raw = event.payload.value(at: ["payload", "turn"]),
                  let turn = try? RACPTurnRef.decoded(from: raw), equalUTF8(turn.id, turnId) else { return nil }
            return turn
        }
        switch kind {
        case "turn.queued":
            recordQueuedTurn(id: turnId, text: nil)
            if let turn = turnDetails() { recordPersistentUpdate(turn) }
        case "turn.started":
            guard !isSettledTurn(turnId) else { return }
            activeTurnId = turnId
            let incoming = turnDetails()
            if !equalUTF8(activeTurn?.id, turnId) || (incoming.map { activeTurn?.hasNewerPersistentRevision(than: $0) != true } ?? false) {
                activeTurn = incoming
            }
            removeQueuedTurn(id: turnId)
        case "agent.progress":
            guard let turn = turnDetails() else { return }
            if equalUTF8(activeTurnId, turnId), !isSettledTurn(turnId) {
                guard (turn.persistent?.revision ?? 0) >= (activeTurn?.persistent?.revision ?? 0) else { return }
                activeTurn = turn
            } else {
                recordPersistentUpdate(turn)
            }
        case "turn.completed", "turn.interrupted", "turn.failed", "turn.canceled", "turn.cancelled":
            let reason = event.payload.value(at: ["payload", "turn", "settledReason"])?.stringValue
            let failure: RACPTurnFailure? = kind == "turn.failed"
                ? Self.turnFailure(id: turnId, reason: reason) : nil
            recordSettledTurn(id: turnId, failure: failure, details: turnDetails())
            // Legacy events may omit the turn id from active rows.
            if activeTurnId == nil { activeItems.removeAll { $0.turnId == nil } }
        default:
            break
        }
    }

    /// Requests older than the bounded terminal window have to leave the view
    /// to the current event stream or snapshot. Callers also check the snapshot generation.
    public func canProjectTurnReceipt(since generation: UInt64) -> Bool {
        turnCompletionGeneration &- generation <= Self.terminalTurnLimit
    }

    public static func turnFailure(id: String, reason: String?) -> RACPTurnFailure {
        if let reason, reason.hasPrefix("budget_") || reason.hasPrefix("persistent_") || ["nothing_to_compact", "compaction_failed"].contains(reason) {
            return .controlled(turnID: id, reason: reason)
        }
        return reason == "queue_start_failed" ? .queuedStart(turnID: id) : .execution(turnID: id)
    }

    public func recordSettledTurn(id: String, failure: RACPTurnFailure? = nil, details: RACPTurnRef? = nil) {
        guard let id = Self.validTurnId(id) else { return }
        let key = Data(id.utf8)
        if terminalTurnGenerations[key] == nil {
            if let details, equalUTF8(details.id, id), activeTurnId == nil || equalUTF8(activeTurnId, id),
               details.status != "canceled", details.status != "cancelled" {
                lastTurn = details
            }
            if let failure { lastTurnFailure = failure }
            turnCompletionGeneration &+= 1
            terminalTurnGenerations[key] = turnCompletionGeneration
            if terminalTurnGenerations.count > Int(Self.terminalTurnLimit),
               let oldest = terminalTurnGenerations.max(by: {
                   turnCompletionGeneration &- $0.value < turnCompletionGeneration &- $1.value
               }) {
                terminalTurnGenerations.removeValue(forKey: oldest.key)
            }
        }
        if equalUTF8(activeTurnId, id) {
            activeTurnId = nil
            activeTurn = nil
            activeItems.removeAll()
        } else {
            activeItems.removeAll { equalUTF8($0.turnId, id) }
        }
        removeQueuedTurn(id: id)
    }

    private func isSettledTurn(_ id: String) -> Bool {
        terminalTurnGenerations[Data(id.utf8)] != nil
    }

    public func recordActiveTurn(id: String?, details: RACPTurnRef? = nil) {
        guard let id = Self.validTurnId(id) else {
            activeTurnId = nil
            activeTurn = nil
            activeItems.removeAll()
            return
        }
        guard !isSettledTurn(id) else { return }
        if !equalUTF8(activeTurn?.id, id) { activeTurn = nil }
        if let details, equalUTF8(details.id, id), activeTurn?.progress == nil,
           activeTurn?.hasNewerPersistentRevision(than: details) != true { activeTurn = details }
        activeTurnId = id
    }

    /// Reduce live `approval.*` frames into `pendingApprovals`.
    ///
    /// The PI-adaptor emits a tool approval as a live session event, not as a history
    /// item, so without this the card never appears and the tool call waits
    /// forever for a decision that cannot be made (the model never receives a
    /// tool result). Snapshot replay covers reattach; this covers the live path.
    private func reduceApprovalLifecycle(_ event: RACPEvent) {
        guard let kind = event.payload.value(at: ["kind"])?.stringValue else { return }
        switch kind {
        case "approval.requested":
            guard let approvalValue = event.payload.value(at: ["payload", "approval"]),
                  let request = try? RACPApprovalRequest(payload: approvalValue)
            else { return }
            if let index = pendingApprovals.firstIndex(where: { $0.id == request.id }) {
                pendingApprovals[index] = request
            } else {
                pendingApprovals.append(request)
            }
            // A re-requested card is live again: clear any stale "expired" marks.
            expiredApprovalIds.remove(request.id)
            explicitlyExpiredApprovals[request.id] = nil
        case "approval.resolved":
            guard let approvalId = event.payload.value(at: ["payload", "approvalId"])?.stringValue
            else { return }
            removeResolvedApproval(id: approvalId)
        default:
            break
        }
    }

    /// An edit receipt may follow a newer progress or terminal event. Only update
    /// an existing row and never restart a turn or reinsert a drained queue item.
    public func recordPersistentUpdate(_ turn: RACPTurnRef) {
        guard let state = turn.persistent else { return }
        let revision = state.revision ?? 0
        if turn.status == "queued" {
            guard let index = queuedTurns.firstIndex(where: { equalUTF8($0.value(at: ["id"])?.stringValue, turn.id) }),
                  var row = queuedTurns[index].objectValue,
                  revision > (queuedTurns[index].value(at: ["persistent", "revision"])?.intValue ?? -1),
                  let data = try? JSONEncoder().encode(turn),
                  let fields = try? JSONDecoder().decode([String: JSONValue].self, from: data) else { return }
            row.merge(fields) { _, new in new }
            row["text"] = .string(state.goal)
            queuedTurns[index] = .object(row)
        } else if turn.isFinished, equalUTF8(lastTurn?.id, turn.id),
                  revision > (lastTurn?.persistent?.revision ?? 0) {
            lastTurn = turn
        } else if !turn.isFinished, equalUTF8(activeTurnId, turn.id), !isSettledTurn(turn.id),
                  revision > (activeTurn?.persistent?.revision ?? 0) {
            activeTurn = turn
        }
    }

    public func recordQueuedTurn(id: String, text: String?, attachmentCount: Int? = nil) {
        guard !id.isEmpty, !equalUTF8(activeTurnId, id), !isSettledTurn(id),
              queuedTurnIDs.insert(Data(id.utf8)).inserted else { return }
        var payload: [String: JSONValue] = ["id": .string(id)]
        if let text, !text.isEmpty { payload["text"] = .string(text) }
        if let attachmentCount, attachmentCount > 0 {
            payload["attachmentCount"] = .number(Double(attachmentCount))
        }
        queuedTurns.append(.object(payload))
    }

    /// 排队项正文只存在于快照的可选字段里。服务端快照缺 `text`/`attachmentCount`
    /// 时，按 `id` 保留本机已知值，否则「发送后立即本地反馈」会在下一次快照刷新
    /// 时被抹掉（AC-13.1 的可见性要求）。快照仍是队列成员与顺序的唯一权威：
    /// 不在快照里的项一律丢弃，本地值只可能补字段，不能新增条目。
    private static func mergedQueuedTurns(
        _ snapshot: [JSONValue],
        preservingLocalFrom local: [JSONValue]
    ) -> [JSONValue] {
        guard !local.isEmpty else { return snapshot }
        var localByID: [Data: JSONValue] = [:]
        for payload in local {
            guard let id = payload.value(at: ["id"])?.stringValue, !id.isEmpty else { continue }
            localByID[Data(id.utf8)] = payload
        }
        return snapshot.map { payload in
            guard var object = payload.objectValue,
                  let id = object["id"]?.stringValue,
                  let known = localByID[Data(id.utf8)]
            else { return payload }
            if let persistent = known.value(at: ["persistent"]),
               object["persistent"] == nil || (persistent.value(at: ["revision"])?.intValue ?? 0) > (payload.value(at: ["persistent", "revision"])?.intValue ?? 0) {
                // Membership and attachment counts still come from the snapshot.
                for key in ["persistent", "budget", "text", "sessionId", "status"] {
                    object[key] = known.value(at: [key])
                }
            }
            let snapshotText = object["text"]?.stringValue?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if snapshotText?.isEmpty != false,
               let localText = known.value(at: ["text"])?.stringValue,
               !localText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                object["text"] = .string(localText)
            }
            if object["attachmentCount"]?.intValue == nil,
               let localCount = known.value(at: ["attachmentCount"])?.intValue {
                object["attachmentCount"] = .number(Double(localCount))
            }
            return .object(object)
        }
    }

    public func removeQueuedTurn(id: String) {
        queuedTurnIDs.remove(Data(id.utf8))
        queuedTurns.removeAll { equalUTF8($0.value(at: ["id"])?.stringValue, id) }
    }

    private static func inferredActiveTurnId(from activeItems: [RACPItem]) -> String? {
        let ids = activeItems.compactMap { validTurnId($0.turnId) }
        guard let id = ids.first, ids.dropFirst().allSatisfy({ equalUTF8($0, id) }) else { return nil }
        return id
    }

    private static func validTurnId(_ raw: String?) -> String? {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return raw
    }

    static let unknownEpoch = "unknown"

    private static func deduplicatedByID(_ source: [RACPItem]) -> [RACPItem] {
        var seen = Set<String>()
        var result: [RACPItem] = []
        result.reserveCapacity(source.count)
        for item in source where seen.insert(item.id).inserted {
            result.append(item)
        }
        return result
    }

    /// History supplies ordering; active content replaces matching rows in place and
    /// active-only rows append in their own order without creating duplicate ids.
    private static func mergingActiveItems(
        _ activeItems: [RACPItem],
        into history: [RACPItem]
    ) -> [RACPItem] {
        let activeByID = Dictionary(
            activeItems.map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let historyIDs = Set(history.map(\.id))
        var result = history.map { activeByID[$0.id] ?? $0 }
        var appendedIDs = Set<String>()
        for item in activeItems where !historyIDs.contains(item.id) {
            guard appendedIDs.insert(item.id).inserted else { continue }
            result.append(activeByID[item.id] ?? item)
        }
        return result
    }

    private static func indexByID(_ source: [RACPItem]) -> [String: Int] {
        var index: [String: Int] = [:]
        index.reserveCapacity(source.count)
        for (offset, item) in source.enumerated() {
            index[item.id] = offset
        }
        return index
    }
}
