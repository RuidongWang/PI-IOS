#if DEBUG
import Foundation
import XCTest
import PIiOSCore
@testable import PIiOSNet
@testable import PI_IOS

@MainActor
final class WorkspaceStreamingStoreTests: XCTestCase {
    func testArchivedRoutineNoticeOpensOnlyTheMatchingPrivateMessage() async throws {
        let hostID = UUID()
        let (connection, client, socket) = await makeOnlineConnection(hostID: hostID)
        let pump = socket.forwardInbound(to: client)
        defer {
            pump.cancel()
            Task { await client.stop(); await socket.close() }
        }
        let store = WorkspaceStore(connection: connection, hostID: hostID, projectID: "archive-project", persistsLocalState: false)
        await store.openNoticeTarget("old-run")
        XCTAssertEqual(store.routes, [.topic("private-1")])
        XCTAssertEqual(store.focusedResultMessageID, "msg-1")
        XCTAssertEqual(store.archivedResult?.run.id, "old-run")
        let topic = try XCTUnwrap(store.board?.topics.first)
        let history = await store.earlierResults(topic: topic, before: 1)
        XCTAssertEqual(history?.map(\.id), ["msg-1"])
        store.routes = []
        await store.openNoticeTarget("unrelated-run")
        XCTAssertTrue(store.routes.isEmpty)
        XCTAssertNotNil(store.error)
        store.installSnapshotForTesting(try makeBoard(projectId: "archive-project", revision: 7, runStatus: "running", runSteps: []))
        XCTAssertNil(store.archivedResult)
        XCTAssertNil(store.focusedResultMessageID)
        await store.openNoticeTarget("old-run")
        XCTAssertTrue(store.routes.isEmpty)
        XCTAssertNil(store.archivedResult)
    }

