import XCTest

@testable import PIiOSCore

/// 契约 §3.2 / §6；spec AC-14.1 / AC-14.2 / AC-14.5 / AC-14.6。
final class SessionViewModelTests: XCTestCase {
    func testSnapshotReplacementResetsOnlyInvalidOrSwitchedSessionState() {
        checkSnapshotRebuildClearsExpiredCursorWithoutDroppingCurrentView()
        checkAC14_2_snapshotReplacesWholeViewAndDropsDraft()
        checkAC14_2_epochChangeRequiresSnapshotRebuild()
        checkSessionSwitchResetDropsPriorApprovalsCursorAndDraft()
        checkFix4_staleEpochReplayDoesNotForceRebuildOrDropDraft()
    }

    private func checkSnapshotRebuildClearsExpiredCursorWithoutDroppingCurrentView() {
        let model = SessionViewModel()
        let item = RACPItem(
            id: "item-1",
            payload: .object(["text": .string("keep me")])
        )
        _ = model.applyEvents([
            RACPEvent(sequence: 7, epoch: "epoch-1", item: item),
        ])
        XCTAssertEqual(model.items.count, 1)

        model.discardCursorForSnapshotRebuild()

        XCTAssertNil(model.cursor)
        XCTAssertEqual(model.items.count, 1)
        XCTAssertEqual(model.items.first?.id, "item-1")
    }

    func testAC14_4_actionIdentityFollowsDraftTextAndRebuiltCardRevision() {
        let model = SessionViewModel()
        model.beginDraft(idempotencyKey: "draft-fixture", text: "fixture")
        model.updateDraft(text: "fixture")
        XCTAssertEqual(model.draft?.idempotencyKey, "draft-fixture")
        model.updateDraft(text: "edited fixture")
        let editedKey = model.draft?.idempotencyKey
        XCTAssertNotEqual(editedKey, "draft-fixture")
        model.updateDraft(text: "edited fixture")
        XCTAssertEqual(model.draft?.idempotencyKey, editedKey)

        model.beginDraft(idempotencyKey: "utf8-fixture", text: "e\u{0301}")
        model.updateDraft(text: "\u{00e9}")
        XCTAssertNotEqual(model.draft?.idempotencyKey, "utf8-fixture")

        do {
            let model = SessionViewModel()
            for revision in [2, 9] {
                model.applySnapshot(
                    RACPSnapshot(
                        cursor: RACPCursor(epoch: "fixture", sequence: revision), revision: 1000,
                        pendingApprovals: [approval("approval", revision: revision)]
                    ), replayComplete: false
                )
                XCTAssertEqual(model.expectedRevisionForApproval(id: "approval"), revision)
            }
            model.applySnapshot(RACPSnapshot(cursor: RACPCursor(epoch: "fixture", sequence: 20), revision: 2000), replayComplete: true)
            XCTAssertNil(model.expectedRevisionForApproval(id: "approval"))
        }
    }

    // MARK: - 去重与游标（AC-14.1）

    func testAC14_1_reducerDeduplicatesIDsAndSequencesWithoutAssumingContiguity() {
        let viewModel = SessionViewModel()
        viewModel.applySnapshot(
            RACPSnapshot(cursor: RACPCursor(epoch: "ep_7f", sequence: 314), revision: 22, items: [item("itm_1", text: "a"), item("itm_2", text: "b")]),
            replayComplete: true
        )

        // 同一 id 的更新与新增混在一批里；同 id 不得产生重复行。
        let outcome = viewModel.applyEvents([
            RACPEvent(sequence: 315, epoch: "ep_7f", item: item("itm_1", text: "a-updated")),
            RACPEvent(sequence: 316, epoch: "ep_7f", item: item("itm_3", text: "c")),
            RACPEvent(sequence: 317, epoch: "ep_7f", item: item("itm_1", text: "a-updated")),
        ])

        XCTAssertEqual(viewModel.items.map(\.id), ["itm_1", "itm_2", "itm_3"])
        XCTAssertEqual(viewModel.item(id: "itm_1")?.text, "a-updated")
        XCTAssertEqual(viewModel.items.count, 3, "不得按追加顺序合并出重复条目")
        if case let .applied(appended, updated, ignored) = outcome {
            XCTAssertEqual(appended, 1)
            XCTAssertEqual(updated, 1)
            XCTAssertEqual(ignored, 1)
        } else {
            XCTFail("应正常应用事件：\(outcome)")
        }
        XCTAssertEqual(viewModel.cursor, RACPCursor(epoch: "ep_7f", sequence: 317))

        do {
            let viewModel = SessionViewModel()
            viewModel.applySnapshot(
                RACPSnapshot(cursor: RACPCursor(epoch: "ep_7f", sequence: 314), revision: 1),
                replayComplete: true
            )

            let duplicate = viewModel.applyEvents([RACPEvent(sequence: 314, epoch: "ep_7f", item: item("itm_old", text: "dup"))])
            XCTAssertEqual(duplicate, .applied(appended: 0, updated: 0, ignored: 1))
            XCTAssertEqual(viewModel.items, [])
            XCTAssertEqual(viewModel.cursor?.sequence, 314)

            viewModel.applyEvents([RACPEvent(sequence: 315, epoch: "ep_7f", item: item("itm_1", text: "x"))])
            let expired = viewModel.applyEvents([RACPEvent(sequence: 300, epoch: "ep_7f", item: item("itm_2", text: "stale"))])
            XCTAssertEqual(expired, .applied(appended: 0, updated: 0, ignored: 1))
            XCTAssertEqual(viewModel.items.map(\.id), ["itm_1"])
            XCTAssertEqual(viewModel.cursor?.sequence, 315)
        }

        do {
            // `sequence` 是全局持久游标（契约 §3.2）：本会话订阅只会收到本会话事件，
            // 其它会话/主机事件的序号会穿插进来。因此「本会话序号跳号」是常态，
            // 不得据此触发重建；真正的缺口由服务端 CURSOR_EXPIRED 告知。
            let viewModel = SessionViewModel()
            viewModel.applySnapshot(
                RACPSnapshot(
                    cursor: RACPCursor(epoch: "ep_7f", sequence: 100),
                    revision: 1,
                    items: [item("itm_0", text: "baseline")]
                ),
                replayComplete: true
            )

            let outcome = viewModel.applyEvents([
                RACPEvent(sequence: 101, epoch: "ep_7f", item: item("itm_1", text: "first")),
                RACPEvent(sequence: 103, epoch: "ep_7f", item: item("itm_3", text: "gap")),
            ])

            XCTAssertEqual(outcome, .applied(appended: 2, updated: 0, ignored: 0))
            XCTAssertEqual(viewModel.items.map(\.id), ["itm_0", "itm_1", "itm_3"])
            XCTAssertEqual(viewModel.cursor?.sequence, 103, "跳号事件仍按顺序推进游标")
        }
    }

