import Foundation
import XCTest
@testable import PIiOSCore

final class WorkspaceB3ContractTests: XCTestCase {
    func testDecodesNewWorkspaceBoardFieldsAndLegacyFallback() throws {
        let legacyJSON: [String: Any] = [
            "projectId": "proj-1",
            "revision": 4,
            "taskBudgetDefaults": [
                "maxRequests": 12,
                "maxTokens": 32_000,
                "maxSeconds": 600,
                "maxRepairs": 1,
            ],
            "bots": [],
            "teams": [],
            "topics": [[
                "id": "topic-1",
                "name": "讨论",
                "botId": "bot-1",
                "teamId": "",
                "coordinator": "bot-1",
                "members": [],
                "messages": [],
            ]],
            "runs": [makeRunJSON(id: "run-legacy-1234", path: "README.md", baseline: "sha256:dir")],
            "memories": [],
            "routines": [[
                "id": "rt-1",
                "name": "日报",
                "timeZone": "Asia/Shanghai",
                "enabled": true,
                "nextAt": 1000,
                "intervalMinutes": 1440,
                "plan": makePlanJSON(),
            ]],
            "delegations": [],
        ]
        let legacy = try JSONDecoder().decode(
            WorkspaceBoard.self,
            from: JSONSerialization.data(withJSONObject: legacyJSON)
        )
        let legacyDefaults = try XCTUnwrap(legacy.taskBudgetDefaults)
        XCTAssertNil(legacyDefaults.toolPolicy)
        XCTAssertNil(legacyDefaults.approvalMode)
        XCTAssertNil(legacyDefaults.deliveryMode)
        XCTAssertNil(legacyDefaults.chatReadOnlyTools)
        XCTAssertEqual(legacyDefaults.effectiveToolPolicy, .readOnly)
        XCTAssertEqual(legacyDefaults.effectiveApprovalMode, .ask)
        XCTAssertEqual(legacyDefaults.effectiveDeliveryMode, .direct)
        XCTAssertTrue(legacyDefaults.effectiveChatReadOnlyTools)
        XCTAssertNil(legacy.topics.first?.readOnlyTools)
        XCTAssertNil(legacy.runs.first?.toolPolicy)
        XCTAssertNil(legacy.runs.first?.changedFiles)
        XCTAssertNil(legacy.runs.first?.deliveryDiff)
        XCTAssertNil(legacy.runs.first?.steps.first?.tools)
        XCTAssertNil(legacy.routines.first?.plan.toolPolicy)
        XCTAssertNil(legacy.activeActors)
        XCTAssertNil(legacy.pendingApprovals)

        var modernJSON = legacyJSON
        modernJSON["taskBudgetDefaults"] = [
            "maxRequests": 20,
            "maxTokens": 0,
            "maxSeconds": 1800,
            "maxRepairs": 3,
            "unlimitedRepairs": true,
            "toolPolicy": "coding",
            "approvalMode": "auto",
            "deliveryMode": "proposal",
            "chatReadOnlyTools": false,
        ]
        modernJSON["topics"] = [[
            "id": "topic-1",
            "name": "讨论",
            "botId": "bot-1",
            "teamId": "",
            "coordinator": "bot-1",
            "members": [],
            "messages": [],
            "readOnlyTools": false,
        ]]
        var modernRun = makeRunJSON(id: "run-modern-9999", path: "src/app.swift", baseline: "sha256:dir")
        modernRun["toolPolicy"] = "coding"
        modernRun["approvalMode"] = "ask"
        modernRun["deliveryMode"] = "direct"
        modernRun["changedFiles"] = ["src/app.swift", "Tests/appTests.swift"]
        modernRun["deliveryDiff"] = "--- a/src/app.swift\n+++ b/src/app.swift\n@@ -1,1 +1,1 @@\n-old\n+new"
        modernRun["steps"] = [[
            "id": "step-1",
            "kind": "write",
            "author": "dev",
            "digest": "d1",
            "text": "updated",
            "taskRevision": 1,
            "attempt": 1,
            "at": 1_700_000_000_000,
            "tokens": 350,
            "passed": true,
            "evidence": ["ok"],
            "tools": [[
                "id": "tc-1",
                "name": "edit_file",
                "status": "completed",
                "inputSummary": "src/app.swift",
                "outputPreview": "applied 1 hunk",
                "durationMs": 45,
            ]],
        ]]
        modernJSON["runs"] = [modernRun]
        var modernPlan = makePlanJSON()
        modernPlan["toolPolicy"] = "coding"
        modernPlan["approvalMode"] = "auto"
        modernPlan["deliveryMode"] = "direct"
        modernJSON["routines"] = [[
            "id": "rt-1",
            "name": "日报",
            "timeZone": "Asia/Shanghai",
            "enabled": true,
            "nextAt": 1000,
            "intervalMinutes": 1440,
            "plan": modernPlan,
        ]]
        modernJSON["activeActors"] = [[
            "projectId": "proj-1",
            "runId": "run-modern-9999",
            "topicId": "topic-1",
            "stepId": "step-live",
            "botId": "dev",
            "kind": "write",
            "attempt": 1,
            "taskRevision": 1,
            "assignedTask": "实现模块",
            "modelId": "claude-sonnet",
            "providerId": "anthropic",
            "startedAt": 1_700_000_001_000,
            "text": "正在编写",
            "tools": [[
                "toolCallId": "tc-live",
                "toolName": "read_file",
                "status": "running",
                "inputSummary": "src/app.swift",
            ]],
        ]]
        modernJSON["pendingApprovals"] = [[
            "approvalId": "appr-1",
            "projectId": "proj-1",
            "runId": "run-modern-9999",
            "topicId": "topic-1",
            "stepId": "step-live",
            "botId": "dev",
            "botName": "全栈开发",
            "toolName": "run_command",
            "risk": "high",
            "summary": "swift test",
            "inputPreview": "{\"command\":\"swift test\"}",
            "taskRevision": 1,
            "revision": 7,
            "expiresAt": 1_800_000_000_000,
        ]]

        let modern = try JSONDecoder().decode(
            WorkspaceBoard.self,
            from: JSONSerialization.data(withJSONObject: modernJSON)
        )
        let defaults = try XCTUnwrap(modern.taskBudgetDefaults)
        XCTAssertEqual(defaults.effectiveToolPolicy, .coding)
        XCTAssertEqual(defaults.effectiveApprovalMode, .auto)
        XCTAssertEqual(defaults.effectiveDeliveryMode, .proposal)
        XCTAssertFalse(defaults.effectiveChatReadOnlyTools)
        XCTAssertEqual(modern.topics.first?.readOnlyTools, false)
        let run = try XCTUnwrap(modern.runs.first)
        XCTAssertEqual(run.toolPolicy, .coding)
        XCTAssertEqual(run.approvalMode, .ask)
        XCTAssertEqual(run.deliveryMode, .direct)
        XCTAssertEqual(run.changedFiles, ["src/app.swift", "Tests/appTests.swift"])
        XCTAssertTrue(run.deliveryDiff?.contains("+new") == true)
        XCTAssertEqual(run.steps.first?.tools?.first?.name, "edit_file")
        XCTAssertEqual(run.steps.first?.tools?.first?.durationMs, 45)
        XCTAssertEqual(modern.routines.first?.plan.toolPolicy, .coding)
        XCTAssertEqual(modern.activeActors?.first?.stepId, "step-live")
        XCTAssertEqual(modern.activeActors?.first?.tools.first?.toolCallId, "tc-live")
        XCTAssertEqual(modern.pendingApprovals?.first?.risk, .high)
        XCTAssertEqual(modern.pendingApprovals?.first?.revision, 7)

        let bumped = modern.withRevision(9)
        XCTAssertEqual(bumped.revision, 9)
        XCTAssertEqual(bumped.activeActors, modern.activeActors)
        XCTAssertEqual(bumped.pendingApprovals, modern.pendingApprovals)
        XCTAssertTrue(modern.shouldReplace(legacy))
    }