    func testParallelLiveActorsDeltaCapToolsAndZeroFlickerHandoff() async throws {
        let hostID = UUID()
        let (connection, client, socket) = await makeOnlineConnection(hostID: hostID)
        defer {
            Task {
                await client.stop()
                await socket.close()
            }
        }
        let store = WorkspaceStore(connection: connection, hostID: hostID, projectID: "proj-1", persistsLocalState: false)
        XCTAssertTrue(store.supportsStreaming)
        XCTAssertTrue(store.supportsTools)
        XCTAssertTrue(store.supportsHostShared)
        XCTAssertTrue(store.supportsProjectFiles)

        let initialBoard = try makeBoard(projectId: "proj-1", revision: 2, runStatus: "running", runSteps: [])
        store.installSnapshotForTesting(initialBoard)
        XCTAssertEqual(store.board?.revision, 2)

        // Events for another project are ignored.
        store.applyStreamEvent(.actorStarted(.init(
            projectId: "other-proj", runId: "run-1", topicId: "topic-1", stepId: "ignored-step",
            botId: "dev", kind: "write", attempt: 1, taskRevision: 0, modelId: "m1", providerId: "p1"
        )))
        XCTAssertTrue(store.activeActors.isEmpty)

        // Out-of-order delta arriving before actorStarted is preserved when actorStarted arrives.
        store.applyStreamEvent(.actorDelta(.init(
            projectId: "proj-1", runId: "run-1", topicId: "topic-1", stepId: "step-a", botId: "dev", delta: "First "
        )))
        store.applyStreamEvent(.actorStarted(.init(
            projectId: "proj-1", runId: "run-1", topicId: "topic-1", stepId: "step-a",
            botId: "dev", kind: "write", attempt: 1, taskRevision: 0, assignedTask: "写后端",
            modelId: "m1", providerId: "p1"
        )))
        // Second parallel writer on the same run.
        store.applyStreamEvent(.actorStarted(.init(
            projectId: "proj-1", runId: "run-1", topicId: "topic-1", stepId: "step-b",
            botId: "qa", kind: "write", attempt: 1, taskRevision: 0, assignedTask: "写测试",
            modelId: "m2", providerId: "p1"
        )))
        // Chat actor on the same topic (runId == "").
        store.applyStreamEvent(.actorStarted(.init(
            projectId: "proj-1", runId: "", topicId: "topic-1", stepId: "chat-1",
            botId: "pi-chief", kind: "chat", attempt: 0, taskRevision: 0, modelId: "m1", providerId: "p1"
        )))

        XCTAssertEqual(store.liveActors(forRun: "run-1").map(\.stepId), ["step-a", "step-b"])
        XCTAssertEqual(store.liveChatActors(forTopic: "topic-1").map(\.stepId), ["chat-1"])

        // Coalesce deltas and enforce 32,768 character cap.
        store.applyStreamEvent(.actorDelta(.init(
            projectId: "proj-1", runId: "run-1", topicId: "topic-1", stepId: "step-a", botId: "dev", delta: "Second"
        )))
        XCTAssertEqual(store.activeActors["step-a"]?.text, "First Second")
        XCTAssertEqual(store.activeActors["step-a"]?.assignedTask, "写后端")

        let hugeChunk = String(repeating: "x", count: 40_000)
        store.applyStreamEvent(.actorDelta(.init(
            projectId: "proj-1", runId: "run-1", topicId: "topic-1", stepId: "step-b", botId: "qa", delta: hugeChunk
        )))
        XCTAssertEqual(store.activeActors["step-b"]?.text.count, 32_768)

        // Tool upsert merges inputSummary with completed outputPreview/durationMs and caps at 24 tools.
        store.applyStreamEvent(.actorTool(.init(
            projectId: "proj-1", runId: "run-1", topicId: "topic-1", stepId: "step-a", botId: "dev",
            toolCallId: "tc-0", toolName: "read_file", status: "running", inputSummary: "README.md"
        )))
        store.applyStreamEvent(.actorTool(.init(
            projectId: "proj-1", runId: "run-1", topicId: "topic-1", stepId: "step-a", botId: "dev",
            toolCallId: "tc-0", toolName: "read_file", status: "completed", outputPreview: "# Spec", durationMs: 18
        )))
        let mergedTool = try XCTUnwrap(store.activeActors["step-a"]?.tools.first)
        XCTAssertEqual(mergedTool.inputSummary, "README.md")
        XCTAssertEqual(mergedTool.outputPreview, "# Spec")
        XCTAssertEqual(mergedTool.durationMs, 18)
        XCTAssertEqual(mergedTool.status, "completed")

        for i in 1...30 {
            store.applyStreamEvent(.actorTool(.init(
                projectId: "proj-1", runId: "run-1", topicId: "topic-1", stepId: "step-a", botId: "dev",
                toolCallId: "tc-\(i)", toolName: "search_files", status: "completed"
            )))
        }
        XCTAssertEqual(store.activeActors["step-a"]?.tools.count, 24)

        // Zero-flicker completion handoff: actor moves from activeActors -> completedLiveSteps -> effectiveRun.steps.
        store.applyStreamEvent(.actorCompleted(.init(
            projectId: "proj-1", runId: "run-1", topicId: "topic-1", stepId: "step-a", botId: "dev",
            kind: "write", passed: true, summary: "完成", text: "最终实现正文",
            evidence: ["编译通过"],
            tools: [.init(id: "tc-0", name: "read_file", status: "completed", inputSummary: "README.md", outputPreview: "# Spec", durationMs: 18)],
            tokens: 420, durationMs: 1200
        )))
        XCTAssertNil(store.activeActors["step-a"])
        XCTAssertEqual(store.liveActors(forRun: "run-1").map(\.stepId), ["step-b"])
        let runBeforeSnapshot = try XCTUnwrap(store.board?.runs.first)
        let effectiveBefore = store.effectiveRun(runBeforeSnapshot)
        XCTAssertEqual(effectiveBefore.steps.map(\.id), ["step-a"])
        XCTAssertEqual(effectiveBefore.steps.first?.text, "最终实现正文")
        XCTAssertEqual(effectiveBefore.steps.first?.tools?.first?.name, "read_file")

        // Snapshot reconciliation drops completedLiveSteps already present in authoritative run.steps without duplicates.
        let persistedStep: [String: Any] = [
            "id": "step-a", "kind": "write", "author": "dev", "digest": "d-a", "text": "最终实现正文",
            "taskRevision": 0, "attempt": 1, "at": 2000, "tokens": 420, "passed": true, "evidence": ["编译通过"],
        ]
        let syncedBoard = try makeBoard(projectId: "proj-1", revision: 3, runStatus: "running", runSteps: [persistedStep])
        store.installSnapshotForTesting(syncedBoard)
        XCTAssertNil(store.completedLiveSteps["run-1"])
        let runAfterSnapshot = try XCTUnwrap(store.board?.runs.first)
        XCTAssertEqual(store.effectiveRun(runAfterSnapshot).steps.map(\.id), ["step-a"])
    }

