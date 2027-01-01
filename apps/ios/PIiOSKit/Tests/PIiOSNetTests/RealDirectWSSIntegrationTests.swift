import Darwin
import Foundation
import PIiOSCore
import XCTest

@testable import PIiOSNet

final class RealDirectWSSIntegrationTests: XCTestCase {
    // Direct WSS allows 60 frames per 10 s, including ACKs and commands.
    // Keep the 12 s wait budget without flooding the host with workspace/read.
    private static let workspacePolls = 0..<24
    private static let workspacePollInterval = Duration.milliseconds(500)

    func testRealDirectWSSAuthenticatesAndListsProjectsWithoutSSH() async throws {
        try await withLocalServer(scenario: "reply", verify: Self.verifyModelTurns)
    }

    func testPersistentEditSupersedesPendingApprovalOverDirectWSS() async throws {
        try await withLocalServer(scenario: "persistent", verify: Self.verifyPersistentEdit)
    }

    func testPersistentDecisionRetainsCheckpointOverDirectWSS() async throws {
        try await withLocalServer(scenario: "decision") { client, _, fixture in
            let project = try await client.registerProject(path: fixture.projectPath)
            let session = try await client.createSession(projectId: project.id, providerId: fixture.providerID,
                                                         modelId: fixture.modelID, permissionMode: .ask)
            let id = session.id
            try await client.attach(sessionId: id)
            func settle(_ turnID: String) async throws -> RACPTurnRef {
                for _ in 0..<180 {
                    let view = await client.sessionView()
                    if let turn = view.lastTurn, turn.id == turnID { return turn }
                    try await Task.sleep(for: .milliseconds(100))
                }
                throw DirectIOSServerError(description: "持续任务未结束")
            }
            var options = RACPPersistentOptions()
            options.acceptanceCriteria = ["verify B"]
            let first = try await client.startTurn(sessionId: id, text: "Check data", admission: nil,
                                                   idempotencyKey: "ask-which", persistent: options)
            let waiting = try await settle(first.turn.id)
            XCTAssertEqual(waiting.persistent?.phase, "needs_input")
            XCTAssertEqual(waiting.persistent?.nextAction, "请选择：A. 使用原件；B. 单独验证。")
            let before = await client.sessionView()
            XCTAssertTrue(before.pendingApprovals.isEmpty)
            let reply = "选择 B：单独验证。"
            let resumed = try await client.startTurn(sessionId: id, text: reply, admission: nil,
                                                    idempotencyKey: "choose-b", persistent: .resume(confirmedTurnID: waiting.id))
            let final = try await settle(resumed.turn.id)
            let state = try XCTUnwrap(final.persistent)
            XCTAssertEqual(state.previousTurnId, waiting.id)
            XCTAssertTrue(state.options.enabled)
            XCTAssertEqual(state.goal, "Check data")
            XCTAssertEqual(state.criteria, ["verify B"])
            XCTAssertTrue(state.constraints.contains(reply))
            XCTAssertEqual(state.phase, "completed")
            XCTAssertEqual(state.verification, "reviewed")
        }
    }

    func testSharedUnlimitedTaskBudgetDefaultsOverDirectWSS() async throws {
        try await withLocalServer(scenario: "workspace-dispatch") { client, _, fixture in
            let info = await client.info()
            XCTAssertTrue(info?.supports(.workspaceTaskBudget) == true)
            let libraryID = WorkspaceBoard.libraryProjectID
            let library = try await client.workspace(projectID: libraryID)
            XCTAssertEqual(library.supportsUnlimitedTaskBudget, true)
            XCTAssertEqual(library.supportsUnlimitedRepairs, true)
            XCTAssertEqual(library.taskBudgetDefaults, WorkspaceBoard.TaskBudget())
            let unlimited = WorkspaceBoard.TaskBudget(maxRequests: 0, maxTokens: 0, maxSeconds: 0, maxRepairs: 0, unlimitedRepairs: true)
            var defaults = WorkspaceCommand(.taskBudgetDefaults)
            defaults.setBudget(unlimited)
            let saved = try await client.applyWorkspace(defaults, to: library)
            XCTAssertEqual(saved.taskBudgetDefaults, unlimited)
            let repeated = try await client.applyWorkspace(defaults, to: library)
            XCTAssertEqual(repeated.revision, saved.revision)
            let projects = try await client.listProjects()
            XCTAssertTrue(projects.isEmpty)

            let project = try await client.registerProject(path: fixture.projectPath)
            var board = try await client.workspace(projectID: project.id)
            XCTAssertEqual(board.supportsUnlimitedTaskBudget, true)
            XCTAssertEqual(board.taskBudgetDefaults, unlimited)
            do {
                _ = try await client.applyWorkspace(defaults, to: board)
                XCTFail("项目不能修改共享任务默认预算")
            } catch RACPClientError.server(code: .invalidArgument, message: _) {}
            struct Providers: Decodable, Sendable { let providers: [RACPV2Provider] }
            let result: Providers = try await client.request(.providerList, params: .object([:]))
            let endpoint = try XCTUnwrap(result.providers.first { $0.id == fixture.providerID }?.baseUrl)
            func draft() -> WorkspaceCommand {
                var task = WorkspaceCommand(.draft)
                task.dispatch = "direct"
                task.botId = "dev"
                task.providerId = fixture.providerID
                task.modelId = fixture.modelID
                task.baseUrl = endpoint
                task.goal = "Produce B"
                task.criteria = ["contains:B"]
                return task
            }
            // A one-off override changes only the provided fields, including an explicit no-repairs limit.
            var oneOff = draft()
            oneOff.maxRequests = 5
            oneOff.maxRepairs = 0
            board = try await client.applyWorkspace(oneOff, to: board)
            let custom = try XCTUnwrap(board.runs.first)
            XCTAssertEqual([custom.maxRequests, custom.maxTokens, custom.maxSeconds, custom.maxRepairs], [5, 0, 0, 0])
            XCTAssertFalse(custom.canRepair)

            // Omit all four values so the host must apply the saved defaults before executing.
            board = try await client.applyWorkspace(draft(), to: board)
            let id = try XCTUnwrap(board.runs.first?.id)
            XCTAssertNotEqual(id, custom.id)
            _ = try await client.applyWorkspace(.init(.start, id: id), to: board)
            for _ in Self.workspacePolls {
                board = try await client.workspace(projectID: project.id)
                if board.runs.first(where: { $0.id == id })?.active == false { break }
                try await Task.sleep(for: Self.workspacePollInterval)
            }
            let run = try XCTUnwrap(board.runs.first { $0.id == id })
            XCTAssertEqual(run.budget, unlimited)
            XCTAssertTrue(run.canRepair)
            XCTAssertEqual(run.status, "approval", run.note)
            XCTAssertEqual(run.artifact, "B")
            XCTAssertEqual(run.steps.map(\.kind), ["plan", "write", "write"])
            XCTAssertEqual(run.requests, 3)
            XCTAssertEqual(run.repairs, 1)
            XCTAssertGreaterThan(run.tokens, 0)
            XCTAssertEqual(run.tokens, run.steps.reduce(0) { $0 + $1.tokens })
            var cap = WorkspaceCommand(.edit, id: id)
            cap.setBudget(.init(maxRequests: 0, maxTokens: 0, maxSeconds: 0, maxRepairs: 0))
            board = try await client.applyWorkspace(cap, to: board)
            let capped = try XCTUnwrap(board.runs.first { $0.id == id })
            XCTAssertFalse(capped.canRepair)
            XCTAssertEqual(capped.digest, run.digest)
            XCTAssertEqual(capped.repairs, run.repairs)
            let final = try await client.workspace(projectID: libraryID)
            XCTAssertEqual(final.taskBudgetDefaults, unlimited)
            XCTAssertTrue(final.runs.isEmpty)
        }
    }

