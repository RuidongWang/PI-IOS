import XCTest
import PIiOSCore
@testable import PI_IOS

final class WorkspaceTaskDraftTests: XCTestCase {
    @MainActor
    func testWorkspaceBadgeAndOfflineSummaryRespectHostDeviceAndHiddenProjects() throws {
        let binding = TaskBinding(hostID: UUID(), serverID: "server", deviceID: "phone")
        let states = [("open", "approval"), ("open", "planning"), ("remote-archived", "planned"),
                      ("local-archived", "budget"), ("deleted", "running"), ("done", "accepted")]
        let items: [[String: Any]] = states.enumerated().map { index, state in
            ["id": String(index), "projectId": state.0, "status": state.1, "taskRevision": 0, "attempt": 1,
             "tokens": 0, "requests": 0, "routine": false, "createdAt": 1]
        }
        let data = try JSONSerialization.data(withJSONObject: ["items": items, "truncated": true])
        let source = WorkspaceSummary(binding: binding, date: Date(), snapshot: try JSONDecoder().decode(WorkspaceInboxSnapshot.self, from: data))
        let hidden: Set<String> = ["local-archived", "deleted"]
        let catalog = HostCatalog()
        catalog.projects = try JSONDecoder().decode([RACPProjectSummary].self, from: Data(#"[{"id":"open"},{"id":"local-archived"},{"id":"deleted"},{"id":"done"},{"id":"remote-archived","archived":true}]"#.utf8))
        let online = try XCTUnwrap(source.visible(to: binding, on: binding.hostID, projects: catalog.activeProjectIDs,
                                                  locallyHidden: hidden.contains))
        XCTAssertEqual(online.snapshot.items.map(\.status), ["approval", "planning", "accepted"])
        XCTAssertEqual(online.snapshot.counts().pending, 1)
        XCTAssertEqual(online.snapshot.counts(in: "open").active, 1)
        XCTAssertEqual(online.snapshot.counts(in: "done").pending, 0)
        XCTAssertTrue(online.snapshot.truncated)
        catalog.projects.removeAll()
        XCTAssertTrue(catalog.activeProjectIDs.isEmpty)
        let offline = try XCTUnwrap(source.visible(to: binding, on: binding.hostID, projects: nil, locallyHidden: hidden.contains))
        XCTAssertEqual(offline.snapshot.items.count, 4)
        XCTAssertEqual(offline.date, source.date)
        XCTAssertNil(source.visible(to: binding, on: UUID(), projects: nil, locallyHidden: hidden.contains))
        let paired = TaskBinding(hostID: binding.hostID, serverID: binding.serverID, deviceID: "tablet")
        XCTAssertNil(source.visible(to: paired, on: binding.hostID, projects: nil, locallyHidden: hidden.contains))
        XCTAssertEqual(source.snapshot.items.count, 6)
    }

    func testSummaryNeverReplaysApprovalOrAlertsAnotherDevice() throws {
        let host = UUID()
        func sample(_ status: String, _ device: String = "one", _ revision: Int = 0) throws -> WorkspaceSummary {
            let json = #"{"items":[{"id":"run","projectId":"p","status":"\#(status)","routine":false,"tokens":50,"requests":2,"createdAt":1,"taskRevision":\#(revision),"attempt":0,"secret":"do-not-store"}],"truncated":false}"#
            let list = try JSONDecoder().decode(WorkspaceInboxSnapshot.self, from: Data(json.utf8))
            return WorkspaceSummary(binding: .init(hostID: host, serverID: "server", deviceID: device), date: Date(), snapshot: list)
        }
        let pending = try sample("approval")
        XCTAssertNil(pending.notice(comparedTo: nil))
        XCTAssertNil(pending.notice(comparedTo: pending))
        XCTAssertNil(pending.notice(comparedTo: try sample("running", "two")))
        XCTAssertEqual(pending.notice(comparedTo: try sample("running"))?.stateTitle, "待验收")
        XCTAssertEqual(try sample("approval", "one", 1).notice(comparedTo: pending)?.taskRevision, 1)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(pending), as: UTF8.self).contains("do-not-store"))
    }

