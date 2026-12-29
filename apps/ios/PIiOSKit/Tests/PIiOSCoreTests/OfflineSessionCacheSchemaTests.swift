import XCTest

@testable import PIiOSCore

/// 契约 §6 C-4、AC-14.5、AC-15.1、AC-15.3。
final class OfflineSessionCacheSchemaTests: XCTestCase {
    private let hostA = UUID(uuidString: "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA")!
    private let hostB = UUID(uuidString: "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB")!
    private let clientA = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    func testDocumentRoundTripEnforcesRetentionScopeAndSafeReadOnlyApprovals() {
        XCTAssertNoThrow(try checkDocumentRoundTripPreservesItemsCursorApprovalsAndDraft())
        XCTAssertNoThrow(try checkLegacyEntriesOnlyFileDecodesAndUpgradesWithoutDataLoss())
        checkHostIsolationCoversEveryTable()
        checkCursorAndDraftDeduplicatePerHostAndSession()
        checkPruningAppliesTwentySessionsAndTwoHundredItemsAcrossSchema()
        checkCachedApprovalsAreReadOnlyAndFollowAuthoritativeRevisions()
        checkWriteLeasesRequireMatchingGenerationHostAndSessionBytes()
        checkDiskProjectionExcludesCredentialsAndRedactsApprovalPayloads()
    }

    private func checkDocumentRoundTripPreservesItemsCursorApprovalsAndDraft() throws {
        let snapshot = OfflineSessionCacheSnapshot(
            entries: [entry("itm_1", session: "ses_1", host: hostA, offset: 1, turnId: "turn:turn_1")],
            cursors: [
                OfflineSessionCursor(
                    hostID: hostA,
                    sessionId: "ses_1",
                    epoch: "ep_7f",
                    sequence: 314,
                    updatedAt: base.addingTimeInterval(2)
                ),
            ],
            approvals: [
                approval(
                    "ap_1",
                    session: "ses_1",
                    host: hostA,
                    offset: 3,
                    revision: 9,
                    status: "pending"
                ),
            ],
            drafts: [
                OfflineSessionDraft(
                    hostID: hostA,
                    sessionId: "ses_1",
                    text: "unsent",
                    idempotencyKey: "turn_stable",
                    updatedAt: base.addingTimeInterval(4)
                ),
            ]
        )
        let document = OfflineSessionCacheDocument(snapshot: snapshot)
        let data = try JSONEncoder().encode(document)
        let decoded = try JSONDecoder().decode(OfflineSessionCacheDocument.self, from: data)

        XCTAssertEqual(decoded.version, OfflineSessionCacheDocument.currentVersion)
        XCTAssertEqual(decoded.snapshot, snapshot)
        let cached = try XCTUnwrap(decoded.snapshot.cachedSession(hostID: hostA, sessionID: "ses_1"))
        XCTAssertEqual(cached.cursor?.sequence, 314)
        XCTAssertEqual(cached.approvals.first?.revision, 9)
        XCTAssertEqual(cached.draft?.idempotencyKey, "turn_stable")
    }

    private func checkLegacyEntriesOnlyFileDecodesAndUpgradesWithoutDataLoss() throws {
        struct LegacyDocument: Encodable {
            let version = 1
            let entries: [OfflineSessionCacheEntry]
        }
        let legacy = LegacyDocument(
            entries: [entry("itm_old", session: "ses_old", host: hostA, offset: 0, text: "old")]
        )
        let data = try JSONEncoder().encode(legacy)
        let decoded = try JSONDecoder().decode(OfflineSessionCacheDocument.self, from: data)

        XCTAssertEqual(decoded.version, OfflineSessionCacheDocument.currentVersion)
        XCTAssertEqual(decoded.entries, legacy.entries)
        XCTAssertEqual(decoded.cursors, [])
        XCTAssertEqual(decoded.approvals, [])
        XCTAssertEqual(decoded.drafts, [])

        let upgradedData = try JSONEncoder().encode(decoded)
        let upgraded = try JSONDecoder().decode(OfflineSessionCacheDocument.self, from: upgradedData)
        XCTAssertEqual(upgraded.entries, legacy.entries)
        XCTAssertEqual(upgraded.version, OfflineSessionCacheDocument.currentVersion)
    }