    func testSharedBotLibraryAndUnlimitedTaskTokensOverDirectWSS() async throws {
        try await withLocalServer(scenario: "workspace-dispatch") { client, _, fixture in
            let info = await client.info()
            XCTAssertTrue(info?.supports(.workspaceLibrary) == true)
            let libraryID = WorkspaceBoard.libraryProjectID
            XCTAssertEqual(libraryID, "")
            var library = try await client.workspace(projectID: libraryID)
            XCTAssertEqual(library.sharedLibrary, true)
            XCTAssertTrue(library.topics.isEmpty && library.runs.isEmpty && library.memories.isEmpty && library.routines.isEmpty)
            struct Providers: Decodable, Sendable { let providers: [RACPV2Provider] }
            let result: Providers = try await client.request(.providerList, params: .object([:]))
            let endpoint = try XCTUnwrap(result.providers.first { $0.id == fixture.providerID }?.baseUrl)

            // Create an assistant with a pinned model and a team before registering any project.
            var role = WorkspaceCommand(.bot)
            role.name = "共享撰稿人"
            role.prompt = "按验收条件撰写文稿。"
            role.providerId = fixture.providerID
            role.modelId = fixture.modelID
            role.baseUrl = endpoint
            library = try await client.applyWorkspace(role, to: library)
            let writer = try XCTUnwrap(library.bots.first { $0.name == role.name })
            var team = WorkspaceCommand(.team)
            team.name = "共享撰稿组"
            team.coordinator = writer.id
            team.members = [writer.id, "qa", "review"]
            library = try await client.applyWorkspace(team, to: library)
            let group = try XCTUnwrap(library.teams.first { $0.name == team.name })
            let archive = try await client.exportWorkspaceTemplate(projectID: libraryID, teamID: group.id)
            let preview = try await client.previewWorkspaceTemplate(projectID: libraryID, archive: archive)
            XCTAssertEqual(preview.teams.first?.name, group.name)
            XCTAssertEqual(preview.bots.count, 3)
            XCTAssertTrue(preview.bots.allSatisfy { $0.providerId == nil && $0.modelId.isEmpty })
            var imported = WorkspaceCommand(.import)
            imported.archive = Data(#"{"name":"资料整理员","prompt":"标记来源。"}"#.utf8).base64EncodedString()
            library = try await client.applyWorkspace(imported, to: library)
            let other = try XCTUnwrap(library.bots.first { $0.name == "资料整理员" })
            let projects = try await client.listProjects()
            XCTAssertTrue(projects.isEmpty)

            var topic = WorkspaceCommand(.topic)
            topic.name = "项目私聊"
            topic.botId = writer.id
            do {
                _ = try await client.applyWorkspace(topic, to: library)
                XCTFail("共享库不能创建项目话题")
            } catch RACPClientError.server(code: .invalidArgument, message: _) {}

            let project = try await client.registerProject(path: fixture.projectPath)
            var board = try await client.workspace(projectID: project.id)
            XCTAssertEqual(board.supportsUnlimitedTaskTokens, true)
            XCTAssertEqual(board.teams.first { $0.id == group.id }?.members, team.members)
            XCTAssertTrue(board.bots.contains { $0.id == other.id })
            let shared = try XCTUnwrap(board.bots.first { $0.id == writer.id })
            XCTAssertEqual(shared.providerId, fixture.providerID)
            XCTAssertEqual(shared.baseUrl, endpoint)
            XCTAssertEqual(shared.modelId, fixture.modelID)
            board = try await client.applyWorkspace(topic, to: board)
            let privateID = try XCTUnwrap(board.topics.first?.id)

            library = try await client.workspace(projectID: libraryID)
            XCTAssertTrue(library.topics.isEmpty)
            var edit = WorkspaceCommand(.bot, id: other.id)
            edit.name = "共享资料整理员"
            edit.prompt = other.prompt
            library = try await client.applyWorkspace(edit, to: library)
            XCTAssertEqual(library.bots.first { $0.id == other.id }?.name, edit.name)
            board = try await client.workspace(projectID: project.id)
            XCTAssertEqual(board.bots.first { $0.id == other.id }?.name, edit.name)
            XCTAssertEqual(board.topics.first?.id, privateID)

            var draft = WorkspaceCommand(.draft)
            draft.dispatch = "direct"
            draft.botId = writer.id
            draft.topicId = privateID
            draft.providerId = fixture.providerID
            draft.modelId = fixture.modelID
            draft.baseUrl = endpoint
            draft.goal = "Produce B"
            draft.criteria = ["contains:B"]
            draft.maxTokens = 0
            draft.maxRequests = 3
            draft.maxRepairs = 1
            board = try await client.applyWorkspace(draft, to: board)
            let id = try XCTUnwrap(board.runs.first?.id)
            _ = try await client.applyWorkspace(.init(.start, id: id), to: board)
            for _ in Self.workspacePolls {
                board = try await client.workspace(projectID: project.id)
                if board.runs.first?.active == false { break }
                try await Task.sleep(for: Self.workspacePollInterval)
            }
            let run = try XCTUnwrap(board.runs.first { $0.id == id })
            XCTAssertEqual(run.status, "approval", run.note)
            XCTAssertEqual(run.maxTokens, 0)
            XCTAssertEqual(run.requests, 3)
            XCTAssertEqual(run.repairs, 1)
            XCTAssertEqual(run.steps.map(\.kind), ["plan", "write", "write"])
            XCTAssertEqual(run.artifact, "B")
            XCTAssertGreaterThan(run.tokens, 0)
            XCTAssertEqual(run.tokens, run.steps.reduce(0) { $0 + $1.tokens })
            let final = try await client.workspace(projectID: libraryID)
            XCTAssertTrue(final.topics.isEmpty && final.runs.isEmpty && final.memories.isEmpty && final.routines.isEmpty)
            XCTAssertEqual(final.bots.first { $0.id == other.id }?.name, edit.name)
        }
    }

    func testWorkspaceRepairAndApprovalOverDirectWSS() async throws {
        try await withLocalServer(scenario: "workspace") { client, _, fixture in
            let project = try await client.registerProject(path: fixture.projectPath)
            let info = await client.info()
            XCTAssertTrue(info?.supports(.workspace) == true)
            XCTAssertTrue(info?.supports(.botsTokenUsage) == true)
            let p = project.id
            struct Providers: Decodable, Sendable { let providers: [RACPV2Provider] }
            let result: Providers = try await client.request(.providerList, params: .object([:]))
            let endpoint = try XCTUnwrap(result.providers.first?.baseUrl)
            var board = try await client.workspace(projectID: p)
            let archive = try await client.exportWorkspaceTemplate(projectID: p, teamID: "dev")
            let preview = try await client.previewWorkspaceTemplate(projectID: p, archive: archive)
            XCTAssertEqual(preview.bots.count, 3)
            func waitFor(_ client: RACPClient, _ ready: (WorkspaceBoard) -> Bool) async throws -> WorkspaceBoard {
                for _ in Self.workspacePolls {
                    let snapshot = try await client.workspace(projectID: p)
                    if ready(snapshot) { return snapshot }
                    try await Task.sleep(for: Self.workspacePollInterval)
                }
                throw RACPClientError.timedOut("工作空间")
            }
            for isPrivate in [true, false] {
                var topic = WorkspaceCommand(.topic)
                if isPrivate { topic.botId = "qa" } else { topic.teamId = "dev" }
                topic.name = isPrivate ? "Private" : "Group"
                board = try await client.applyWorkspace(topic, to: board)
                var send = WorkspaceCommand(.send)
                send.topicId = board.topics.first?.id
                send.text = isPrivate ? "personal" : "public"
                send.botId = "qa"
                send.providerId = fixture.providerID
                send.baseUrl = endpoint
                send.modelId = fixture.modelID
                _ = try await client.applyWorkspace(send, to: board)
                board = try await waitFor(client) { $0.topics.first?.pending == nil }
                XCTAssertEqual(board.topics.first?.messages.last?.text, isPrivate ? "private reply" : "group reply")
            }
            let chats = try await client.tokenUsage(after: nil, source: .bots)
            XCTAssertEqual(chats.entries.count, 2)
            XCTAssertTrue(chats.entries.allSatisfy { $0.source == .bots && $0.tokens?.total == 17 })
            var draft = WorkspaceCommand(.draft)
            draft.goal = "Write B"
            draft.criteria = ["contains:B"]
            draft.teamId = "dev"
            draft.topicId = board.topics.first?.id
            draft.path = "answer.txt"
            draft.providerId = fixture.providerID
            draft.baseUrl = endpoint
            draft.modelId = fixture.modelID
            let created = try await client.applyWorkspace(draft, to: board)
            let repeated = try await client.applyWorkspace(draft, to: board)
            XCTAssertEqual(repeated.runs.first?.id, created.runs.first?.id)
            let id = try XCTUnwrap(created.runs.first?.id)
            let file = URL(fileURLWithPath: fixture.projectPath).appendingPathComponent("answer.txt")
            _ = try await client.applyWorkspace(WorkspaceCommand(.start, id: id), to: created)
            // The phone disconnects immediately after dispatch. Recreate the client without any cached board.
            let configuration = await client.configuration
            await client.stop()
            let client = RACPClient(configuration: configuration, confirmer: RejectHostKey())
            await client.start()
            do {
                _ = try await Self.waitForDirectOnline(client)
                board = try await waitFor(client) { $0.runs.first?.active == false }
                let run = try XCTUnwrap(board.runs.first)
                XCTAssertEqual(run.id, id)
                XCTAssertEqual(run.status, "approval", run.note)
                let pending = try await client.workspaceInbox()
                XCTAssertEqual(pending.items.map(\.id), [id])
                XCTAssertEqual(pending.items.first?.status, "approval")
                XCTAssertEqual(pending.items.first?.projectId, p)
                let encoded = String(decoding: try JSONEncoder().encode(pending), as: UTF8.self)
                XCTAssertFalse(encoded.contains("Write B"))
                XCTAssertFalse(encoded.contains("answer.txt"))
                XCTAssertEqual(run.steps.filter { $0.kind == "test" }.map(\.passed), [false, true])
                XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
                var confirm = WorkspaceCommand(.accept, id: id)
                confirm.digest = run.digest
                let pendingBoard = board
                board = try await client.applyWorkspace(confirm, to: pendingBoard)
                let replay = try await client.applyWorkspace(confirm, to: pendingBoard)
                XCTAssertEqual(replay.revision, board.revision)
                XCTAssertEqual(replay.runs.first?.requests, run.requests)
                XCTAssertEqual(board.runs.first?.status, "completed")
                let steps = try await client.tokenUsage(after: chats.cursor, source: .bots)
                XCTAssertEqual(steps.entries.count, run.requests)
                XCTAssertEqual(steps.entries.reduce(0) { $0 + ($1.tokens?.total ?? 0) }, run.requests * 17)
                let repeatedUsage = try await client.tokenUsage(after: steps.cursor, source: .bots)
                XCTAssertTrue(repeatedUsage.entries.isEmpty)
                let sessions = try await client.tokenUsage(after: nil)
                XCTAssertTrue(sessions.entries.isEmpty)
                let completed = try await client.workspaceInbox()
                XCTAssertEqual(completed.items.first?.status, "completed")
                XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "B")
                await client.stop()
            } catch {
                await client.stopBestEffort()
                throw error
            }
        }
    }

