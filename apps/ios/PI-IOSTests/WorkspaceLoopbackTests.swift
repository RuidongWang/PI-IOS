#if DEBUG
import NIOPosix
import SwiftUI
import UIKit
import XCTest
import PIiOSCore
@testable import PIiOSNet
@testable import PI_IOS

/// Run via scripts/test-bots-loopback.mjs. Both the project and credentials are disposable.
@MainActor
final class WorkspaceLoopbackTests: XCTestCase {
    func testGroupStreamApprovalAndDelivery() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let rawPort = environment["PI_BOTS_LOOPBACK_PORT"], let port = Int(rawPort) else {
            throw XCTSkip("Run with the local PI-adaptor fixture in scripts/test-bots-loopback.mjs")
        }
        let token = try XCTUnwrap(environment["PI_BOTS_LOOPBACK_TOKEN"])
        let projectID = try XCTUnwrap(environment["PI_BOTS_LOOPBACK_PROJECT"])
        let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .connect(host: "127.0.0.1", port: port).get()
        let socket = try await RACPWebSocket.connect(on: channel, bearerToken: token)
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: nil)
        let reader = Task {
            for await data in socket.inbound { await client.receiveForTesting(data) }
        }
        defer {
            reader.cancel()
            Task { await client.stop(); await socket.close() }
        }
        try await client.handshake()
        try await client.subscribeHost()
        let connection = ConnectionModel(cacheStoreOverride: SessionCacheStore(offlineCacheLimit: 50, inMemory: .init()))
        let hostID = UUID()
        connection.installConnectionPiecesForTesting(oldClient: client, hostID: hostID)
        connection.info = await client.info()
        let store = WorkspaceStore(connection: connection, hostID: hostID, projectID: projectID, persistsLocalState: false)
        XCTAssertTrue(store.supportsHostShared && store.supportsStreaming && store.supportsFullAccess)
        XCTAssertTrue(store.availableToolPolicies.contains(.fullAccess))
        await store.refresh(models: true)
        let board = try XCTUnwrap(store.board, store.readError ?? "Missing project board")
        let provider = try XCTUnwrap(store.provider)
        let paths = try await store.searchProjectFiles(query: "counter")
        XCTAssertEqual(paths.paths, ["src/counter.ts"])

        let topic = try XCTUnwrap(board.topics.first)
        store.open(.topic(topic.id))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let view = UIHostingController(rootView: WorkspaceHome(preview: store, isTabVisible: true)
            .environment(\.scenePhase, .active)
            .environment(\.locale, Locale(identifier: "zh_CN")))
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = view
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }

        var events = Set<String>()
        let updates = await client.stream()
        let generation = connection.currentConnectionGeneration
        let consumer = Task {
            for await update in updates {
                if case .hostChanged(let change) = update, change.changedEntities.contains("workspace") {
                    await connection.apply(update, client: client, generation: generation)
                    continue
                }
                guard case .workspaceEvent(let event) = update else { continue }
                switch event {
                case .actorStarted: events.insert("started")
                case .actorDelta: events.insert("delta")
                case .actorTool: events.insert("tool")
                case .actorCompleted: events.insert("completed")
                case .approvalRequested: events.insert("requested")
                case .approvalResolved: events.insert("resolved")
                case .runUpdated: events.insert("updated")
                }
                await connection.apply(update, client: client, generation: generation)
            }
        }
        defer { consumer.cancel() }
        var draft = WorkspaceTaskDraft(seed: topic.taskSeed(goal: "修复计数器的初始值"), board: board,
                                       provider: provider, model: store.modelID)
        draft.path = "src/counter.ts"
        draft.criteria = "contains:count = 1"
        draft.parallel = true
        draft.toolPolicy = .coding
        draft.approvalMode = .ask
        draft.deliveryMode = .direct
        let command = draft.command(provider: provider, board: board)
        let created = await store.apply(command)
        let id = try XCTUnwrap(created?.runs.first?.id, store.error ?? "Could not create task")
        let started = await store.apply(.init(.start, id: id))
        XCTAssertNotNil(started, store.error ?? "Could not start task")
        try await waitFor("two writers streaming") {
            let writers = store.liveActors(forRun: id).filter { $0.kind == "write" && !$0.text.isEmpty }
            return Set(writers.map(\.botId)) == ["dev", "pi-chief"]
        }
        try await attach("bots-parallel", window: window)
        try await waitFor("one writer completed") {
            guard let run = store.board?.runs.first else { return false }
            return store.effectiveRun(run).steps.filter { $0.kind == "write" }.count == 1 &&
                store.liveActors(forRun: id).filter { $0.kind == "write" }.count == 1
        }
        try await waitFor("merge approval") { !store.pendingApprovals.isEmpty }
        let approval = try XCTUnwrap(store.approvals(forTopic: topic.id).first)
        XCTAssertEqual(approval.toolName, "edit")
        XCTAssertTrue(store.liveActors(forRun: id).contains { $0.stepId == approval.stepId && $0.botId == approval.botId })
        try await attach("bots-approval", window: window)
        await store.respondToApproval(approval, decision: .allowOnce)
        try await waitFor("review") { store.board?.runs.first?.status == "approval" }
        let ready = try XCTUnwrap(store.board?.runs.first)
        XCTAssertTrue(store.readyForAcceptance(ready))
        XCTAssertTrue(ready.hasAppliedEdits)
        XCTAssertEqual(ready.requests, 7) // Six steps plus the coordinator's follow-up after edit.
        XCTAssertEqual(ready.tokens, 119)
        XCTAssertEqual(ready.steps.map(\.kind), ["plan", "write", "write", "merge", "test", "review"])
        XCTAssertTrue(ready.steps.contains { $0.text.contains("保持导出名称不变") })
        XCTAssertTrue(ready.steps.contains { $0.text.contains("合并后请核对首个返回值") })
        XCTAssertEqual(ready.changedFiles, [draft.path])
        XCTAssertTrue(ready.deliveryDiff?.contains("+export const count = 1;") == true)
        XCTAssertTrue(store.pendingApprovals.isEmpty)
        XCTAssertTrue(store.liveActors(forRun: id).isEmpty)
        XCTAssertEqual(events, ["started", "delta", "tool", "completed", "requested", "resolved", "updated"])
        let choices = WorkspaceAcceptCopy.choices(for: ready)
        XCTAssertEqual(choices.map(\.title), ["确认代码改动并验收"])
        try await attach("bots-review", window: window)
        var accept = WorkspaceCommand(.accept, id: id)
        accept.digest = ready.digest
        accept.applyMode = choices.first?.applyMode
        let accepted = await store.apply(accept)
        XCTAssertEqual(accepted?.runs.first?.status, "completed", store.error ?? "Could not confirm changes")

        // Upgrade a running task with an outstanding write request. The next operation
        // targets a sibling of the disposable project, which regular coding cannot edit.
        let current = try XCTUnwrap(store.board)
        var solo = WorkspaceTaskDraft(seed: topic.taskSeed(goal: "保存本次修改的说明", dispatch: "direct", botID: "dev"),
                                      board: current, provider: provider, model: store.modelID)
        solo.toolPolicy = .coding
        let soloBoard = await store.apply(solo.command(provider: provider, board: current))
        let soloID = try XCTUnwrap(soloBoard?.runs.first?.id, store.error ?? "Could not create solo task")
        let launched = await store.apply(.init(.start, id: soloID))
        XCTAssertNotNil(launched)
        try await waitFor("solo write approval") { !store.approvals(forRun: soloID).isEmpty }
        await store.refresh()
        let active = try XCTUnwrap(store.board)
        var edit = WorkspaceTaskDraft(seed: .init(runID: soloID), board: active, provider: provider, model: store.modelID)
        edit.toolPolicy = .fullAccess
        XCTAssertFalse(edit.changesRequirements)
        let elevated = await store.apply(edit.command(provider: provider, board: active))
        XCTAssertEqual(elevated?.runs.first?.toolPolicy, .fullAccess, store.error ?? "Failed to change policy")
        try await waitFor("solo delivery") { store.board?.runs.first?.status == "approval" }
        let receipt = try XCTUnwrap(store.board?.runs.first)
        XCTAssertEqual(receipt.steps.last?.tools?.filter { $0.status == "completed" }.count, 2)
        XCTAssertTrue(store.pendingApprovals.isEmpty)
        var finish = WorkspaceCommand(.accept, id: soloID)
        finish.digest = receipt.digest
        let delivered = await store.apply(finish)
        XCTAssertEqual(delivered?.runs.first?.status, "accepted")

        let library = try await client.workspace(projectID: WorkspaceBoard.libraryProjectID)
        var preferences = WorkspaceCommand(.taskBudgetDefaults)
        preferences.setDefaults(.init(toolPolicy: .fullAccess, approvalMode: .ask, deliveryMode: .direct))
        _ = try await client.applyWorkspace(preferences, to: library)
        await store.refresh()
        XCTAssertEqual(store.board?.taskBudgetDefaults?.toolPolicy, .fullAccess)
        store.open(.compose(topic.taskSeed(goal: "核对另一个项目中的依赖版本")))
        try await Task.sleep(for: .milliseconds(450))
        if let scroll = verticalScrollView(in: view.view) {
            let inset = scroll.adjustedContentInset
            let bottom = scroll.contentSize.height - scroll.bounds.height + inset.bottom
            scroll.setContentOffset(CGPoint(x: 0, y: min(bottom, 522)), animated: false)
        }
        try await attach("bots-full-access", window: window)

        // A manual team run starts real work, keeps the existing grant intact and awaits acceptance.
        var team = WorkspaceCommand(.routine)
        team.teamId = "dev"
        team.name = "每周开发小结"
        team.goal = "整理本周项目变更"
        team.criteria = []
        team.timeZone = "Asia/Shanghai"
        team.intervalMinutes = 10080
        team.schedule = .weekly
        team.nextAt = Int(Date.now.addingTimeInterval(900).timeIntervalSince1970 * 1000)
        team.toolPolicy = WorkspaceToolPolicy.none
        store.configure(&team)
        let planBoard = await store.apply(team)
        let routine = try XCTUnwrap(planBoard?.routines.first, store.error ?? "team plan missing")
        var grant = WorkspaceCommand(.delegate, id: routine.id)
        grant.minutes = 60
        grant.count = 2
        let authorized = await store.apply(grant)
        let before = try XCTUnwrap(authorized, store.error ?? "grant missing")
        XCTAssertEqual(before.delegations.first?.remaining, 2)
        store.routes = [.delegation(routine.id)]
        try await Task.sleep(for: .milliseconds(450))
        await store.runRoutineNow(routine.id, snapshot: before)
        let manual = try XCTUnwrap(store.board?.runs.first, store.error ?? "manual task missing")
        XCTAssertEqual(store.routes.last, .task(manual.id))
        XCTAssertEqual(manual.routineId, routine.id)
        XCTAssertTrue(manual.manualRoutine == true && !manual.automatic)
        try await waitFor("manual team acceptance") { store.board?.runs.first?.status == "approval" }
        XCTAssertEqual(store.board?.routines.first?.nextAt, routine.nextAt)
        XCTAssertEqual(store.board?.delegations, before.delegations)
        XCTAssertEqual(store.board?.runs.first?.steps.map(\.kind), ["plan", "write", "test", "review"])
        try await Task.sleep(for: .milliseconds(450))
        try await attach("team-run-now", window: window)
        try await checkFreeDiscussion(store, in: window)
    }

    private func checkFreeDiscussion(_ store: WorkspaceStore, in window: UIWindow) async throws {
        XCTAssertTrue(store.supportsFreeDiscussion)
        var group = WorkspaceCommand(.topic)
        group.teamId = "dev"
        group.name = "计数器方案讨论"
        let created = await store.apply(group)
        let snapshot = try XCTUnwrap(created)
        let topic = try XCTUnwrap(snapshot.topics.first)
        XCTAssertFalse(store.usesFreeDiscussion(topic))
        store.setFreeDiscussion(true, for: topic)
        store.routes = [.topic(topic.id)]
        let question = "计数器刷新后应该保留吗？"
        let command = try XCTUnwrap(store.discussionCommand(topic, text: question))
        let sent = await store.apply(command, snapshot: snapshot)
        let round = try XCTUnwrap(sent?.topics.first?.pendingDiscussionID, store.error ?? "No discussion")
        try await waitFor("one public opinion while others decide silently") {
            store.board?.topics.first?.messages.count == 2 && store.board?.topics.first?.pendingDiscussionID == round
        }
        XCTAssertTrue(store.liveChatActors(forTopic: topic.id).isEmpty)
        try await attach("discussion-live", window: window)
        try await waitFor("no more contributions") { store.board?.topics.first?.pending == nil }
        let settled = try XCTUnwrap(store.board)
        let saved = try XCTUnwrap(settled.topics.first)
        XCTAssertNil(saved.error)
        XCTAssertEqual(saved.messages.map(\.author), ["user", "qa", "review", "qa", "dev"])
        XCTAssertTrue(saved.messages.allSatisfy { $0.discussionId == round })
        XCTAssertEqual(saved.messages.map(\.tokens), [0, 17, 17, 17, 17])
        XCTAssertEqual(saved.messages.last?.outcome, "needsInput")
        XCTAssertEqual(saved.messages.dropLast().last?.replyTo, saved.messages.dropLast(2).last?.id)
        XCTAssertTrue(store.liveChatActors(forTopic: topic.id).isEmpty)
        XCTAssertEqual(settled.runs.map(\.id), snapshot.runs.map(\.id))
        XCTAssertEqual(settled.delegations, snapshot.delegations)
        XCTAssertEqual(settled.routines.first?.nextAt, snapshot.routines.first?.nextAt)
        try await attach("discussion-exchange", window: window)
        guard saved.messages.count == 5 else { return XCTFail("Missing discussion messages") }
        let idea = saved.messages[2]
        let seed = try XCTUnwrap(saved.discussionTaskSeed(idea: idea))
        XCTAssertEqual(seed.teamID, topic.teamId)
        XCTAssertEqual(seed.topicID, topic.id)
        XCTAssertTrue(seed.goal.contains(question) && seed.goal.contains(idea.text))
        XCTAssertFalse(seed.goal.contains(saved.messages[1].text))
        store.open(.compose(seed))
        try await Task.sleep(for: .milliseconds(400))
        try await attach("discussion-task-draft", window: window)
        store.back()
        let quiet = try XCTUnwrap(store.discussionCommand(saved, text: "没别的意见就到这里。"))
        let quietResult = await store.apply(quiet)
        XCTAssertNotNil(quietResult)
        try await waitFor("everyone passed") { store.board?.topics.first?.pending == nil }
        let quietTopic = try XCTUnwrap(store.board?.topics.first)
        XCTAssertNil(quietTopic.error)
        XCTAssertEqual(quietTopic.messages.count, 6)
        XCTAssertEqual(quietTopic.messages.last?.author, "user")
        XCTAssertTrue(store.liveChatActors(forTopic: topic.id).isEmpty)
        try await attach("discussion-quiet", window: window)
        let next = try XCTUnwrap(store.discussionCommand(quietTopic, text: "那跨设备呢？"))
        let started = await store.apply(next)
        let nextID = try XCTUnwrap(started?.topics.first?.pendingDiscussionID)
        try await Task.sleep(for: .milliseconds(500))
        var stop = WorkspaceCommand(.stopDiscussion, id: nextID)
        stop.topicId = topic.id
        let stopped = await store.apply(stop)
        XCTAssertNil(stopped?.topics.first?.pending)
        XCTAssertEqual(stopped?.topics.first?.discussionStopped, true)
        XCTAssertEqual(stopped?.topics.first?.messages.count, 7)
        XCTAssertTrue(store.liveChatActors(forTopic: topic.id).isEmpty)
        await store.refresh()
        XCTAssertEqual(store.board?.topics.first?.messages, stopped?.topics.first?.messages)
        XCTAssertEqual(store.board?.runs.map(\.id), snapshot.runs.map(\.id))
        try await attach("discussion-stopped", window: window)
        let last = try XCTUnwrap(stopped?.topics.first)
        let action = try XCTUnwrap(store.discussionCommand(last, text: "请运行命令检查计数器初值是否为 1，写入核对结果。", tools: .coding))
        let requested = await store.apply(action)
        XCTAssertNotNil(requested, store.error ?? "Discussion command failed")
        try await waitFor("chair assigned verification to QA") { !store.approvals(forTopic: last.id).isEmpty }
        await store.refresh()
        let approval = try XCTUnwrap(store.approvals(forTopic: last.id).first)
        XCTAssertEqual(approval.botId, "qa")
        XCTAssertEqual(approval.toolName, "bash")
        XCTAssertTrue(approval.runId.isEmpty)
        XCTAssertEqual(store.board?.topics.first?.discussion?.botId, "qa")
        XCTAssertEqual(store.board?.topics.first?.discussion?.mode, "operate")
        XCTAssertEqual(store.board?.topics.first?.discussion?.toolPolicy, .coding)
        try await attach("discussion-command", window: window)
        await store.respondToApproval(approval, decision: .allowOnce)
        try await waitFor("chair compared tool results with the user goal") { store.board?.topics.first?.pending == nil }
        let verified = try XCTUnwrap(store.board?.topics.first)
        XCTAssertNil(verified.error)
        XCTAssertEqual(verified.messages.last?.outcome, "met")
        XCTAssertEqual(verified.messages.last?.author, topic.coordinator)
        XCTAssertEqual(verified.messages.dropLast().last?.tools?.first?.status, "completed")
        XCTAssertEqual(store.board?.runs.map(\.id), snapshot.runs.map(\.id))
        XCTAssertTrue(store.approvals(forTopic: last.id).isEmpty)
        try await attach("discussion-verified", window: window)
    }

    func testSoloRoutinePostsToPrivateChat() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let rawPort = environment["PI_BOTS_LOOPBACK_PORT"], let port = Int(rawPort) else {
            throw XCTSkip("Run with the local PI-adaptor fixture in scripts/test-bots-loopback.mjs")
        }
        let token = try XCTUnwrap(environment["PI_BOTS_LOOPBACK_TOKEN"])
        let projectID = try XCTUnwrap(environment["PI_BOTS_LOOPBACK_PROJECT"])
        let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .connect(host: "127.0.0.1", port: port).get()
        let socket = try await RACPWebSocket.connect(on: channel, bearerToken: token)
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: nil)
        let reader = Task {
            for await data in socket.inbound { await client.receiveForTesting(data) }
        }
        defer {
            reader.cancel()
            Task { await client.stop(); await socket.close() }
        }
        try await client.handshake()
        try await client.subscribeHost()
        let connection = ConnectionModel(cacheStoreOverride: SessionCacheStore(offlineCacheLimit: 50, inMemory: .init()))
        let hostID = UUID()
        connection.installConnectionPiecesForTesting(oldClient: client, hostID: hostID)
        connection.info = await client.info()
        let store = WorkspaceStore(connection: connection, hostID: hostID, projectID: projectID, persistsLocalState: false)
        XCTAssertTrue(store.supportsHostShared && store.supportsStreaming && store.supportsFullAccess)
        XCTAssertTrue(store.availableToolPolicies.contains(.fullAccess))
        await store.refresh(models: true)
        let board = try XCTUnwrap(store.board, store.readError ?? "Missing project board")
        let provider = try XCTUnwrap(store.provider)
        XCTAssertTrue(store.supportsSoloRoutines)
        XCTAssertTrue(store.supportsRoutineEdit)
        XCTAssertTrue(store.supportsRoutineRunNow)
        let startInbox = try await client.workspaceInbox()
        let bot = try XCTUnwrap(board.bots.first { $0.id == "dev" })
        let seed = WorkspaceSeed(goal: "汇总项目近期的开发进度", routine: true, botID: bot.id, dispatch: "direct")
        store.open(.compose(seed))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let view = UIHostingController(rootView: WorkspaceHome(preview: store).environment(\.locale, Locale(identifier: "zh_CN")))
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = view
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }

        try await attach("solo-create", window: window)
        let draft = WorkspaceTaskDraft(seed: seed, board: board, provider: provider, model: store.modelID)
        XCTAssertEqual(draft.toolPolicy, .readOnly)
        XCTAssertNil(draft.issue(board: board, provider: provider, providers: store.providers))
        var command = draft.command(provider: provider, board: board)
        command.name = "每日项目简报"
        command.timeZone = "Asia/Shanghai"
        command.nextAt = Int(Date.now.addingTimeInterval(3600).timeIntervalSince1970 * 1000)
        command.criteria = ["contains:开发进度"]
        command.toolPolicy = WorkspaceToolPolicy.none
        command.schedule = .daily
        command.intervalMinutes = 1440
        command.notifyOnResult = true
        let response = await store.apply(command)
        let created = try XCTUnwrap(response, store.error ?? "no routine board")
        let original = try XCTUnwrap(created.routines.first, "no routine")
        XCTAssertTrue(original.plan.isSolo)
        XCTAssertEqual(original.plan.botId, bot.id)
        XCTAssertTrue(created.runs.isEmpty)
        store.back(replacing: .delegation(original.id))
        try await Task.sleep(for: .milliseconds(460))
        try await attach("solo-details", window: window)
        store.open(.editRoutine(original.id))
        try await Task.sleep(for: .milliseconds(450))
        try await attach("routine-edit", window: window)
        if let scroll = verticalScrollView(in: window) {
            scroll.setContentOffset(CGPoint(x: 0, y: min(scroll.contentSize.height - scroll.bounds.height, 464)), animated: false)
            try await attach("routine-requirements", window: window)
        }
        var changes = WorkspaceTaskDraft(routine: original, board: created)
        var timing = WorkspaceRoutineDraft(routine: original)
        XCTAssertNil(timing.editCommand(for: changes))
        timing.fire = .now.addingTimeInterval(4)
        timing.schedule = .interval
        timing.interval = 60
        timing.name = "每小时项目简报"
        changes.goal = "核对计数器的初始值，给我一份项目简报"
        changes.criteria = "contains:初始值为 0\ncontains:测试"
        changes.toolPolicy = .readOnly
        changes.requests = 3
        let edit = try XCTUnwrap(timing.editCommand(for: changes))
        let edited = await store.apply(edit, snapshot: created)
        let routine = try XCTUnwrap(edited?.routines.first, store.error ?? "edit failed")
        XCTAssertEqual(edited?.routines.count, 1)
        XCTAssertEqual(routine.id, original.id)
        XCTAssertEqual(routine.plan.topicId, original.plan.topicId)
        XCTAssertEqual(routine.plan.goal, changes.goal)
        XCTAssertEqual(routine.plan.criteria, changes.rules)
        XCTAssertEqual(routine.plan.toolPolicy, .readOnly)
        XCTAssertEqual(routine.nextAt, edit.nextAt)
        XCTAssertEqual(routine.intervalMinutes, 60)
        XCTAssertEqual(routine.schedule, .interval)
        store.back()
        try await Task.sleep(for: .milliseconds(460))
        try await attach("routine-updated", window: window)
        store.routes = [.topic(routine.plan.topicId)]
        let stream = await client.stream()
        let consumer = Task {
            for await update in stream {
                guard case .workspaceEvent = update else { continue }
                await connection.apply(update, client: client, generation: connection.currentConnectionGeneration)
            }
        }
        defer { consumer.cancel() }
        // The production scheduler ticks every 15 seconds. Do not manually start or accept this run.
        try await waitFor("private result", timeout: .seconds(35)) { store.board?.runs.first?.resultTopicId != nil }
        let result = try XCTUnwrap(store.board)
        let run = try XCTUnwrap(result.runs.first)
        XCTAssertEqual(run.status, "completed")
        XCTAssertTrue(run.automatic)
        XCTAssertEqual(run.goal, changes.goal)
        XCTAssertEqual(run.criteria, changes.rules)
        XCTAssertEqual(run.routineId, original.id)
        XCTAssertEqual(run.maxRequests, 3)
        XCTAssertEqual(result.routines.first?.nextAt, routine.nextAt + 3600_000)
        XCTAssertTrue(store.pendingApprovals.isEmpty)
        let topic = try XCTUnwrap(result.topics.first { $0.id == routine.plan.topicId })
        let message = try XCTUnwrap(topic.messages.first)
        XCTAssertEqual(message.text, run.artifact)
        XCTAssertEqual(message.author, bot.id)
        XCTAssertEqual(message.routineName, routine.name)
        XCTAssertTrue(message.text.contains("今日项目简报"))
        XCTAssertTrue(message.text.contains("初始值为 0"))
        XCTAssertEqual(run.requests, 2)
        let target = try XCTUnwrap(result.privateResult(for: run.id))
        XCTAssertEqual(target.messageID, message.id)
        XCTAssertEqual(target.topicID, topic.id)
        let binding = TaskBinding(hostID: hostID, serverID: "local-host", deviceID: "simulator")
        let old = WorkspaceSummary(binding: binding, date: .distantPast, snapshot: startInbox)
        let current = WorkspaceSummary(binding: binding, date: Date(), snapshot: try await client.workspaceInbox())
        let item = try XCTUnwrap(current.notice(comparedTo: old))
        XCTAssertEqual(item.resultTopicId, topic.id)
        XCTAssertNotNil(item.resultAt)
        XCTAssertNotNil(current.snapshot.observedAt)
        XCTAssertTrue(current.notices(comparedTo: current).isEmpty)
        XCTAssertTrue(current.notices(comparedTo: old, remoteEnabled: true).isEmpty)
        let content = LocalNotificationCoordinator.workspaceContent(item, binding: binding)
        XCTAssertEqual(content.userInfo["task"] as? String, run.id)
        XCTAssertTrue(content.body.contains("私聊"))
        XCTAssertFalse(content.body.contains(message.text))
        store.routes = []
        try await Task.sleep(for: .milliseconds(500))
        await store.openNoticeTarget(item.id)
        XCTAssertEqual(store.routes, [.topic(topic.id)])
        try await Task.sleep(for: .milliseconds(500))
        try await attach("solo-result", window: window)
        let originalNextAt = try XCTUnwrap(result.routines.first?.nextAt)
        store.routes = [.delegation(routine.id)]
        try await Task.sleep(for: .milliseconds(500))
        try await attach("run-now-enabled", window: window)
        await store.runRoutineNow(routine.id, snapshot: result)
        XCTAssertEqual(store.routes.last, .topic(topic.id), store.error ?? "manual launch did not open the private conversation")
        try await waitFor("manual private reply") { store.board?.topics.first?.messages.count == 2 }
        let manual = try XCTUnwrap(store.board)
        let once = try XCTUnwrap(manual.runs.first)
        XCTAssertTrue(once.manualRoutine == true && !once.automatic)
        XCTAssertEqual(once.withLivePatch(status: "completed").manualRoutine, true)
        XCTAssertEqual(once.routineId, routine.id)
        XCTAssertEqual(once.resultTopicId, topic.id)
        XCTAssertEqual(once.status, "completed")
        XCTAssertEqual(manual.topics.first?.messages.last?.manualRoutine, true)
        XCTAssertEqual(manual.topics.first?.messages.last?.routineRunId, once.id)
        XCTAssertEqual(manual.routines.first?.nextAt, originalNextAt)
        XCTAssertEqual(manual.routines.first?.enabled, true)
        XCTAssertEqual(manual.routines.first?.editRevision, routine.editRevision)
        let afterManual = WorkspaceSummary(binding: binding, date: Date(), snapshot: try await client.workspaceInbox())
        XCTAssertEqual(afterManual.notices(comparedTo: current).map(\.id), [once.id])
        try await attach("run-now-result", window: window)
        var settings = WorkspaceCommand(.routineSettings, id: routine.id)
        settings.enabled = false
        settings.notifyOnResult = false
        let paused = await store.apply(settings)
        XCTAssertEqual(paused?.routines.first?.enabled, false)
        XCTAssertEqual(paused?.routines.first?.notifyOnResult, false)
        var future = WorkspaceCommand(.editRoutine, id: original.id)
        future.goal = "重新启用后生成每周简报"
        future.schedule = .weekly
        future.toolPolicy = .coding
        future.approvalMode = .ask
        future.criteria = []
        let saved = await store.apply(future)
        XCTAssertEqual(saved?.routines.first?.enabled, false)
        XCTAssertEqual(saved?.routines.first?.notifyOnResult, false)
        XCTAssertEqual(saved?.routines.first?.plan.criteria, [])
        XCTAssertEqual(saved?.routines.first?.nextAt, result.routines.first?.nextAt)
        XCTAssertEqual(saved?.topics.first?.messages, manual.topics.first?.messages)
        XCTAssertEqual(saved?.runs.first?.goal, changes.goal)
        let pausedPlan = try XCTUnwrap(saved)
        store.routes = [.delegation(routine.id)]
        try await Task.sleep(for: .milliseconds(500))
        try await attach("run-now-paused", window: window)
        await store.runRoutineNow(routine.id, snapshot: pausedPlan)
        XCTAssertEqual(store.routes.last, .topic(topic.id), store.error ?? "manual paused launch failed")
        try await waitFor("muted paused reply") { store.board?.topics.first?.messages.count == 3 }
        let after = try XCTUnwrap(store.board)
        XCTAssertEqual(after.routines.first?.nextAt, originalNextAt)
        XCTAssertEqual(after.routines.first?.enabled, false)
        XCTAssertEqual(after.routines.first?.notifyOnResult, false)
        XCTAssertEqual(after.routines.first?.schedule, .weekly)
        XCTAssertEqual(after.runs.first?.goal, future.goal)
        XCTAssertEqual(after.runs.first?.manualRoutine, true)
        let muted = WorkspaceSummary(binding: binding, date: Date(), snapshot: try await client.workspaceInbox())
        XCTAssertTrue(muted.notices(comparedTo: afterManual).isEmpty)
        XCTAssertEqual(after.topics.first?.messages.first, message)
    }

    private func verticalScrollView(in root: UIView) -> UIScrollView? {
        if let scroll = root as? UIScrollView, scroll.contentSize.height > scroll.bounds.height + 200,
           scroll.bounds.width > 300, scroll.window != nil { return scroll }
        for child in root.subviews.reversed() {
            if let scroll = verticalScrollView(in: child) { return scroll }
        }
        return nil
    }

    private func waitFor(_ stage: String, timeout: Duration = .seconds(20), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(25)) }
        if !condition() { print("Loopback timed out waiting for \(stage)"); throw LoopbackError.timeout(stage) }
    }

    private enum LoopbackError: Error { case timeout(String) }

    private func attach(_ name: String, window: UIWindow) async throws {
        try await Task.sleep(for: .milliseconds(350))
        window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(size: window.bounds.size).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true))
        }
        let attachment = XCTAttachment(image: image)
        attachment.lifetime = .keepAlways
        attachment.name = name
        add(attachment)
    }
}
#endif