    private func checkHostIsolationCoversEveryTable() {
        let snapshot = OfflineSessionCacheSnapshot(
            entries: [
                entry("itm_1", session: "ses_1", host: hostA, offset: 0, text: "A"),
                entry("itm_1", session: "ses_1", host: hostB, offset: 1, text: "B"),
            ],
            cursors: [
                cursor("ses_1", host: hostA, sequence: 10),
                cursor("ses_1", host: hostB, sequence: 20),
            ],
            approvals: [
                approval("ap_1", session: "ses_1", host: hostA, offset: 1, revision: 1),
                approval("ap_1", session: "ses_1", host: hostB, offset: 2, revision: 2),
            ],
            drafts: [
                draft("ses_1", host: hostA, text: "draft A"),
                draft("ses_1", host: hostB, text: "draft B"),
            ]
        )

        for (host, label, sequence, revision) in [(hostA, "A", 10, 1), (hostB, "B", 20, 2)] {
            let cached = snapshot.cachedSession(hostID: host, sessionID: "ses_1")
            XCTAssertEqual(cached?.entries.map(\.text), [label], label)
            XCTAssertEqual(cached?.cursor?.sequence, sequence, label)
            XCTAssertEqual(cached?.approvals.first?.revision, revision, label)
            XCTAssertEqual(cached?.draft?.text, "draft \(label)", label)
        }
        XCTAssertNil(snapshot.cachedSession(hostID: nil, sessionID: "ses_1"))
    }

    private func checkCachedApprovalsAreReadOnlyAndFollowAuthoritativeRevisions() {
        let card = approval(
            "ap_1",
            session: "ses_1",
            host: hostA,
            offset: 0,
            revision: 17,
            status: "pending"
        )

        XCTAssertFalse(card.isActionable)
        XCTAssertEqual(card.revision, 17)
        XCTAssertEqual(card.status, "pending")
        XCTAssertTrue(card.offlineStatusText.contains("离线只读"))
        XCTAssertTrue(card.offlineStatusText.contains("可能已过期"))

        var snapshot = OfflineSessionCacheSnapshot(
            approvals: [
                approval("ap_old", session: "ses_1", host: hostA, offset: 0, revision: 1),
            ],
            drafts: [draft("ses_1", host: hostA, text: "keep me")]
        )
        XCTAssertEqual(snapshot.cachedSession(hostID: hostA, sessionID: "ses_1")?.approvals.count, 1)

        snapshot.removeSession(hostID: hostA, sessionID: "ses_1")
        XCTAssertEqual(snapshot.cachedSession(hostID: hostA, sessionID: "ses_1")?.approvals, [])
        XCTAssertEqual(
            snapshot.cachedSession(hostID: hostA, sessionID: "ses_1")?.draft?.text,
            "keep me",
            "权威快照替换审批与游标时不能误删用户草稿"
        )

        let newest = approval("ap", session: "ses_1", host: hostA, offset: 0, revision: 2)
        let older = approval("ap", session: "ses_1", host: hostA, offset: 1, revision: 1)
        var legacy = older
        legacy.revision = nil
        legacy.createdAt = older.createdAt.addingTimeInterval(1)
        for values in [[newest, older, legacy], [legacy, older, newest]] {
            let snapshot = OfflineSessionCacheSnapshot(approvals: values)
            XCTAssertEqual(snapshot.cachedSession(hostID: hostA, sessionID: "ses_1")?.approvals, [newest])
            XCTAssertEqual(OfflineSessionCachePolicy.prunedSnapshot(snapshot, offlineCacheLimit: nil).approvals, [newest])
        }
    }