    func testIndependentBotModelsOverDirectWSS() async throws {
        try await withLocalServer(scenario: "workspace-bot-models") { client, _, fixture in
            let project = try await client.registerProject(path: fixture.projectPath)
            let countPath = try XCTUnwrap(fixture.requestCountPath)
            struct Providers: Decodable, Sendable { let providers: [RACPV2Provider] }
            let result: Providers = try await client.request(.providerList, params: .object([:]))
            let first = try XCTUnwrap(result.providers.first { $0.id == fixture.providerID })
            let second = try XCTUnwrap(result.providers.first { $0.id != fixture.providerID })
            XCTAssertNotEqual(first.baseUrl, second.baseUrl)
            let shared = fixture.modelID
            let qaModel = "local-qa-model"
            let firstKey = WorkspaceProviderKey(providerId: first.id, baseUrl: first.baseUrl, apiKey: "fixture-runtime-first")
            let secondKey = WorkspaceProviderKey(providerId: second.id, baseUrl: second.baseUrl, apiKey: "fixture-runtime-second")
            var board = try await client.workspace(projectID: project.id)
            XCTAssertEqual(board.supportsBotModels, true)

            func bind(_ id: String, to provider: RACPV2Provider?, model: String) async throws {
                let current = try XCTUnwrap(board.bots.first { $0.id == id })
                var command = WorkspaceCommand(.bot, id: id)
                command.name = current.name
                command.prompt = current.prompt
                command.skill = current.skill
                command.thinking = model == qaModel ? "max" : ""
                command.providerId = provider?.id ?? ""
                command.baseUrl = provider?.baseUrl ?? ""
                command.modelId = model
                board = try await client.applyWorkspace(command, to: board)
                let saved = try XCTUnwrap(board.bots.first { $0.id == id })
                XCTAssertEqual(saved.providerId ?? "", provider?.id ?? "")
                XCTAssertEqual(saved.baseUrl ?? "", provider?.baseUrl ?? "")
                XCTAssertEqual(saved.modelId, model)
            }
            func useDefault(_ action: WorkspaceCommand.Action) -> WorkspaceCommand {
                var command = WorkspaceCommand(action)
                command.providerId = first.id
                command.baseUrl = first.baseUrl
                command.modelId = shared
                return command
            }
            func waitFor(_ ready: (WorkspaceBoard) -> Bool) async throws -> WorkspaceBoard {
                for _ in Self.workspacePolls {
                    let snapshot = try await client.workspace(projectID: project.id)
                    if ready(snapshot) { return snapshot }
                    try await Task.sleep(for: Self.workspacePollInterval)
                }
                throw RACPClientError.timedOut("等待独立助手模型回复")
            }
            func ask(_ topic: String, bot: String, provider: RACPV2Provider, model: String, reply: String) async throws {
                var send = useDefault(.send)
                send.topicId = topic
                send.botId = bot
                send.text = "Which model is handling this message?"
                let key = provider.id == first.id ? firstKey : secondKey
                _ = try await client.applyWorkspace(send, to: board, providerKeys: [key])
                board = try await waitFor { $0.topics.first { $0.id == topic }?.pending == nil }
                let chat = try XCTUnwrap(board.topics.first { $0.id == topic })
                XCTAssertNil(chat.error)
                let last = try XCTUnwrap(chat.messages.last)
                XCTAssertEqual(last.author, bot)
                XCTAssertEqual(last.text, reply)
                XCTAssertEqual(last.providerId, provider.id)
                XCTAssertEqual(last.modelId, model)
            }

            try await bind("dev", to: second, model: shared)
            try await bind("qa", to: second, model: qaModel)
            var personal = WorkspaceCommand(.topic)
            personal.name = "Private"
            personal.botId = "dev"
            board = try await client.applyWorkspace(personal, to: board)
            let privateID = try XCTUnwrap(board.topics.first?.id)
            var group = WorkspaceCommand(.topic)
            group.name = "Group"
            group.teamId = "dev"
            board = try await client.applyWorkspace(group, to: board)
            let groupID = try XCTUnwrap(board.topics.first?.id)
            try await ask(privateID, bot: "dev", provider: second, model: shared, reply: "Private on second")
            try await ask(groupID, bot: "qa", provider: second, model: qaModel, reply: "Group on QA")

            var draft = useDefault(.draft)
            draft.teamId = "dev"
            draft.topicId = groupID
            draft.goal = "Write B"
            draft.criteria = ["contains:B"]
            board = try await client.applyWorkspace(draft, to: board)
            let id = try XCTUnwrap(board.runs.first?.id)
            // Rebind the same model ID to another provider, then clear the QA override.
            try await bind("dev", to: first, model: shared)
            try await bind("qa", to: nil, model: "")
            try await ask(privateID, bot: "dev", provider: first, model: shared, reply: "Private on first")
            try await ask(groupID, bot: "qa", provider: first, model: shared, reply: "Group follows default")
            let history = try XCTUnwrap(board.topics.first { $0.id == privateID })
            XCTAssertEqual(history.messages.filter { $0.author == "dev" }.compactMap(\.providerId), [second.id, first.id])

            // Planning uses only the coordinator's provider from the frozen draft.
            _ = try await client.applyWorkspace(.init(.plan, id: id), to: board, providerKeys: [secondKey])
            board = try await waitFor { $0.runs.first?.active == false }
            let planned = try XCTUnwrap(board.runs.first)
            XCTAssertEqual(planned.status, "planned", planned.note)
            XCTAssertEqual(planned.members.first { $0.id == "dev" }?.providerId, second.id)
            XCTAssertEqual(planned.members.first { $0.id == "qa" }?.modelId, qaModel)
            _ = try await client.applyWorkspace(.init(.start, id: id), to: board, providerKeys: [firstKey, secondKey])
            board = try await waitFor { $0.runs.first?.active == false }
            let run = try XCTUnwrap(board.runs.first)
            XCTAssertEqual(run.status, "approval", run.note)
            XCTAssertEqual(run.steps.map(\.kind), ["plan", "write", "test", "review"])
            XCTAssertEqual(run.steps.compactMap(\.providerId), [second.id, second.id, second.id, first.id])
            XCTAssertEqual(run.steps.compactMap(\.modelId), [shared, shared, qaModel, shared])
            XCTAssertEqual(run.steps.compactMap(\.thinking), ["", "", "max", ""])
            XCTAssertEqual(try String(contentsOfFile: countPath, encoding: .utf8), "8")
            let template = try await client.exportWorkspaceTemplate(projectID: project.id, teamID: "dev")
            let manifest = String(decoding: template, as: UTF8.self)
            for privateValue in [first.id, second.id, first.baseUrl, second.baseUrl, shared, qaModel, "fixture-runtime-"] {
                XCTAssertFalse(manifest.contains(privateValue))
            }
        }
    }

