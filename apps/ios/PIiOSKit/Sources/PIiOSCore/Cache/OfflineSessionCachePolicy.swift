import Foundation

/// 离线缓存条目。`hostID` 是分区键的一部分，同一 `sessionId` 在不同 PI-adaptor 上不能互相覆盖。
public struct OfflineSessionCacheEntry: Codable, Equatable, Sendable {
    public var id: String
    public var sessionId: String
    public var hostID: UUID?
    public var text: String
    public var createdAt: Date
    /// C-4 `items` 表的其余关键列。旧 JSON 缓存没有这些字段时保持 nil。
    public var kind: String?
    public var role: String?
    public var toolName: String?
    public var status: String?
    public var epoch: String?
    public var sequence: Int?
    /// Stable turn key projected from ordered history; nil for legacy caches.
    public var turnId: String?
    /// Redacted wire metadata for rich messages. Older rows have only the typed columns.
    public var payload: JSONValue? {
        didSet {
            payload = payload.map(CacheFieldPolicy.redactedForCache)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, sessionId, hostID, text, createdAt, kind, role, toolName, status, epoch, sequence, turnId, payload
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.sessionId = try container.decode(String.self, forKey: .sessionId)
        self.hostID = try container.decodeIfPresent(UUID.self, forKey: .hostID)
        self.text = try container.decode(String.self, forKey: .text)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.kind = try container.decodeIfPresent(String.self, forKey: .kind)
        self.role = try container.decodeIfPresent(String.self, forKey: .role)
        self.toolName = try container.decodeIfPresent(String.self, forKey: .toolName)
        self.status = try container.decodeIfPresent(String.self, forKey: .status)
        self.epoch = try container.decodeIfPresent(String.self, forKey: .epoch)
        self.sequence = try container.decodeIfPresent(Int.self, forKey: .sequence)
        self.turnId = try container.decodeIfPresent(String.self, forKey: .turnId)
        self.payload = try container.decodeIfPresent(JSONValue.self, forKey: .payload)
            .map(CacheFieldPolicy.redactedForCache)
    }

    public init(
        id: String,
        sessionId: String,
        hostID: UUID?,
        text: String,
        createdAt: Date,
        kind: String? = nil,
        role: String? = nil,
        toolName: String? = nil,
        status: String? = nil,
        epoch: String? = nil,
        sequence: Int? = nil,
        turnId: String? = nil,
        payload: JSONValue? = nil
    ) {
        self.id = id
        self.sessionId = sessionId
        self.hostID = hostID
        self.text = text
        self.createdAt = createdAt
        self.kind = kind
        self.role = role
        self.toolName = toolName
        self.status = status
        self.epoch = epoch
        self.sequence = sequence
        self.turnId = turnId
        self.payload = payload.map(CacheFieldPolicy.redactedForCache)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.hostID == rhs.hostID && equalUTF8(lhs.sessionId, rhs.sessionId) && equalUTF8(lhs.id, rhs.id)
            && lhs.createdAt == rhs.createdAt && lhs.sequence == rhs.sequence
            && equalUTF8(lhs.kind, rhs.kind) && equalUTF8(lhs.role, rhs.role)
            && equalUTF8(lhs.toolName, rhs.toolName) && equalUTF8(lhs.status, rhs.status)
            && equalUTF8(lhs.epoch, rhs.epoch) && equalUTF8(lhs.turnId, rhs.turnId)
            && equalUTF8(lhs.text, rhs.text) && lhs.payload == rhs.payload
    }

    /// Reuse the live message renderer without inventing text for empty messages.
    /// Cache metadata is sufficient for role styling and collapsed tool results.
    public var conversationItem: RACPItem {
        var fields = payload?.objectValue ?? [:]
        fields["id"] = .string(id)
        fields["text"] = .string(text)
        if let kind { fields["kind"] = .string(kind) }
        if let role { fields["role"] = .string(role) }
        if let toolName { fields["toolName"] = .string(toolName) }
        if let status { fields["status"] = .string(status) }
        if let turnId { fields["turnId"] = .string(turnId) }
        return RACPItem(id: id, payload: .object(fields))
    }

    /// Offline history still needs a readable row for tool/status items whose
    /// canonical payload has no text body.
    public var displayText: String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return text }
        if let toolName, !toolName.isEmpty { return "工具调用：\(toolName)" }
        if let kind, !kind.isEmpty { return "\(kind)（无文本内容）" }
        return "（无文本内容）"
    }
}

