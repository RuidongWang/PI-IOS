import XCTest
import PIiOSCore
@testable import PI_IOS

final class WorkspaceTaskDraftTests: XCTestCase {
    private func routineBoard(enabled: Bool = true, next: Int = 1_900_000_020_000, revision: Int = 1,
                              editRevision: Int = 1, team: Bool = false) throws -> WorkspaceBoard {
        let members = (team ? ["dev", "qa"] : ["dev"]).map { id -> [String: Any] in
            ["id": id, "name": id, "prompt": "saved", "skill": "", "modelId": "m", "thinking": "", "version": 1]
        }
        var plan: [String: Any] = ["goal": "original", "criteria": ["contains:release", "heading:Summary"], "path": team ? "src/doc.txt" : "",
            "teamId": team ? "t" : "", "topicId": team ? "" : "dm", "coordinator": "dev", "members": members,
            "providerId": "p", "baseUrl": "https://local.invalid", "modelId": "m", "parallel": false,
            "maxRequests": 9, "maxTokens": 42000, "maxSeconds": 120, "maxRepairs": 3, "unlimitedRepairs": true,
            "toolPolicy": "coding", "approvalMode": "ask", "deliveryMode": "proposal"]
        if !team { plan["dispatch"] = "direct"; plan["botId"] = "dev" }
        var routine: [String: Any] = ["id": "r", "name": "Summary", "enabled": enabled, "timeZone": "Asia/Shanghai",
            "intervalMinutes": team ? 45 : 1440, "nextAt": next, "plan": plan, "editRevision": editRevision]
        if !team { routine["schedule"] = "daily"; routine["notifyOnResult"] = false }
        let board: [String: Any] = ["projectId": "project", "revision": revision, "chiefId": "dev", "supportsUnlimitedRepairs": true,
            "bots": [], "teams": [], "topics": [], "runs": [], "memories": [], "routines": [routine], "delegations": []]
        return try JSONDecoder().decode(WorkspaceBoard.self, from: JSONSerialization.data(withJSONObject: board))
    }

    @MainActor
    func testManualRoutineUsesFrozenParticipantsEvenWhenPausedAndHasAnIndependentReceipt() throws {
        for team in [true, false] {
            let board = try routineBoard(enabled: false, team: team)
            let routine = try XCTUnwrap(board.routines.first)
            let command = WorkspaceCommand(.runRoutineNow, id: routine.id)
            let other = WorkspaceCommand(.runRoutineNow, id: routine.id)
            XCTAssertNotEqual(command.key, other.key)
            XCTAssertEqual(board.requestedModels(for: command).count, team ? 2 : 1)
            XCTAssertTrue(board.requestedModels(for: command).allSatisfy { $0.providerId == "p" && $0.modelId == "m" })
            let data = try JSONEncoder().encode(command)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(Set(payload.keys), ["action", "key", "id"])
            XCTAssertEqual(try JSONDecoder().decode(WorkspaceCommand.self, from: data), command)
            XCTAssertEqual(WorkspaceStore.describe(command, board: board), "立即执行一次「Summary」")
        }
    }

