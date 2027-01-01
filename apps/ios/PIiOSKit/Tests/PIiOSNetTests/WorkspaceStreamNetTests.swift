import Foundation
import PIiOSCore
import XCTest
@testable import PIiOSNet

final class WorkspaceStreamNetTests: XCTestCase {
    private func savedRoutineBoard(enabled: Bool) throws -> WorkspaceBoard {
        let raw = #"""
        {"projectId":"p1","revision":9,"supportsBotModels":true,"bots":[],"teams":[],"topics":[],"runs":[],"memories":[],"delegations":[],
         "routines":[{"id":"rt","name":"Report","timeZone":"Asia/Shanghai","enabled":\#(enabled),"nextAt":123456,"intervalMinutes":60,
           "plan":{"goal":"First","path":"","teamId":"","topicId":"t1","coordinator":"dev","providerId":"default","modelId":"m1",
           "baseUrl":"https://default.invalid","dispatch":"direct","botId":"dev","parallel":false,"criteria":[],
           "maxRequests":8,"maxTokens":4096,"maxSeconds":90,"maxRepairs":1,
           "members":[{"id":"dev","name":"Dev","version":1,"prompt":"","skill":"","thinking":"","providerId":"saved",
                       "baseUrl":"https://saved.invalid","modelId":"m"}]}}]}
        """#
        return try JSONDecoder().decode(WorkspaceBoard.self, from: Data(raw.utf8))
    }

    func testFreeDiscussionNegotiatesGroupRepliesAndNeverAuthorizesAStopOrPrivateChat() async throws {
        let raw = #"""
        {"projectId":"p1","revision":9,"supportsBotModels":true,"bots":[],"teams":[],"runs":[],"memories":[],"delegations":[],"routines":[],"topics":[
          {"id":"group","name":"Group","botId":"","teamId":"t","coordinator":"lead","pending":"question",
          "members":[{"id":"lead","name":"Lead","version":1,"prompt":"","skill":"","thinking":"","modelId":""},
            {"id":"qa","name":"QA","version":1,"prompt":"","skill":"","thinking":"","modelId":"other","providerId":"pinned","baseUrl":"https://pinned.invalid"}],
          "messages":[{"id":"question","author":"user","at":1,"text":"hi","tokens":0,"discussionId":"question"},
            {"id":"one","author":"qa","at":2,"text":"first","tokens":10,"discussionId":"question","replyTo":"question"}]},
          {"id":"dm","name":"DM","botId":"qa","teamId":"","coordinator":"qa","members":[],"messages":[]}]}
        """#
        let board = try JSONDecoder().decode(WorkspaceBoard.self, from: Data(raw.utf8))
        XCTAssertEqual(board.topics.first?.pendingDiscussionID, "question")
        XCTAssertEqual(board.topics.first?.messages.last?.replyTo, "question")
        let socket = WorkspaceWireSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: nil)
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }
        var command = WorkspaceCommand(.discuss)
        command.topicId = "group"
        command.text = "hi"
        command.toolPolicy = .coding
        command.providerId = "main"
        command.baseUrl = "https://main.invalid"
        command.modelId = "primary"
        var stop = WorkspaceCommand(.stopDiscussion, id: "question")
        stop.topicId = "group"
        let bindings = board.requestedModels(for: command)
        XCTAssertEqual(bindings.map(\.providerId), ["main", "pinned"])
        XCTAssertEqual(bindings.map(\.modelId), ["primary", "other"])
        XCTAssertTrue(board.requestedModels(for: stop).isEmpty)
        let keys = bindings.map { WorkspaceProviderKey(providerId: $0.providerId, baseUrl: $0.baseUrl, apiKey: "temporary-fixture-only") }
        for enabled in [false, true] {
            await client.setServerInfoForTesting(.init(protocolVersion: RACPInitializeParams.protocolVersion,
                serverName: "pi-adaptor", serverVersion: "0.5.0", hostId: "h", connectionId: "c", roles: ["owner"],
                capabilities: .object(["workspace": .bool(true), "workspaceTools": .bool(true), "workspaceFreeDiscussion": .bool(enabled)])))
            for operation in [command, stop] {
                XCTAssertEqual(try JSONDecoder().decode(WorkspaceCommand.self, from: JSONEncoder().encode(operation)), operation)
                do {
                    _ = try await client.applyWorkspace(operation, to: board, providerKeys: operation.action == .discuss ? keys : [])
                    XCTAssertTrue(enabled)
                    let params = try XCTUnwrap(socket.requests().last?.params)
                    XCTAssertEqual(params["action"], .string(operation.action.rawValue))
                    XCTAssertEqual(params["topicId"], .string("group"))
                    XCTAssertNil(params["botId"])
                    if operation.action == .discuss {
                        XCTAssertEqual(params["toolPolicy"], .string("coding"))
                        XCTAssertEqual(params["providerKeys"]?.arrayValue?.count, 2)
                    } else {
                        XCTAssertEqual(params["id"], .string("question"))
                        XCTAssertNil(params["providerKeys"])
                    }
                } catch RACPClientError.server(let code, _) {
                    XCTAssertFalse(enabled)
                    XCTAssertEqual(code, .capabilityUnavailable)
                    XCTAssertTrue(socket.requests().isEmpty)
                }
            }
        }
        command.topicId = "dm"
        XCTAssertTrue(board.requestedModels(for: command).isEmpty)
        do {
            _ = try await client.applyWorkspace(command, to: board, providerKeys: keys)
            XCTFail("A private chat may not start a group round")
        } catch RACPClientError.server(let code, _) { XCTAssertEqual(code, .invalidArgument) }
        XCTAssertEqual(socket.requests().count, 2)
        await client.stop()
        await socket.close()
    }

    func testManualRoutineRequiresCapabilityAndOnlySendsSavedBindingForOneOccurrence() async throws {
        let socket = WorkspaceWireSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: nil)
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }
        let board = try savedRoutineBoard(enabled: false)
        let command = WorkspaceCommand(.runRoutineNow, id: "rt")
        let key = WorkspaceProviderKey(providerId: "saved", baseUrl: "https://saved.invalid", apiKey: "temporary-fixture-only")
        XCTAssertEqual(board.requestedModels(for: command).map(\.providerId), ["saved"])
        XCTAssertEqual(try JSONDecoder().decode(WorkspaceCommand.self, from: JSONEncoder().encode(command)), command)
        for supported in [false, true] {
            await client.setServerInfoForTesting(.init(protocolVersion: RACPInitializeParams.protocolVersion,
                serverName: "pi-adaptor", serverVersion: "0.4.2", hostId: "h", connectionId: "c", roles: ["owner"],
                capabilities: .object(["workspace": .bool(true), "workspaceSoloRoutines": .bool(true),
                    "workspaceRoutineRunNow": .bool(supported)])))
            do {
                _ = try await client.applyWorkspace(command, to: board, providerKeys: [key])
                XCTAssertTrue(supported)
                let params = try XCTUnwrap(socket.requests().last?.params)
                XCTAssertEqual(Set(params.keys), ["projectId", "expectedRevision", "action", "id", "key", "providerKeys"])
                XCTAssertEqual(params["action"], .string("runRoutineNow"))
                XCTAssertEqual(params["key"], .string(command.key))
                XCTAssertEqual(params["id"], .string("rt"))
                XCTAssertEqual(params["expectedRevision"], .integer(9))
            } catch RACPClientError.server(let code, _) {
                XCTAssertFalse(supported)
                XCTAssertEqual(code, .capabilityUnavailable)
                XCTAssertTrue(socket.requests().isEmpty)
            }
        }
        await client.stop()
        await socket.close()
    }

    func testRoutineEditsRequireHostSupportAndUseOnlyTheFrozenCredential() async throws {
        let socket = WorkspaceWireSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: nil)
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }
        let board = try savedRoutineBoard(enabled: true)
        let key = WorkspaceProviderKey(providerId: "saved", baseUrl: "https://saved.invalid", apiKey: "ephemeral-only")
        var edit = WorkspaceCommand(.editRoutine, id: "rt")
        edit.nextAt = 1_900_000_020_000
        edit.criteria = []
        edit.goal = "Second"
        edit.schedule = .weekly
        edit.toolPolicy = .fullAccess
        XCTAssertEqual(board.requestedModels(for: edit).map(\.providerId), ["saved"])
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(edit), as: UTF8.self).contains(key.apiKey))
        for enabled in [false, true] {
            await client.setServerInfoForTesting(.init(protocolVersion: RACPInitializeParams.protocolVersion,
                serverName: "pi-adaptor", serverVersion: "0.4.2", hostId: "h", connectionId: "c", roles: ["owner"],
                capabilities: .object(["workspace": .bool(true), "workspaceSoloRoutines": .bool(true),
                    "workspaceRoutineEdit": .bool(enabled), "workspaceFullAccess": .bool(true)])))
            do {
                _ = try await client.applyWorkspace(edit, to: board, providerKeys: [key])
                XCTAssertTrue(enabled)
                let params = try XCTUnwrap(socket.requests().last?.params)
                XCTAssertEqual(params["action"], .string("editRoutine"))
                XCTAssertEqual(params["id"], .string("rt"))
                XCTAssertEqual(params["criteria"], .array([]))
                XCTAssertEqual(params["expectedRevision"], .integer(9))
                XCTAssertEqual(params["schedule"], .string("weekly"))
                XCTAssertEqual(params["toolPolicy"], .string("full_access"))
                XCTAssertNotNil(params["providerKeys"])
                XCTAssertNil(params["enabled"])
                XCTAssertNil(params["topicId"])
            } catch RACPClientError.server(let code, _) {
                XCTAssertFalse(enabled)
                XCTAssertEqual(code, .capabilityUnavailable)
                XCTAssertTrue(socket.requests().isEmpty)
            }
        }
        await client.stop()
        await socket.close()
    }

    func testSoloRoutineCredentialBindingAndRemoteNoticeResolution() async throws {
        let socket = WorkspaceWireSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: nil)
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }
        let board = try JSONDecoder().decode(WorkspaceBoard.self, from: Data(#"""
        {"projectId":"p1","revision":2,"supportsBotModels":true,"bots":[{"id":"dev","name":"Dev","prompt":"","skill":"",
         "providerId":"pinned","baseUrl":"https://pinned.invalid","modelId":"m","thinking":"","version":1}],
         "teams":[],"topics":[],"runs":[],"memories":[],"routines":[],"delegations":[]}
        """#.utf8))
        var command = WorkspaceCommand(.routine)
        command.dispatch = "direct"
        command.botId = "dev"
        command.name = "weekdays"
        command.providerId = "default"
        command.baseUrl = "https://default.invalid"
        command.modelId = "other"
        command.schedule = .weekdays
        command.notifyOnResult = false
        let key = WorkspaceProviderKey(providerId: "pinned", baseUrl: "https://pinned.invalid", apiKey: "memory-only")
        XCTAssertEqual(board.requestedModels(for: command).map(\.providerId), ["pinned"])
        let saved = try JSONEncoder().encode(command)
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains(key.apiKey))
        XCTAssertEqual(try JSONDecoder().decode(WorkspaceCommand.self, from: saved), command)
        for enabled in [false, true] {
            await client.setServerInfoForTesting(RACPServerInfo(protocolVersion: RACPInitializeParams.protocolVersion,
                serverName: "pi-adaptor", serverVersion: "0.4.2", hostId: "h", connectionId: "c", roles: ["owner"],
                capabilities: .object(["workspace": .bool(true), "workspaceSoloRoutines": .bool(enabled), "taskNotifications": .bool(true)])))
            do {
                _ = try await client.applyWorkspace(command, to: board, providerKeys: [key])
                XCTAssertTrue(enabled)
                let params = try XCTUnwrap(socket.requests().last?.params)
                XCTAssertEqual(params["schedule"], .string("weekdays"))
                XCTAssertEqual(params["notifyOnResult"], .bool(false))
                XCTAssertNil(params["teamId"])
                XCTAssertNotNil(params["providerKeys"])
            } catch RACPClientError.server(let code, _) {
                XCTAssertFalse(enabled)
                XCTAssertEqual(code, .capabilityUnavailable)
                XCTAssertTrue(socket.requests().isEmpty)
            }
        }
        let locator = UUID().uuidString.lowercased()
        let link = try XCTUnwrap(URL(string: "pi-ios://task/0123456789abcdef01234567/" + locator))
        let route = try XCTUnwrap(TaskNotificationRoute(url: link))
        guard case .workspace(let notice) = try await client.resolveNotificationTarget(route) else { return XCTFail() }
        XCTAssertEqual(notice.projectId, "p1")
        XCTAssertEqual(notice.topicId, "t1")
        XCTAssertEqual(notice.runId, "r1")
        XCTAssertEqual(socket.requests().last?.params["locator"], .string(locator))
        for invalid in [#"{"workspace":{"projectId":"","topicId":"t1","runId":"r1"}}"#,
                        #"{"workspace":{"projectId":"p1","topicId":"t1","runId":"r1"},"actionable":true}"#] {
            XCTAssertThrowsError(try JSONDecoder().decode(ResolvedNotificationTarget.self, from: Data(invalid.utf8)))
        }
        await client.stop()
        await socket.close()
    }

    func testFullAccessRequiresAnExplicitHostCapability() async throws {
        let socket = WorkspaceWireSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: nil)
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }
        let board = try JSONDecoder().decode(WorkspaceBoard.self, from: Data("""
        {"projectId":"p1","revision":2,"bots":[],"teams":[],"topics":[],"runs":[],"memories":[],"routines":[],"delegations":[]}
        """.utf8))
        var command = WorkspaceCommand(.edit, id: "r1")
        command.toolPolicy = .fullAccess
        for enabled in [false, true] {
            let info = RACPServerInfo(protocolVersion: RACPInitializeParams.protocolVersion,
                serverName: "pi-adaptor", serverVersion: "0.4.2", hostId: "h", connectionId: "c", roles: ["owner"],
                capabilities: .object(["workspace": .bool(true), "workspaceTools": .bool(true), "workspaceFullAccess": .bool(enabled)]))
            await client.setServerInfoForTesting(info)
            do {
                _ = try await client.applyWorkspace(command, to: board)
                XCTAssertTrue(enabled)
                XCTAssertEqual(socket.requests().last?.params["toolPolicy"], .string("full_access"))
            } catch RACPClientError.server(let code, _) {
                XCTAssertFalse(enabled)
                XCTAssertEqual(code, .capabilityUnavailable)
                XCTAssertTrue(socket.requests().isEmpty)
            }
        }
        await client.stop()
        await socket.close()
    }

    func testEphemeralAndDurableWorkspaceHostEventsRouteCorrectly() async throws {
        let socket = WorkspaceWireSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: nil)
        await client.setOnlineForTesting(route: .direct)
        await client.installHostSubscriptionForTesting("sub_host", starting: RACPCursor(epoch: "ep_1", sequence: 10))
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }

        let updates = await client.stream()
        var iterator = updates.makeAsyncIterator()

        // 1. Ephemeral workspace.actor.delta (afterSequence only, durableSequence == nil):
        // must be emitted directly without advancing durable cursor or sending ACK.
        let deltaFrame = """
        {"jsonrpc":"2.0","method":"events/event","params":{"event":{"scope":"host","kind":"workspace.actor.delta","epoch":"ep_1","afterSequence":10,"payload":{"projectId":"p1","runId":"r1","topicId":"t1","stepId":"s1","botId":"b1","delta":"chunk-1"}}}}
        """
        await client.receiveForTesting(Data(deltaFrame.utf8))
        let firstUpdate = await iterator.next()
        guard case .workspaceEvent(.actorDelta(let delta)) = firstUpdate else {
            return XCTFail("expected ephemeral actorDelta, got \(String(describing: firstUpdate))")
        }
        XCTAssertEqual(delta.delta, "chunk-1")
        let cursorAfterDelta = await client.hostCursorForTesting()
        XCTAssertEqual(cursorAfterDelta, RACPCursor(epoch: "ep_1", sequence: 9), "ephemeral event must not advance durable host cursor")

        // 2. Ephemeral workspace.actor.tool (afterSequence only):
        let toolFrame = """
        {"jsonrpc":"2.0","method":"events/event","params":{"event":{"scope":"host","kind":"workspace.actor.tool","epoch":"ep_1","afterSequence":10,"payload":{"projectId":"p1","runId":"r1","topicId":"t1","stepId":"s1","botId":"b1","toolCallId":"tc1","toolName":"read_file","status":"running","inputSummary":"README.md"}}}}
        """
        await client.receiveForTesting(Data(toolFrame.utf8))
        let secondUpdate = await iterator.next()
        guard case .workspaceEvent(.actorTool(let tool)) = secondUpdate else {
            return XCTFail("expected ephemeral actorTool, got \(String(describing: secondUpdate))")
        }
        XCTAssertEqual(tool.toolCallId, "tc1")
        let cursorAfterTool = await client.hostCursorForTesting()
        XCTAssertEqual(cursorAfterTool, RACPCursor(epoch: "ep_1", sequence: 9))
        XCTAssertTrue(socket.acks().isEmpty, "ephemeral workspace events must not schedule events/ack")

        // 3. Durable workspace.actor.started (sequence: 10):
        // advances cursor, suppresses duplicates, ACKs, and must NOT emit .hostChanged.
        let startedFrame = """
        {"jsonrpc":"2.0","method":"events/event","params":{"event":{"scope":"host","kind":"workspace.actor.started","epoch":"ep_1","sequence":10,"payload":{"projectId":"p1","runId":"r1","topicId":"t1","stepId":"s1","botId":"b1","kind":"write","attempt":1,"taskRevision":0,"modelId":"m1","providerId":"prov1"}}}}
        """
        await client.receiveForTesting(Data(startedFrame.utf8))
        // Duplicate sequence 10 must be suppressed.
        await client.receiveForTesting(Data(startedFrame.utf8))

        let runUpdatedFrame = """
        {"jsonrpc":"2.0","method":"events/event","params":{"event":{"scope":"host","kind":"workspace.run.updated","epoch":"ep_1","sequence":11,"payload":{"projectId":"p1","runId":"r1","topicId":"t1","status":"running","stage":"write","note":"working","requests":1,"tokens":50,"elapsed":200,"repairs":0,"revision":2}}}}
        """
        await client.receiveForTesting(Data(runUpdatedFrame.utf8))

        let thirdUpdate = await iterator.next()
        guard case .workspaceEvent(.actorStarted(let started)) = thirdUpdate else {
            return XCTFail("expected durable actorStarted, got \(String(describing: thirdUpdate))")
        }
        XCTAssertEqual(started.stepId, "s1")

        let fourthUpdate = await iterator.next()
        guard case .workspaceEvent(.runUpdated(let runUpdate)) = fourthUpdate else {
            return XCTFail("expected durable runUpdated (with duplicate started suppressed and no hostChanged), got \(String(describing: fourthUpdate))")
        }
        XCTAssertEqual(runUpdate.revision, 2)
        let finalCursor = await client.hostCursorForTesting()
        XCTAssertEqual(finalCursor, RACPCursor(epoch: "ep_1", sequence: 11))

        let deadline = ContinuousClock.now + .seconds(2)
        while socket.acks().last?.sequence != 11, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(socket.acks().last, WorkspaceRecordedAck(subscriptionId: "sub_host", sequence: 11))

        await client.stop()
        await socket.close()
    }

    func testApproveWorkspaceToolAndProjectFilesAndTopicSettingsWirePayloads() async throws {
        let socket = WorkspaceWireSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: nil)
        await client.setOnlineForTesting(route: .direct)
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }

        // Missing capabilities fail closed before sending any wire request.
        await client.setServerInfoForTesting(RACPServerInfo(
            protocolVersion: "2.0.0",
            serverName: "pi-adaptor",
            serverVersion: "0.4.0",
            hostId: "h1",
            connectionId: "c1",
            roles: ["owner"],
            capabilities: .object(["workspace": .bool(true)])
        ))
        do {
            _ = try await client.approveWorkspaceTool(projectID: "p1", approvalID: "ap1", decision: .allowOnce, expectedRevision: 4)
            XCTFail("expected capabilityUnavailable without workspaceTools")
        } catch let error as RACPClientError {
            XCTAssertEqual(error, .server(code: .capabilityUnavailable, message: "当前主机不支持工具审批"))
        }
        do {
            _ = try await client.projectFiles(projectID: "p1", query: "App")
            XCTFail("expected capabilityUnavailable without projectFiles")
        } catch let error as RACPClientError {
            XCTAssertEqual(error, .server(code: .capabilityUnavailable, message: nil))
        }
        XCTAssertTrue(socket.requests().isEmpty)

        // Enable full Bots 2.0 capabilities.
        await client.setServerInfoForTesting(RACPServerInfo(
            protocolVersion: "2.0.0",
            serverName: "pi-adaptor",
            serverVersion: "0.5.0",
            hostId: "h1",
            connectionId: "c1",
            roles: ["owner"],
            capabilities: .object([
                "workspace": .bool(true),
                "workspaceTools": .bool(true),
                "workspaceStreaming": .bool(true),
                "projectFiles": .bool(true),
            ])
        ))

        let approvalReply = try await client.approveWorkspaceTool(
            projectID: "p1",
            approvalID: "ap1",
            decision: .allowTask,
            expectedRevision: 7
        )
        XCTAssertEqual(approvalReply, WorkspaceApprovalResponse(resolved: true, alreadyResolved: false))
        let approveWire = try XCTUnwrap(socket.requests().last)
        XCTAssertEqual(approveWire.method, "workspace/approve")
        XCTAssertEqual(approveWire.params["projectId"], .string("p1"))
        XCTAssertEqual(approveWire.params["approvalId"], .string("ap1"))
        XCTAssertEqual(approveWire.params["decision"], .string("allow_task"))
        XCTAssertEqual(approveWire.params["expectedRevision"]?.intValue, 7)

        let files = try await client.projectFiles(projectID: "p1", query: "main")
        XCTAssertEqual(files.paths, ["src/main.ts"])
        XCTAssertFalse(files.truncated)
        let filesWire = try XCTUnwrap(socket.requests().last)
        XCTAssertEqual(filesWire.method, "project/files")
        XCTAssertEqual(filesWire.params["projectId"], .string("p1"))
        XCTAssertEqual(filesWire.params["query"], .string("main"))
        XCTAssertNil(filesWire.params["sessionId"])

        // Apply .topicSettings with clearReadOnlyTools = true encodes explicit null on the wire.
        let boardData = Data("""
        {"projectId":"p1","revision":2,"bots":[],"teams":[],"topics":[],"runs":[],"memories":[],"routines":[],"delegations":[]}
        """.utf8)
        let board = try JSONDecoder().decode(WorkspaceBoard.self, from: boardData)
        var reset = WorkspaceCommand(.topicSettings, key: "k-reset")
        reset.topicId = "topic-1"
        reset.clearReadOnlyTools = true
        let updated = try await client.applyWorkspace(reset, to: board)
        XCTAssertEqual(updated.revision, 3)
        let applyWire = try XCTUnwrap(socket.requests().last)
        XCTAssertEqual(applyWire.method, "workspace/apply")
        XCTAssertEqual(applyWire.params["action"], .string("topicSettings"))
        XCTAssertEqual(applyWire.params["topicId"], .string("topic-1"))
        XCTAssertEqual(applyWire.params["readOnlyTools"], .null)
        XCTAssertNil(applyWire.params["clearReadOnlyTools"])

        await client.stop()
        await socket.close()
    }
}

private struct WorkspaceRecordedAck: Equatable, Sendable {
    let subscriptionId: String
    let sequence: Int
}

private struct WorkspaceRecordedRequest: Sendable {
    let method: String
    let params: [String: JSONValue]
}

private final class WorkspaceWireSocket: RACPSocket, @unchecked Sendable {
    let inbound: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let lock = NSLock()
    private var recordedAcks: [WorkspaceRecordedAck] = []
    private var recordedRequests: [WorkspaceRecordedRequest] = []

    init() {
        let pair = AsyncStream<Data>.makeStream()
        inbound = pair.stream
        continuation = pair.continuation
    }

    func acks() -> [WorkspaceRecordedAck] { lock.withLock { recordedAcks } }
    func requests() -> [WorkspaceRecordedRequest] { lock.withLock { recordedRequests } }

    func send(text: String) async throws {
        guard let data = text.data(using: .utf8),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["id"],
              let method = object["method"] as? String,
              let rawParams = object["params"] as? [String: Any]
        else { return }

        if method == "events/ack",
           let sub = rawParams["subscriptionId"] as? String,
           let seq = rawParams["sequence"] as? Int {
            lock.withLock { recordedAcks.append(.init(subscriptionId: sub, sequence: seq)) }
            let ackReply = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": [:]])
            continuation.yield(ackReply)
            return
        }

        let decodedParams = try JSONDecoder().decode(
            [String: JSONValue].self,
            from: JSONSerialization.data(withJSONObject: rawParams)
        )
        lock.withLock { recordedRequests.append(.init(method: method, params: decodedParams)) }

        let result: [String: Any]
        switch method {
        case "task/resolve":
            result = ["workspace": ["projectId": "p1", "topicId": "t1", "runId": "r1"]]
        case "workspace/approve":
            result = ["resolved": true, "alreadyResolved": false]
        case "project/files":
            result = ["paths": ["src/main.ts"], "truncated": false]
        case "workspace/apply":
            result = [
                "projectId": rawParams["projectId"] as? String ?? "p1",
                "revision": ((rawParams["expectedRevision"] as? Int) ?? 0) + 1,
                "bots": [], "teams": [], "topics": [], "runs": [],
                "memories": [], "routines": [], "delegations": [],
            ]
        default:
            result = [:]
        }
        let reply = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": result])
        continuation.yield(reply)
    }

    func close() async { continuation.finish() }
    func waitUntilClosed() async { await Task.yield() }
}