    func testIndependentBotAndTeamReviewSettingsOverDirectWSS() async throws {
        let legacy = #"{"projectId":"legacy","revision":0,"bots":[],"teams":[],"topics":[],"runs":[],"memories":[],"routines":[],"delegations":[]}"#
        let legacyBoard = try JSONDecoder().decode(WorkspaceBoard.self, from: Data(legacy.utf8))
        XCTAssertNil(legacyBoard.reviewSettings)
        XCTAssertNil(legacyBoard.supportsUnlimitedReview)

        try await withLocalServer(scenario: "workspace-dispatch") { client, _, fixture in
            let project = try await client.registerProject(path: fixture.projectPath)
            let initial = try await client.workspace(projectID: project.id)
            XCTAssertEqual(initial.supportsUnlimitedReview, true)
            let defaults = try XCTUnwrap(initial.reviewSettings)
            // The built-in developer and development team deliberately share the same identifier.
            XCTAssertEqual(defaults.bots["dev"]?.review, true)
            XCTAssertEqual(defaults.bots["dev"]?.evolution, true)
            XCTAssertEqual(defaults.teams["dev"]?.review, true)
            XCTAssertEqual(defaults.teams["dev"]?.evolution, true)
            XCTAssertNil(initial.idleReview)

            var bot = WorkspaceCommand(.reviewSetting, id: "dev")
            bot.target = "bot"
            bot.scope = "review"
            bot.enabled = false
            let configured = try await client.applyWorkspace(bot, to: initial)
            let replay = try await client.applyWorkspace(bot, to: initial)
            XCTAssertEqual(replay.revision, configured.revision)
            XCTAssertEqual(replay.reviewSettings?.bots["dev"]?.review, false)
            XCTAssertEqual(replay.reviewSettings?.bots["dev"]?.evolution, true)
            XCTAssertEqual(replay.reviewSettings?.teams["dev"]?.review, true)
            XCTAssertNil(replay.idleReview)

            struct Providers: Decodable, Sendable { let providers: [RACPV2Provider] }
            let result: Providers = try await client.request(.providerList, params: .object([:]))
            let endpoint = try XCTUnwrap(result.providers.first { $0.id == fixture.providerID }?.baseUrl)
            func authorize(minutes: Int, count: Int, maxTokens: Int) -> WorkspaceCommand {
                var command = WorkspaceCommand(.idleReview)
                command.enabled = true
                command.providerId = fixture.providerID
                command.modelId = fixture.modelID
                command.baseUrl = endpoint
                command.minutes = minutes
                command.intervalMinutes = 5
                command.count = count
                command.maxTokens = maxTokens
                return command
            }
            let active = try await client.applyWorkspace(authorize(minutes: 60, count: 2, maxTokens: 64_000), to: configured)
            let grant = try XCTUnwrap(active.idleReview)
            XCTAssertNotEqual(grant.unlimitedCount, true)

            var team = WorkspaceCommand(.reviewSetting, id: "dev")
            team.target = "team"
            team.scope = "evolution"
            team.enabled = false
            team.grantId = grant.id
            let changed = try await client.applyWorkspace(team, to: active)
            XCTAssertEqual(changed.idleReview?.id, grant.id)
            XCTAssertEqual(changed.idleReview?.until, grant.until)
            XCTAssertEqual(changed.idleReview?.remaining, 2)
            XCTAssertEqual(changed.reviewSettings?.teams["dev"]?.review, true)
            XCTAssertEqual(changed.reviewSettings?.teams["dev"]?.evolution, false)
            XCTAssertEqual(changed.reviewSettings?.bots["dev"]?.evolution, true)

            var revoke = WorkspaceCommand(.idleReview, id: grant.id)
            revoke.enabled = false
            _ = try await client.applyWorkspace(revoke, to: changed)
            let saved = try await client.workspace(projectID: project.id)
            XCTAssertNil(saved.idleReview)
            XCTAssertEqual(saved.reviewSettings?.bots["dev"]?.review, false)
            XCTAssertEqual(saved.reviewSettings?.bots["dev"]?.evolution, true)
            XCTAssertEqual(saved.reviewSettings?.teams["dev"]?.review, true)
            XCTAssertEqual(saved.reviewSettings?.teams["dev"]?.evolution, false)
            XCTAssertEqual(saved.bots.map(\.version), initial.bots.map(\.version))
            XCTAssertEqual(saved.teams.map(\.version), initial.teams.map(\.version))
            XCTAssertTrue(saved.runs.isEmpty)

            // Zero removes only the selected limit. An unlimited grant still has a revocable identity.
            var current = saved
            for (minutes, count, tokens) in [(0, 2, 64_000), (60, 0, 64_000), (60, 2, 0), (0, 0, 0)] {
                let command = authorize(minutes: minutes, count: count, maxTokens: tokens)
                let authorized = try await client.applyWorkspace(command, to: current)
                let snapshot = try await client.workspace(projectID: project.id)
                let policy = try XCTUnwrap(snapshot.idleReview)
                XCTAssertEqual(policy.id, authorized.idleReview?.id)
                XCTAssertEqual(policy.until == 0, minutes == 0)
                XCTAssertEqual(policy.remaining, count)
                XCTAssertEqual(policy.unlimitedCount == true, count == 0)
                XCTAssertEqual(policy.maxTokens, tokens)
                XCTAssertEqual(policy.intervalMinutes, 5)
                var stop = WorkspaceCommand(.idleReview, id: policy.id)
                stop.enabled = false
                current = try await client.applyWorkspace(stop, to: snapshot)
                XCTAssertNil(current.idleReview)
                XCTAssertEqual(current.reviewSettings?.bots["dev"]?.review, false)
                XCTAssertEqual(current.reviewSettings?.teams["dev"]?.evolution, false)
            }
        }
    }