    @MainActor
    func testRoutineEditPrefillsAndEncodesOnlyChangedSettings() throws {
        let board = try routineBoard()
        let original = try XCTUnwrap(board.routines.first)
        var draft = WorkspaceTaskDraft(routine: original, board: board)
        var timing = WorkspaceRoutineDraft(routine: original)
        XCTAssertEqual(draft.goal, "original")
        XCTAssertEqual(draft.rules, original.plan.criteria)
        XCTAssertEqual(draft.linkedTopic, "dm")
        XCTAssertEqual(draft.toolPolicy, .coding)
        XCTAssertEqual(draft.approvalMode, .ask)
        XCTAssertEqual(draft.deliveryMode, .proposal)
        XCTAssertEqual(draft.budget, original.plan.routineBudget)
        XCTAssertFalse(timing.notifyOnResult)
        XCTAssertEqual(timing.schedule, .daily)
        XCTAssertEqual(timing.timeZoneID, "Asia/Shanghai")
        XCTAssertNil(timing.editCommand(for: draft))
        draft.goal = "  next report  "
        draft.criteria = ""
        draft.toolPolicy = .fullAccess
        draft.deliveryMode = .direct
        draft.unlimitedRepairs = false
        timing.notifyOnResult = true
        timing.name = "New name"
        let command = try XCTUnwrap(timing.editCommand(for: draft))
        XCTAssertEqual(command.action, .editRoutine)
        XCTAssertEqual(command.id, "r")
        XCTAssertEqual(command.goal, "next report")
        XCTAssertEqual(command.criteria, [])
        XCTAssertEqual(command.toolPolicy, .fullAccess)
        XCTAssertEqual(command.deliveryMode, .direct)
        XCTAssertNil(command.approvalMode)
        XCTAssertNil(command.schedule)
        XCTAssertNil(command.nextAt)
        XCTAssertNil(command.timeZone)
        XCTAssertNil(command.botId)
        XCTAssertNil(command.topicId)
        XCTAssertNil(command.providerId)
        XCTAssertNil(command.enabled)
        XCTAssertEqual(command.maxRepairs, 3)
        XCTAssertEqual(command.notifyOnResult, true)
        XCTAssertEqual(board.requestedModels(for: command).map(\.providerId), ["p"])
        XCTAssertEqual(try JSONDecoder().decode(WorkspaceCommand.self, from: JSONEncoder().encode(command)), command)
        XCTAssertTrue(WorkspaceStore.describe(command, board: board).contains("New name"))
    }

    func testRoutineEditFollowsTimerTicksButDetectsConcurrentEditsAndPreservesUserTime() throws {
        let board = try routineBoard()
        let original = try XCTUnwrap(board.routines.first)
        let draft = WorkspaceTaskDraft(routine: original, board: board)
        var timing = WorkspaceRoutineDraft(routine: original)
        let tick = try routineBoard(next: original.nextAt + 86400000, revision: 2)
        timing.followNextFire(tick.routines.first?.nextAt)
        XCTAssertNil(timing.issue(board: tick))
        XCTAssertNil(timing.editCommand(for: draft))
        XCTAssertNotNil(timing.issue(board: try routineBoard(revision: 3, editRevision: 2)))
        XCTAssertNotNil(timing.issue(board: try routineBoard(enabled: false)))
        let entered = timing.fire.addingTimeInterval(3600)
        timing.fire = entered
        timing.followNextFire(original.nextAt + 172800000)
        XCTAssertEqual(timing.fire, entered)
        timing.changeTimeZone(to: "UTC")
        timing.schedule = .weekly
        let command = try XCTUnwrap(timing.editCommand(for: draft))
        XCTAssertEqual(command.timeZone, "UTC")
        XCTAssertEqual(command.nextAt, Int(entered.timeIntervalSince1970 * 1000) + 8 * 3600_000)
        XCTAssertEqual(command.schedule, .weekly)
        XCTAssertEqual(command.intervalMinutes, 10080)
        timing.fire = .distantPast
        XCTAssertNotNil(timing.issue(board: tick))
    }

    func testRoutineEditAllowsPausedOrLegacyTeamWithoutCredentialOrReassignment() throws {
        for team in [false, true] {
            let board = try routineBoard(enabled: false, next: 1000, team: team)
            let original = try XCTUnwrap(board.routines.first)
            var draft = WorkspaceTaskDraft(routine: original, board: board)
            var timing = WorkspaceRoutineDraft(routine: original)
            XCTAssertNil(timing.issue(board: board))
            XCTAssertNil(timing.editCommand(for: draft))
            if team {
                XCTAssertEqual(timing.interval, 45)
                XCTAssertEqual(timing.schedule, .interval)
                XCTAssertEqual(draft.path, "src/doc.txt")
                timing.schedule = .weekdays
            }
            draft.criteria = "contains:ok\ncontains:ok"
            XCTAssertNotNil(draft.requirementsIssue(board: board))
            draft.criteria = "contains:ok"
            draft.approvalMode = .auto
            XCTAssertNil(draft.requirementsIssue(board: board))
            let command = try XCTUnwrap(timing.editCommand(for: draft))
            XCTAssertEqual(command.approvalMode, .auto)
            XCTAssertEqual(command.criteria, ["contains:ok"])
            XCTAssertNil(command.nextAt)
            XCTAssertNil(command.notifyOnResult)
            XCTAssertNil(command.enabled)
            XCTAssertNil(command.teamId)
            XCTAssertNil(command.path)
            XCTAssertTrue(board.requestedModels(for: command).isEmpty)
        }
    }