    func testRunDestinationMatchesDirectAndProposalRules() throws {
        func decodeRun(id: String, path: String, baseline: String, deliveryMode: String?) throws -> WorkspaceBoard.Run {
            var json = makeRunJSON(id: id, path: path, baseline: baseline)
            if let deliveryMode { json["deliveryMode"] = deliveryMode }
            return try JSONDecoder().decode(
                WorkspaceBoard.Run.self,
                from: JSONSerialization.data(withJSONObject: json)
            )
        }

        XCTAssertEqual(
            try decodeRun(id: "abcdef129999", path: "docs/spec.md", baseline: "hash:dir", deliveryMode: "direct").destination,
            "docs/spec.md"
        )
        XCTAssertEqual(
            try decodeRun(id: "abcdef129999", path: "docs/spec.md", baseline: "hash:dir", deliveryMode: "proposal").destination,
            "docs/spec.md.abcdef12.proposal"
        )
        XCTAssertEqual(
            try decodeRun(id: "abcdef129999", path: "docs/spec.md", baseline: "new:dir", deliveryMode: "proposal").destination,
            "docs/spec.md"
        )
        XCTAssertEqual(
            try decodeRun(id: "abcdef129999", path: "docs/spec.md", baseline: "hash:dir", deliveryMode: nil).destination,
            "docs/spec.md.abcdef12.proposal"
        )
        XCTAssertEqual(
            try decodeRun(id: "abcdef129999", path: "", baseline: "document", deliveryMode: "proposal").destination,
            ""
        )
    }