    func testRunPatchesApprovalsAndSnapshotReconciliation() async throws {
        let hostID = UUID()
        let (connection, client, socket) = await makeOnlineConnection(hostID: hostID)
        let pump = socket.forwardInbound(to: client)
        defer {
            pump.cancel()
            Task {
                await client.stop()
                await socket.close()
            }
        }
        let store = WorkspaceStore(connection: connection, hostID: hostID, projectID: "proj-1", persistsLocalState: false)
        let initialBoard = try makeBoard(projectId: "proj-1", revision: 4, runStatus: "running", runSteps: [])
        store.installSnapshotForTesting(initialBoard)

        // Stale runUpdated (< board.revision) is ignored.
        store.applyStreamEvent(.runUpdated(.init(
            projectId: "proj-1", runId: "run-1", topicId: "topic-1", status: "failed", stage: "write",
            note: "stale", requests: 99, tokens: 99, elapsed: 99, repairs: 1, revision: 3
        )))
        XCTAssertTrue(store.liveRunPatches.isEmpty)

        // Fresh runUpdated (>= board.revision) overlays effectiveRun.
        let assignment = WorkspaceBoard.Assignment(
            writers: [.init(botId: "dev", task: "写代码")],
            testerId: "qa",
            reviewerId: "review"
        )
        store.applyStreamEvent(.runUpdated(.init(
            projectId: "proj-1", runId: "run-1", topicId: "topic-1", status: "running", stage: "test",
            note: "测试中", requests: 5, tokens: 2400, elapsed: 9000, repairs: 1,
            assignment: assignment, changedFiles: ["Sources/App.swift"], deliveryDiff: "+hello", revision: 5
        )))
        let patched = store.effectiveRun(try XCTUnwrap(store.board?.runs.first))
        XCTAssertEqual(patched.stage, "test")
        XCTAssertEqual(patched.requests, 5)
        XCTAssertEqual(patched.tokens, 2400)
        XCTAssertEqual(patched.assignment, assignment)
        XCTAssertEqual(patched.changedFiles, ["Sources/App.swift"])
        XCTAssertEqual(patched.deliveryDiff, "+hello")

        // Snapshot with revision >= patch.revision drops liveRunPatches.
        let newerBoard = try makeBoard(projectId: "proj-1", revision: 5, runStatus: "running", runSteps: [])
        store.installSnapshotForTesting(newerBoard)
        XCTAssertTrue(store.liveRunPatches.isEmpty)

        // Approval requested & sorted by revision, scoped by topic & run.
        let secondApproval = WorkspaceBoard.PendingApproval(
            approvalId: "ap-2", projectId: "proj-1", runId: "run-1", topicId: "topic-1", stepId: "s1",
            botId: "dev", botName: "开发", toolName: "run_command", risk: .high,
            summary: "rm build", inputPreview: "{}", taskRevision: 0, revision: 9, expiresAt: 9_999_999
        )
        let firstApproval = WorkspaceBoard.PendingApproval(
            approvalId: "ap-1", projectId: "proj-1", runId: "run-1", topicId: "topic-1", stepId: "s1",
            botId: "dev", botName: "开发", toolName: "write_file", risk: .medium,
            summary: "edit file", inputPreview: "{}", taskRevision: 0, revision: 6, expiresAt: 9_999_999
        )
        store.applyStreamEvent(.approvalRequested(.init(
            projectId: "proj-1", runId: "run-1", topicId: "topic-1", botId: "dev", approval: secondApproval
        )))
        store.applyStreamEvent(.approvalRequested(.init(
            projectId: "proj-1", runId: "run-1", topicId: "topic-1", botId: "dev", approval: firstApproval
        )))
        XCTAssertEqual(store.approvals(forTopic: "topic-1").map(\.approvalId), ["ap-1", "ap-2"])
        XCTAssertEqual(store.approvals(forRun: "run-1").map(\.approvalId), ["ap-1", "ap-2"])

        // Respond to approval via RPC succeeds and removes approval.
        await store.respondToApproval(firstApproval, decision: .allowOnce)
        XCTAssertEqual(store.pendingApprovals.map(\.approvalId), ["ap-2"])
        XCTAssertTrue(store.approvingIDs.isEmpty)
        XCTAssertNil(store.error)

        // Stale approval response removes approval gracefully without showing error alert.
        socket.setNextApproveError(code: "APPROVAL_STALE")
        await store.respondToApproval(secondApproval, decision: .allowTask)
        XCTAssertTrue(store.pendingApprovals.isEmpty)
        XCTAssertNil(store.error)

        // approvalResolved event removes matching approval.
        store.applyStreamEvent(.approvalRequested(.init(
            projectId: "proj-1", runId: "run-1", topicId: "topic-1", botId: "dev", approval: firstApproval
        )))
        store.applyStreamEvent(.approvalResolved(.init(
            projectId: "proj-1", runId: "run-1", topicId: "topic-1", botId: "dev", approvalId: "ap-1", status: "denied"
        )))
        XCTAssertTrue(store.pendingApprovals.isEmpty)

        // searchProjectFiles delegates to connection.projectFiles and rejects library scope.
        let files = try await store.searchProjectFiles(query: "App")
        XCTAssertEqual(files.paths, ["Sources/App.swift"])

        let libraryStore = WorkspaceStore(
            connection: connection,
            hostID: hostID,
            projectID: WorkspaceBoard.libraryProjectID,
            persistsLocalState: false
        )
        do {
            _ = try await libraryStore.searchProjectFiles(query: "App")
            XCTFail("library store must not query project files")
        } catch let error as RACPClientError {
            XCTAssertEqual(error, .notConnected)
        }

        // Describe handles .topicSettings.
        XCTAssertEqual(
            WorkspaceStore.describe(WorkspaceCommand(.topicSettings), board: initialBoard),
            "更新讨论工具设置"
        )
    }

