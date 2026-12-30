import XCTest
import PIiOSCore
@testable import PI_IOS

final class WorkspaceUnlimitedTokensTests: XCTestCase {
    func testRepairBudgetCanBeUnlimitedIndependentlyOfTheOtherThreeLimits() throws {
        func board(unlimited: Bool = false, automatic: Bool = false, supported: Bool = true) throws -> WorkspaceBoard {
            let body = #"""
            {"projectId":"p","revision":8,"supportsUnlimitedTaskBudget":true,"supportsUnlimitedRepairs":\#(supported),
             "taskBudgetDefaults":{"maxRequests":15,"maxTokens":64000,"maxSeconds":900,"maxRepairs":4,"unlimitedRepairs":true},
             "bots":[],"teams":[],"topics":[],"routines":[],"memories":[],"delegations":[],
             "runs":[{"id":"r","goal":"Write","originalGoal":"Write","criteria":["done"],"originalCriteria":["done"],
              "providerId":"local","modelId":"m","baseUrl":"https://local.invalid","teamId":"t","topicId":"","path":"",
              "coordinator":"dev","members":[],"steps":[],"status":"running","stage":"write","note":"","artifact":"",
              "digest":"","baseline":"document","plan":"plan","feedback":"","routineId":"","parallel":false,
              "automatic":\#(automatic),"planOnly":false,"maxRequests":9,"maxTokens":124000,"maxSeconds":540,
              "maxRepairs":0,"unlimitedRepairs":\#(unlimited),"taskRevision":2,"attempt":7,"requests":8,
              "tokens":735,"elapsed":1250,"repairs":7,"createdAt":1,"startedAt":0}]}
            """#
            return try JSONDecoder().decode(WorkspaceBoard.self, from: Data(body.utf8))
        }
        let finite = try board()
        let legacy = try board(supported: false)
        let delegated = try board(automatic: true)
        let expanded = try board(unlimited: true)
        let automatic = try board(unlimited: true, automatic: true)
        func edit(_ snapshot: WorkspaceBoard) -> WorkspaceTaskDraft {
            WorkspaceTaskDraft(seed: .init(runID: "r"), board: snapshot, provider: nil, model: "")
        }
        for mask in 0..<16 {
            var draft = edit(finite)
            draft.unlimitedRequests = mask & 1 != 0
            draft.unlimitedTokens = mask & 2 != 0
            draft.unlimitedSeconds = mask & 4 != 0
            draft.unlimitedRepairs = mask & 8 != 0
            let command = draft.command(provider: nil)
            XCTAssertEqual([command.maxRequests, command.maxTokens, command.maxSeconds, command.maxRepairs],
                           [mask & 1 != 0 ? 0 : 9, mask & 2 != 0 ? 0 : 124_000, mask & 4 != 0 ? 0 : 540, 0])
            XCTAssertEqual(command.unlimitedRepairs, mask & 8 != 0 ? true : nil)
            XCTAssertEqual(draft.allUnlimited, mask == 15)
            XCTAssertEqual(draft.budgetChanged, mask != 0)
            XCTAssertNil(draft.issue(board: finite, provider: nil))
            XCTAssertEqual(draft.issue(board: legacy, provider: nil) != nil, mask & 8 != 0)
            XCTAssertEqual(draft.issue(board: delegated, provider: nil) != nil, mask != 0)
            XCTAssertNil(command.goal)
            XCTAssertNil(command.providerId)
        }
        for seed in [WorkspaceSeed(dispatch: "direct"), .init(dispatch: "chief"), .init(teamID: "t"), .init(teamID: "t", routine: true)] {
            var draft = WorkspaceTaskDraft(seed: seed, board: finite, provider: nil, model: "")
            XCTAssertTrue(draft.unlimitedRepairs)
            XCTAssertEqual(draft.repairs, 4)
            XCTAssertFalse(draft.allUnlimited)
            draft.allUnlimited = true
            XCTAssertTrue(draft.budget.unlimitedRepairs)
            draft.allUnlimited = false
            XCTAssertEqual(draft.budget, .init(maxRepairs: 4))
            draft.applyBudget(try XCTUnwrap(finite.taskBudgetDefaults))
            var save = WorkspaceCommand(.taskBudgetDefaults)
            save.setBudget(draft.budget)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(save)) as? [String: Any])
            XCTAssertEqual(payload["unlimitedRepairs"] as? Bool, true)
            XCTAssertEqual(payload["maxRepairs"] as? Int, 4)
        }
        var restored = edit(automatic)
        XCTAssertTrue(restored.unlimitedRepairs)
        XCTAssertFalse(restored.budgetChanged)
        restored.unlimitedRepairs = false
        restored.repairs = 3
        XCTAssertNil(restored.issue(board: automatic, provider: nil))
        XCTAssertNotNil(restored.issue(board: finite, provider: nil))
        let run = try XCTUnwrap(expanded.runs.first)
        XCTAssertTrue(run.canRepair)
        XCTAssertEqual(run.repairUsage, "7/不限")
        XCTAssertTrue(run.budgetSummary.contains("返工不限"))
        XCTAssertTrue(run.report.contains("返工 7/不限"))
        let disabled = try XCTUnwrap(finite.runs.first)
        XCTAssertFalse(disabled.canRepair)
        XCTAssertTrue(disabled.repairUsage.contains("已关闭"))
        XCTAssertTrue(disabled.budgetSummary.contains("不返工"))
    }

    func testThreeUnlimitedLimitsAndRestoringFiniteValues() throws {
        func board(_ limits: [Int], automatic: Bool = false, full: Bool = true,
                   defaults: [Int] = [18, 92_000, 1_800, 3]) throws -> WorkspaceBoard {
            let body = #"""
            {"projectId":"p","revision":1,"chiefId":"dev","supportsUnlimitedTaskTokens":true,
             "supportsUnlimitedTaskBudget":\#(full),"taskBudgetDefaults":{
               "maxRequests":\#(defaults[0]),"maxTokens":\#(defaults[1]),"maxSeconds":\#(defaults[2]),"maxRepairs":\#(defaults[3])},
             "bots":[],"teams":[],"topics":[],"routines":[],"memories":[],"delegations":[],
             "runs":[{"id":"r","goal":"Write B","originalGoal":"Write B","criteria":["contains:B"],"originalCriteria":["contains:B"],
              "providerId":"local","modelId":"m","baseUrl":"https://local.invalid","teamId":"t","topicId":"","path":"",
              "coordinator":"dev","members":[],"steps":[],"status":"running","stage":"write","note":"","artifact":"",
              "digest":"","baseline":"document","plan":"plan","feedback":"","routineId":"","parallel":false,
              "automatic":\#(automatic),"planOnly":false,"maxRequests":\#(limits[0]),"maxTokens":\#(limits[1]),
              "maxSeconds":\#(limits[2]),"maxRepairs":2,"taskRevision":2,"attempt":1,"requests":5,
              "tokens":735,"elapsed":1250,"repairs":1,"createdAt":1,"startedAt":0}]}
            """#
            return try JSONDecoder().decode(WorkspaceBoard.self, from: Data(body.utf8))
        }
        func draft(_ board: WorkspaceBoard, _ seed: WorkspaceSeed = .init(runID: "r")) -> WorkspaceTaskDraft {
            WorkspaceTaskDraft(seed: seed, board: board, provider: nil, model: "")
        }
        func wire(_ draft: WorkspaceTaskDraft) -> [Int?] {
            let command = draft.command(provider: nil)
            return [command.maxRequests, command.maxTokens, command.maxSeconds, command.maxRepairs]
        }

        let fixed = [9, 124_000, 540]
        let finite = try board(fixed)
        let legacy = try board(fixed, full: false)
        let delegated = try board(fixed, automatic: true)
        let sharedDefaults = try XCTUnwrap(finite.taskBudgetDefaults)
        for seed in [WorkspaceSeed(botID: "dev", dispatch: "direct"), .init(dispatch: "chief"),
                     .init(teamID: "t"), .init(teamID: "t", routine: true)] {
            var created = draft(finite, seed)
            XCTAssertEqual(wire(created), [18, 92_000, 1_800, 3])
            created.requests = 20
            created.tokens = 80_000
            created.seconds = 600
            created.allUnlimited = true
            XCTAssertEqual(wire(created), [0, 0, 0, 3])
            created.allUnlimited = false
            XCTAssertEqual(wire(created), [20, 80_000, 600, 3])
            created.applyBudget(sharedDefaults)
            XCTAssertEqual(wire(created), [18, 92_000, 1_800, 3])
        }
        for mask in 0..<8 {
            var edit = draft(finite)
            edit.unlimitedRequests = mask & 1 != 0
            edit.unlimitedTokens = mask & 2 != 0
            edit.unlimitedSeconds = mask & 4 != 0
            XCTAssertEqual(wire(edit), [edit.unlimitedRequests ? 0 : 9, edit.unlimitedTokens ? 0 : 124_000,
                                       edit.unlimitedSeconds ? 0 : 540, 2])
            XCTAssertNil(edit.issue(board: finite, provider: nil))
            XCTAssertEqual(edit.budgetChanged, mask != 0)
            XCTAssertFalse(edit.changesRequirements)
            XCTAssertNil(edit.command(provider: nil).goal)
            XCTAssertEqual(edit.allUnlimited, mask == 7)
            XCTAssertEqual(edit.issue(board: legacy, provider: nil) == nil, mask == 0 || mask == 2)
            XCTAssertEqual(edit.issue(board: delegated, provider: nil) == nil, mask == 0)
        }
        let unlimited = try board([0, 0, 0], automatic: true)
        var restored = draft(unlimited)
        XCTAssertTrue(restored.allUnlimited)
        XCTAssertFalse(restored.budgetChanged)
        restored.allUnlimited = false
        XCTAssertEqual(wire(restored), [18, 92_000, 1_800, 2])
        XCTAssertNil(restored.issue(board: unlimited, provider: nil))
        restored.repairs += 1
        XCTAssertNotNil(restored.issue(board: unlimited, provider: nil))
        let defaultsOff = try board(fixed, defaults: [0, 0, 0, 0])
        var fresh = draft(defaultsOff, .init())
        XCTAssertTrue(fresh.allUnlimited)
        fresh.allUnlimited = false
        XCTAssertEqual(wire(fresh), [15, 64_000, 900, 0])
        XCTAssertEqual(wire(draft(defaultsOff, .init(runID: "r", routine: true))), [9, 124_000, 540, 2])
        let fields: [WritableKeyPath<WorkspaceTaskDraft, Int>] = [\.requests, \.tokens, \.seconds]
        for field in fields {
            var invalid = draft(finite)
            invalid[keyPath: field] = 0
            XCTAssertNotNil(invalid.issue(board: finite, provider: nil))
        }
    }

    func testUnlimitedTokenBudgetAndDelegationGuard() throws {
        let provider = try JSONDecoder().decode(RACPV2Provider.self, from: Data(#"""
        {"id":"local","name":"Local","vendorKey":"local","type":"local","protocol":"local","baseUrl":"https://local.invalid",
         "authKind":"none","hasApiKey":false,"isDefault":true,"createdAt":"","updatedAt":"",
         "models":[{"id":"m","displayName":"m","contextWindow":128000,"maxTokens":8192,"thinkingLevels":[],"supportsImages":false}]}
        """#.utf8))
        func snapshot(limit: Int, delegated: Bool = false, supported: Bool = true) throws -> WorkspaceBoard {
            let members = ["dev", "qa", "review"].map { id in
                #"{"id":"\#(id)","name":"\#(id)","prompt":"role","skill":"","modelId":"","thinking":"","version":1}"#
            }.joined(separator: ",")
            let body = #"""
            {"projectId":"p","revision":7,"chiefId":"dev","supportsUnlimitedTaskTokens":\#(supported),"bots":[\#(members)],
             "teams":[{"id":"t","name":"Editors","coordinator":"dev","members":["dev","qa","review"],"version":1}],
             "topics":[],"routines":[],"memories":[],"delegations":[],
             "runs":[{"id":"r","goal":"Write B","originalGoal":"Write B","criteria":["contains:B"],"originalCriteria":["contains:B"],
              "providerId":"local","modelId":"m","baseUrl":"https://local.invalid","teamId":"t","topicId":"","path":"",
              "coordinator":"dev","members":[\#(members)],"steps":[],"status":"running","stage":"write","note":"","artifact":"",
              "digest":"","baseline":"document","plan":"plan","feedback":"","routineId":"","parallel":false,
              "automatic":\#(delegated),"planOnly":false,"maxRequests":10,"maxTokens":\#(limit),"maxSeconds":300,"maxRepairs":2,
              "taskRevision":2,"attempt":1,"requests":5,"tokens":735,"elapsed":1250,"repairs":1,"createdAt":1,"startedAt":0}]}
            """#
            return try JSONDecoder().decode(WorkspaceBoard.self, from: Data(body.utf8))
        }
        let finite = try snapshot(limit: 96_000)
        let legacy = try snapshot(limit: 96_000, supported: false)
        let seeds: [WorkspaceSeed] = [.init(botID: "dev", dispatch: "direct"), .init(dispatch: "chief"),
                                      .init(teamID: "t"), .init(teamID: "t", routine: true)]
        for seed in seeds {
            var draft = WorkspaceTaskDraft(seed: seed, board: finite, provider: provider, model: "m")
            draft.goal = "Write B"
            draft.criteria = "contains:B"
            XCTAssertFalse(draft.unlimitedTokens)
            XCTAssertEqual(draft.command(provider: provider, board: finite).maxTokens, 64_000)
            draft.tokens = 85_000
            draft.unlimitedTokens = true
            XCTAssertNil(draft.issue(board: finite, provider: provider))
            XCTAssertNotNil(draft.issue(board: legacy, provider: provider))
            let command = draft.command(provider: provider, board: finite)
            XCTAssertEqual(command.action, seed.routine ? .routine : .draft)
            XCTAssertEqual(command.maxTokens, 0)
            XCTAssertEqual(command.maxRequests, 15)
            XCTAssertEqual(command.maxSeconds, 900)
            XCTAssertEqual(command.maxRepairs, 2)
            draft.unlimitedTokens = false
            XCTAssertEqual(draft.command(provider: provider, board: finite).maxTokens, 85_000)
            draft.tokens = 0
            XCTAssertNotNil(draft.issue(board: finite, provider: provider))
        }
        var edit = WorkspaceTaskDraft(seed: .init(runID: "r"), board: finite, provider: nil, model: "")
        edit.unlimitedTokens = true
        XCTAssertFalse(edit.changesRequirements)
        XCTAssertTrue(edit.budgetChanged)
        XCTAssertNil(edit.issue(board: finite, provider: nil))
        XCTAssertNotNil(edit.issue(board: try snapshot(limit: 96_000, delegated: true), provider: nil))
        let change = edit.command(provider: nil)
        XCTAssertEqual(change.action, .edit)
        XCTAssertEqual(change.maxTokens, 0)
        XCTAssertNil(change.goal)
        XCTAssertNil(change.criteria)
        XCTAssertNil(change.providerId)
        let unlimited = try snapshot(limit: 0, delegated: true)
        XCTAssertNotNil(edit.issue(board: unlimited, provider: nil))
        var reduced = WorkspaceTaskDraft(seed: .init(runID: "r"), board: unlimited, provider: nil, model: "")
        XCTAssertTrue(reduced.unlimitedTokens)
        XCTAssertFalse(reduced.budgetChanged)
        reduced.unlimitedTokens = false
        XCTAssertTrue(reduced.budgetChanged)
        XCTAssertEqual(reduced.command(provider: nil).maxTokens, 64_000)
        XCTAssertNil(reduced.issue(board: unlimited, provider: nil))
        reduced.requests += 1
        XCTAssertNotNil(reduced.issue(board: unlimited, provider: nil))
        let run = try XCTUnwrap(unlimited.runs.first)
        XCTAssertEqual(WorkspaceTokenBudget.usage(run.tokens, limit: 0, compact: true), "735/不限")
        XCTAssertEqual(WorkspaceTokenBudget.usage(run.tokens, limit: 64_000, compact: true), "735/64K")
        XCTAssertTrue(run.report.contains("Token 735 / 不限"))
        XCTAssertTrue(run.budgetSummary.contains("Token 不限"))
        XCTAssertTrue(run.budgetSummary.contains("735"))
    }
}