    func testDesignBotFromChiefConversationOverDirectWSS() async throws {
        try await withLocalServer(scenario: "workspace-bot-design") { client, _, fixture in
            let project = try await client.registerProject(path: fixture.projectPath)
            let countPath = try XCTUnwrap(fixture.requestCountPath)
            struct Providers: Decodable, Sendable { let providers: [RACPV2Provider] }
            let result: Providers = try await client.request(.providerList, params: .object([:]))
            let endpoint = try XCTUnwrap(result.providers.first { $0.id == fixture.providerID }?.baseUrl)
            let initial = try await client.workspace(projectID: project.id)
            XCTAssertEqual(initial.supportsBotDesign, true)
            XCTAssertNil(initial.botDesign)
            let chiefID = try XCTUnwrap(initial.chiefId)
            var topic = WorkspaceCommand(.topic)
            topic.botId = chiefID
            topic.name = "助手需求"
            var board = try await client.applyWorkspace(topic, to: initial)
            let topicID = try XCTUnwrap(board.topics.first?.id)

            func bound(_ action: WorkspaceCommand.Action) -> WorkspaceCommand {
                var command = WorkspaceCommand(action)
                command.topicId = topicID
                command.providerId = fixture.providerID
                command.modelId = fixture.modelID
                command.baseUrl = endpoint
                return command
            }
            func waitFor(_ ready: (WorkspaceBoard) -> Bool) async throws -> WorkspaceBoard {
                for _ in Self.workspacePolls {
                    let snapshot = try await client.workspace(projectID: project.id)
                    if ready(snapshot) { return snapshot }
                    try await Task.sleep(for: Self.workspacePollInterval)
                }
                throw RACPClientError.timedOut("等待首席助手回复或生成草稿")
            }

            let requests = ["我想让一位助手把访谈记录整理成简报。", "请保留来源并标注待核实项。"]
            for (index, text) in requests.enumerated() {
                var send = bound(.send)
                send.text = text
                _ = try await client.applyWorkspace(send, to: board)
                board = try await waitFor { $0.topics.first?.pending == nil }
                let chat = try XCTUnwrap(board.topics.first)
                XCTAssertNil(chat.error)
                XCTAssertEqual(chat.messages.count, (index + 1) * 2)
                XCTAssertEqual(chat.messages.last?.author, chiefID)
            }
            // Only the topic is supplied. The fixture checks that both previous user turns reach the model.
            let design = bound(.designBot)
            let submitted = try await client.applyWorkspace(design, to: board)
            let designID = try XCTUnwrap(submitted.botDesign?.id)
            let ready = try await waitFor { $0.botDesign?.id == designID && $0.botDesign?.status != "pending" }
            let proposal = try XCTUnwrap(ready.botDesign)
            XCTAssertEqual(proposal.status, "ready", proposal.note)
            XCTAssertEqual(proposal.topicId, topicID)
            XCTAssertEqual(proposal.messageId, board.topics.first?.messages.last?.id)
            XCTAssertEqual(proposal.name, "访谈编辑")
            XCTAssertEqual(proposal.prompt, "将访谈记录整理成简报。")
            XCTAssertEqual(proposal.skill, "保留来源，标出待核实项。")
            XCTAssertEqual(ready.bots.map(\.id), initial.bots.map(\.id))
            let replay = try await client.applyWorkspace(design, to: board)
            XCTAssertEqual(replay.revision, ready.revision)
            XCTAssertEqual(replay.botDesign?.id, designID)

            var create = WorkspaceCommand(.createDesignedBot, id: designID)
            create.name = "访谈简报助手"
            create.prompt = proposal.prompt + "先写结论。"
            create.skill = proposal.skill + "附上日期。"
            let confirmed = try await client.applyWorkspace(create, to: ready)
            XCTAssertNil(confirmed.botDesign)
            let bot = try XCTUnwrap(confirmed.bots.first)
            XCTAssertFalse(initial.bots.contains { $0.id == bot.id })
            XCTAssertEqual(bot.name, create.name)
            XCTAssertEqual(bot.prompt, create.prompt)
            XCTAssertEqual(bot.skill, create.skill)
            XCTAssertEqual(confirmed.reviewSettings?.bots[bot.id]?.review, false)
            XCTAssertEqual(confirmed.reviewSettings?.bots[bot.id]?.evolution, false)
            let repeated = try await client.applyWorkspace(create, to: ready)
            XCTAssertEqual(repeated.revision, confirmed.revision)
            XCTAssertNil(repeated.botDesign)
            XCTAssertEqual(repeated.bots.map(\.id), [bot.id] + initial.bots.map(\.id))
            XCTAssertEqual(try String(contentsOfFile: countPath, encoding: .utf8), "3")
            var turn = bound(.send)
            turn.text = "再建一位专门分析财报里的现金流的助手。"
            _ = try await client.applyWorkspace(turn, to: repeated)
            let discussion = try await waitFor { $0.topics.first?.pending == nil }
            var automatic = bound(.designBot)
            automatic.enabled = true
            _ = try await client.applyWorkspace(automatic, to: discussion)
            let done = try await waitFor { $0.botDesign?.status != "pending" }
            let created = try XCTUnwrap(done.botDesign)
            XCTAssertEqual(created.status, "created", created.note)
            let id = try XCTUnwrap(created.createdBotId)
            XCTAssertEqual(done.bots.first?.id, id)
            XCTAssertEqual(done.bots.first?.name, "财报专员")
            XCTAssertEqual(done.reviewSettings?.bots[id]?.review, false)
            XCTAssertEqual(done.reviewSettings?.bots[id]?.evolution, false)
            let retried = try await client.applyWorkspace(automatic, to: discussion)
            XCTAssertEqual(retried.bots.count, initial.bots.count + 2)
            XCTAssertEqual(try String(contentsOfFile: countPath, encoding: .utf8), "5")
        }
    }