    func testReadMergesIndependentApprovalsWhileAnotherDeviceResolvesOne() async throws {
        let hostID = UUID()
        let (connection, client, socket) = await makeOnlineConnection(hostID: hostID)
        let pump = socket.forwardInbound(to: client)
        defer {
            pump.cancel()
            Task { await client.stop(); await socket.close() }
        }
        let store = WorkspaceStore(connection: connection, hostID: hostID, projectID: "proj-1", persistsLocalState: false)
        let live = WorkspaceBoard.PendingApproval(
            approvalId: "live", projectId: "proj-1", runId: "run-1", topicId: "topic-1", stepId: "s3",
            botId: "dev", botName: "开发", toolName: "edit", risk: .medium, summary: "edit", inputPreview: "{}",
            taskRevision: 0, revision: 3, expiresAt: 9_999_999
        )
        socket.interceptNextRead {
            store.applyStreamEvent(.approvalResolved(.init(projectId: "proj-1", runId: "run-1", topicId: "topic-1",
                                                           botId: "dev", approvalId: "resolved", status: "denied")))
            store.applyStreamEvent(.approvalRequested(.init(projectId: "proj-1", runId: "run-1", topicId: "topic-1",
                                                            botId: "dev", approval: live)))
        }
        await store.refresh()
        XCTAssertEqual(store.pendingApprovals.map(\.approvalId), ["independent", "live"])
        store.applyStreamEvent(.runUpdated(.init(projectId: "proj-1", runId: "run-1", topicId: "topic-1", status: "paused",
                                                  stage: "test", note: "", requests: 5, tokens: 2400, elapsed: 9000, repairs: 1, revision: 6)))
        XCTAssertTrue(store.pendingApprovals.isEmpty)
    }