/// C-4 `sessions` 表。PI-adaptor 与会话 ID 组成复合键，避免两个 PI-adaptor 的同名会话互相覆盖。
public struct OfflineSessionCacheSession: Codable, Equatable, Sendable {
    public var hostID: UUID?
    public var id: String
    public var title: String?
    public var projectID: String?
    public var mode: String?
    public var permissionMode: String?
    public var modelID: String?
    public var providerID: String?
    public var epoch: String?
    public var sequence: Int?
    public var updatedAt: Date

    public init(
        hostID: UUID?,
        id: String,
        title: String?,
        projectID: String?,
        mode: String?,
        permissionMode: String?,
        modelID: String?,
        providerID: String?,
        epoch: String?,
        sequence: Int?,
        updatedAt: Date
    ) {
        self.hostID = hostID
        self.id = id
        self.title = title
        self.projectID = projectID
        self.mode = mode
        self.permissionMode = permissionMode
        self.modelID = modelID
        self.providerID = providerID
        self.epoch = epoch
        self.sequence = sequence
        self.updatedAt = updatedAt
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.hostID == rhs.hostID && equalUTF8(lhs.id, rhs.id)
            && lhs.updatedAt == rhs.updatedAt && lhs.sequence == rhs.sequence
            && equalUTF8(lhs.title, rhs.title) && equalUTF8(lhs.projectID, rhs.projectID)
            && equalUTF8(lhs.mode, rhs.mode) && equalUTF8(lhs.permissionMode, rhs.permissionMode)
            && equalUTF8(lhs.modelID, rhs.modelID) && equalUTF8(lhs.providerID, rhs.providerID)
            && equalUTF8(lhs.epoch, rhs.epoch)
    }
}

/// 离线缓存的纯策略：PI-adaptor 分区、去重、读取隔离与保留上限。
public enum OfflineSessionCachePolicy {
    /// 会话缓存键：PI-adaptor + 会话 ID。`nil` PI-adaptor 也不会退化成仅按会话 ID 跨 PI-adaptor 合并。
    public static func sessionKey(hostID: UUID?, sessionID: String) -> String {
        [
            lengthPrefixedField("host", hostID?.uuidString ?? "none"),
            lengthPrefixedField("session", sessionID),
        ].joined(separator: "|")
    }

    /// 条目缓存键：PI-adaptor + 会话 ID + 条目 ID。
    public static func itemKey(hostID: UUID?, sessionID: String, itemID: String) -> String {
        [
            sessionKey(hostID: hostID, sessionID: sessionID),
            lengthPrefixedField("item", itemID),
        ].joined(separator: "|")
    }