    private func checkCursorAndDraftDeduplicatePerHostAndSession() {
        let cursors = OfflineSessionCachePolicy.deduplicatedCursors([
            cursor("ses_1", host: hostA, sequence: 1),
            cursor("ses_1", host: hostA, sequence: 2),
            cursor("ses_1", host: hostB, sequence: 3),
        ])
        XCTAssertEqual(cursors.count, 2)
        XCTAssertEqual(
            cursors.first { $0.hostID == hostA }?.sequence,
            2
        )

        let drafts = OfflineSessionCachePolicy.deduplicatedDrafts([
            draft("ses_1", host: hostA, text: "old", offset: 0),
            draft("ses_1", host: hostA, text: "new", offset: 1),
            draft("ses_1", host: hostB, text: "other", offset: 2),
        ])
        XCTAssertEqual(drafts.count, 2)
        XCTAssertEqual(
            drafts.first { $0.hostID == hostA }?.text,
            "new"
        )
    }

    private func checkPruningAppliesTwentySessionsAndTwoHundredItemsAcrossSchema() {
        var snapshot = OfflineSessionCacheSnapshot()
        for sessionIndex in 0..<25 {
            let sessionID = "ses_\(sessionIndex)"
            let start = sessionIndex * 1_000
            snapshot.drafts.append(draft(sessionID, host: hostA, text: "draft", offset: TimeInterval(start)))
            snapshot.cursors.append(cursor(sessionID, host: hostA, sequence: sessionIndex))
            for index in 0..<205 {
                snapshot.entries.append(entry(
                    "itm_\(index)", session: sessionID, host: hostA,
                    offset: TimeInterval(start + index), turnId: "turn:\(index)"
                ))
            }
        }

        let pruned = OfflineSessionCachePolicy.prunedSnapshot(
            snapshot,
            offlineCacheLimit: 200
        )
        XCTAssertEqual(pruned.entries.count, 20 * 200)
        XCTAssertEqual(pruned.drafts.count, 20)
        XCTAssertEqual(pruned.cursors.count, 20)
        XCTAssertFalse(pruned.drafts.contains { $0.sessionId == "ses_0" })
        XCTAssertFalse(pruned.drafts.contains { $0.sessionId == "ses_4" })
        XCTAssertTrue(pruned.drafts.contains { $0.sessionId == "ses_24" })
        XCTAssertFalse(pruned.entries.contains {
            $0.sessionId == "ses_24" && $0.id == "itm_0"
        })
    }

    private func checkWriteLeasesRequireMatchingGenerationHostAndSessionBytes() {
        let lease = OfflineSessionCacheWriteLease(
            clientID: clientA,
            connectionGeneration: 7,
            hostID: hostA,
            sessionID: "ses_1"
        )
        let cases: [(name: String, client: UUID, generation: Int, host: UUID, isCurrent: Bool)] = [
            ("matching", clientA, 7, hostA, true),
            ("other client", UUID(), 7, hostA, false),
            ("new generation", clientA, 8, hostA, false),
            ("other Host", clientA, 7, hostB, false),
        ]
        for entry in cases {
            XCTAssertEqual(lease.isCurrent(clientID: entry.client, connectionGeneration: entry.generation,
                                           hostID: entry.host, sessionID: "ses_1"), entry.isCurrent, entry.name)
            XCTAssertEqual(lease.isCurrentHost(clientID: entry.client, connectionGeneration: entry.generation,
                                               hostID: entry.host), entry.isCurrent, entry.name)
        }
        XCTAssertFalse(lease.isCurrent(clientID: clientA, connectionGeneration: 7, hostID: hostA, sessionID: "ses_2"),
                       "会话变更阻止提交会话快照，但仍允许原 Host 的草稿提交")

        let first = OfflineSessionCacheWriteLease(
            clientID: clientA, connectionGeneration: 7, hostID: hostA, sessionID: "e\u{0301}"
        )
        let second = OfflineSessionCacheWriteLease(
            clientID: clientA, connectionGeneration: 7, hostID: hostA, sessionID: "\u{00E9}"
        )
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(first.isCurrent(clientID: clientA, connectionGeneration: 7, hostID: hostA, sessionID: second.sessionID))
        XCTAssertTrue(first.isCurrentHost(clientID: clientA, connectionGeneration: 7, hostID: hostA))
    }

