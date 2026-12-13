import XCTest

@testable import PIiOSCore

/// 契约 §6；spec AC-15.1 / AC-15.3。
final class CacheRetentionTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    // MARK: - 保留上限（AC-15.1）

    func testAC15_1_itemAndSessionLimitsRetainNewestWithinEachScope() {
        checkAC15_1_retentionLimitsMatchContract()
        checkAC15_1_keepsNewestItemsRegardlessOfInputOrder()
        checkAC15_1_prunesEachSessionIndependently()
        checkAC15_1_keepsAtMostTwentySessionsEvictingOldest()
        checkAC15_1_pruneCombinesSessionAndItemLimits()
        checkFix18_settingsLimitDrivesItemPruning()
    }

    private func checkAC15_1_retentionLimitsMatchContract() {
        XCTAssertEqual(CacheRetention.maxTurnsPerSession, 200)
        XCTAssertEqual(CacheRetention.defaultTurnsPerSession, 200)
        XCTAssertEqual(CacheRetention.turnsPerSessionLimit(offlineCacheLimit: 1000), 1000)
        XCTAssertEqual(CacheRetention.maxItemsPerSession, CacheRetention.maxTurnsPerSession)
        XCTAssertEqual(CacheRetention.defaultItemsPerSession, CacheRetention.defaultTurnsPerSession)
        XCTAssertEqual(CacheRetention.maxSessions, 20)
    }

    private func checkAC15_1_keepsNewestItemsRegardlessOfInputOrder() {
        let counts = [(250, 50), (205, 5), (10, 0)]
        for (count, evictedCount) in counts {
            let items = (0..<count).map { index in
                CacheItemRecord(id: "itm_\(index)", sessionId: "ses_1", createdAt: base.addingTimeInterval(Double(index)))
            }
            var input = items
            // 非单调输入保证首尾方向不足以推断时间顺序。
            if count == 205 { input.swapAt(0, count - 1) }
            let plan = CacheRetention.pruneItems(input)
            let label = "\(count) items"
            XCTAssertEqual(plan.kept.count, count - evictedCount, label)
            XCTAssertEqual(plan.evicted.count, evictedCount, label)
            XCTAssertEqual(Set(plan.evicted), Set(items.prefix(evictedCount).map(\.id)), label)
            XCTAssertEqual(Set(plan.kept), Set(items.dropFirst(evictedCount).map(\.id)), label)
        }
    }

    private func checkAC15_1_prunesEachSessionIndependently() {
        let sessionOne = (0..<250).map { index in
            CacheItemRecord(id: "a_\(index)", sessionId: "ses_a", createdAt: base.addingTimeInterval(Double(index)))
        }
        let sessionTwo = (0..<10).map { index in
            CacheItemRecord(id: "b_\(index)", sessionId: "ses_b", createdAt: base.addingTimeInterval(Double(index)))
        }
        let plan = CacheRetention.pruneItems(sessionOne + sessionTwo)
        XCTAssertEqual(plan.kept.count, 200 + 10)
        XCTAssertEqual(plan.evicted.count, 50)
        XCTAssertTrue(plan.kept.contains("b_9"), "会话 b 未超限，不应被淘汰")
    }

    private func checkAC15_1_keepsAtMostTwentySessionsEvictingOldest() {
        let sessions = (0..<25).map { index in
            CacheSessionRecord(id: "ses_\(index)", createdAt: base.addingTimeInterval(Double(index)))
        }
        let plan = CacheRetention.pruneSessions(sessions)

        XCTAssertEqual(plan.kept.count, 20)
        XCTAssertEqual(plan.evicted.count, 5)
        XCTAssertEqual(Set(plan.evicted), Set((0..<5).map { "ses_\($0)" }), "按 created_at 淘汰最旧的 5 个会话")
        XCTAssertTrue(plan.kept.contains("ses_24"))
        XCTAssertFalse(plan.kept.contains("ses_0"))

        XCTAssertEqual(CacheRetention.pruneSessions([CacheSessionRecord(id: "ses_1", createdAt: base)]).evicted, [])
    }

    private func checkAC15_1_pruneCombinesSessionAndItemLimits() {
        let sessions = (0..<22).map { index in
            CacheSessionRecord(id: "ses_\(index)", createdAt: base.addingTimeInterval(Double(index)))
        }
        var items: [CacheItemRecord] = []
        for sessionIndex in 0..<22 {
            for itemIndex in 0..<205 {
                items.append(
                    CacheItemRecord(
                        id: "ses\(sessionIndex)_itm\(itemIndex)",
                        sessionId: "ses_\(sessionIndex)",
                        createdAt: base.addingTimeInterval(Double(itemIndex))
                    )
                )
            }
        }
        let plan = CacheRetention.prune(sessions: sessions, items: items)

        XCTAssertEqual(plan.sessions.evicted.count, 2)
        // 被淘汰会话里的记录整体出清：2 * 205
        XCTAssertEqual(plan.items.evicted.count, 2 * 205 + 20 * 5)
        XCTAssertEqual(plan.items.kept.count, 20 * 200)
        XCTAssertFalse(plan.items.kept.contains { $0.hasPrefix("ses0_") }, "被淘汰会话的记录不得保留")
        XCTAssertTrue(plan.items.kept.allSatisfy { $0.contains("_itm") })
    }

    // MARK: - 设置里的上限（审查 fix 18）

    private func checkFix18_settingsLimitDrivesItemPruning() {
        // 默认仍是 200（契约 §6）。
        XCTAssertEqual(CacheRetention.defaultItemsPerSession, 200)
        XCTAssertEqual(CacheRetention.itemsPerSessionLimit(offlineCacheLimit: nil), 200)
        XCTAssertEqual(CacheRetention.itemsPerSessionLimit(offlineCacheLimit: 0), 200)
        XCTAssertEqual(CacheRetention.itemsPerSessionLimit(offlineCacheLimit: 1000), 1000)

        let items = (0..<1_200).map { index in
            CacheItemRecord(id: "itm_\(index)", sessionId: "ses_1", createdAt: base.addingTimeInterval(Double(index)))
        }

        // 设置里选 1000 就必须保留 1000 条，而不是仍按 200 淘汰。
        let wide = CacheRetention.pruneItems(items, offlineCacheLimit: 1000)
        XCTAssertEqual(wide.kept.count, 1_000)
        XCTAssertEqual(wide.evicted.count, 200)
        XCTAssertEqual(Set(wide.evicted), Set((0..<200).map { "itm_\($0)" }))

        // 不给设置值时保持默认 200。
        XCTAssertEqual(CacheRetention.pruneItems(items, offlineCacheLimit: nil).kept.count, 200)
        XCTAssertEqual(CacheRetention.pruneItems(items).kept.count, 200)

        // `prune` 也要把设置值传下去。
        let sessions = [CacheSessionRecord(id: "ses_1", createdAt: base)]
        XCTAssertEqual(CacheRetention.prune(sessions: sessions, items: items, offlineCacheLimit: 1000).items.kept.count, 1_000)
        XCTAssertEqual(CacheRetention.prune(sessions: sessions, items: items).items.kept.count, 200)
    }

    // MARK: - 完整轮次裁剪

    func testTurnRetentionPreservesGroupsOrderingAndSessionIsolation() {
        let items = [
            CacheItemRecord(id: "old-user", sessionId: "ses_1", createdAt: base, turnId: "turn:old"),
            CacheItemRecord(id: "old-reply", sessionId: "ses_1", createdAt: base.addingTimeInterval(1), turnId: "turn:old"),
            CacheItemRecord(id: "middle-user", sessionId: "ses_1", createdAt: base.addingTimeInterval(2), turnId: "turn:middle"),
            CacheItemRecord(id: "middle-tool", sessionId: "ses_1", createdAt: base.addingTimeInterval(3), turnId: "turn:middle"),
            CacheItemRecord(id: "middle-reply", sessionId: "ses_1", createdAt: base.addingTimeInterval(4), turnId: "turn:middle"),
            CacheItemRecord(id: "active-user", sessionId: "ses_1", createdAt: base.addingTimeInterval(5), turnId: "turn:active"),
            CacheItemRecord(id: "active-delta", sessionId: "ses_1", createdAt: base.addingTimeInterval(6), turnId: "turn:active"),
        ]

        let plan = CacheRetention.pruneItems(items, limit: 2)

        XCTAssertEqual(Set(plan.kept), Set(items.dropFirst(2).map(\.id)))
        XCTAssertEqual(Set(plan.evicted), ["old-user", "old-reply"])
        XCTAssertEqual(plan.kept.filter { $0.hasPrefix("active-") }.count, 2, "活动轮同样按一整组保留")

        do {
            let items = [
                CacheItemRecord(id: "a-first", sessionId: "ses_1", createdAt: base, turnId: "turn:a"),
                CacheItemRecord(id: "a-last", sessionId: "ses_1", createdAt: base.addingTimeInterval(100), turnId: "turn:a"),
                CacheItemRecord(id: "b-only", sessionId: "ses_1", createdAt: base.addingTimeInterval(50), turnId: "turn:b"),
            ]
            let latestWins = CacheRetention.pruneItems(items, limit: 1)
            XCTAssertEqual(Set(latestWins.kept), ["a-first", "a-last"])
            XCTAssertEqual(latestWins.evicted, ["b-only"])

            let tied = [
                CacheItemRecord(id: "b", sessionId: "ses_1", createdAt: base, turnId: "turn:b"),
                CacheItemRecord(id: "a", sessionId: "ses_1", createdAt: base, turnId: "turn:aaaaaa"),
            ]
            XCTAssertEqual(CacheRetention.pruneItems(tied, limit: 1).kept, ["a"])

            let composed = CacheItemRecord(id: "old", sessionId: "ses_1", createdAt: base, turnId: "\u{00e9}")
            let decomposed = CacheItemRecord(id: "new", sessionId: "ses_1", createdAt: base.addingTimeInterval(1), turnId: "e\u{0301}")
            XCTAssertEqual(CacheRetention.pruneItems([composed, decomposed], limit: 1), .init(kept: ["new"], evicted: ["old"]))
        }

        do {
            let items = [
                CacheItemRecord(id: "a-old", sessionId: "ses_a", createdAt: base, turnId: "turn:old"),
                CacheItemRecord(id: "a-new-user", sessionId: "ses_a", createdAt: base.addingTimeInterval(1), turnId: "turn:new"),
                CacheItemRecord(id: "a-new-reply", sessionId: "ses_a", createdAt: base.addingTimeInterval(2), turnId: "turn:new"),
                CacheItemRecord(id: "b-only", sessionId: "ses_b", createdAt: base, turnId: "turn:only"),
                CacheItemRecord(id: "legacy-1", sessionId: "ses_legacy", createdAt: base),
                CacheItemRecord(id: "legacy-2", sessionId: "ses_legacy", createdAt: base.addingTimeInterval(1)),
            ]
            let plan = CacheRetention.pruneItems(items, limit: 1)
            XCTAssertEqual(Set(plan.kept), ["a-new-user", "a-new-reply", "b-only", "legacy-2"])
            XCTAssertEqual(Set(plan.evicted), ["a-old", "legacy-1"], "纯函数 nil-turn 必须保持一项一个兼容单元")
        }
    }

    // MARK: - 缓存不得含密钥（AC-15.3）

    func testAC15_3_schemaGuardRejectsSecretColumns() {
        checkAC15_3_cacheSchemaContainsNoSecretFields()
        checkAC15_3_secretFieldNamesAreDetected()
        checkAC15_3_assertCleanRejectsSecretColumns()
    }

    private func checkAC15_3_cacheSchemaContainsNoSecretFields() {
        XCTAssertEqual(CacheFieldPolicy.schemaViolations, [], "契约 §6 的列名里不得出现密钥类字段")
        for kind in CacheRecordKind.allCases {
            XCTAssertEqual(CacheFieldPolicy.violations(inFields: kind.columns), [], "\(kind.rawValue) 表列名应干净")
        }
    }

    private func checkAC15_3_secretFieldNamesAreDetected() {
        let forbidden = ["secretValue", "apiKey", "api_key", "deviceToken", "pairing_token", "Authorization", "x-api-key"]
        for field in forbidden {
            XCTAssertFalse(
                CacheFieldPolicy.violations(inFields: [field]).isEmpty,
                "应识别出密钥类字段：\(field)"
            )
        }
        XCTAssertTrue(CacheFieldPolicy.violations(inFields: ["idempotency_key"]).isEmpty, "普通字段不应被误判")
        XCTAssertEqual(CacheFieldPolicy.violations(inFields: CacheRecordKind.allColumns), [])
    }

    private func checkAC15_3_assertCleanRejectsSecretColumns() {
        XCTAssertNoThrow(try CacheFieldPolicy.assertClean(CacheRecordKind.allColumns, context: "contract §6"))
        XCTAssertThrowsError(try CacheFieldPolicy.assertClean(["id", "secretValue"], context: "自定义表")) { error in
            guard case let CacheFieldPolicyError.forbiddenFields(context, fields) = error else {
                return XCTFail("错误类型不对：\(error)")
            }
            XCTAssertEqual(context, "自定义表")
            XCTAssertEqual(fields, ["secretValue"])
        }
        XCTAssertTrue(CacheFieldPolicy.rule.contains("禁止"))
    }
}