    func testWorkspaceCommandTopicSettingsAndDefaultsEncodingRoundTrip() throws {
        var enable = WorkspaceCommand(.topicSettings, key: "k-enable")
        enable.topicId = "t1"
        enable.readOnlyTools = true
        let enableData = try JSONEncoder().encode(enable)
        let enableObj = try XCTUnwrap(JSONSerialization.jsonObject(with: enableData) as? [String: Any])
        XCTAssertEqual(enableObj["action"] as? String, "topicSettings")
        XCTAssertEqual(enableObj["topicId"] as? String, "t1")
        XCTAssertEqual(enableObj["readOnlyTools"] as? Bool, true)
        XCTAssertNil(enableObj["clearReadOnlyTools"])
        XCTAssertEqual(try JSONDecoder().decode(WorkspaceCommand.self, from: enableData), enable)

        var disable = WorkspaceCommand(.topicSettings, key: "k-disable")
        disable.topicId = "t1"
        disable.readOnlyTools = false
        let disableData = try JSONEncoder().encode(disable)
        let disableObj = try XCTUnwrap(JSONSerialization.jsonObject(with: disableData) as? [String: Any])
        XCTAssertEqual(disableObj["readOnlyTools"] as? Bool, false)
        XCTAssertNil(disableObj["clearReadOnlyTools"])
        XCTAssertEqual(try JSONDecoder().decode(WorkspaceCommand.self, from: disableData), disable)

        var clear = WorkspaceCommand(.topicSettings, key: "k-clear")
        clear.topicId = "t1"
        clear.clearReadOnlyTools = true
        let clearData = try JSONEncoder().encode(clear)
        let clearObj = try XCTUnwrap(JSONSerialization.jsonObject(with: clearData) as? [String: Any])
        XCTAssertTrue(clearObj.keys.contains("readOnlyTools"), "topicSettings reset must explicitly encode readOnlyTools: null")
        XCTAssertTrue(clearObj["readOnlyTools"] is NSNull)
        XCTAssertNil(clearObj["clearReadOnlyTools"], "clearReadOnlyTools must never appear on the wire")
        let decodedClear = try JSONDecoder().decode(WorkspaceCommand.self, from: clearData)
        XCTAssertEqual(decodedClear, clear)
        XCTAssertNil(decodedClear.readOnlyTools)
        XCTAssertEqual(decodedClear.clearReadOnlyTools, true)

        var defaultsCmd = WorkspaceCommand(.taskBudgetDefaults, key: "k-defaults")
        defaultsCmd.setDefaults(.init(
            maxRequests: 30,
            maxTokens: 0,
            maxSeconds: 1200,
            maxRepairs: 2,
            unlimitedRepairs: true,
            toolPolicy: .coding,
            approvalMode: .ask,
            deliveryMode: .direct,
            chatReadOnlyTools: false
        ))
        let defaultsObj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(defaultsCmd)) as? [String: Any]
        )
        XCTAssertEqual(defaultsObj["toolPolicy"] as? String, "coding")
        XCTAssertEqual(defaultsObj["approvalMode"] as? String, "ask")
        XCTAssertEqual(defaultsObj["deliveryMode"] as? String, "direct")
        XCTAssertEqual(defaultsObj["chatReadOnlyTools"] as? Bool, false)
        XCTAssertNil(defaultsObj["readOnlyTools"])

        var acceptCmd = WorkspaceCommand(.accept, id: "run-1", key: "k-accept")
        acceptCmd.digest = "abc"
        acceptCmd.applyMode = .proposal
        let acceptObj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try JSONEncoder().encode(acceptCmd)) as? [String: Any]
        )
        XCTAssertEqual(acceptObj["applyMode"] as? String, "proposal")
    }

    func testParsesAllSevenWorkspaceStreamEventsAndChangedProjectId() throws {
        func makeEvent(kind: String, body: [String: Any], ephemeral: Bool = false, scope: String = "host") throws -> RACPEvent {
            var envelope: [String: Any] = [
                "scope": scope,
                "kind": kind,
                "epoch": "ep-1",
                "payload": body,
            ]
            if ephemeral {
                envelope["afterSequence"] = 10
            } else {
                envelope["sequence"] = 11
            }
            return try JSONDecoder().decode(RACPEvent.self, from: JSONSerialization.data(withJSONObject: envelope))
        }

        let started = try XCTUnwrap(WorkspaceStreamEvent.parse(try makeEvent(kind: "workspace.actor.started", body: [
            "projectId": "p1", "runId": "r1", "topicId": "t1", "stepId": "s1", "botId": "b1",
            "kind": "write", "attempt": 1, "taskRevision": 2, "assignedTask": "实现",
            "modelId": "m1", "providerId": "prov1",
        ])))
        XCTAssertEqual(started.projectId, "p1")
        if case .actorStarted(let info) = started {
            XCTAssertEqual(info.assignedTask, "实现")
            XCTAssertEqual(info.taskRevision, 2)
        } else { XCTFail("expected actorStarted") }

        let delta = try XCTUnwrap(WorkspaceStreamEvent.parse(try makeEvent(kind: "workspace.actor.delta", body: [
            "projectId": "p1", "runId": "r1", "topicId": "t1", "stepId": "s1", "botId": "b1", "delta": "hello",
        ], ephemeral: true)))
        if case .actorDelta(let d) = delta {
            XCTAssertEqual(d.delta, "hello")
        } else { XCTFail("expected actorDelta") }

        let tool = try XCTUnwrap(WorkspaceStreamEvent.parse(try makeEvent(kind: "workspace.actor.tool", body: [
            "projectId": "p1", "runId": "r1", "topicId": "t1", "stepId": "s1", "botId": "b1",
            "toolCallId": "tc1", "toolName": "read_file", "status": "completed",
            "inputSummary": "a.swift", "outputPreview": "ok", "durationMs": 12,
        ], ephemeral: true)))
        if case .actorTool(let t) = tool {
            XCTAssertEqual(t.toolCallId, "tc1")
            XCTAssertEqual(t.durationMs, 12)
        } else { XCTFail("expected actorTool") }

        let completed = try XCTUnwrap(WorkspaceStreamEvent.parse(try makeEvent(kind: "workspace.actor.completed", body: [
            "projectId": "p1", "runId": "r1", "topicId": "t1", "stepId": "s1", "botId": "b1",
            "kind": "write", "passed": true, "summary": "done", "text": "full text",
            "evidence": ["e1"],
            "tools": [["id": "tc1", "name": "read_file", "status": "completed"]],
            "tokens": 220, "durationMs": 800,
        ])))
        if case .actorCompleted(let c) = completed {
            XCTAssertEqual(c.passed, true)
            XCTAssertEqual(c.tools?.count, 1)
            XCTAssertEqual(c.tokens, 220)
        } else { XCTFail("expected actorCompleted") }

        let requested = try XCTUnwrap(WorkspaceStreamEvent.parse(try makeEvent(kind: "workspace.approval.requested", body: [
            "projectId": "p1", "runId": "r1", "topicId": "t1", "botId": "b1",
            "approval": [
                "approvalId": "ap1", "projectId": "p1", "runId": "r1", "topicId": "t1", "stepId": "s1",
                "botId": "b1", "botName": "Dev", "toolName": "write_file", "risk": "medium",
                "summary": "write a.swift", "inputPreview": "{}", "taskRevision": 1, "revision": 3, "expiresAt": 99999,
            ],
        ])))
        if case .approvalRequested(let req) = requested {
            XCTAssertEqual(req.approval.approvalId, "ap1")
            XCTAssertEqual(req.approval.risk, .medium)
        } else { XCTFail("expected approvalRequested") }

        let resolved = try XCTUnwrap(WorkspaceStreamEvent.parse(try makeEvent(kind: "workspace.approval.resolved", body: [
            "projectId": "p1", "runId": "r1", "topicId": "t1", "botId": "b1",
            "approvalId": "ap1", "status": "allowed",
        ])))
        if case .approvalResolved(let res) = resolved {
            XCTAssertEqual(res.status, "allowed")
        } else { XCTFail("expected approvalResolved") }

        let runUpdated = try XCTUnwrap(WorkspaceStreamEvent.parse(try makeEvent(kind: "workspace.run.updated", body: [
            "projectId": "p1", "runId": "r1", "topicId": "t1", "status": "approval", "stage": "review",
            "note": "ready", "requests": 4, "tokens": 1200, "elapsed": 4000, "repairs": 0,
            "assignment": ["writers": [["botId": "b1", "task": "write"]], "testerId": "b2", "reviewerId": "b3"],
            "changedFiles": ["a.swift"], "deliveryDiff": "+line", "revision": 12,
        ])))
        if case .runUpdated(let upd) = runUpdated {
            XCTAssertEqual(upd.revision, 12)
            XCTAssertEqual(upd.assignment?.writers.first?.botId, "b1")
            XCTAssertEqual(upd.changedFiles, ["a.swift"])
            XCTAssertEqual(upd.deliveryDiff, "+line")
        } else { XCTFail("expected runUpdated") }

        XCTAssertNil(WorkspaceStreamEvent.parse(try makeEvent(kind: "host.changed", body: ["entities": ["workspace"]])))
        XCTAssertNil(WorkspaceStreamEvent.parse(try makeEvent(kind: "workspace.actor.delta", body: [
            "projectId": "p1", "runId": "r1", "topicId": "t1", "stepId": "s1", "botId": "b1", "delta": "x",
        ], scope: "session")))

        let hostChange = RACPHostChange(
            reason: .catalogChanged,
            kind: "host.changed",
            sessionId: nil,
            revision: 5,
            cursor: nil,
            payload: .object(["payload": .object(["entities": .array([.string("workspace")]), "projectId": .string("proj-42")])])
        )
        XCTAssertEqual(hostChange.changedProjectId, "proj-42")
    }

    private func makePlanJSON() -> [String: Any] {
        [
            "goal": "目标",
            "criteria": ["条件"],
            "path": "",
            "teamId": "team-1",
            "topicId": "",
            "coordinator": "bot-1",
            "providerId": "prov",
            "baseUrl": "https://example.invalid",
            "modelId": "model",
            "members": [],
            "maxRequests": 10,
            "maxTokens": 32_000,
            "maxSeconds": 600,
            "maxRepairs": 1,
            "parallel": false,
        ]
    }

    private func makeRunJSON(id: String, path: String, baseline: String) -> [String: Any] {
        [
            "id": id,
            "originalGoal": "目标",
            "goal": "目标",
            "path": path,
            "teamId": "team-1",
            "topicId": "topic-1",
            "coordinator": "bot-1",
            "providerId": "prov",
            "baseUrl": "https://example.invalid",
            "modelId": "model",
            "status": "approval",
            "stage": "review",
            "routineId": "",
            "note": "",
            "artifact": "content",
            "digest": "digest-1",
            "baseline": baseline,
            "plan": "",
            "feedback": "",
            "parallel": false,
            "automatic": false,
            "planOnly": false,
            "members": [],
            "criteria": ["条件"],
            "originalCriteria": ["条件"],
            "maxRequests": 10,
            "maxTokens": 32_000,
            "maxSeconds": 600,
            "maxRepairs": 1,
            "taskRevision": 0,
            "attempt": 1,
            "requests": 1,
            "tokens": 100,
            "elapsed": 1000,
            "repairs": 0,
            "createdAt": 100,
            "startedAt": 0,
            "steps": [],
        ]
    }
}