    func testSnapshotReconciliationSeedsActiveActorsAndPreservesLongerLivePrefix() async throws {
        let hostID = UUID()
        let (connection, client, socket) = await makeOnlineConnection(hostID: hostID)
        defer {
            Task {
                await client.stop()
                await socket.close()
            }
        }
        let store = WorkspaceStore(connection: connection, hostID: hostID, projectID: "proj-1", persistsLocalState: false)
        let seedBoard = try makeBoard(
            projectId: "proj-1",
            revision: 1,
            runStatus: "running",
            runSteps: [],
            activeActors: [[
                "projectId": "proj-1", "runId": "run-1", "topicId": "topic-1", "stepId": "live-1",
                "botId": "dev", "kind": "write", "attempt": 1, "taskRevision": 0,
                "modelId": "m1", "providerId": "p1", "startedAt": 5000, "text": "Hello",
                "tools": [["toolCallId": "tc-1", "toolName": "read_file", "status": "running"]],
            ]],
            pendingApprovals: [[
                "approvalId": "ap-seed", "projectId": "proj-1", "runId": "run-1", "topicId": "topic-1",
                "stepId": "live-1", "botId": "dev", "botName": "开发", "toolName": "write_file",
                "risk": "medium", "summary": "edit", "inputPreview": "{}", "taskRevision": 0,
                "revision": 2, "expiresAt": 9_999_999,
            ]]
        )
        store.installSnapshotForTesting(seedBoard)
        XCTAssertEqual(store.activeActors["live-1"]?.text, "Hello")
        XCTAssertEqual(store.pendingApprovals.map(\.approvalId), ["ap-seed"])

        // Local live stream advances ahead of next snapshot.
        store.applyStreamEvent(.actorDelta(.init(
            projectId: "proj-1", runId: "run-1", topicId: "topic-1", stepId: "live-1", botId: "dev", delta: " world!"
        )))
        store.applyStreamEvent(.actorTool(.init(
            projectId: "proj-1", runId: "run-1", topicId: "topic-1", stepId: "live-1", botId: "dev",
            toolCallId: "tc-1", toolName: "read_file", status: "completed", outputPreview: "ok", durationMs: 9
        )))
        let slightlyOlderTextSnapshot = try makeBoard(
            projectId: "proj-1",
            revision: 2,
            runStatus: "running",
            runSteps: [],
            activeActors: [[
                "projectId": "proj-1", "runId": "run-1", "topicId": "topic-1", "stepId": "live-1",
                "botId": "dev", "kind": "write", "attempt": 1, "taskRevision": 0,
                "modelId": "m1", "providerId": "p1", "startedAt": 5000, "text": "Hello",
                "tools": [["toolCallId": "tc-1", "toolName": "read_file", "status": "running"]],
            ]],
            pendingApprovals: []
        )
        store.installSnapshotForTesting(slightlyOlderTextSnapshot)
        XCTAssertEqual(store.activeActors["live-1"]?.text, "Hello world!", "must not regress live streamed text")
        XCTAssertEqual(store.activeActors["live-1"]?.tools.first?.status, "completed")
        XCTAssertTrue(store.pendingApprovals.isEmpty)

        // Once the step is persisted in runs.steps, activeActors drops it even if snapshot still lists it.
        let finalizedSnapshot = try makeBoard(
            projectId: "proj-1",
            revision: 3,
            runStatus: "approval",
            runSteps: [[
                "id": "live-1", "kind": "write", "author": "dev", "digest": "d1", "text": "Hello world!",
                "taskRevision": 0, "attempt": 1, "at": 6000, "tokens": 100, "passed": true, "evidence": [],
            ]],
            activeActors: [],
            pendingApprovals: []
        )
        store.installSnapshotForTesting(finalizedSnapshot)
        XCTAssertTrue(store.activeActors.isEmpty)
    }