    func testBudgetEditsKeepFrozenMembersAndStaleDraftCannotOverwriteNewGoal() throws {
        let body = #"""
        {"projectId":"p","revision":7,"bots":[],"teams":[],"topics":[],"routines":[],"memories":[],"delegations":[],
         "runs":[{"id":"r","goal":"Write B","originalGoal":"Write A","criteria":["contains:B"],"originalCriteria":["contains:A"],
          "providerId":"model-vendor","modelId":"m","baseUrl":"https://local.invalid","teamId":"dev","topicId":"","path":"",
          "coordinator":"author","members":[],"steps":[],"status":"approval","stage":"review","note":"","artifact":"B",
          "digest":"current","baseline":"document","plan":"plan","feedback":"","routineId":"","parallel":false,
          "automatic":false,"planOnly":false,"maxRequests":10,"maxTokens":64000,"maxSeconds":300,"maxRepairs":2,
          "taskRevision":2,"attempt":1,"requests":5,"tokens":600,"elapsed":1250,"repairs":1,"createdAt":1,"startedAt":0}]}
        """#
        func board(_ body: String) throws -> WorkspaceBoard { try JSONDecoder().decode(WorkspaceBoard.self, from: Data(body.utf8)) }
        let snapshot = try board(body)
        var draft = WorkspaceTaskDraft(seed: .init(runID: "r"), board: snapshot, provider: nil, model: "")
        draft.requests = 15
        XCTAssertFalse(draft.changesRequirements)
        XCTAssertTrue(draft.budgetChanged)
        XCTAssertNil(draft.issue(board: snapshot, provider: nil))
        let delegated = try board(body.replacingOccurrences(of: #""automatic":false"#, with: #""automatic":true"#)
            .replacingOccurrences(of: #""status":"approval""#, with: #""status":"running""#))
        XCTAssertNotNil(draft.issue(board: delegated, provider: nil))
        var reduced = draft
        reduced.requests = 9
        XCTAssertNil(reduced.issue(board: delegated, provider: nil))
        reduced.repairs += 1
        XCTAssertNotNil(reduced.issue(board: delegated, provider: nil))
        let budget = draft.command(provider: nil)
        XCTAssertEqual(budget.action, .edit)
        XCTAssertEqual(budget.maxRequests, 15)
        XCTAssertNil(budget.goal)
        XCTAssertNil(budget.teamId)
        XCTAssertNil(budget.providerId)
        draft.criteria = "contains:C\ncontains:C"
        XCTAssertNotNil(draft.issue(board: snapshot, provider: nil))
        draft.criteria = "contains:C\n\n heading:Details "
        XCTAssertEqual(draft.command(provider: nil).criteria, ["contains:C", "heading:Details"])
        XCTAssertTrue(draft.changesRequirements)
        let newer = try board(body.replacingOccurrences(of: #""taskRevision":2"#, with: #""taskRevision":3"#))
        XCTAssertNotNil(draft.issue(board: newer, provider: nil))
        XCTAssertEqual(snapshot.runs.first?.stateTitle, "待验收")
    }

    func testDispatchRespectsTopicAudienceAndPreservesEdits() throws {
        let model = #"""
        {"id":"provider","name":"local","vendorKey":"local","type":"local","protocol":"local","baseUrl":"https://local.invalid",
         "authKind":"none","hasApiKey":false,"isDefault":true,"createdAt":"","updatedAt":"",
         "models":[{"id":"m","displayName":"m","contextWindow":50000,"maxTokens":5000,"thinkingLevels":[],"supportsImages":false}]}
        """#
        let provider = try JSONDecoder().decode(RACPV2Provider.self, from: Data(model.utf8))
        func bot(_ name: String) -> String {
            #"{"id":"\#(name)","name":"\#(name)","prompt":"text","skill":"","thinking":"","modelId":"","version":1}"#
        }
        let members = ["author", "tester", "reviewer"].map(bot).joined(separator: ",")
        let json = #"""
        {"projectId":"p","revision":4,"chiefId":"chief","bots":[\#(bot("chief")),\#(members)],"routines":[],"memories":[],"delegations":[],
         "teams":[{"id":"t","name":"team","coordinator":"author","members":["author","tester","reviewer"],"version":1}],
         "topics":[{"id":"g","name":"group","botId":"","teamId":"t","coordinator":"author","members":[\#(members)],"messages":[]},
                   {"id":"p","name":"private","botId":"author","teamId":"","coordinator":"author","members":[\#(bot("author"))],"messages":[]},
                   {"id":"c","name":"private","botId":"chief","teamId":"","coordinator":"chief","members":[\#(bot("chief"))],"messages":[]}],
         "runs":[{"id":"r","goal":"Doc","originalGoal":"Doc","criteria":["clear"],"originalCriteria":["clear"],"providerId":"provider",
          "modelId":"m","baseUrl":"https://local.invalid","teamId":"t","topicId":"g","path":"","dispatch":"chief","coordinator":"author",
          "members":[\#(members)],"steps":[],"status":"planned","stage":"write","note":"","artifact":"","digest":"","baseline":"document",
          "assignment":{"writers":[{"botId":"author","task":"Write a sample"}],"testerId":"tester","reviewerId":"reviewer"},
          "plan":"plan","feedback":"","routineId":"","parallel":false,"automatic":false,"planOnly":false,"maxRequests":10,
          "maxTokens":64000,"maxSeconds":300,"maxRepairs":2,"taskRevision":2,"attempt":1,"requests":5,"tokens":600,"elapsed":1250,
          "repairs":1,"createdAt":1,"startedAt":0}]}
        """#
        let board = try JSONDecoder().decode(WorkspaceBoard.self, from: Data(json.utf8))
        func draft(_ seed: WorkspaceSeed) -> WorkspaceTaskDraft {
            var draft = WorkspaceTaskDraft(seed: seed, board: board, provider: provider, model: "m")
            draft.criteria = "clear"
            return draft
        }

        var direct = draft(.init(topicID: "p", goal: "Doc", botID: "author", dispatch: "direct"))
        XCTAssertNil(direct.issue(board: board, provider: provider))
        let single = direct.command(provider: provider)
        XCTAssertEqual(single.botId, "author")
        XCTAssertEqual(single.dispatch, "direct")
        XCTAssertEqual(single.topicId, "p")
        XCTAssertNil(single.teamId)
        direct.botID = "tester"
        XCTAssertNil(direct.command(provider: provider).topicId)
        direct.select(.chief, board: board)
        XCTAssertNil(direct.command(provider: provider).topicId)

        var chief = draft(.init(topicID: "c", goal: "Doc", botID: "chief", dispatch: "chief"))
        chief.parallel = true
        XCTAssertNil(chief.issue(board: board, provider: provider))
        let fromChief = chief.command(provider: provider)
        XCTAssertEqual(fromChief.dispatch, "chief")
        XCTAssertEqual(fromChief.topicId, "c")
        XCTAssertNil(fromChief.teamId)
        XCTAssertNil(fromChief.botId)
        chief.teamID = "t"
        XCTAssertNil(chief.command(provider: provider).topicId)
        XCTAssertNotNil(chief.issue(board: board, provider: provider))

        var group = draft(.init(teamID: "t", topicID: "g", goal: "Doc", botID: "tester", dispatch: "direct"))
        XCTAssertNil(group.issue(board: board, provider: provider))
        XCTAssertEqual(group.command(provider: provider).topicId, "g")
        XCTAssertEqual(group.command(provider: provider).teamId, "t")
        group.botID = "chief"
        XCTAssertNotNil(group.issue(board: board, provider: provider))
        group.select(.chief, board: board)
        XCTAssertNil(group.issue(board: board, provider: provider))
        XCTAssertNil(group.command(provider: provider).botId)
        XCTAssertEqual(group.command(provider: provider).topicId, "g")
        group.select(.fixed, board: board)
        XCTAssertNil(group.command(provider: provider).dispatch)

        var edit = draft(.init(runID: "r"))
        XCTAssertFalse(edit.changesConfiguration)
        edit.tokens += 1
        XCTAssertNil(edit.command(provider: provider).dispatch)
        edit.path = "doc.md"
        XCTAssertTrue(edit.changesConfiguration)
        XCTAssertEqual(edit.command(provider: provider).dispatch, "chief")
        XCTAssertEqual(edit.command(provider: provider).topicId, "g")
        edit.teamID = ""
        XCTAssertNil(edit.command(provider: provider).topicId)
        XCTAssertTrue(try XCTUnwrap(board.runs.first).report.contains("Write a sample"))
    }

    func testBotGlyphResolvesDistinctRoleIconsAndStableFallback() {
        XCTAssertEqual(WorkspaceBotGlyph.resolve(name: "全栈开发", prompt: "负责实现").symbol, "chevron.left.forwardslash.chevron.right")
        XCTAssertEqual(WorkspaceBotGlyph.resolve(name: "测试工程师", prompt: "独立验证").symbol, "checkmark.shield.fill")
        XCTAssertEqual(WorkspaceBotGlyph.resolve(name: "审查员", prompt: "只读审查").symbol, "doc.text.magnifyingglass")
        XCTAssertEqual(WorkspaceBotGlyph.resolve(name: "安全审计", prompt: "").symbol, "lock.shield.fill")
        XCTAssertEqual(WorkspaceBotGlyph.resolve(name: "UI 设计师", prompt: "").symbol, "paintbrush.pointed.fill")
        let a = WorkspaceBotGlyph.resolve(name: "Nova", prompt: "通用助理", id: "bot-nova")
        let b = WorkspaceBotGlyph.resolve(name: "Nova", prompt: "通用助理", id: "bot-nova")
        XCTAssertEqual(a, b)
        XCTAssertFalse(a.symbol.isEmpty)
    }
}
