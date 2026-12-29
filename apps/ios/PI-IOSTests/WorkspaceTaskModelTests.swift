import XCTest
import PIiOSCore
@testable import PI_IOS

final class WorkspaceTaskModelTests: XCTestCase {
    func testModelSelectionUsesTheCorrectProvidersAndKeepsSavedBindings() throws {
        typealias JSON = [String: Any]
        func decode<T: Decodable>(_ type: T.Type, _ data: JSON) throws -> T {
            try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: data))
        }
        func service(_ id: String, _ models: [String]) throws -> RACPV2Provider {
            try decode(RACPV2Provider.self, [
                "id": id, "name": "Service " + id, "vendorKey": "local", "type": "local", "protocol": "local",
                "baseUrl": "https://\(id).invalid", "authKind": "none", "hasApiKey": false, "isDefault": true,
                "createdAt": "", "updatedAt": "", "models": models.map { model -> JSON in
                    ["id": model, "displayName": model, "contextWindow": 64000, "maxTokens": 4096,
                     "thinkingLevels": ["low", "high"], "supportsImages": false]
                }
            ])
        }
        let a = try service("alpha", ["shared", "legacy"])
        let b = try service("beta", ["shared", "review-model"])
        func bot(_ name: String, provider: RACPV2Provider? = nil, model: String = "", thinking: String = "") -> JSON {
            var values: JSON = ["id": name, "name": name, "prompt": "role", "skill": "", "version": 1,
                                "modelId": model, "thinking": thinking]
            if let provider {
                values["providerId"] = provider.id
                values["baseUrl"] = provider.baseUrl
            }
            return values
        }
        let members = [bot("lead"), bot("qa", model: "legacy"), bot("review", provider: b, model: "review-model", thinking: "high"),
                       bot("optional", provider: b, model: "deleted")]
        var task: JSON = ["goal": "Write", "path": "", "teamId": "t", "topicId": "", "coordinator": "lead", "providerId": a.id,
                          "baseUrl": a.baseUrl, "modelId": "shared", "criteria": ["clear"], "members": members, "parallel": false,
                          "maxRequests": 15, "maxTokens": 64000, "maxSeconds": 900, "maxRepairs": 2]
        let plan = try decode(WorkspaceBoard.Plan.self, task)
        XCTAssertEqual(plan.taskModels.map(\.binding.providerId), [a.id, a.id, b.id])
        XCTAssertEqual(plan.taskModels.map(\.binding.modelId), ["shared", "legacy", "review-model"])
        let step: JSON = ["id": "s", "kind": "test", "author": "qa", "digest": "d", "text": "ok", "taskRevision": 0,
                          "attempt": 0, "at": 0, "tokens": 12, "passed": true, "evidence": [], "providerId": "old-provider",
                          "modelId": "old-model", "thinking": "low"]
        task.merge(["id": "task", "originalGoal": "Write", "originalCriteria": ["clear"], "taskRevision": 1, "attempt": 0,
                    "status": "draft", "stage": "plan", "routineId": "", "note": "", "artifact": "", "digest": "", "baseline": "",
                    "plan": "", "feedback": "", "automatic": false, "planOnly": false, "requests": 0, "tokens": 0, "elapsed": 0,
                    "repairs": 0, "createdAt": 1, "startedAt": 0, "steps": [step]] as JSON) { _, value in value }
        let team: JSON = ["id": "t", "version": 1, "name": "Team", "coordinator": "lead", "members": ["lead", "qa", "review", "optional"]]
        func snapshot(_ bots: [JSON]) throws -> WorkspaceBoard {
            try decode(WorkspaceBoard.self, ["revision": 1, "chiefId": "lead", "supportsBotModels": true, "projectId": "p",
                                              "bots": bots, "teams": [team], "topics": [], "runs": [task],
                                              "memories": [], "routines": [], "delegations": []])
        }
        let board = try snapshot(members)
        var draft = WorkspaceTaskDraft(seed: .init(teamID: "t", goal: "Write"), board: board, provider: a, model: "shared")
        draft.criteria = "clear"
        XCTAssertNil(draft.issue(board: board, provider: a, providers: [a, b]))
        XCTAssertNotNil(draft.issue(board: board, provider: a, providers: [a]))
        var changed = b
        changed.baseUrl = "https://changed.invalid"
        XCTAssertNotNil(draft.issue(board: board, provider: a, providers: [a, changed]))
        changed = b
        changed.models[1].thinkingLevels = ["low"]
        XCTAssertNotNil(draft.issue(board: board, provider: a, providers: [a, changed]))
        draft.parallel = true
        XCTAssertNotNil(draft.issue(board: board, provider: a, providers: [a, b]))

        var current = members
        current[2] = bot("review", provider: b, model: "shared", thinking: "low")
        let newer = try snapshot(current)
        draft.select(.direct, board: newer)
        draft.botID = "review"
        XCTAssertNil(draft.issue(board: newer, provider: nil, providers: [b]))
        let command = draft.command(provider: nil, board: newer)
        XCTAssertEqual(command.providerId, b.id)
        XCTAssertEqual(command.baseUrl, b.baseUrl)
        XCTAssertEqual(command.modelId, "shared")
        draft.botID = "qa"
        let legacy = draft.command(provider: a, board: newer)
        XCTAssertEqual(legacy.providerId, a.id)
        XCTAssertEqual(legacy.modelId, "legacy")

        var edit = WorkspaceTaskDraft(seed: .init(runID: "task"), board: newer, provider: a, model: "shared")
        edit.requests += 1
        XCTAssertNil(edit.command(provider: a, board: newer).providerId)
        XCTAssertEqual(edit.selectedMembers(in: newer)[2].modelId, "review-model")
        edit.refreshMembers = true
        XCTAssertTrue(edit.changesConfiguration)
        XCTAssertEqual(edit.selectedMembers(in: newer)[2].modelId, "shared")
        XCTAssertEqual(edit.command(provider: a, board: newer).providerId, a.id)
        let saved = try XCTUnwrap(newer.runs.first)
        XCTAssertEqual(saved.taskModels(planningOnly: true).map(\.id), ["lead"])
        XCTAssertEqual(saved.taskModels().map(\.binding), plan.taskModels.map(\.binding))
        let summary = WorkspaceTaskModel.serviceSummary(saved.taskModels(), providers: [a, b])
        XCTAssertTrue(summary.contains(b.baseUrl))
        XCTAssertFalse(summary.contains("deleted"))
        XCTAssertTrue(saved.report.contains("review-model · 思考 high"))
        XCTAssertTrue(saved.report.contains("old-provider · old-model · 思考 low"))
        XCTAssertFalse(saved.report.contains(b.baseUrl))
    }
}