    private func checkDiskProjectionExcludesCredentialsAndRedactsApprovalPayloads() {
        XCTAssertEqual(
            CacheFieldPolicy.violations(inFields: OfflineSessionCacheSchema.allColumns),
            []
        )
        XCTAssertEqual(
            OfflineSessionCacheSchema.draftColumns.filter { $0 == "idempotency_key" }.count,
            1,
            "幂等键可以缓存；API Key/设备令牌/配对令牌不可以"
        )

        let payload = JSONValue.object([
            "id": .string("apr_1"),
            "summary": .string("safe summary"),
            "secretValue": .string("must-not-persist"),
            "nested": .object([
                "authorization": .string("Bearer must-not-persist"),
                "toolName": .string("read_file"),
            ]),
            "array": .array([
                .object(["apiKey": .string("must-not-persist")]),
                .string("visible"),
            ]),
        ])

        let redacted = CacheFieldPolicy.redactedForCache(payload)
        XCTAssertEqual(redacted.value(at: ["id"])?.stringValue, "apr_1")
        XCTAssertEqual(redacted.value(at: ["summary"])?.stringValue, "safe summary")
        XCTAssertEqual(redacted.value(at: ["nested", "toolName"])?.stringValue, "read_file")
        XCTAssertEqual(redacted.value(at: ["secretValue"])?.stringValue, "[redacted]")
        XCTAssertEqual(redacted.value(at: ["nested", "authorization"])?.stringValue, "[redacted]")
        XCTAssertEqual(
            redacted.value(at: ["array"])?.arrayValue?[0].value(at: ["apiKey"])?.stringValue,
            "[redacted]"
        )
        XCTAssertFalse(String(describing: redacted).contains("must-not-persist"))
    }

    private func entry(
        _ id: String,
        session: String,
        host: UUID?,
        offset: TimeInterval,
        text: String = "text",
        turnId: String? = nil
    ) -> OfflineSessionCacheEntry {
        OfflineSessionCacheEntry(
            id: id,
            sessionId: session,
            hostID: host,
            text: text,
            createdAt: base.addingTimeInterval(offset),
            turnId: turnId
        )
    }

    private func cursor(
        _ session: String,
        host: UUID?,
        sequence: Int
    ) -> OfflineSessionCursor {
        OfflineSessionCursor(
            hostID: host,
            sessionId: session,
            epoch: "ep_1",
            sequence: sequence,
            updatedAt: base.addingTimeInterval(TimeInterval(sequence))
        )
    }

    private func draft(
        _ session: String,
        host: UUID?,
        text: String,
        offset: TimeInterval = 0
    ) -> OfflineSessionDraft {
        OfflineSessionDraft(
            hostID: host,
            sessionId: session,
            text: text,
            idempotencyKey: "turn_\(session)",
            updatedAt: base.addingTimeInterval(offset)
        )
    }

    private func approval(
        _ id: String,
        session: String,
        host: UUID?,
        offset: TimeInterval,
        revision: Int,
        status: String = "pending"
    ) -> OfflineSessionApproval {
        OfflineSessionApproval(
            id: id,
            sessionId: session,
            hostID: host,
            payload: .object([
                "id": .string(id),
                "kind": .string("tool"),
                "toolName": .string("Bash"),
                "revision": .number(Double(revision)),
                "status": .string(status),
            ]),
            revision: revision,
            status: status,
            decision: nil,
            createdAt: base.addingTimeInterval(offset)
        )
    }
}