    func testAC14_1_wireItemsAndEventsProjectCanonicalContentAndNativeReference() {
        XCTAssertNoThrow(try checkAssistantCompletionKeepsTheNativeCopyReference())
        XCTAssertNoThrow(try checkAC14_1_decodesEventFrameAndItemPayloadVerbatim())
        checkAC14_1_itemAccessorsAreOptionalForUnknownPayloads()
        checkHostItemSummaryProjectsCanonicalMessageContent()
        XCTAssertNoThrow(try checkHostMessageEventAndDeltaProjectToSameCanonicalRow())
    }

    private func checkAssistantCompletionKeepsTheNativeCopyReference() throws {
        let model = SessionViewModel()
        let frames = [
            #"{"kind":"item.delta","epoch":"fixture","sequence":1,"payload":{"itemId":"stream","itemType":"message","delta":"streamed text"}}"#,
            #"{"kind":"item.completed","epoch":"fixture","sequence":2,"payload":{"item":{"id":"stream","itemType":"message","role":"assistant","text":"preview","historyItemId":"native","textByteLength":300000}}}"#,
        ]
        model.applyEvents(try frames.map { try JSONDecoder().decode(RACPEvent.self, from: Data($0.utf8)) })

        XCTAssertEqual(model.items.map(\.id), ["stream"])
        let item = try XCTUnwrap(model.item(id: "stream"))
        XCTAssertEqual(item.text, "preview")
        XCTAssertEqual(item.historyItemID, "native")
        XCTAssertEqual(item.historyTextByteLength, 300_000)
    }

    private func checkAC14_1_decodesEventFrameAndItemPayloadVerbatim() throws {
        let json = """
        {"sequence":315,"epoch":"ep_7f","type":"item.updated","item":{
          "id":"itm_1","kind":"message","role":"assistant","text":"hi","toolName":"shell","status":"ok","extra":{"n":1}
        }}
        """
        let event = try JSONDecoder().decode(RACPEvent.self, from: Data(json.utf8))
        XCTAssertEqual(event.sequence, 315)
        XCTAssertEqual(event.epoch, "ep_7f")
        XCTAssertEqual(event.item?.id, "itm_1")
        XCTAssertEqual(event.item?.kind, "message")
        XCTAssertEqual(event.item?.role, "assistant")
        XCTAssertEqual(event.item?.text, "hi")
        XCTAssertEqual(event.item?.toolName, "shell")
        XCTAssertEqual(event.item?.status, "ok")
        // 未冻结字段原样保留
        XCTAssertEqual(event.item?.payload.value(at: ["extra", "n"])?.intValue, 1)
        XCTAssertEqual(event.payload.value(at: ["type"])?.stringValue, "item.updated")

        // 重新编码后保持同一形状
        let reencoded = try JSONEncoder().encode(event)
        let roundTrip = try JSONDecoder().decode(JSONValue.self, from: reencoded)
        XCTAssertEqual(roundTrip.value(at: ["item", "id"])?.stringValue, "itm_1")
        XCTAssertEqual(roundTrip.value(at: ["item", "extra", "n"])?.intValue, 1)
    }

    private func checkAC14_1_itemAccessorsAreOptionalForUnknownPayloads() {
        let bare = RACPItem(id: "itm_bare", payload: .object(["id": .string("itm_bare")]))
        XCTAssertNil(bare.kind)
        XCTAssertNil(bare.role)
        XCTAssertNil(bare.text)
        XCTAssertNil(bare.toolName)
        XCTAssertNil(bare.status)
    }

    private func checkHostItemSummaryProjectsCanonicalMessageContent() {
        let item = RACPItem(
            id: "msg_1",
            payload: .object([
                "id": .string("msg_1"),
                "turnId": .string("turn_1"),
                "itemType": .string("message"),
                "status": .string("completed"),
                "content": .object([
                    "id": .string("msg_1"),
                    "role": .string("assistant"),
                    "content": .string("真实 pi-host 回复"),
                    "status": .string("complete"),
                ]),
            ])
        )

        XCTAssertEqual(item.kind, "message")
        XCTAssertEqual(item.role, "assistant")
        XCTAssertEqual(item.text, "真实 pi-host 回复")
        XCTAssertEqual(item.status, "complete")
        XCTAssertEqual(item.turnId, "turn_1")
    }

    private func checkHostMessageEventAndDeltaProjectToSameCanonicalRow() throws {
        let start = try JSONDecoder().decode(
            RACPEvent.self,
            from: Data(
                #"{"sequence":1,"epoch":"ep","kind":"item.started","turnId":"turn_1","payload":{"itemType":"message","itemId":"msg_1","event":{"type":"message_start","message":{"id":"msg_1","role":"assistant","content":"","status":"streaming","createdAt":"2026-10-30T00:00:00Z"}}}}"#.utf8
            )
        )
        XCTAssertEqual(start.item?.role, "assistant")

        let model = SessionViewModel()
        model.applySnapshot(
            RACPSnapshot(cursor: RACPCursor(epoch: "ep", sequence: 0), revision: 0),
            replayComplete: true
        )
        model.applyEvents([start])
        let delta = try JSONDecoder().decode(
            RACPEvent.self,
            from: Data(
                #"{"afterSequence":1,"epoch":"ep","kind":"item.delta","turnId":"turn_1","payload":{"itemType":"message","itemId":"msg_1","event":{"type":"message_update","message":{"id":"msg_1","role":"assistant","content":"","status":"streaming","createdAt":"2026-10-30T00:00:00Z"},"deltaText":"真实回复"}}}"#.utf8
            )
        )
        XCTAssertEqual(delta.item?.id, "msg_1")

        // Actually apply the delta and assert it lands on the same canonical row
        // with the accumulated text; merely decoding the frame proved nothing.
        _ = model.applyEvents([delta])
        XCTAssertEqual(model.items.count, 1)
        let updated = try XCTUnwrap(model.items.first)
        XCTAssertEqual(updated.id, "msg_1")
        XCTAssertEqual(updated.text, "真实回复")
    }