    /// 同一 PI-adaptor 的同一会话、同一消息只保留最新副本；不同 PI-adaptor 的同名 ID 仍是不同条目。
    public static func deduplicatedEntries(_ entries: [OfflineSessionCacheEntry]) -> [OfflineSessionCacheEntry] {
        var latestByKey: [String: OfflineSessionCacheEntry] = [:]
        for entry in entries {
            let key = itemKey(hostID: entry.hostID, sessionID: entry.sessionId, itemID: entry.id)
            if let existing = latestByKey[key], existing.createdAt > entry.createdAt {
                continue
            }
            latestByKey[key] = entry
        }
        return latestByKey.values.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            // Give legacy rows their own bucket so mixed comparisons are transitive.
            if $0.sequence != $1.sequence {
                switch ($0.sequence, $1.sequence) {
                case (nil, _): return true
                case (_, nil): return false
                case let (left?, right?): return left > right
                }
            }
            return itemKey(hostID: $0.hostID, sessionID: $0.sessionId, itemID: $0.id)
                < itemKey(hostID: $1.hostID, sessionID: $1.sessionId, itemID: $1.id)
        }
    }

    /// C-4 `sessions` 表按 PI-adaptor + 会话 ID 去重，保留最近写入的行。
    public static func deduplicatedSessions(
        _ sessions: [OfflineSessionCacheSession]
    ) -> [OfflineSessionCacheSession] {
        var latestByKey: [String: OfflineSessionCacheSession] = [:]
        for session in sessions {
            let key = sessionKey(hostID: session.hostID, sessionID: session.id)
            guard let existing = latestByKey[key] else {
                latestByKey[key] = session
                continue
            }
            if session.updatedAt >= existing.updatedAt {
                latestByKey[key] = session
            }
        }
        return latestByKey.values.sorted {
            sessionKey(hostID: $0.hostID, sessionID: $0.id)
                < sessionKey(hostID: $1.hostID, sessionID: $1.id)
        }
    }

    /// 当前 PI-adaptor 的指定会话条目（新→旧）。PI-adaptor 未确定时必须返回空，禁止跨 PI-adaptor 猜取。
    public static func cachedEntries(
        _ entries: [OfflineSessionCacheEntry],
        hostID: UUID?,
        sessionID: String
    ) -> [OfflineSessionCacheEntry] {
        guard let hostID else { return [] }
        return deduplicatedEntries(entries.filter {
            $0.hostID == hostID && equalUTF8($0.sessionId, sessionID)
        })
    }

    /// 当前 PI-adaptor 已缓存过的会话 ID（按最近条目时间新→旧）。PI-adaptor 未确定时返回空。
    public static func sessionIDs(
        _ entries: [OfflineSessionCacheEntry],
        hostID: UUID?
    ) -> [String] {
        return OfflineSessionCacheSnapshot(entries: entries).sessionIDs(hostID: hostID)
    }

    /// 合并写回时先按完整复合键去重，避免重复条目进入落盘文件。
    public static func merged(
        _ existing: [OfflineSessionCacheEntry],
        with incoming: [OfflineSessionCacheEntry]
    ) -> [OfflineSessionCacheEntry] {
        deduplicatedEntries(existing + incoming)
    }

    /// 同一会话只保留最新一份游标；PI-adaptor 是键的一部分。
    public static func deduplicatedCursors(
        _ cursors: [OfflineSessionCursor]
    ) -> [OfflineSessionCursor] {
        var latestByKey: [String: OfflineSessionCursor] = [:]
        for cursor in cursors {
            let key = sessionKey(hostID: cursor.hostID, sessionID: cursor.sessionId)
            guard let existing = latestByKey[key] else {
                latestByKey[key] = cursor
                continue
            }
            if cursor.updatedAt > existing.updatedAt
                || (cursor.updatedAt == existing.updatedAt && cursor.sequence >= existing.sequence) {
                latestByKey[key] = cursor
            }
        }
        return latestByKey.values.sorted {
            let lhsKey = sessionKey(hostID: $0.hostID, sessionID: $0.sessionId)
            let rhsKey = sessionKey(hostID: $1.hostID, sessionID: $1.sessionId)
            return lhsKey < rhsKey
        }
    }

    /// 审批卡按 PI-adaptor + 会话 + `approval.id` 去重，重复写入时保留最新状态与 revision。
    public static func deduplicatedApprovals(
        _ approvals: [OfflineSessionApproval]
    ) -> [OfflineSessionApproval] {
        var latestByKey: [String: OfflineSessionApproval] = [:]
        for approval in approvals {
            let key = approvalKey(
                hostID: approval.hostID,
                sessionID: approval.sessionId,
                approvalID: approval.id
            )
            guard let existing = latestByKey[key] else {
                latestByKey[key] = approval
                continue
            }
            if approval.revision != existing.revision {
                if let revision = approval.revision,
                   existing.revision.map({ revision > $0 }) ?? true {
                    latestByKey[key] = approval
                }
            } else if approval.createdAt >= existing.createdAt {
                latestByKey[key] = approval
            }
        }
        return latestByKey.values.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return approvalKey(hostID: $0.hostID, sessionID: $0.sessionId, approvalID: $0.id)
                < approvalKey(hostID: $1.hostID, sessionID: $1.sessionId, approvalID: $1.id)
        }
    }

    /// 每个 PI-adaptor + 会话只保留最新一份草稿。
    public static func deduplicatedDrafts(
        _ drafts: [OfflineSessionDraft]
    ) -> [OfflineSessionDraft] {
        var latestByKey: [String: OfflineSessionDraft] = [:]
        for draft in drafts {
            let key = sessionKey(hostID: draft.hostID, sessionID: draft.sessionId)
            guard let existing = latestByKey[key] else {
                latestByKey[key] = draft
                continue
            }
            if draft.updatedAt >= existing.updatedAt {
                latestByKey[key] = draft
            }
        }
        return latestByKey.values.sorted {
            sessionKey(hostID: $0.hostID, sessionID: $0.sessionId)
                < sessionKey(hostID: $1.hostID, sessionID: $1.sessionId)
        }
    }

    /// 对完整缓存快照执行统一裁剪：
    /// - 会话活动时间取自 items/cursors/approvals/drafts 的最新时间；
    /// - 最多保留 20 个 PI-adaptor + 会话；
    /// - 每个会话按设置上限（默认 200）保留最新完整轮次，轮次内 items 不拆分；
    /// - 游标与草稿每会话一份，审批卡去重后只保留未淘汰会话。
    public static func prunedSnapshot(
        _ snapshot: OfflineSessionCacheSnapshot,
        offlineCacheLimit: Int?
    ) -> OfflineSessionCacheSnapshot {
        let sessions = deduplicatedSessions(snapshot.sessions)
        let entries = projectingTurnIDs(deduplicatedEntries(snapshot.entries))
        let cursors = deduplicatedCursors(snapshot.cursors)
        let approvals = deduplicatedApprovals(snapshot.approvals)
        let drafts = deduplicatedDrafts(snapshot.drafts)

        var latestBySession: [String: Date] = [:]
        func record(_ hostID: UUID?, _ sessionID: String, _ date: Date) {
            let key = sessionKey(hostID: hostID, sessionID: sessionID)
            latestBySession[key] = max(latestBySession[key] ?? .distantPast, date)
        }
        for session in sessions {
            record(session.hostID, session.id, session.updatedAt)
        }
        for entry in entries {
            record(entry.hostID, entry.sessionId, entry.createdAt)
        }
        for cursor in cursors {
            record(cursor.hostID, cursor.sessionId, cursor.updatedAt)
        }
        for approval in approvals {
            record(approval.hostID, approval.sessionId, approval.createdAt)
        }
        for draft in drafts {
            record(draft.hostID, draft.sessionId, draft.updatedAt)
        }

        let sessionPlan = CacheRetention.pruneSessions(
            latestBySession.map { CacheSessionRecord(id: $0.key, createdAt: $0.value) }
        )
        let keptSessions = Set(sessionPlan.kept)
        func isKept(_ hostID: UUID?, _ sessionID: String) -> Bool {
            keptSessions.contains(sessionKey(hostID: hostID, sessionID: sessionID))
        }

        let keptEntries = entries.filter { isKept($0.hostID, $0.sessionId) }
        let itemRecords = keptEntries.map { entry in
            CacheItemRecord(
                id: itemKey(hostID: entry.hostID, sessionID: entry.sessionId, itemID: entry.id),
                sessionId: sessionKey(hostID: entry.hostID, sessionID: entry.sessionId),
                createdAt: entry.createdAt,
                turnId: entry.turnId
            )
        }
        let itemPlan = CacheRetention.pruneItems(
            itemRecords,
            offlineCacheLimit: offlineCacheLimit
        )
        let entryByKey = Dictionary(
            uniqueKeysWithValues: keptEntries.map { entry in
                (itemKey(hostID: entry.hostID, sessionID: entry.sessionId, itemID: entry.id), entry)
            }
        )

        return OfflineSessionCacheSnapshot(
            sessions: sessions.filter { isKept($0.hostID, $0.id) },
            entries: itemPlan.kept.compactMap { entryByKey[$0] },
            cursors: cursors.filter { isKept($0.hostID, $0.sessionId) },
            approvals: approvals.filter { isKept($0.hostID, $0.sessionId) },
            drafts: drafts.filter { isKept($0.hostID, $0.sessionId) }
        )
    }

    /// 按契约保留单会话最新 N 轮、最多 20 个 PI-adaptor+会话；重复条目先去重，避免以重复键建字典。
    public static func prunedEntries(
        _ entries: [OfflineSessionCacheEntry],
        offlineCacheLimit: Int?
    ) -> [OfflineSessionCacheEntry] {
        prunedSnapshot(
            OfflineSessionCacheSnapshot(entries: entries),
            offlineCacheLimit: offlineCacheLimit
        ).entries
    }

    /// Projects legacy nil-turn entries once per host+session. Reliable ordering uses
    /// the composite (createdAt, sequence) key; ambiguous subsets stay indivisible.
    private static func projectingTurnIDs(
        _ entries: [OfflineSessionCacheEntry]
    ) -> [OfflineSessionCacheEntry] {
        let legacyGroups = Dictionary(grouping: entries.filter { $0.turnId == nil }) {
            sessionKey(hostID: $0.hostID, sessionID: $0.sessionId)
        }
        var projectedKeys: [String: String] = [:]
        for legacyEntries in legacyGroups.values {
            let itemKeys = legacyEntries.map {
                itemKey(hostID: $0.hostID, sessionID: $0.sessionId, itemID: $0.id)
            }
            let hasCompleteUniqueOrder = legacyEntries.allSatisfy { $0.sequence != nil }
                && Set(legacyEntries.map {
                    LegacyOrderKey(createdAt: $0.createdAt, sequence: $0.sequence ?? 0)
                }).count == legacyEntries.count
            guard hasCompleteUniqueOrder else {
                let conservativeKey = "legacy:\(itemKeys.min() ?? "")"
                for key in itemKeys { projectedKeys[key] = conservativeKey }
                continue
            }

            let ordered = legacyEntries.sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return (lhs.sequence ?? 0) < (rhs.sequence ?? 0)
            }
            var keyer = ConversationTurnKeyer()
            for entry in ordered {
                projectedKeys[itemKey(hostID: entry.hostID, sessionID: entry.sessionId, itemID: entry.id)] =
                    keyer.key(itemID: entry.id, role: entry.role, turnID: nil)
            }
        }
        return entries.map { entry in
            guard entry.turnId == nil else { return entry }
            var projected = entry
            projected.turnId = projectedKeys[
                itemKey(hostID: entry.hostID, sessionID: entry.sessionId, itemID: entry.id)
            ]
            return projected
        }
    }

    private struct LegacyOrderKey: Hashable {
        let createdAt: Date
        let sequence: Int
    }

    private static func approvalKey(
        hostID: UUID?,
        sessionID: String,
        approvalID: String
    ) -> String {
        [
            sessionKey(hostID: hostID, sessionID: sessionID),
            lengthPrefixedField("approval", approvalID),
        ].joined(separator: "|")
    }

    private static func lengthPrefixedField(_ name: String, _ value: String) -> String {
        // These strings pass through retention policies keyed by Swift String.
        // Keep the existing ASCII format; a separate tag and ASCII encoding prevent
        // canonical-equivalence collisions even when distinct values have equal byte lengths.
        if value.utf8.allSatisfy({ $0 < 128 }) { return "\(name):\(value.utf8.count):\(value)" }
        return "\(name):base64:\(Data(value.utf8).base64EncodedString())"
    }
}