    @MainActor
    func testMultiplePrivateResultsNotifyOnceAndRespectPerScheduleMute() throws {
        let binding = TaskBinding(hostID: UUID(), serverID: "host", deviceID: "device")
        func summary(_ status: String) throws -> WorkspaceSummary {
            let reports = (0..<3).map { i -> [String: Any] in
                ["id": "run-\(i)", "projectId": "p", "status": status, "routine": true, "taskRevision": 0,
                 "createdAt": 50, "attempt": 0, "requests": 1, "tokens": 25, "resultTopicId": "topic-\(i)", "notifyOnResult": i != 1]
            }
            let data = try JSONSerialization.data(withJSONObject: ["items": reports, "truncated": false])
            return .init(binding: binding, date: .now, snapshot: try JSONDecoder().decode(WorkspaceInboxSnapshot.self, from: data))
        }
        let before = try summary("running")
        let after = try summary("completed")
        XCTAssertEqual(after.notices(comparedTo: before).map(\.id), ["run-0", "run-2"])
        XCTAssertTrue(after.notices(comparedTo: nil).isEmpty)
        XCTAssertTrue(after.notices(comparedTo: after).isEmpty)
        XCTAssertTrue(after.notices(comparedTo: before, remoteEnabled: true).isEmpty)
        let failed = try summary("failed")
        let item = try XCTUnwrap(failed.notice(comparedTo: before))
        let content = LocalNotificationCoordinator.workspaceContent(item, binding: binding)
        XCTAssertTrue(content.body.contains("未完成"))
        XCTAssertEqual(content.userInfo["task"] as? String, item.id)
        XCTAssertNil(content.userInfo["text"])
        XCTAssertNil(content.userInfo["topic"])
    }

    @MainActor
    func testOfflineSoloResultUsesHostDeliveryTimeAndIgnoresStoppedRuns() throws {
        let binding = TaskBinding(hostID: UUID(), serverID: "host", deviceID: "device")
        func snapshot(_ items: [[String: Any]], at: Int) throws -> WorkspaceSummary {
            let data = try JSONSerialization.data(withJSONObject: ["items": items, "truncated": false, "observedAt": at])
            return .init(binding: binding, date: .distantFuture, snapshot: try JSONDecoder().decode(WorkspaceInboxSnapshot.self, from: data))
        }
        let prior = try snapshot([], at: 100)
        let rows = ["completed", "failed", "paused", "canceled", "uncertain"].enumerated().map { i, status -> [String: Any] in
            var item: [String: Any] = ["id": "run-\(i)", "projectId": "p", "status": status, "routine": true,
                "taskRevision": 0, "createdAt": 50, "attempt": 0, "requests": 1, "tokens": 25, "notifyOnResult": true]
            if i < 2 {
                item["resultTopicId"] = "topic"
                item["resultAt"] = i == 0 ? 125 : 75
            }
            return item
        }
        let latest = try snapshot(rows, at: 150)
        XCTAssertEqual(latest.notices(comparedTo: prior).map(\.id), ["run-0"])
        XCTAssertTrue(latest.notices(comparedTo: latest).isEmpty)
        XCTAssertTrue(latest.notices(comparedTo: prior, remoteEnabled: true).isEmpty)
    }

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

        var routine = draft(.init(topicID: "p", goal: "Report", routine: true, botID: "author", dispatch: "direct"))
        XCTAssertNil(routine.issue(board: board, provider: provider))
        XCTAssertEqual(routine.command(provider: provider).topicId, "p")
        routine.botID = "tester"
        XCTAssertNil(routine.command(provider: provider).topicId)
        routine.select(.fixed, board: board)
        XCTAssertNil(routine.command(provider: provider).topicId)
        XCTAssertNil(routine.command(provider: provider).botId)
        XCTAssertEqual(routine.command(provider: provider).teamId, "t")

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