    // MARK: - 快照整体替换（AC-14.2）

    private func checkAC14_2_snapshotReplacesWholeViewAndDropsDraft() {
        let viewModel = SessionViewModel()
        viewModel.applySnapshot(
            RACPSnapshot(
                cursor: RACPCursor(epoch: "ep_7f", sequence: 314),
                revision: 22,
                items: [item("itm_1", text: "a"), item("itm_2", text: "b"), item("itm_3", text: "c")],
                activeItems: [item("itm_3", text: "c")],
                hasMoreHistory: true
            ),
            replayComplete: true
        )
        viewModel.beginDraft(idempotencyKey: "idem_1", text: "半截输入")
        viewModel.updateDraft(text: "半截输入，正在流式")

        let outcome = viewModel.applySnapshot(
            RACPSnapshot(
                cursor: RACPCursor(epoch: "ep_80", sequence: 1),
                revision: 23,
                items: [item("itm_9", text: "rebuild")],
                hasMoreHistory: false
            ),
            replayComplete: false
        )

        XCTAssertEqual(viewModel.items.map(\.id), ["itm_9"], "必须整体替换，不做合并")
        XCTAssertEqual(viewModel.activeItems, [])
        XCTAssertFalse(viewModel.hasMoreHistory)
        XCTAssertEqual(viewModel.revision, 23)
        XCTAssertEqual(viewModel.cursor, RACPCursor(epoch: "ep_80", sequence: 1))
        XCTAssertNil(viewModel.draft, "快照重建必须丢弃未完成草稿")
        XCTAssertTrue(outcome.discardedDraft)
        XCTAssertFalse(viewModel.lastReplayComplete)
        // 旧 item 不能残留
        XCTAssertNil(viewModel.item(id: "itm_1"))
    }

    private func checkAC14_2_epochChangeRequiresSnapshotRebuild() {
        let viewModel = SessionViewModel()
        viewModel.applySnapshot(
            RACPSnapshot(cursor: RACPCursor(epoch: "ep_7f", sequence: 314), revision: 22, items: [item("itm_1", text: "a")]),
            replayComplete: true
        )

        let outcome = viewModel.applyEvents([RACPEvent(sequence: 1, epoch: "ep_9a", item: item("itm_2", text: "b"))])
        XCTAssertEqual(outcome, .requiresSnapshotRebuild(.epochChanged(from: "ep_7f", to: "ep_9a")))
        XCTAssertTrue(outcome.needsRebuild)
        XCTAssertEqual(viewModel.items.map(\.id), ["itm_1"], "epoch 变化时不得就地应用事件")
        XCTAssertEqual(viewModel.cursor?.epoch, "ep_7f", "游标只在快照重建后更新")
    }

    func testPersistentEditsSurviveOlderSnapshotsAndReceiptsWithoutRestoringDrainedTurns() throws {
        let view = SessionViewModel()
        func row(_ id: String, _ status: String, _ edit: Int) throws -> JSONValue {
            let payload = """
            {"id":"\(id)","sessionId":"s","status":"\(status)","text":"goal \(edit)","persistent":{
                "revision":\(edit),"options":{"enabled":true},"goal":"goal \(edit)","phase":"\(status == "interrupted" ? "paused" : "working")",
                "constraints":[],"criteria":[],"completed":[],"remaining":[],"failedApproaches":[],"evidence":[],
                "nextAction":"","lastProgressAt":"now","verification":"unconfirmed","checks":0,"continuations":0,"replans":0,"stalled":0}}
            """
            return try JSONDecoder().decode(JSONValue.self, from: Data(payload.utf8))
        }
        func snapshot(_ edit: Int) throws -> RACPSnapshot {
            try RACPSnapshot(cursor: .init(epoch: "ep_turn", sequence: 1), revision: 1,
                activeTurn: .decoded(from: row("a", "running", edit)), lastTurn: .decoded(from: row("p", "interrupted", edit)),
                queuedTurns: [row("q", "queued", edit)])
        }
        view.applySnapshot(try snapshot(0), replayComplete: true)
        for edit in [2, 1] {
            for (id, status) in [("a", "running"), ("p", "interrupted"), ("q", "queued")] {
                view.recordPersistentUpdate(try .decoded(from: row(id, status, edit)))
            }
        }
        view.applySnapshot(try snapshot(1), replayComplete: true)
        XCTAssertEqual(view.activeTurn?.persistent?.goal, "goal 2")
        XCTAssertEqual(view.lastTurn?.persistent?.goal, "goal 2")
        let queued = try XCTUnwrap(QueuedTurn.parse(view.queuedTurns).first)
        XCTAssertEqual(queued.displayText, "goal 2")
        XCTAssertEqual(queued.persistentTurn?.persistent?.revision, 2)
        view.applySnapshot(try snapshot(3), replayComplete: true)
        XCTAssertEqual(view.activeTurn?.persistent?.goal, "goal 3")
        view.recordSettledTurn(id: "a")
        view.removeQueuedTurn(id: "q")
        view.recordPersistentUpdate(try .decoded(from: row("a", "running", 4)))
        view.recordPersistentUpdate(try .decoded(from: row("q", "queued", 4)))
        XCTAssertNil(view.activeTurn)
        XCTAssertTrue(view.queuedTurns.isEmpty)
    }

    func testActiveTurnFollowsStartAndPromotionNotQueuedReceipts() {
        checkSnapshotActiveTurnSurvivesEmptyActiveItems()
        checkTurnLifecyclePromotesQueuedTurnAndIgnoresLateOldCompletion()
        checkQueuedTurnDoesNotBecomeActiveUntilStartedEvent()
        XCTAssertNoThrow(try checkTurnLifecycleSupportsContractNestedTurnPayloadAndClearsActiveItems())
    }