    private func makeOnlineConnection(hostID: UUID) async -> (ConnectionModel, RACPClient, StoreTestSocket) {
        let socket = StoreTestSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: nil)
        let cache = SessionCacheStore(offlineCacheLimit: 50, inMemory: .init())
        let connection = ConnectionModel(cacheStoreOverride: cache)
        connection.installConnectionPiecesForTesting(oldClient: client, hostID: hostID)
        let info = RACPServerInfo(
            protocolVersion: RACPInitializeParams.protocolVersion,
            serverName: "pi-adaptor",
            serverVersion: "0.5.0",
            hostId: "host-1",
            connectionId: "conn-1",
            roles: ["owner"],
            capabilities: .object([
                "workspace": .bool(true),
                "workspaceStreaming": .bool(true),
                "workspaceTools": .bool(true),
                "workspaceHostShared": .bool(true),
                "workspaceSoloRoutines": .bool(true),
                "projectFiles": .bool(true),
            ])
        )
        connection.info = info
        await client.setOnlineForTesting(route: .direct)
        await client.setServerInfoForTesting(info)
        return (connection, client, socket)
    }

    private func makeBoard(
        projectId: String,
        revision: Int,
        runStatus: String,
        runSteps: [[String: Any]],
        activeActors: [[String: Any]] = [],
        pendingApprovals: [[String: Any]] = []
    ) throws -> WorkspaceBoard {
        let json: [String: Any] = [
            "projectId": projectId,
            "revision": revision,
            "bots": [],
            "teams": [],
            "topics": [[
                "id": "topic-1", "name": "群聊", "botId": "", "teamId": "team-1",
                "coordinator": "dev", "members": [], "messages": [], "pending": "msg-pending",
            ]],
            "runs": [[
                "id": "run-1", "originalGoal": "实现功能", "goal": "实现功能", "path": "Sources/App.swift",
                "teamId": "team-1", "topicId": "topic-1", "coordinator": "dev",
                "providerId": "p1", "baseUrl": "https://example.invalid", "modelId": "m1",
                "status": runStatus, "stage": "write", "routineId": "", "note": "", "artifact": "",
                "digest": "", "baseline": "new:dir", "plan": "", "feedback": "",
                "parallel": false, "automatic": false, "planOnly": false, "members": [],
                "criteria": ["通过测试"], "originalCriteria": ["通过测试"],
                "maxRequests": 15, "maxTokens": 64_000, "maxSeconds": 900, "maxRepairs": 2,
                "taskRevision": 0, "attempt": 1, "requests": 1, "tokens": 100, "elapsed": 500, "repairs": 0,
                "createdAt": 1000, "startedAt": 1000, "steps": runSteps,
            ]],
            "memories": [],
            "routines": [],
            "delegations": [],
            "activeActors": activeActors,
            "pendingApprovals": pendingApprovals,
        ]
        return try JSONDecoder().decode(WorkspaceBoard.self, from: JSONSerialization.data(withJSONObject: json))
    }
}

private final class StoreTestSocket: RACPSocket, @unchecked Sendable {
    let inbound: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let lock = NSLock()
    private var nextApproveErrorCode: String?
    private var nextRead: (@MainActor @Sendable () -> Void)?

    func interceptNextRead(_ operation: @escaping @MainActor @Sendable () -> Void) {
        lock.withLock { nextRead = operation }
    }

    init() {
        let pair = AsyncStream<Data>.makeStream()
        inbound = pair.stream
        continuation = pair.continuation
    }

    func setNextApproveError(code: String?) {
        lock.withLock { nextApproveErrorCode = code }
    }

    func forwardInbound(to client: RACPClient) -> Task<Void, Never> {
        Task {
            for await data in inbound { await client.receiveForTesting(data) }
        }
    }

