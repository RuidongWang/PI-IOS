import PIHistoryTestSupport
import XCTest
@testable import PIiOSCore
@testable import PIiOSNet

/// 本轮新增的线缆形状测试：撤销配对与提问回答必须与冻结契约逐字一致。
///
/// 断言走解码后的结构，而不是原始字符串：`JSONEncoder` 会把 `/` 转义成 `\/`，
/// 拿字符串比对会把「编码器行为」当成契约失败。
final class RACPCommandWireTests: XCTestCase {
    func testPairingRevocationAndApprovalsBindOnlyTheReviewedIdentity() async {
        await assertAsyncNoThrow(checkApprovalReceiptRetiresOnlyTheReviewedCardWithoutAnEvent)
        checkContractDecisionWireUsesTheActionModeAndCardRevision()
        await assertAsyncNoThrow(checkInstallationRevokeUsesV2MethodAndWriteContext)
        await checkOnlyPairingTokensReachConnectionSetup()
    }

    private func checkApprovalReceiptRetiresOnlyTheReviewedCardWithoutAnEvent() async throws {
        let socket = RevokeRecordingSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: "s")
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }
        func card(_ id: String, revision: Int) throws -> RACPApprovalRequest {
            try .init(payload: .object(["id": .string(id), "toolName": .string("bash"), "revision": .number(Double(revision))]))
        }
        let first = try card("first", revision: 3)
        let second = try card("second", revision: 4)
        await client.installApprovals([first, second])
        var params = RACPApprovalRespondParams(approvalId: first.id, decision: .allowOnce,
            context: .init(requestId: "r", idempotencyKey: "k", expectedRevision: 3))
        params.inputDigest = "reviewed"
        let alreadyResolved = try await client.respondToApproval(params, sessionID: "s", displayed: first)
        XCTAssertFalse(alreadyResolved)
        let wire = try XCTUnwrap(socket.request())
        XCTAssertEqual(wire.method, "approval/respond")
        XCTAssertEqual(wire.params["context"]?.value(at: ["expectedRevision"])?.intValue, 3)
        XCTAssertEqual(wire.params["inputDigest"], .string("reviewed"))
        XCTAssertEqual(wire.params["decision"], .string("allow-once"))
        let after = await client.sessionView()
        XCTAssertEqual(after.pendingApprovals, [second])
        params.approvalId = second.id
        do {
            _ = try await client.respondToApproval(params, sessionID: "s", displayed: try card("second", revision: 3))
            XCTFail("Must not approve a newer card with the previous revision")
        } catch RACPClientError.protocolMismatch { }
        XCTAssertEqual(socket.request()?.params["approvalId"], .string("first"))
        params.decision = "deny"
        params.inputDigest = nil
        params.context = .init(requestId: "r2", idempotencyKey: "k2", expectedRevision: 4)
        let duplicate = try await client.respondToApproval(params, sessionID: "s", displayed: second)
        XCTAssertTrue(duplicate)
        let final = await client.sessionView()
        XCTAssertTrue(final.pendingApprovals.isEmpty)
        await socket.close()
    }

    func testTurnMutationsEnforceCapabilitiesReceiptsAndScopedWriteKeys() async {
        await assertAsyncNoThrow(checkPersistentEditSendsOnlyChangedFieldsAndChecksReceipt)
        await assertAsyncNoThrow(checkUnknownSubmissionOutcomeDoesNotBecomeATransportRetry)
        await assertAsyncNoThrow(checkUnlimitedBudgetRequiresPersistentCapabilityAndPreservesZeroOnWire)
        await assertAsyncNoThrow(checkTurnControlsRequireCapabilitiesAndBindOperationsToTheAttachedSession)
        await assertAsyncNoThrow(checkConfigureUsesReturnedThinkingLevelIncludingExplicitNull)
        XCTAssertNoThrow(try checkSessionConfigureSupportsExactlyTheHostSessionModes())
        checkSessionConfigureCarriesOnlyProvidedModelOptions()
        XCTAssertNoThrow(try checkTurnCommandsScopeIDKeyAndOptionalCredentialToTheirWireLocations())
    }

    private func checkPersistentEditSendsOnlyChangedFieldsAndChecksReceipt() async throws {
        let socket = RevokeRecordingSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: "s")
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }
        var base = RACPPersistentConfiguration(goal: "first", options: .init(), budget: .init(maxRequests: 12))
        base.options.acceptanceCriteria = ["review"]
        base.options.plannerModelId = "p"
        var edit = base
        edit.options.plannerModelId = nil
        edit.options.acceptanceCriteria = []
        edit.goal = "next"
        edit.budget = .init()
        let changes = edit.changes(from: base)
        XCTAssertTrue(base.changes(from: base).isEmpty)
        XCTAssertEqual(changes, ["plannerModelId": .null, "goal": .string("next"), "acceptanceCriteria": .array([]), "budget": .null])
        func submit(_ revision: Int) async throws -> RACPTurnRef {
            try await client.updatePersistent(sessionID: "s", turnID: "task", revision: revision,
                                              changes: changes, idempotencyKey: "edit")
        }
        do {
            _ = try await submit(0)
            XCTFail("Missing capability")
        } catch let error as RACPClientError { XCTAssertEqual(error, .server(code: .capabilityUnavailable, message: nil)) }
        XCTAssertNil(socket.request())
        await client.enableTurnFeatures()
        let updated = try await submit(0)
        XCTAssertEqual(updated.persistent?.original?.goal, "first")
        XCTAssertEqual(updated.persistent?.goal, "next")
        let request = try XCTUnwrap(socket.request())
        XCTAssertEqual(request.method, "turn/update-persistent")
        XCTAssertEqual(request.idempotencyKey, "edit")
        XCTAssertEqual(request.params["context"]?.value(at: ["expectedRevision"])?.intValue, 0)
        XCTAssertEqual(request.params["changes"], .object(changes))
        do {
            _ = try await submit(1)
            XCTFail("Stale receipt")
        } catch RACPClientError.malformedFrame { }
        await socket.close()
    }

    private func checkUnknownSubmissionOutcomeDoesNotBecomeATransportRetry() async throws {
        let socket = RevokeRecordingSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: "s")
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }
        do {
            _ = try await client.startTurn(sessionId: "s", text: "goal", admission: nil, idempotencyKey: "uncertain")
            XCTFail("An uncertain submission must not be repeated automatically")
        } catch let conflict as RACPSubmissionConflict {
            XCTAssertEqual(conflict, .unknown)
        }
        await socket.close()
    }

    private func checkUnlimitedBudgetRequiresPersistentCapabilityAndPreservesZeroOnWire() async throws {
        let socket = RevokeRecordingSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: "s")
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }
        let budget = RACPTurnBudget(maxTokens: 0, maxSeconds: 0)
        await client.enableTurnFeatures()
        do {
            _ = try await client.startTurn(sessionId: "s", text: "goal", admission: nil, idempotencyKey: "k",
                                           budget: budget, persistent: .init())
            XCTFail("Legacy Host must not receive zero limits")
        } catch let error as RACPClientError { XCTAssertEqual(error, .server(code: .capabilityUnavailable, message: nil)) }
        await client.enableTurnFeatures(unlimited: true)
        do {
            _ = try await client.startTurn(sessionId: "s", text: "goal", admission: nil, idempotencyKey: "k", budget: budget)
            XCTFail("Ordinary turns require positive limits")
        } catch let error as RACPClientError { XCTAssertEqual(error, .server(code: .invalidArgument, message: "任务预算超出范围")) }
        XCTAssertNil(socket.request())
        _ = try await client.startTurn(sessionId: "s", text: "goal", admission: nil, idempotencyKey: "k",
                                       budget: budget, persistent: .init())
        XCTAssertEqual(socket.request()?.params["budget"], .object(["maxSeconds": .number(0), "maxTokens": .number(0)]))
        await socket.close()
    }

    private func checkTurnControlsRequireCapabilitiesAndBindOperationsToTheAttachedSession() async throws {
        let socket = RevokeRecordingSocket(sessionReply: #"{"id":"child","projectId":"p"}"#)
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: "s")
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }
        do {
            _ = try await client.startTurn(sessionId: "s", text: "hello", admission: nil, idempotencyKey: "k", budget: .init(maxRequests: 1))
            XCTFail("A budget must not be dropped on legacy servers")
        } catch let error as RACPClientError { XCTAssertEqual(error, .server(code: .capabilityUnavailable, message: nil)) }
        XCTAssertNil(socket.request())
        await client.enableTurnFeatures()
        let branch = try await client.branchSession(sessionID: "s", entryID: "native", idempotencyKey: "branch-key")
        XCTAssertEqual(branch.id, "child")
        XCTAssertEqual(socket.request()?.idempotencyKey, "branch-key")
        XCTAssertEqual(socket.request()?.params["fromItemId"], .string("native"))
        let compact = try await client.compactSession(sessionID: "s", providerID: "p", modelID: "m", apiKey: "transient",
            providerBinding: .init(providerId: "p", baseUrl: "https://example.org"), idempotencyKey: "compact-key", isRetry: false)
        XCTAssertEqual(compact.turn.id, "compact")
        let view = await client.sessionView()
        XCTAssertEqual(view.activeTurn?.compact, true)
        XCTAssertEqual(socket.request()?.method, "session/compact")
        XCTAssertEqual(socket.request()?.params["apiKey"], .string("transient"))
        XCTAssertNil(socket.request()?.params["input"])
        let files = try await client.projectFiles(sessionID: "s", query: "main")
        XCTAssertEqual(files.paths, ["src/main.ts"])
        let preview = try await client.projectPreview(sessionID: "s", path: "src/main.ts")
        XCTAssertEqual(preview.text, "hello")
        do {
            _ = try await client.projectPreview(sessionID: "other", path: "src/main.ts")
            XCTFail("stale session")
        } catch let error as RACPClientError { XCTAssertEqual(error, .notConnected) }
        await socket.close()
    }

    private func checkConfigureUsesReturnedThinkingLevelIncludingExplicitNull() async throws {
        for (session, expected) in [(#"{"id":"s","thinkingLevel":"low"}"#, "low"),
                                    (#"{"id":"s","thinkingLevel":null}"#, nil),
                                    (#"{"id":"s"}"#, "high")] as [(String, String?)] {
            let socket = RevokeRecordingSocket(sessionReply: session)
            let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: nil)
            let pump = socket.forwardInbound(to: client)
            defer { pump.cancel() }
            let result = try await client.configureSession(sessionId: "s", modelId: "target", thinkingLevel: .high)
            XCTAssertEqual(result.thinkingLevel, expected)
            await socket.close()
        }
    }
    private func checkContractDecisionWireUsesTheActionModeAndCardRevision() {
        let card = RACPApprovalRequest(id: "contract_1", payload: .object([
            "revision": .number(7), "allowedPermissionModes": .array([.string("ask"), .string("auto")]),
        ]))
        let context = RACPContext(requestId: "request_1", idempotencyKey: "key_1", expectedRevision: card.revision)
        func assertWire(_ action: @autoclosure () throws -> SessionRequestAction, decision: String, mode: String) {
            let label = "\(decision) with resolved mode \(mode)"
            do {
                let params = try RACPApprovalRespondParams(approvalId: card.id, action: action(), context: context)
                let request = RACPRequest(id: .number(1), method: .approvalRespond, params: params)
                let actual = try JSONEncoder().encode(request)
                let golden = Data(#"{"id":1,"jsonrpc":"2.0","method":"approval/respond","params":{"approvalId":"contract_1","context":{"expectedRevision":7,"idempotencyKey":"key_1","requestId":"request_1"},"decision":"\#(decision)","permissionMode":"\#(mode)"}}"#.utf8)
                XCTAssertEqual(try JSONDecoder().decode(JSONValue.self, from: actual), try JSONDecoder().decode(JSONValue.self, from: golden), label)
            } catch {
                XCTFail("\(label): \(error)")
            }
        }
        for (current, expected) in [(RACPPermissionMode.auto, "auto"), (.acceptEdits, "ask")] {
            assertWire(try DecisionPolicy.contractAction(for: card, decision: .approve, currentMode: current),
                       decision: "approve", mode: expected)
        }
        assertWire(.contract(decision: .reject, permissionMode: .ask), decision: "reject", mode: "ask")
        for decision in [RACPContractDecision.approve, .reject] {
            XCTAssertThrowsError(try RACPApprovalRespondParams(approvalId: card.id, action: .contract(decision: decision), context: context), decision.rawValue)
        }
    }

    private func encodedObject<P: Encodable>(_ method: RACPMethod, params: P) throws -> [String: Any] {
        let request = RACPRequest(id: .number(1), method: method, params: params)
        let data = try JSONEncoder().encode(request)
        let object = try JSONSerialization.jsonObject(with: data)
        return try XCTUnwrap(object as? [String: Any])
    }

    private func checkInstallationRevokeUsesV2MethodAndWriteContext() async throws {
        let socket = RevokeRecordingSocket()
        let client = RACPClient(
            testingSocket: socket,
            subscriptionId: nil,
            subscribedSessionId: nil
        )
        let pump = socket.forwardInbound(to: client)

        let revoked = try await client.revokeDevice(deviceId: "dev_staged")
        XCTAssertTrue(revoked)

        let request = try XCTUnwrap(socket.request())
        XCTAssertEqual(request.method, "connection/revoke")
        XCTAssertNotEqual(request.method, "session/revoke")
        XCTAssertEqual(request.deviceId, "dev_staged")
        XCTAssertFalse(try XCTUnwrap(request.requestId).isEmpty)
        XCTAssertFalse(try XCTUnwrap(request.idempotencyKey).isEmpty)

        pump.cancel()
        await socket.close()
    }

    private func checkTurnCommandsScopeIDKeyAndOptionalCredentialToTheirWireLocations() throws {
        do {
            let params = RACPTurnStartParams(
                sessionId: "ses_1",
                admission: .queue,
                input: RACPTurnInput(text: "继续"),
                context: RACPContext(requestId: "req_2", idempotencyKey: "turn_key")
            )
            let object = try encodedObject(.turnStart, params: params)
            let payload = try XCTUnwrap(object["params"] as? [String: Any])
            XCTAssertEqual(payload["admission"] as? String, "queue")
            XCTAssertNil(payload["idempotencyKey"], "幂等键只能出现在 context 内")
            let context = try XCTUnwrap(payload["context"] as? [String: Any])
            XCTAssertEqual(context["idempotencyKey"] as? String, "turn_key")
            let input = try XCTUnwrap(payload["input"] as? [String: Any])
            XCTAssertEqual((input["attachments"] as? [Any])?.count, 0, "P0 恒为空数组")
        } catch {
            XCTFail("TurnStartPutsIdempotencyKeyOnlyInContext: \(error)")
        }

        do {
            // key 不落服务器：只在本次 turn/start 顶层携带，服务端不持久化。
            let withKey = RACPTurnStartParams(
                sessionId: "ses_1",
                admission: nil,
                input: RACPTurnInput(text: "继续"),
                context: RACPContext(requestId: "req_3"),
                apiKey: "sk-transient-only-in-memory",
                providerBinding: .init(providerId: "provider-1", baseUrl: "https://provider.invalid/v1")
            )
            let withKeyPayload = try XCTUnwrap(
                try encodedObject(.turnStart, params: withKey)["params"] as? [String: Any]
            )
            XCTAssertEqual(withKeyPayload["apiKey"] as? String, "sk-transient-only-in-memory")
            XCTAssertEqual(
                withKeyPayload["providerBinding"] as? [String: String],
                ["providerId": "provider-1", "baseUrl": "https://provider.invalid/v1"]
            )
            XCTAssertNil(withKeyPayload["idempotencyKey"], "幂等键仍只能出现在 context 内")

            let withoutKey = RACPTurnStartParams(
                sessionId: "ses_1",
                input: RACPTurnInput(text: "继续"),
                context: RACPContext(requestId: "req_4")
            )
            let withoutKeyPayload = try XCTUnwrap(
                try encodedObject(.turnStart, params: withoutKey)["params"] as? [String: Any]
            )
            XCTAssertNil(withoutKeyPayload["apiKey"], "nil 必须省略字段，不能发送 null")
            XCTAssertNil(withoutKeyPayload["providerBinding"])
        } catch {
            XCTFail("TurnStartCarriesTransientAPIKeyOnlyWhenPresent: \(error)")
        }

        let params = RACPTurnIDParams(
            turnId: "turn_9",
            context: RACPContext(requestId: "req_9", idempotencyKey: nil)
        )
        let object = try encodedObject(.turnInterrupt, params: params)
        XCTAssertEqual(object["method"] as? String, "turn/interrupt")
        let payload = try XCTUnwrap(object["params"] as? [String: Any])
        XCTAssertEqual(payload["turnId"] as? String, "turn_9")
        XCTAssertNotNil(payload["context"], "v2 契约要求写操作携带 context")
    }

    private func checkSessionConfigureSupportsExactlyTheHostSessionModes() throws {
        // Goal 是审批类型；会话配置只能生成 Host 支持的 agent / plan。
        XCTAssertEqual(RACPSessionMode.allCases.map(\.rawValue), ["agent", "plan"])

        for mode in RACPSessionMode.allCases {
            let params = RACPSessionConfigureParams(sessionId: "ses_1", mode: mode)
            let object = try encodedObject(.sessionConfigure, params: params)
            let payload = try XCTUnwrap(object["params"] as? [String: Any])
            XCTAssertEqual(payload["mode"] as? String, mode.rawValue)
        }
    }

    private func checkSessionConfigureCarriesOnlyProvidedModelOptions() {
        let cases: [(model: String, thinking: RACPThinkingLevel?, permission: RACPPermissionMode?, expected: [String: String])] = [
            ("model_a", .high, .acceptEdits, ["thinkingLevel": "high", "permissionMode": "accept-edits"]),
            ("model_b", nil, nil, [:]),
        ]
        for (model, thinking, permission, expectedOptions) in cases {
            let params = RACPSessionConfigureParams(
                sessionId: "ses_1", providerId: "prv_1", modelId: model,
                thinkingLevel: thinking, permissionMode: permission
            )
            var expected = expectedOptions
            expected["sessionId"] = "ses_1"
            expected["providerId"] = "prv_1"
            expected["modelId"] = model
            do {
                let object = try encodedObject(.sessionConfigure, params: params)
                XCTAssertEqual(object["method"] as? String, "session/configure", model)
                XCTAssertEqual(object["params"] as? [String: String], expected, model)
            } catch {
                XCTFail("\(model): \(error)")
            }
        }
    }
}

private extension RACPClient {
    func installApprovals(_ cards: [RACPApprovalRequest]) {
        viewModel.applySnapshot(.init(cursor: .init(epoch: "epoch", sequence: 1), revision: 123,
                                      pendingApprovals: cards), replayComplete: true)
    }

    func enableTurnFeatures(unlimited: Bool = false) {
        serverInfo = RACPServerInfo(protocolVersion: "2.0.0", serverName: "pi-adaptor", serverVersion: "fixture",
            hostId: "host", connectionId: "connection", roles: ["owner"], capabilities: .object([
                "sessionBranches": .bool(true), "manualCompaction": .bool(true), "projectFiles": .bool(true),
                "turnBudget": .bool(true), "persistentMode": .bool(true), "persistentEditing": .bool(true), "persistentUnlimitedBudget": .bool(unlimited)
            ]))
    }
}

private struct RecordedRevokeRequest: Sendable {
    let method: String
    let params: [String: JSONValue]
    let deviceId: String?
    let requestId: String?
    let idempotencyKey: String?
}

private final class RevokeRecordingSocket: RACPSocket, @unchecked Sendable {
    let inbound: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let lock = NSLock()
    private var recorded: RecordedRevokeRequest?

    private let sessionReply: String?
    init(sessionReply: String? = nil) {
        self.sessionReply = sessionReply
        var sink: AsyncStream<Data>.Continuation!
        inbound = AsyncStream { sink = $0 }
        continuation = sink
    }

    func send(text: String) async throws {
        guard let data = text.data(using: .utf8),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["id"],
              let method = object["method"] as? String,
              let params = object["params"] as? [String: Any]
        else { return }
        let context = params["context"] as? [String: Any]
        let payload = try JSONDecoder().decode([String: JSONValue].self, from: JSONSerialization.data(withJSONObject: params))
        lock.withLock {
            recorded = RecordedRevokeRequest(
                method: method,
                params: payload,
                deviceId: params["deviceId"] as? String,
                requestId: context?["requestId"] as? String,
                idempotencyKey: context?["idempotencyKey"] as? String
            )
        }
        if context?["idempotencyKey"] as? String == "uncertain" {
            continuation.yield(try JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0", "id": id,
                "error": ["code": -32006, "data": ["code": "CONFLICT", "reason": "idempotency_outcome_unknown"]]
            ]))
            return
        }
        var result: [String: Any] = ["revoked": true]
        if let sessionReply { result = ["session": try JSONSerialization.jsonObject(with: Data(sessionReply.utf8))] }
        if method == "session/compact" { result = ["turn": ["id": "compact", "sessionId": "s", "status": "running", "compact": true]] }
        if method == "turn/start" { result = ["turn": ["id": "task", "sessionId": "s", "status": "running"]] }
        if method == "approval/respond" {
            result = ["resolved": true, "alreadyResolved": (params["approvalId"] as? String) == "second", "effectivePermissionMode": "ask"]
        }
        if method == "turn/update-persistent" {
            let state: [String: Any] = [
                "revision": 1, "options": ["enabled": true], "goal": "next", "phase": "working",
                "original": ["goal": "first", "options": ["enabled": true], "budget": ["maxRequests": 12]],
                "constraints": [], "criteria": [], "completed": [], "remaining": [], "failedApproaches": [], "evidence": [],
                "nextAction": "", "verification": "unconfirmed", "checks": 0, "continuations": 0, "replans": 0,
                "stalled": 0, "lastProgressAt": "2026-01-01T00:00:00Z"
            ]
            result = ["turn": ["id": "task", "sessionId": "s", "status": "running", "persistent": state]]
        }
        if method == "project/files" { result = ["paths": ["src/main.ts"], "truncated": false] }
        if method == "project/preview" { result = ["path": "src/main.ts", "text": "hello", "truncated": false] }
        let response = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "id": id,
            "result": result,
        ])
        continuation.yield(response)
    }

    func request() -> RecordedRevokeRequest? {
        lock.withLock { recorded }
    }

    func close() async {
        continuation.finish()
    }

    func waitUntilClosed() async {
        await Task.yield()
    }
}