    func testPIBotTemplateDirectAndChiefRevisionOverDirectWSS() async throws {
        try await withLocalServer(scenario: "workspace-dispatch") { client, _, fixture in
            let project = try await client.registerProject(path: fixture.projectPath)
            let projectID = project.id
            struct Providers: Decodable, Sendable { let providers: [RACPV2Provider] }
            let result: Providers = try await client.request(.providerList, params: .object([:]))
            let endpoint = try XCTUnwrap(result.providers.first { $0.id == fixture.providerID }?.baseUrl)
            func bound(_ action: WorkspaceCommand.Action) -> WorkspaceCommand {
                var command = WorkspaceCommand(action)
                command.providerId = fixture.providerID
                command.modelId = fixture.modelID
                command.baseUrl = endpoint
                return command
            }
            func execute(_ board: WorkspaceBoard, id: String) async throws -> WorkspaceBoard {
                _ = try await client.applyWorkspace(WorkspaceCommand(.start, id: id), to: board)
                for _ in Self.workspacePolls {
                    let next = try await client.workspace(projectID: projectID)
                    if let run = next.runs.first(where: { $0.id == id }), !run.active {
                        XCTAssertEqual(run.status, "approval", run.note)
                        return next
                    }
                    try await Task.sleep(for: Self.workspacePollInterval)
                }
                throw RACPClientError.timedOut("等待 PI Bot 交付")
            }

            var board = try await client.workspace(projectID: projectID)
            XCTAssertEqual(board.chiefId, "pi-chief")
            XCTAssertNil(board.idleReview)
            var idle = bound(.idleReview)
            idle.enabled = true
            idle.minutes = 60
            idle.intervalMinutes = 5
            idle.count = 1
            idle.maxTokens = 64_000
            board = try await client.applyWorkspace(idle, to: board)
            XCTAssertEqual(board.idleReview?.remaining, 1)
            XCTAssertEqual(board.idleReview?.intervalMinutes, 5)
            var revoke = WorkspaceCommand(.idleReview, id: try XCTUnwrap(board.idleReview?.id))
            revoke.enabled = false
            board = try await client.applyWorkspace(revoke, to: board)
            XCTAssertNil(board.idleReview)

            let manifest = """
            {"format":"pibot-team","version":3,"groups":[],"bots":[
              {"ref":"writer","name":"写作助手","systemPrompt":"按读者和场合拟写、润色文稿。","skillText":""}
            ]}
            """
            var add = WorkspaceCommand(.import)
            add.archive = Data(manifest.utf8).base64EncodedString()
            add.language = "zh"
            board = try await client.applyWorkspace(add, to: board)
            let writer = try XCTUnwrap(board.bots.first { $0.name == "写作助手" })
            XCTAssertNotEqual(writer.id, "writer")
            var topic = WorkspaceCommand(.topic)
            topic.botId = writer.id
            topic.name = "Private brief"
            board = try await client.applyWorkspace(topic, to: board)
            let chat = try XCTUnwrap(board.topics.first)
            XCTAssertTrue(chat.isPrivate)
            var direct = bound(.draft)
            direct.dispatch = "direct"
            direct.botId = writer.id
            direct.topicId = chat.id
            direct.goal = "Produce B"
            direct.criteria = ["contains:B"]
            board = try await client.applyWorkspace(direct, to: board)
            let directID = try XCTUnwrap(board.runs.first?.id)
            board = try await execute(board, id: directID)
            let solo = try XCTUnwrap(board.runs.first)
            XCTAssertEqual(solo.topicId, chat.id)
            XCTAssertEqual(solo.dispatch, "direct")
            XCTAssertEqual(solo.botId, writer.id)
            XCTAssertEqual(solo.members.map(\.id), [writer.id])
            XCTAssertEqual(solo.requests, 3)
            XCTAssertEqual(solo.repairs, 1)
            XCTAssertEqual(solo.artifact, "B")
            XCTAssertEqual(solo.steps.map(\.kind), ["plan", "write", "write"])
            XCTAssertTrue(solo.steps.allSatisfy { $0.author == writer.id })
            var receive = WorkspaceCommand(.accept, id: directID)
            receive.digest = solo.digest
            board = try await client.applyWorkspace(receive, to: board)
            XCTAssertEqual(board.runs.first?.status, "accepted")

            var chief = bound(.draft)
            chief.dispatch = "chief"
            chief.goal = "Delegate B"
            chief.criteria = ["contains:B"]
            board = try await client.applyWorkspace(chief, to: board)
            let chiefID = try XCTUnwrap(board.runs.first?.id)
            board = try await execute(board, id: chiefID)
            let first = try XCTUnwrap(board.runs.first)
            XCTAssertEqual(first.dispatch, "chief")
            XCTAssertEqual(first.coordinator, board.chiefId)
            XCTAssertEqual(first.requests, 4)
            XCTAssertEqual(first.steps.map(\.author), ["pi-chief", "dev", "qa", "review"])
            let assignment = try XCTUnwrap(first.assignment)
            XCTAssertEqual(assignment.writers.map(\.botId), ["dev"])
            XCTAssertEqual(assignment.writers.first?.task, "Write B")
            XCTAssertEqual(assignment.testerId, "qa")
            XCTAssertEqual(assignment.reviewerId, "review")

            var revise = WorkspaceCommand(.revise, id: chiefID)
            revise.digest = first.digest
            revise.text = "Append revised"
            board = try await client.applyWorkspace(revise, to: board)
            XCTAssertEqual(board.runs.first?.steps.last?.kind, "revise")
            XCTAssertEqual(board.runs.first?.requests, first.requests)
            board = try await execute(board, id: chiefID)
            let revised = try XCTUnwrap(board.runs.first)
            XCTAssertEqual(revised.id, chiefID)
            XCTAssertEqual(revised.requests, 7)
            XCTAssertEqual(revised.artifact, "B revised")
            XCTAssertEqual(revised.steps.suffix(3).map(\.author), ["dev", "qa", "review"])
            XCTAssertTrue(revised.steps.suffix(2).allSatisfy { $0.passed && $0.digest == revised.digest })
            XCTAssertNotEqual(revised.digest, first.digest)
            var obsolete = WorkspaceCommand(.accept, id: chiefID)
            obsolete.digest = first.digest
            do {
                _ = try await client.applyWorkspace(obsolete, to: board)
                XCTFail("退回前的验收凭据不能用于修改后的交付物")
            } catch RACPClientError.server(code: .conflict, message: _) {}
            var approve = WorkspaceCommand(.accept, id: chiefID)
            approve.digest = revised.digest
            board = try await client.applyWorkspace(approve, to: board)
            XCTAssertEqual(board.runs.first?.status, "completed")
            XCTAssertEqual(board.runs.first { $0.id == directID }?.status, "accepted")
        }
    }