    func send(text: String) async throws {
        guard let data = text.data(using: .utf8),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = object["id"],
              let method = object["method"] as? String
        else { return }

        if method == "workspace/approve" {
            let errorCode = lock.withLock { () -> String? in
                defer { nextApproveErrorCode = nil }
                return nextApproveErrorCode
            }
            if let errorCode {
                let err = try JSONSerialization.data(withJSONObject: [
                    "jsonrpc": "2.0",
                    "id": id,
                    "error": ["code": -32009, "message": errorCode, "data": ["code": errorCode]],
                ])
                continuation.yield(err)
                return
            }
            let reply = try JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0", "id": id, "result": ["resolved": true, "alreadyResolved": false],
            ])
            continuation.yield(reply)
            return
        }

        if method == "project/files" {
            let reply = try JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0", "id": id, "result": ["paths": ["Sources/App.swift"], "truncated": false],
            ])
            continuation.yield(reply)
            return
        }

        if method == "provider/list" {
            let reply = try JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0",
                "id": id,
                "result": ["providers": [], "revision": 1],
            ])
            continuation.yield(reply)
            return
        }

        if let params = object["params"] as? [String: Any], params["projectId"] as? String == "archive-project",
           method == "workspace/read" || method == "workspace/results" {
            let bot: [String: Any] = ["id": "dev", "name": "开发", "prompt": "", "skill": "", "version": 1, "thinking": "", "modelId": "m"]
            let topic: [String: Any] = ["id": "private-1", "name": "私聊", "botId": "dev", "teamId": "", "coordinator": "dev",
                                        "members": [bot], "messages": [], "archivedResultCount": 1]
            var page: [String: Any] = ["projectId": "archive-project"]
            if method == "workspace/read" {
                page.merge(["revision": 6, "bots": [bot], "teams": [], "topics": [topic], "runs": [], "memories": [], "routines": [],
                            "delegations": []]) { _, value in value }
            } else {
                page["topicId"] = "private-1"
                page["messages"] = [["id": "msg-1", "author": "dev", "text": "简报", "at": 1001, "tokens": 30, "routineRunId": "old-run"]]
                if let before = params["before"] { page["before"] = before }
                else {
                    page["run"] = ["id": "old-run", "originalGoal": "简报", "goal": "简报", "path": "", "teamId": "",
                        "topicId": "private-1", "resultTopicId": "private-1", "coordinator": "dev", "dispatch": "direct", "botId": "dev",
                        "providerId": "p1", "baseUrl": "https://example.invalid", "modelId": "m", "status": "completed", "stage": "write",
                        "routineId": "r", "note": "", "artifact": "简报", "digest": "", "baseline": "", "plan": "", "feedback": "",
                        "parallel": false, "automatic": true, "planOnly": false, "members": [bot], "criteria": [], "originalCriteria": [],
                        "maxRequests": 15, "maxTokens": 64000, "maxSeconds": 900, "maxRepairs": 2, "taskRevision": 0, "attempt": 0,
                        "requests": 1, "tokens": 30, "elapsed": 10, "repairs": 0, "createdAt": 1000, "startedAt": 0, "steps": []] as [String: Any]
                }
            }
            continuation.yield(try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": page]))
            return
        }

        if method == "workspace/read" {
            let params = object["params"] as? [String: Any]
            let projectId = params?["projectId"] as? String ?? "proj-1"
            let intercept = lock.withLock {
                defer { nextRead = nil }
                return nextRead
            }
            let approvals: [[String: Any]] = intercept == nil ? [] : ["resolved", "independent"].enumerated().map { index, name in
                ["approvalId": name, "projectId": projectId, "runId": "run-1", "topicId": "topic-1", "stepId": name,
                 "botId": "dev", "botName": "开发", "toolName": "edit", "risk": "medium", "summary": "edit",
                 "inputPreview": "{}", "taskRevision": 0, "revision": index + 1, "expiresAt": 9_999_999]
            }
            await intercept?()
            let reply = try JSONSerialization.data(withJSONObject: [
                "jsonrpc": "2.0",
                "id": id,
                "result": [
                    "projectId": projectId, "revision": 5,
                    "bots": [], "teams": [], "topics": [],
                    "runs": [[
                        "id": "run-1", "originalGoal": "实现功能", "goal": "实现功能", "path": "Sources/App.swift",
                        "teamId": "team-1", "topicId": "topic-1", "coordinator": "dev",
                        "providerId": "p1", "baseUrl": "https://example.invalid", "modelId": "m1",
                        "status": "running", "stage": "test", "routineId": "", "note": "测试中", "artifact": "",
                        "digest": "", "baseline": "new:dir", "plan": "", "feedback": "",
                        "parallel": false, "automatic": false, "planOnly": false, "members": [],
                        "criteria": ["通过测试"], "originalCriteria": ["通过测试"],
                        "maxRequests": 15, "maxTokens": 64_000, "maxSeconds": 900, "maxRepairs": 2,
                        "taskRevision": 0, "attempt": 1, "requests": 5, "tokens": 2400, "elapsed": 9000, "repairs": 1,
                        "createdAt": 1000, "startedAt": 1000, "steps": [],
                    ]],
                    "memories": [], "routines": [], "delegations": [],
                    "activeActors": [], "pendingApprovals": approvals,
                ],
            ])
            continuation.yield(reply)
        }
    }

    func close() async { continuation.finish() }
    func waitUntilClosed() async { await Task.yield() }
}
#endif