    private func checkSnapshotActiveTurnSurvivesEmptyActiveItems() {
        let viewModel = SessionViewModel()
        viewModel.applySnapshot(
            RACPSnapshot(
                cursor: RACPCursor(epoch: "ep_turn", sequence: 1),
                revision: 1,
                activeItems: [],
                activeTurn: RACPTurnRef(id: "turn_waiting", status: "waiting_approval")
            ),
            replayComplete: true
        )

        XCTAssertEqual(viewModel.activeTurnId, "turn_waiting")
    }

    private func checkTurnLifecyclePromotesQueuedTurnAndIgnoresLateOldCompletion() {
        let viewModel = SessionViewModel()
        viewModel.applySnapshot(
            RACPSnapshot(
                cursor: RACPCursor(epoch: "ep_turn", sequence: 10),
                revision: 1,
                activeTurn: RACPTurnRef(id: "turn_a", status: "running")
            ),
            replayComplete: true
        )

        viewModel.applyEvents([
            turnEvent(11, "turn.completed", "turn_a"),
            turnEvent(12, "turn.started", "turn_q"),
            turnEvent(13, "turn.completed", "turn_a"),
        ])

        XCTAssertEqual(viewModel.activeTurnId, "turn_q")
    }

    private func checkQueuedTurnDoesNotBecomeActiveUntilStartedEvent() {
        let viewModel = SessionViewModel()
        viewModel.applySnapshot(
            RACPSnapshot(
                cursor: RACPCursor(epoch: "ep_turn", sequence: 20),
                revision: 1
            ),
            replayComplete: true
        )

        viewModel.applyEvents([turnEvent(21, "turn.queued", "turn_q")])
        XCTAssertNil(viewModel.activeTurnId)
        XCTAssertEqual(viewModel.queuedTurns.count, 1)

        viewModel.applyEvents([turnEvent(22, "turn.started", "turn_q")])
        XCTAssertEqual(viewModel.activeTurnId, "turn_q")
        XCTAssertTrue(viewModel.queuedTurns.isEmpty)
    }

    private func checkTurnLifecycleSupportsContractNestedTurnPayloadAndClearsActiveItems() throws {
        let viewModel = SessionViewModel()
        let activeItem = try RACPItem(payload: .object([
            "id": .string("msg_active"),
            "itemType": .string("assistant_message"),
            "status": .string("streaming"),
            "text": .string("generating..."),
        ]))
        viewModel.applySnapshot(
            RACPSnapshot(
                cursor: RACPCursor(epoch: "ep_turn", sequence: 10),
                revision: 1,
                activeItems: [activeItem],
                activeTurn: RACPTurnRef(id: "turn_nested", status: "running")
            ),
            replayComplete: true
        )
        XCTAssertEqual(viewModel.activeTurnId, "turn_nested")
        XCTAssertEqual(viewModel.activeItems.count, 1)

        // Golden shape: nested under payload.turn.id, with no root turnId
        viewModel.applyEvents([
            RACPEvent(
                sequence: 11,
                epoch: "ep_turn",
                payload: .object([
                    "kind": .string("turn.completed"),
                    "payload": .object([
                        "turn": .object([
                            "id": .string("turn_nested"),
                            "status": .string("completed")
                        ])
                    ])
                ])
            )
        ])

        XCTAssertNil(viewModel.activeTurnId)
        XCTAssertTrue(viewModel.activeItems.isEmpty, "Active items must be cleared when turn settles")
    }

    func testCompletedTurnsStaySettledAcrossSnapshotsEpochsAndLateReceipts() {
        checkSnapshotAtOrAfterCompletionDoesNotReviveSettledTurn()
        checkCompletedTurnStaysSettledAfterNewIdleSnapshotAndLateReceipts()
        checkCompletionWindowBoundsLateReceiptProjectionAcrossBusySession()
    }

    private func checkSnapshotAtOrAfterCompletionDoesNotReviveSettledTurn() {
        let turn = RACPTurnRef(id: "turn_fast", status: "running")
        let rebuilds = [("ep_turn", "ep_turn", 12), ("ep_before", "ep_rebuilt", 0)]
        for (initial, rebuilt, sequence) in rebuilds {
            let model = SessionViewModel()
            let initialSnapshot = RACPSnapshot(cursor: .init(epoch: initial, sequence: 10), revision: 1, activeTurn: turn)
            model.applySnapshot(initialSnapshot, replayComplete: true)
            model.applyEvents([turnEvent(11, "turn.completed", "turn_fast", epoch: initial)])
            let stale = RACPSnapshot(cursor: .init(epoch: rebuilt, sequence: sequence), revision: 1, activeTurn: turn)
            model.applySnapshot(stale, replayComplete: true)
            XCTAssertNil(model.activeTurnId, "\(initial) → \(rebuilt): 陈旧的 activeTurn 不得复活已经完成的轮次")
        }
    }

    func testTerminalEventsUpdateOnlyMatchingActiveStateAndPreserveHistory() {
        checkTurnFailuresFollowTheAcceptedEventAndResetWithSession()
        checkUnrelatedTerminalReceiptDoesNotClearUnscopedActiveItems()
        checkTurnCompletionClearsOnlyActiveProjectionNotMergedVisibleItems()
        checkTerminalTurnEventClearsMatchingAndOrphanActiveItemsWhenActiveTurnIdIsNil()
    }

    private func checkTurnFailuresFollowTheAcceptedEventAndResetWithSession() {
        let viewModel = SessionViewModel()
        let event = RACPEvent(sequence: 3, epoch: "ep_failure", payload: .object([
            "kind": .string("turn.failed"),
            "payload": .object(["turn": .object([
                "id": .string("turn_queue"),
                "settledReason": .string("queue_start_failed"),
            ])]),
        ]))
        viewModel.applyEvents([event])
        XCTAssertEqual(viewModel.lastTurnFailure, .queuedStart(turnID: "turn_queue"))
        viewModel.recordSettledTurn(id: "turn_live", failure: .execution(turnID: "turn_live"))
        viewModel.applyEvents([event])
        XCTAssertEqual(viewModel.lastTurnFailure, .execution(turnID: "turn_live"))
        viewModel.resetForSession()
        XCTAssertNil(viewModel.lastTurnFailure)
    }