    private func withLocalServer(
        scenario: String,
        verify: (RACPClient, AsyncStream<RACPClientUpdate>, DirectIOSServerProcess.Payload) async throws -> Void
    ) async throws {
        var environment = ProcessInfo.processInfo.environment
        environment["DIRECT_IOS_SCENARIO"] = scenario
        for tool in ["node", "pnpm", "openssl"] {
            guard DirectIOSServerProcess.executable(named: tool, environment: environment) != nil else {
                throw XCTSkip("缺少 \(tool)，无法执行本地真实 iOS↔adaptor WSS 集成测试")
            }
        }
        let pnpm = try XCTUnwrap(
            DirectIOSServerProcess.executable(named: "pnpm", environment: environment)
        )
        let repositoryRoot = Self.repositoryRoot
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: repositoryRoot.appendingPathComponent("apps/pi-adaptor/package.json").path
            ),
            "#filePath 推导的 repo 根目录无效：\(repositoryRoot.path)"
        )

        let launched = try DirectIOSServerProcess.launch(
            repositoryRoot: repositoryRoot,
            pnpm: pnpm,
            environment: environment
        )
        let server = launched.server
        defer { server.close() }
        let fixture = launched.payload

        let endpoint = try XCTUnwrap(
            URL(string: "wss://127.0.0.1:\(fixture.directPort)/v1/racp/ws")
        )
        let configuration = RACPConfiguration(
            ssh: nil,
            hostPort: nil,
            deviceToken: fixture.deviceToken,
            connectionPreference: .directPreferred,
            direct: DirectRACPConfiguration(
                endpoint: endpoint,
                certificateSHA256: fixture.certificateSha256,
                adaptorHostId: fixture.hostId
            )
        )
        // 生产 LiveRACPConnectionFactory 会创建 DirectRACPWebSocket；这里不注入任何 socket/factory。
        let client = RACPClient(
            configuration: configuration,
            confirmer: RejectHostKey()
        )

        do {
            let updates = await client.start()
            let status = try await Self.waitForDirectOnline(client)
            XCTAssertEqual(status.activeRoute, .direct)
            XCTAssertNil(status.directFailure)
            XCTAssertNil(status.sshFailure)

            // online(.direct) 的前置已经包含真实 WSS 上的认证 ping、pong 和 ping.hostId 核对。
            try await client.ping()
            let projects = try await client.listProjects(timeout: 10)
            XCTAssertTrue(projects.isEmpty, "临时 adaptor 数据目录不应包含预存项目")
            try await verify(client, updates, fixture)
            await client.stop()
        } catch {
            await client.stopBestEffort()
            throw error
        }

        let stopped = await client.connectionStatus()
        XCTAssertEqual(stopped.phase, .offline)
    }

    private static func verifyModelTurns(
        client: RACPClient,
        updates: AsyncStream<RACPClientUpdate>,
        fixture: DirectIOSServerProcess.Payload
    ) async throws {
        let project = try await client.registerProject(path: fixture.projectPath)
        let session = try await client.createSession(
            projectId: project.id, providerId: fixture.providerID, modelId: fixture.modelID
        )
        try await client.attach(sessionId: session.id)
        let successful = try await client.startTurn(
            sessionId: session.id, text: "Receive a local reply", admission: nil, idempotencyKey: "direct-reply"
        )
        let failed = try await client.startTurn(
            sessionId: session.id, text: "Observe a local upstream refusal", admission: .queue, idempotencyKey: "direct-failure"
        )
        XCTAssertTrue(successful.accepted)
        XCTAssertTrue(failed.accepted)
        let events = try await collectTurnEvents(updates, turnIDs: [successful.turn.id, failed.turn.id])
        let reply = "Reply through direct WSS"
        let successfulEvents = events.filter { $0.payload.value(at: ["turnId"])?.stringValue == successful.turn.id }
        let deltas = successfulEvents.filter { $0.kind == "item.delta" }.compactMap {
            $0.payload.value(at: ["payload", "delta"])?.stringValue
        }.joined()
        XCTAssertEqual(deltas, reply)
        XCTAssertTrue(successfulEvents.contains { $0.kind == "item.completed" && $0.item?.role == "assistant" && $0.item?.text == reply })
        XCTAssertEqual(successfulEvents.last?.kind, "turn.completed")

        let failureEvents = events.filter { $0.payload.value(at: ["turnId"])?.stringValue == failed.turn.id }
        XCTAssertEqual(failureEvents.last?.kind, "turn.failed")
        XCTAssertEqual(try String(contentsOfFile: fixture.upstreamFailurePath, encoding: .utf8), "401")
        XCTAssertEqual(failureEvents.last?.payload.value(at: ["payload", "error"])?.stringValue,
                       "Agent turn failed; sensitive error details withheld")
        let view = await client.sessionView()
        XCTAssertTrue(view.items.contains { $0.role == "assistant" && $0.text == reply })
        XCTAssertEqual(view.lastTurnFailure, .execution(turnID: failed.turn.id))
        XCTAssertNil(view.runningTurnId)
    }

    private static func verifyPersistentEdit(
        client: RACPClient, updates: AsyncStream<RACPClientUpdate>, fixture: DirectIOSServerProcess.Payload
    ) async throws {
        let project = try await client.registerProject(path: fixture.projectPath)
        let session = try await client.createSession(
            projectId: project.id, providerId: fixture.providerID, modelId: fixture.modelID, permissionMode: .ask
        )
        let id = session.id
        try await client.attach(sessionId: id)
        var options = RACPPersistentOptions()
        options.acceptanceCriteria = ["include B"]
        let started = try await client.startTurn(sessionId: id, text: "Write B", admission: nil,
                                                 idempotencyKey: "direct-persistent", persistent: options)
        let turnID = started.turn.id
        try await withNetworkDeadline(seconds: 20, timeoutError: {
            DirectIOSServerError(description: "等待审批撤销或持续任务结束超时")
        }) { () async throws -> Void in
            var approvalID: String?
            var resolved = false
            for await update in updates {
                guard case .event(let event) = update,
                      event.payload.value(at: ["turnId"])?.stringValue == turnID else { continue }
                switch event.kind {
                case "approval.requested":
                    XCTAssertNil(approvalID)
                    let requestID = try XCTUnwrap(event.payload.value(at: ["payload", "approval", "id"])?.stringValue)
                    approvalID = requestID
                    let budget = try await client.updatePersistent(
                        sessionID: id, turnID: turnID, revision: 0, changes: ["budget": .object(["maxRequests": .number(8)])],
                        idempotencyKey: "direct-budget"
                    )
                    XCTAssertEqual(budget.persistent?.budgetOverrides?.maxRequests, 8)
                    let pending = await client.sessionView().pendingApprovals
                    XCTAssertEqual(pending.map(\.id), [requestID])
                    do {
                        _ = try await client.updatePersistent(sessionID: id, turnID: turnID, revision: 0,
                            changes: ["goal": .string("Stale edit")], idempotencyKey: "direct-stale")
                        XCTFail("过期版本不应覆盖已确认的预算")
                    } catch RACPClientError.server(code: .conflict, message: _) {}
                    let edited = try await client.updatePersistent(sessionID: id, turnID: turnID, revision: 1,
                        changes: ["goal": .string("Write C"), "acceptanceCriteria": .array([.string("include C")])],
                        idempotencyKey: "direct-edit")
                    XCTAssertEqual(edited.persistent?.revision, 2)
                case "approval.resolved":
                    XCTAssertNotNil(approvalID)
                    XCTAssertEqual(event.payload.value(at: ["payload", "approvalId"])?.stringValue, approvalID)
                    XCTAssertEqual(event.payload.value(at: ["payload", "status"])?.stringValue, "superseded")
                    resolved = true
                case "turn.completed":
                    XCTAssertTrue(resolved)
                    return
                case "turn.failed", "turn.interrupted", "turn.canceled":
                    throw DirectIOSServerError(description: "旧审批不应终止修改后的任务：\(event.kind ?? "")")
                default: continue
                }
            }
            throw DirectIOSServerError(description: "任务结束前连接已关闭")
        }
        let final = try await client.taskStatus(sessionID: id, turnID: turnID)
        XCTAssertEqual(final.status, "completed")
        let state = try XCTUnwrap(final.persistent)
        XCTAssertEqual(state.original?.goal, "Write B")
        XCTAssertEqual(state.goal, "Write C")
        XCTAssertEqual(state.criteria, ["include C"])
        XCTAssertEqual(state.budgetOverrides?.maxRequests, 8)
        let view = await client.sessionView()
        XCTAssertTrue(view.pendingApprovals.isEmpty)
        XCTAssertTrue(view.items.contains { $0.role == "assistant" && $0.text == "C" })
    }

    private static func collectTurnEvents(
        _ updates: AsyncStream<RACPClientUpdate>, turnIDs: Set<String>
    ) async throws -> [RACPEvent] {
        try await withNetworkDeadline(seconds: 20, timeoutError: {
            DirectIOSServerError(description: "等待真实 WSS 轮次终态超时")
        }) {
            var pending = turnIDs
            var events: [RACPEvent] = []
            for await update in updates {
                guard case .event(let event) = update,
                      let kind = event.kind,
                      let turnID = event.payload.value(at: ["turnId"])?.stringValue,
                      turnIDs.contains(turnID) else { continue }
                events.append(event)
                if ["turn.completed", "turn.failed", "turn.interrupted", "turn.canceled"].contains(kind) {
                    pending.remove(turnID)
                    if pending.isEmpty { return events }
                }
            }
            throw DirectIOSServerError(description: "真实 WSS 在轮次终态前关闭")
        }
    }

    private static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func waitForDirectOnline(
        _ client: RACPClient,
        timeout: TimeInterval = 20
    ) async throws -> ConnectionStatus {
        let deadline = ContinuousClock.now + .seconds(timeout)
        var status = await client.connectionStatus()
        while status.phase != .online(.direct), ContinuousClock.now < deadline {
            if status.phase == .failed {
                throw DirectIOSServerError(description: "真实 direct 连接失败，最后状态：\(status)")
            }
            try await Task.sleep(for: .milliseconds(20))
            status = await client.connectionStatus()
        }
        guard status.phase == .online(.direct) else {
            throw DirectIOSServerError(description: "等待真实 direct online 超时，最后状态：\(status)")
        }
        return status
    }
}