    private func checkCompletedTurnStaysSettledAfterNewIdleSnapshotAndLateReceipts() {
        let model = SessionViewModel()
        let turnID = "turn-fast"
        let epoch = "ep_turn"
        let initial = RACPSnapshot(cursor: .init(epoch: epoch, sequence: 10), revision: 1)
        model.applySnapshot(initial, replayComplete: true)
        model.applyEvents([turnEvent(11, "turn.completed", turnID, epoch: epoch)])
        model.applySnapshot(.init(cursor: .init(epoch: epoch, sequence: 12), revision: 2), replayComplete: true)
        model.recordActiveTurn(id: turnID)
        model.recordQueuedTurn(id: turnID, text: "late")
        model.applyEvents([turnEvent(13, "turn.started", turnID, epoch: epoch)])
        XCTAssertNil(model.activeTurnId)
        XCTAssertTrue(model.queuedTurns.isEmpty)

        let staleActive = RACPItem(id: "answer", payload: .object([
            "turnId": .string(turnID), "text": .string("partial"),
        ]))
        model.applySnapshot(.init(cursor: .init(epoch: "new", sequence: 1), revision: 3,
                                  items: [item("answer", text: "final")],
                                  activeItems: [staleActive, item("orphan", text: "partial")],
                                  activeTurn: .init(id: turnID),
                                  queuedTurns: [.object(["id": .string(turnID)])]), replayComplete: true)
        XCTAssertNil(model.activeTurnId)
        XCTAssertTrue(model.activeItems.isEmpty)
        XCTAssertTrue(model.queuedTurns.isEmpty)
        XCTAssertEqual(model.items.map(\.id), ["answer"])
        XCTAssertEqual(model.item(id: "answer")?.text, "final")
    }

    private func checkCompletionWindowBoundsLateReceiptProjectionAcrossBusySession() {
        let model = SessionViewModel()
        let initialGeneration = model.turnCompletionGeneration
        for index in 0..<128 { model.recordSettledTurn(id: "turn-\(index)") }
        XCTAssertTrue(model.canProjectTurnReceipt(since: initialGeneration))
        model.recordActiveTurn(id: "turn-0")
        XCTAssertNil(model.activeTurnId)
        model.recordSettledTurn(id: "turn-128")
        XCTAssertFalse(model.canProjectTurnReceipt(since: initialGeneration))
        let recentGeneration = model.turnCompletionGeneration
        XCTAssertTrue(model.canProjectTurnReceipt(since: recentGeneration))
        model.recordActiveTurn(id: "new-turn")
        XCTAssertEqual(model.activeTurnId, "new-turn")
        model.resetForSession()
        XCTAssertFalse(model.canProjectTurnReceipt(since: recentGeneration))
    }

    private func checkUnrelatedTerminalReceiptDoesNotClearUnscopedActiveItems() {
        let model = SessionViewModel()
        model.applySnapshot(.init(cursor: .init(epoch: "epoch", sequence: 1), revision: 1,
                                  activeItems: [item("answer", text: "streaming")]), replayComplete: true)
        model.recordSettledTurn(id: "previous-turn")
        XCTAssertEqual(model.activeItems.map(\.id), ["answer"])
    }

    func testAC14_2_snapshotAndStreamingProjectionMergeItemsByIdentityInOrder() {
        XCTAssertNoThrow(try checkInitialItemDeltaAppliesDeltaTextEvenWhenItemNotYetInIndex())
        XCTAssertNoThrow(try checkAC14_2_decodesContractSnapshotShape())
        XCTAssertNoThrow(try checkAC14_2_snapshotDropsDuplicateItemIds())
        checkSnapshotMergesActiveItemsByIDWithoutLosingStreamingContent()
        checkSnapshotDeduplicatesActiveOnlyIDsAndKeepsTheirOriginalOrder()
    }

    private func checkInitialItemDeltaAppliesDeltaTextEvenWhenItemNotYetInIndex() throws {
        let viewModel = SessionViewModel()
        viewModel.applySnapshot(
            RACPSnapshot(cursor: RACPCursor(epoch: "ep_delta", sequence: 50), revision: 1),
            replayComplete: true
        )

        let initialItem = try RACPItem(payload: .object([
            "id": .string("msg_first_chunk"),
            "itemType": .string("assistant_message"),
            "status": .string("streaming"),
            "text": .string(""),
        ]))

        viewModel.applyEvents([
            RACPEvent(
                sequence: 51,
                epoch: "ep_delta",
                item: initialItem,
                payload: .object([
                    "kind": .string("item.delta"),
                    "payload": .object([
                        "delta": .string("Hello ")
                    ])
                ])
            )
        ])

        XCTAssertEqual(viewModel.items.count, 1)
        XCTAssertEqual(viewModel.items.first?.text, "Hello ")
    }

    private func checkSessionSwitchResetDropsPriorApprovalsCursorAndDraft() {
        let viewModel = SessionViewModel()
        viewModel.applySnapshot(
            RACPSnapshot(
                cursor: RACPCursor(epoch: "ep_session_a", sequence: 41),
                revision: 7,
                items: [item("itm_a", text: "A")],
                activeItems: [item("itm_a", text: "A running")],
                pendingApprovals: [approval("approval_a", revision: 3)],
                hasMoreHistory: true
            ),
            replayComplete: false
        )
        viewModel.beginDraft(idempotencyKey: "draft_a", text: "A draft")

        viewModel.resetForSession()

        XCTAssertNil(viewModel.cursor)
        XCTAssertEqual(viewModel.revision, 0)
        XCTAssertEqual(viewModel.items, [])
        XCTAssertEqual(viewModel.activeItems, [])
        XCTAssertEqual(viewModel.pendingApprovals, [])
        XCTAssertNil(viewModel.draft)
        XCTAssertFalse(viewModel.hasMoreHistory)
        XCTAssertFalse(viewModel.lastReplayComplete)
        XCTAssertTrue(viewModel.expiredApprovalIds.isEmpty)
    }

    private func checkAC14_2_decodesContractSnapshotShape() throws {
        let json = """
        {
          "cursor": { "epoch": "ep_7f", "sequence": 314 },
          "revision": 22,
          "items": [],
          "activeItems": [],
          "queuedTurns": [],
          "pendingApprovals": [],
          "hasMoreHistory": true
        }
        """
        let snapshot = try JSONDecoder().decode(RACPSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(snapshot.cursor, RACPCursor(epoch: "ep_7f", sequence: 314))
        XCTAssertEqual(snapshot.revision, 22)
        XCTAssertEqual(snapshot.items, [])
        XCTAssertTrue(snapshot.hasMoreHistory)

        let viewModel = SessionViewModel()
        viewModel.applySnapshot(snapshot, replayComplete: true)
        XCTAssertEqual(viewModel.cursor?.sequence, 314)
        XCTAssertTrue(viewModel.hasMoreHistory)
        XCTAssertTrue(viewModel.lastReplayComplete)
    }

    private func checkAC14_2_snapshotDropsDuplicateItemIds() throws {
        let json = """
        {"cursor":{"epoch":"ep_1","sequence":1},"revision":1,
         "items":[{"id":"itm_1","text":"first"},{"id":"itm_1","text":"second"}]}
        """
        let snapshot = try JSONDecoder().decode(RACPSnapshot.self, from: Data(json.utf8))
        let viewModel = SessionViewModel()
        viewModel.applySnapshot(snapshot, replayComplete: true)
        XCTAssertEqual(viewModel.items.count, 1)
        XCTAssertEqual(viewModel.items.first?.text, "first")
    }

    // MARK: - 审批卡（AC-14.5 / AC-14.6）

    func testAC14_5_snapshotsAndLiveEventsReconcileOnlyMatchingApprovals() {
        checkLiveApprovalResolution()
        checkAC14_5_pendingApprovalsRebuiltFromSnapshotAndStaleMarked()
        checkFix5_reappearingApprovalIsNoLongerMarkedExpired()
        checkFix20_newlyExpiredApprovalIsReportedOnce()
    }

    private func checkAC14_5_pendingApprovalsRebuiltFromSnapshotAndStaleMarked() {
        let viewModel = SessionViewModel()
        viewModel.applySnapshot(
            RACPSnapshot(
                cursor: RACPCursor(epoch: "ep_7f", sequence: 314),
                revision: 22,
                pendingApprovals: [
                    approval("ap_a", revision: 5),
                    approval("ap_b", revision: 6),
                ]
            ),
            replayComplete: true
        )

        // 离线期间留下的两张卡，重建后只剩 ap_b（revision 变成 9）。
        let outcome = viewModel.applySnapshot(
            RACPSnapshot(
                cursor: RACPCursor(epoch: "ep_80", sequence: 1),
                revision: 30,
                pendingApprovals: [approval("ap_b", revision: 9)]
            ),
            replayComplete: false
        )

        XCTAssertEqual(viewModel.pendingApprovals.map(\.id), ["ap_b"])
        XCTAssertEqual(outcome.newlyExpiredApprovalIds, ["ap_a"])
        XCTAssertEqual(viewModel.expiredApprovalIds, Set(["ap_a"]), "已失效的卡片应显示为过期而不是可点击")
        XCTAssertTrue(viewModel.pendingApprovals.allSatisfy { !viewModel.expiredApprovalIds.contains($0.id) })
        XCTAssertEqual(viewModel.expectedRevisionForApproval(id: "ap_b"), 9, "必须用快照里该卡的 revision")
        XCTAssertNil(viewModel.expectedRevisionForApproval(id: "ap_missing"))
        XCTAssertEqual(viewModel.approval(id: "ap_b")?.revision, 9)
        XCTAssertEqual(viewModel.approval(id: "ap_b")?.status, "pending")
    }

    // MARK: - 审查返工（fix 4 / 5）

    private func checkFix4_staleEpochReplayDoesNotForceRebuildOrDropDraft() {
        let viewModel = SessionViewModel()
        viewModel.applySnapshot(
            RACPSnapshot(cursor: RACPCursor(epoch: "ep_7f", sequence: 314), revision: 22, items: [item("itm_1", text: "a")]),
            replayComplete: true
        )
        // 重建到新 epoch：ep_7f 变成陈旧 epoch。
        viewModel.applySnapshot(
            RACPSnapshot(cursor: RACPCursor(epoch: "ep_80", sequence: 1), revision: 23, items: [item("itm_9", text: "b")]),
            replayComplete: true
        )
        viewModel.beginDraft(idempotencyKey: "idem_1", text: "还没发出去")

        let outcome = viewModel.applyEvents([RACPEvent(sequence: 315, epoch: "ep_7f", item: item("itm_old", text: "replay"))])

        XCTAssertEqual(outcome, .applied(appended: 0, updated: 0, ignored: 1), "旧 epoch 的重放帧必须丢弃：\(outcome)")
        XCTAssertFalse(outcome.needsRebuild, "旧 epoch 的重放帧不得要求重建")
        XCTAssertEqual(viewModel.cursor, RACPCursor(epoch: "ep_80", sequence: 1))
        XCTAssertNotNil(viewModel.draft, "不得因旧 epoch 重放触发重建而清空未发送草稿")
        XCTAssertEqual(viewModel.items.map(\.id), ["itm_9"])
    }

    private func checkFix5_reappearingApprovalIsNoLongerMarkedExpired() {
        let viewModel = SessionViewModel()
        viewModel.applySnapshot(
            RACPSnapshot(
                cursor: RACPCursor(epoch: "ep_7f", sequence: 314),
                revision: 22,
                pendingApprovals: [approval("ap_a", revision: 5), approval("ap_stale", revision: 2)]
            ),
            replayComplete: true
        )
        // 重建后 ap_a 与 ap_stale 都不在快照里：两张卡都标过期。
        viewModel.applySnapshot(
            RACPSnapshot(cursor: RACPCursor(epoch: "ep_80", sequence: 1), revision: 30, pendingApprovals: []),
            replayComplete: false
        )
        XCTAssertEqual(viewModel.expiredApprovalIds, Set(["ap_a", "ap_stale"]))

        // ap_a 重新出现在快照里：必须恢复成可点击，不能一直标过期。
        viewModel.applySnapshot(
            RACPSnapshot(
                cursor: RACPCursor(epoch: "ep_80", sequence: 2),
                revision: 31,
                pendingApprovals: [approval("ap_a", revision: 7)]
            ),
            replayComplete: false
        )
        XCTAssertEqual(viewModel.expiredApprovalIds, Set(["ap_stale"]), "现存于快照的卡片不得再标过期")
        XCTAssertEqual(viewModel.expectedRevisionForApproval(id: "ap_a"), 7)
    }

    private func checkSnapshotMergesActiveItemsByIDWithoutLosingStreamingContent() {
        let viewModel = SessionViewModel()
        viewModel.applySnapshot(
            RACPSnapshot(
                cursor: RACPCursor(epoch: "ep_active", sequence: 1),
                revision: 1,
                items: [item("user", text: "task"), item("answer", text: "historical")],
                activeItems: [
                    item("answer", text: "partial"),
                    item("tool-active", text: "running tool"),
                ],
                activeTurn: RACPTurnRef(id: "turn-active", status: "running")
            ),
            replayComplete: true
        )

        XCTAssertEqual(viewModel.items.map(\.id), ["user", "answer", "tool-active"])
        XCTAssertEqual(viewModel.item(id: "answer")?.text, "partial")
        XCTAssertEqual(viewModel.activeItems.map(\.id), ["answer", "tool-active"])

        let outcome = viewModel.applyEvents([
            RACPEvent(
                sequence: 2,
                epoch: "ep_active",
                item: item("answer", text: "partial"),
                payload: .object([
                    "kind": .string("item.delta"),
                    "payload": .object(["delta": .string(" continues")]),
                ])
            ),
        ])
        XCTAssertEqual(outcome, .applied(appended: 0, updated: 1, ignored: 0))
        XCTAssertEqual(viewModel.items.map(\.id), ["user", "answer", "tool-active"])
        XCTAssertEqual(viewModel.item(id: "answer")?.text, "partial continues")
    }

    private func checkSnapshotDeduplicatesActiveOnlyIDsAndKeepsTheirOriginalOrder() {
        let viewModel = SessionViewModel()
        viewModel.applySnapshot(
            RACPSnapshot(
                cursor: RACPCursor(epoch: "ep_active", sequence: 1),
                revision: 1,
                items: [item("history", text: "old")],
                activeItems: [
                    item("active-a", text: "first"),
                    item("active-b", text: "middle"),
                    item("active-a", text: "latest"),
                    item("history", text: "active replacement"),
                ]
            ),
            replayComplete: true
        )

        XCTAssertEqual(viewModel.items.map(\.id), ["history", "active-a", "active-b"])
        XCTAssertEqual(viewModel.item(id: "active-a")?.text, "latest")
        XCTAssertEqual(viewModel.item(id: "history")?.text, "active replacement")
    }

    private func checkTurnCompletionClearsOnlyActiveProjectionNotMergedVisibleItems() {
        let viewModel = SessionViewModel()
        viewModel.applySnapshot(
            RACPSnapshot(
                cursor: RACPCursor(epoch: "ep_active", sequence: 1),
                revision: 1,
                activeItems: [item("answer", text: "completed body")],
                activeTurn: RACPTurnRef(id: "turn-active", status: "running")
            ),
            replayComplete: true
        )
        XCTAssertEqual(viewModel.items.map(\.id), ["answer"])

        viewModel.applyEvents([turnEvent(2, "turn.completed", "turn-active", epoch: "ep_active")])

        XCTAssertTrue(viewModel.activeItems.isEmpty)
        XCTAssertNil(viewModel.activeTurnId)
        XCTAssertEqual(viewModel.item(id: "answer")?.text, "completed body")
    }

    private func checkTerminalTurnEventClearsMatchingAndOrphanActiveItemsWhenActiveTurnIdIsNil() {
        let viewModel = SessionViewModel()
        viewModel.applyEvents([
            RACPEvent(
                sequence: 1,
                epoch: "ep_orphan",
                item: RACPItem(
                    id: "itm_orphan",
                    payload: .object([
                        "id": .string("itm_orphan"),
                        "turnId": .string("turn_orphan"),
                        "kind": .string("message"),
                        "status": .string("streaming"),
                        "text": .string("partial"),
                    ])
                ),
                payload: .object(["kind": .string("item.started")])
            ),
            turnEvent(2, "turn.completed", "turn_orphan", epoch: "ep_orphan"),
        ])

        XCTAssertNil(viewModel.activeTurnId)
        XCTAssertTrue(viewModel.activeItems.isEmpty)
        XCTAssertFalse(
            TurnQueuePolicy.isRunning(
                activeItemCount: viewModel.activeItems.count,
                runningTurnId: viewModel.activeTurnId
            )
        )
    }

    // MARK: - 工具

    private func turnEvent(_ sequence: Int, _ kind: String, _ id: String, epoch: String = "ep_turn") -> RACPEvent {
        RACPEvent(sequence: sequence, epoch: epoch, payload: .object([
            "kind": .string(kind), "turnId": .string(id),
        ]))
    }

    private func item(_ id: String, text: String) -> RACPItem {
        RACPItem(id: id, payload: .object(["id": .string(id), "text": .string(text)]))
    }

    private func checkLiveApprovalResolution() {
        // 修复：工具的审批是实时 session 事件（不是历史条目）。客户端若不归约
        // `approval.requested`，卡片永远不出现，工具调用会一直等一个无法做出的决定。
        let model = SessionViewModel()
        let outcome = model.applyEvents([approvalEvent(kind: "approval.requested", sequence: 31, id: "ap_live", revision: 4)])
        XCTAssertEqual(outcome, .applied(appended: 0, updated: 0, ignored: 0))
        XCTAssertEqual(model.pendingApprovals.map(\.id), ["ap_live"])
        XCTAssertEqual(model.expectedRevisionForApproval(id: "ap_live"), 4)

        do {
            let model = SessionViewModel()
            model.applyEvents([approvalEvent(kind: "approval.requested", sequence: 31, id: "ap_live", revision: 1)])
            XCTAssertEqual(model.pendingApprovals.count, 1)
            model.applyEvents([approvalEvent(kind: "approval.resolved", sequence: 32, id: "ap_live", revision: 1)])
            XCTAssertTrue(model.pendingApprovals.isEmpty)
        }

        do {
            let model = SessionViewModel()
            model.applyEvents([approvalEvent(kind: "approval.requested", sequence: 31, id: "first", revision: 1),
                               approvalEvent(kind: "approval.requested", sequence: 32, id: "second", revision: 2)])
            model.markApprovalExpired(id: "first")
            model.removeResolvedApproval(id: "first")
            model.removeResolvedApproval(id: "first")
            XCTAssertEqual(model.pendingApprovals.map(\.id), ["second"])
            XCTAssertFalse(model.expiredApprovalIds.contains("first"))
        }
    }

    private func approvalEvent(kind: String, sequence: Int, id: String, revision: Int) -> RACPEvent {
        let inner: [String: JSONValue] = kind == "approval.requested"
            ? ["approval": .object([
                "id": .string(id),
                "revision": .number(Double(revision)),
                "kind": .string("tool"),
                "title": .string("bash"),
                "input": .object(["command": .string("echo hi")]),
                "expiresAt": .null,
            ])]
            : ["approvalId": .string(id), "status": .string("allowed")]
        return RACPEvent(
            sequence: sequence,
            epoch: "ep_live",
            payload: .object([
                "kind": .string(kind),
                "sequence": .number(Double(sequence)),
                "epoch": .string("ep_live"),
                "sessionId": .string("ses_1"),
                "payload": .object(inner),
            ])
        )
    }

    /// 返工复审新增：同一张卡消失只上报一次。
    ///
    /// 重复 attach / 重建时，界面若把累计过期集合当作「新失效」上报，会反复弹同一条提示。
    private func checkFix20_newlyExpiredApprovalIsReportedOnce() {
        let viewModel = SessionViewModel()
        viewModel.applySnapshot(
            RACPSnapshot(
                cursor: RACPCursor(epoch: "ep_1", sequence: 5),
                revision: 3,
                pendingApprovals: [approval("ap_1", revision: 1)]
            ),
            replayComplete: true
        )

        let first = viewModel.applySnapshot(
            RACPSnapshot(cursor: RACPCursor(epoch: "ep_1", sequence: 6), revision: 4, pendingApprovals: []),
            replayComplete: false
        )
        XCTAssertEqual(first.newlyExpiredApprovalIds, ["ap_1"])

        let second = viewModel.applySnapshot(
            RACPSnapshot(cursor: RACPCursor(epoch: "ep_1", sequence: 7), revision: 5, pendingApprovals: []),
            replayComplete: false
        )
        XCTAssertEqual(second.newlyExpiredApprovalIds, [], "同一张失效卡不得被重复上报为新失效")
        XCTAssertEqual(viewModel.expiredApprovalIds, Set(["ap_1"]), "累计过期集合仍保留该卡，用于置灰")
    }

    func testFinishedSnapshotTurnAndClearingActiveTurnClearActiveItems() {
        let model = SessionViewModel()
        let activeItem = RACPItem(
            id: "msg_active",
            payload: .object([
                "id": .string("msg_active"),
                "role": .string("assistant"),
                "turnId": .string("turn_done"),
                "text": .string("final reply"),
            ])
        )
        let finishedTurn = RACPTurnRef(id: "turn_done", sessionId: "ses_1", status: "completed")
        model.applySnapshot(
            RACPSnapshot(
                cursor: RACPCursor(epoch: "ep_1", sequence: 10),
                revision: 2,
                items: [activeItem],
                activeItems: [activeItem],
                activeTurn: finishedTurn
            ),
            replayComplete: true
        )
        XCTAssertNil(model.activeTurnId, "已终态的 activeTurn 不得残留为运行中")
        XCTAssertNil(model.activeTurn)
        XCTAssertTrue(model.activeItems.isEmpty, "已终态的 turn 不得保留 activeItems")
        XCTAssertEqual(model.lastTurn?.id, "turn_done")

        // 运行中快照在收到 recordActiveTurn(id: nil) 后应同步清空 activeItems。
        let runningItem = RACPItem(
            id: "msg_running",
            payload: .object([
                "id": .string("msg_running"),
                "role": .string("assistant"),
                "turnId": .string("turn_live"),
                "text": .string("working"),
            ])
        )
        model.applySnapshot(
            RACPSnapshot(
                cursor: RACPCursor(epoch: "ep_1", sequence: 11),
                revision: 3,
                items: [runningItem],
                activeItems: [runningItem],
                activeTurn: RACPTurnRef(id: "turn_live", sessionId: "ses_1", status: "running")
            ),
            replayComplete: true
        )
        XCTAssertEqual(model.activeTurnId, "turn_live")
        XCTAssertEqual(model.activeItems.count, 1)

        model.recordActiveTurn(id: nil)
        XCTAssertNil(model.activeTurnId)
        XCTAssertNil(model.activeTurn)
        XCTAssertTrue(model.activeItems.isEmpty)

        // turn.cancelled（双 l 拼写）同样应清掉运行态。
        model.applyEvents([
            RACPEvent(
                sequence: 12,
                epoch: "ep_1",
                payload: .object([
                    "kind": .string("turn.started"),
                    "sequence": .number(12),
                    "epoch": .string("ep_1"),
                    "turnId": .string("turn_cancel_me"),
                    "payload": .object(["turn": .object(["id": .string("turn_cancel_me"), "status": .string("running")])]),
                ])
            ),
            RACPEvent(
                sequence: 13,
                epoch: "ep_1",
                payload: .object([
                    "kind": .string("turn.cancelled"),
                    "sequence": .number(13),
                    "epoch": .string("ep_1"),
                    "turnId": .string("turn_cancel_me"),
                    "payload": .object(["turn": .object(["id": .string("turn_cancel_me"), "status": .string("cancelled")])]),
                ])
            ),
        ])
        XCTAssertNil(model.activeTurnId)
        XCTAssertTrue(model.activeItems.isEmpty)
    }

    private func approval(_ id: String, revision: Int) -> RACPApprovalRequest {
        RACPApprovalRequest(
            id: id,
            payload: .object([
                "id": .string(id),
                "revision": .number(Double(revision)),
                "status": .string("pending"),
            ])
        )
    }
}