private struct DirectIOSServerError: Error, CustomStringConvertible {
    let description: String
}

private final class DirectIOSServerProcess: @unchecked Sendable {
    struct Payload: Decodable {
        let hostId: String
        let directPort: Int
        let certificateSha256: String
        let deviceToken: String
        let projectPath: String
        let providerID: String
        let modelID: String
        let upstreamFailurePath: String
        let requestCountPath: String?

        func validate() throws {
            guard !hostId.isEmpty,
                  (1...65_535).contains(directPort),
                  certificateSha256.count == 64,
                  certificateSha256 == certificateSha256.lowercased(),
                  certificateSha256.allSatisfy(\.isHexDigit),
                  deviceToken.hasPrefix("pdt2."),
                  !deviceToken.contains(where: \.isWhitespace),
                  projectPath.hasPrefix("/"),
                  !providerID.isEmpty,
                  !modelID.isEmpty,
                  upstreamFailurePath.hasPrefix("/")
            else {
                throw DirectIOSServerError(description: "Node fixture 首行 JSON 字段无效")
            }
        }
    }

    private let process = Process()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let startupSemaphore = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var stdoutBuffer = Data()
    private var stderrBuffer = Data()
    private var startupResult: Result<Payload, Error>?
    private var launched = false
    private var closed = false

    static func executable(named name: String, environment: [String: String]) -> URL? {
        let searchPath = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        for component in searchPath.split(separator: ":", omittingEmptySubsequences: false) {
            let directory = component.isEmpty ? "." : String(component)
            let candidate = URL(fileURLWithPath: directory).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    static func launch(
        repositoryRoot: URL,
        pnpm: URL,
        environment: [String: String]
    ) throws -> (server: DirectIOSServerProcess, payload: Payload) {
        let server = DirectIOSServerProcess()
        server.configure(repositoryRoot: repositoryRoot, pnpm: pnpm, environment: environment)
        do {
            try server.process.run()
            server.lock.withLock { server.launched = true }
        } catch {
            throw DirectIOSServerError(description: "无法启动 pnpm fixture：\(error.localizedDescription)")
        }

        guard server.startupSemaphore.wait(timeout: .now() + 30) == .success else {
            server.close()
            throw DirectIOSServerError(description: "等待 Node fixture 首行 JSON 超时")
        }
        do {
            let payload = try server.payloadAfterStartup()
            server.stdoutPipe.fileHandleForReading.readabilityHandler = nil
            return (server, payload)
        } catch {
            server.close()
            throw error
        }
    }

    func close() {
        let wasLaunched = lock.withLock { () -> Bool in
            guard !closed else { return false }
            closed = true
            return launched
        }
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil
        guard wasLaunched else { return }

        if process.isRunning {
            process.terminate() // SIGTERM：Node fixture 关闭两个 listener 并删除临时目录。
        }
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
        process.waitUntilExit()
    }

    private func configure(
        repositoryRoot: URL,
        pnpm: URL,
        environment: [String: String]
    ) {
        process.executableURL = pnpm
        process.arguments = [
            "--dir", "apps/pi-adaptor",
            "exec", "tsx", "test/fixtures/direct-ios-server.ts",
        ]
        process.currentDirectoryURL = repositoryRoot
        process.environment = environment
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.receiveStdout(handle.availableData)
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self.lock.withLock { self.stderrBuffer.append(data) }
        }
        process.terminationHandler = { [weak self] process in
            self?.completeStartup(.failure(DirectIOSServerError(
                description: "Node fixture 在输出启动 JSON 前退出（status \(process.terminationStatus)）"
            )))
        }
    }

    private func receiveStdout(_ data: Data) {
        guard !data.isEmpty else {
            completeStartup(.failure(DirectIOSServerError(
                description: "Node fixture stdout 在首行 JSON 前关闭\(stderrSummary())"
            )))
            return
        }
        let firstLine: Data? = lock.withLock {
            stdoutBuffer.append(data)
            guard let newline = stdoutBuffer.firstIndex(of: 0x0A) else { return nil }
            return Data(stdoutBuffer.prefix(upTo: newline))
        }
        guard let firstLine else { return }
        do {
            let payload = try JSONDecoder().decode(Payload.self, from: firstLine)
            try payload.validate()
            completeStartup(.success(payload))
        } catch {
            completeStartup(.failure(DirectIOSServerError(
                description: "无法解析 Node fixture 首行 JSON：\(error.localizedDescription)"
            )))
        }
    }

    private func completeStartup(_ result: Result<Payload, Error>) {
        let shouldSignal = lock.withLock { () -> Bool in
            guard startupResult == nil else { return false }
            startupResult = result
            return true
        }
        if shouldSignal { startupSemaphore.signal() }
    }

    private func payloadAfterStartup() throws -> Payload {
        let result = lock.withLock { startupResult }
        guard let result else {
            throw DirectIOSServerError(description: "Node fixture 启动结果缺失")
        }
        do {
            return try result.get()
        } catch {
            throw DirectIOSServerError(
                description: "\(error.localizedDescription)\(stderrSummary())"
            )
        }
    }

    private func stderrSummary() -> String {
        let text = lock.withLock {
            String(decoding: stderrBuffer, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !text.isEmpty else { return "" }
        return "；stderr：\(text.suffix(4_000))"
    }
}
