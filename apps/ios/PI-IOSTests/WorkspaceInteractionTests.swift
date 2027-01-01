#if DEBUG
import SwiftUI
import UIKit
import XCTest
import PIiOSCore
import PIiOSNet
@testable import PI_IOS

@MainActor
final class WorkspaceInteractionTests: XCTestCase {
    func testFreeDiscussionIsOptInPerTopicAndSkipsUnavailablePeersWithoutRerouting() async throws {
        let hostID = UUID()
        defer { WorkspaceStore.clearPersistedState(forHostID: hostID) }
        let local = try previewProvider()
        var dedicated = local
        dedicated.id = "dedicated"
        dedicated.name = "写作服务"
        dedicated.isDefault = false
        dedicated.baseUrl = "https://dedicated.invalid"
        dedicated.models[0].id = "writer-pro"
        dedicated.models[0].thinkingLevels = ["high"]
        dedicated.authKind = "api_key"
        let board = try fixture(authorized: false, dedicated: dedicated)
        let group = try XCTUnwrap(board.topics.first(where: { $0.id == "group" }))
        let dm = try XCTUnwrap(board.topics.first(where: { $0.id == "writer-chat" }))
        let connection = ConnectionModel(cacheStoreOverride: SessionCacheStore(offlineCacheLimit: 50, inMemory: .init()))
        let store = WorkspaceStore(connection: connection, hostID: hostID, projectID: board.projectId)
        store.installProviders([local, dedicated])
        store.setFreeDiscussion(true, for: group)
        XCTAssertFalse(store.usesFreeDiscussion(group))
        XCTAssertNil(store.discussionCommand(group, text: "讨论"))
        connection.info = RACPServerInfo(protocolVersion: RACPInitializeParams.protocolVersion,
            serverName: "pi-adaptor", serverVersion: "0.5.0", hostId: "test", connectionId: "test", roles: ["owner"],
            capabilities: .object(["workspace": .bool(true), "workspaceFreeDiscussion": .bool(true)]))
        XCTAssertFalse(store.usesFreeDiscussion(group))
        store.setFreeDiscussion(true, for: group)
        XCTAssertTrue(store.usesFreeDiscussion(group))
        XCTAssertNil(store.discussionCommand(group, text: "  "))
        XCTAssertNil(store.discussionCommand(group, text: String(repeating: "a", count: 8193)))
        XCTAssertNil(store.discussionCommand(dm, text: "私聊"))
        XCTAssertFalse(store.usesFreeDiscussion(dm))
        let command = try XCTUnwrap(store.discussionCommand(group, text: "  还有别的想法吗？  "))
        XCTAssertEqual(command.text, "还有别的想法吗？")
        XCTAssertEqual(command.action, .discuss)
        XCTAssertNil(command.botId)
        XCTAssertEqual(command.toolPolicy, WorkspaceToolPolicy.none)
        XCTAssertNil(store.discussionCommand(group, text: "更改", tools: .fullAccess))
        XCTAssertEqual(board.requestedModels(for: command).map(\.providerId), [local.id, dedicated.id, local.id, local.id])
        let keys = try await store.authorizationForTesting(command, board: board)
        XCTAssertTrue(keys.isEmpty)
        let restored = WorkspaceStore(connection: connection, hostID: hostID, projectID: board.projectId)
        XCTAssertTrue(restored.usesFreeDiscussion(group))
        let other = WorkspaceStore(connection: connection, hostID: hostID, projectID: "other")
        XCTAssertFalse(other.usesFreeDiscussion(group))
        store.installProviders([local])
        let remaining = try XCTUnwrap(store.discussionCommand(group, text: "个别成员模型已移除"))
        let reducedKeys = try await store.authorizationForTesting(remaining, board: board)
        XCTAssertTrue(reducedKeys.isEmpty)
        store.installProviders([dedicated])
        XCTAssertNil(store.discussionCommand(group, text: "首席模型已移除"))
        restored.setFreeDiscussion(false, for: group)
        XCTAssertFalse(WorkspaceStore(connection: connection, hostID: hostID, projectID: board.projectId).usesFreeDiscussion(group))
    }

    func testProviderRefreshDoesNotSilentlyRerouteDraftOrBreakPinnedBots() throws {
        let local = try previewProvider()
        var dedicated = local
        dedicated.id = "dedicated"
        dedicated.isDefault = false
        dedicated.baseUrl = "https://dedicated.invalid"
        dedicated.models[0].id = "writer-pro"
        dedicated.models[0].thinkingLevels = ["high"]
        let board = try fixture(authorized: false, dedicated: dedicated)
        let store = WorkspaceStore(preview: board, providers: [dedicated, local])
        let writer = try XCTUnwrap(board.bots.first { $0.id == "writer" })
        let assistant = try XCTUnwrap(board.bots.first { $0.id == "fact" })
        XCTAssertEqual(store.providerID, local.id)
        XCTAssertTrue(store.canSend(to: assistant))
        store.installProviders([dedicated])
        XCTAssertTrue(store.providerID.isEmpty)
        XCTAssertFalse(store.canSend(to: assistant))
        XCTAssertTrue(store.canSend(to: writer))
        var send = WorkspaceCommand(.send)
        send.topicId = "group"
        send.botId = writer.id
        store.configure(&send, for: writer)
        XCTAssertEqual(board.requestedModels(for: send), [store.chatModel(writer).binding])
        store.installProviders([local, dedicated])
        XCTAssertFalse(store.canSend)
        store.select(local.id)
        var changed = local
        changed.models[0].id = "replacement"
        store.installProviders([changed, dedicated])
        XCTAssertEqual(store.providerID, local.id)
        XCTAssertTrue(store.modelID.isEmpty)
        XCTAssertFalse(store.canSend)
        store.modelID = "replacement"
        XCTAssertTrue(store.canSend)
        changed.baseUrl = "https://changed.invalid"
        store.installProviders([changed, dedicated])
        XCTAssertTrue(store.providerID.isEmpty)
        XCTAssertFalse(store.canSend)
        store.select(changed.id)
        XCTAssertTrue(store.canSend)
        changed.protocolName = "different"
        store.installProviders([changed, dedicated])
        XCTAssertFalse(store.canSend)
    }

    func testOverlappingWorkspaceRefreshesKeepModelRequestsAndLateEvents() async throws {
        let (started, markStarted) = AsyncStream<Int>.makeStream()
        let (permits, resume) = AsyncStream<Void>.makeStream()
        var starts = started.makeAsyncIterator()
        var steps = permits.makeAsyncIterator()
        var calls: [WorkspaceRefreshQueue.Scope] = []
        var completed = 0
        let queue = WorkspaceRefreshQueue { scope in
            calls.append(scope)
            markStarted.yield(calls.count)
            _ = await steps.next()
            completed += 1
        }
        let first = queue.enqueue(.board)
        _ = await starts.next()
        let pull = queue.enqueue(.boardAndModels)
        XCTAssertEqual(pull, queue.enqueue(.board))
        XCTAssertNotEqual(first, pull)
        resume.yield(())
        await first.value
        _ = await starts.next()
        XCTAssertEqual(completed, 1)
        XCTAssertEqual(calls, [.board, .boardAndModels])
        let event = queue.enqueue(.board)
        XCTAssertNotEqual(pull, event)
        XCTAssertEqual(event, queue.enqueue(.board))
        resume.yield(())
        await pull.value
        _ = await starts.next()
        XCTAssertEqual(completed, 2)
        XCTAssertEqual(calls, [.board, .boardAndModels, .board])
        resume.finish()
        await event.value
        let final = queue.enqueue(.board)
        XCTAssertEqual(final, queue.enqueue(.boardAndModels))
        await final.value
        markStarted.finish()
        XCTAssertEqual(calls, [.board, .boardAndModels, .board, .boardAndModels])
        XCTAssertEqual(completed, 4)
    }

    func testWorkspacePollingSkipsIdenticalBoardsButKeepsExpiringGrants() throws {
        func board(_ revision: Int = 3, project: String = "project", grant: Bool = false, review: Bool = false) throws -> WorkspaceBoard {
            var body: [String: Any] = ["projectId": project, "revision": revision, "bots": [], "teams": [],
                                       "runs": [], "topics": [], "memories": [], "routines": [], "delegations": []]
            if grant { body["delegations"] = [["id": "day", "until": 25000, "remaining": 2]] }
            if review {
                body["idleReview"] = ["id": "review", "providerId": "provider", "baseUrl": "https://local.invalid", "modelId": "local",
                                      "until": 50000, "remaining": 1, "maxTokens": 8192, "intervalMinutes": 15]
            }
            return try JSONDecoder().decode(WorkspaceBoard.self, from: JSONSerialization.data(withJSONObject: body))
        }
        let current = try board()
        XCTAssertTrue(current.shouldReplace(nil))
        XCTAssertFalse(try board().shouldReplace(current))
        XCTAssertFalse(try board(2, grant: true).shouldReplace(current))
        XCTAssertFalse(try board(4, project: "other").shouldReplace(current))
        XCTAssertTrue(try board(4).shouldReplace(current))
        XCTAssertTrue(try current.shouldReplace(board(grant: true)))
        XCTAssertTrue(try current.shouldReplace(board(review: true)))
    }

    func testWorkspaceStorePreservesStateAcrossDirectPromotionAndRespectsCredentialCleanup() async throws {
        let host = HostRecord(
            id: UUID(),
            name: "WS Host",
            host: "127.0.0.1",
            port: 22,
            username: "tester",
            authKind: .password,
            createdAt: Date(),
            isCurrent: true,
            pairedAt: Date()
        )
        let storeCache = SessionCacheStore(offlineCacheLimit: 100, inMemory: .init())
        let connection = ConnectionModel(cacheStoreOverride: storeCache)
        let app = AppModel(seed: PersistedState(hosts: [host]), connectionOverride: connection)
        let sshClient = makeDisconnectedClient()
        let directClient = makeDisconnectedClient()
        defer {
            Task {
                await sshClient.stop()
                await directClient.stop()
            }
        }
        connection.installConnectionPiecesForTesting(oldClient: sshClient, candidate: nil, hostID: host.id)
        connection.info = RACPServerInfo(
            protocolVersion: RACPInitializeParams.protocolVersion,
            serverName: "pi-adaptor",
            serverVersion: "0.4.0",
            hostId: "host-1",
            connectionId: "conn-1",
            roles: ["owner"],
            capabilities: .object(["workspace": .bool(true)])
        )
        var remote = try previewProvider()
        remote.id = "remote-keyed"
        remote.authKind = "api_key"
        remote.hasApiKey = true
        remote.baseUrl = "https://ws-provider.invalid/v1"
        let board = try fixture(authorized: false)
        let store = WorkspaceStore(connection: connection, hostID: host.id, projectID: board.projectId)
        store.installProviders([remote])
        store.open(.task("pending"))
        XCTAssertTrue(store.current)
        XCTAssertEqual(store.routes, [.task("pending")])

        // Same-host SSH→Direct route promotion swaps the client without bumping hostConnectionGeneration.
        connection.advanceTransportPromotionGeneration()
        connection.client = directClient
        XCTAssertTrue(store.current, "same-host SSH→Direct promotion must preserve WorkspaceStore")
        XCTAssertEqual(store.routes, [.task("pending")])

        // Pending host credential cleanup must block WorkspaceStore authorization even if a Keychain record exists.
        if KeychainStore.saveProviderKey("sk-ws-secret", hostID: host.id, providerId: remote.id, baseURL: remote.baseUrl) {
            defer { _ = KeychainStore.deleteProviderKey(hostID: host.id, providerId: remote.id) }
            var send = WorkspaceCommand(.send)
            send.topicId = "group"
            send.botId = "fact"
            store.configure(&send)
            let allowed = try await store.authorizationForTesting(send, board: board)
            XCTAssertEqual(allowed.map(\.apiKey), ["sk-ws-secret"])

            app.pendingHostCredentialCleanup[host.id] = host.sshAccount
            do {
                _ = try await store.authorizationForTesting(send, board: board)
                XCTFail("pendingHostCredentialCleanup must block WorkspaceStore authorization")
            } catch RACPClientError.server(let code, _) {
                XCTAssertEqual(code, .providerSecretMissing)
            }
            app.pendingHostCredentialCleanup.removeValue(forKey: host.id)
        }

        // Disconnect / fresh connect bumps hostConnectionGeneration and invalidates the old store.
        connection.advanceHostConnectionGeneration()
        XCTAssertFalse(store.current)
    }

    func testLocalModelSelectionDoesNotPolluteGlobalStoreAndPersistsDefaultModel() throws {
        let hostID = UUID()
        defer { WorkspaceStore.clearPersistedState(forHostID: hostID) }

        let local = try previewProvider()
        var secondary = local
        secondary.id = "deepseek"
        secondary.name = "DeepSeek"
        secondary.isDefault = false
        secondary.baseUrl = "https://deepseek.invalid/v1"
        var dsChat = local.models[0]
        dsChat.id = "ds-chat"
        dsChat.displayName = "DeepSeek Chat"
        var dsReasoner = local.models[0]
        dsReasoner.id = "ds-reasoner"
        dsReasoner.displayName = "DeepSeek Reasoner"
        dsReasoner.thinkingLevels = ["high"]
        secondary.models = [dsChat, dsReasoner]

        let cache = SessionCacheStore(offlineCacheLimit: 100, inMemory: .init())
        let connection = ConnectionModel(cacheStoreOverride: cache)
        let store = WorkspaceStore(connection: connection, hostID: hostID, projectID: "proj-alpha")
        store.installProviders([local, secondary])
        XCTAssertEqual(store.providerID, local.id)
        XCTAssertEqual(store.modelID, local.models[0].id)

        // Picking a local model for Idle Review / Forwarding must NEVER mutate store.providerID / store.modelID.
        var localSelection = WorkspaceLocalModelSelection()
        localSelection.syncInitial(providerID: store.providerID, modelID: store.modelID, providers: store.providers)
        XCTAssertEqual(localSelection.providerID, local.id)
        localSelection.providerID = secondary.id
        localSelection.modelID = "ds-reasoner"
        var reviewCommand = WorkspaceCommand(.idleReview)
        reviewCommand.enabled = true
        localSelection.configure(&reviewCommand, providers: store.providers)
        XCTAssertEqual(reviewCommand.providerId, secondary.id)
        XCTAssertEqual(reviewCommand.modelId, "ds-reasoner")
        XCTAssertEqual(reviewCommand.baseUrl, secondary.baseUrl)
        XCTAssertEqual(store.providerID, local.id, "local selection must not pollute project default provider")
        XCTAssertEqual(store.modelID, local.models[0].id, "local selection must not pollute project default model")

        // Changing default model in store persists per (hostID, projectID) and restores on reload.
        store.select(secondary.id)
        store.selectModel("ds-reasoner")
        let reloaded = WorkspaceStore(connection: connection, hostID: hostID, projectID: "proj-alpha")
        reloaded.installProviders([local, secondary])
        XCTAssertEqual(reloaded.providerID, secondary.id)
        XCTAssertEqual(reloaded.modelID, "ds-reasoner")

        // Different project on the same host remains isolated.
        let otherProject = WorkspaceStore(connection: connection, hostID: hostID, projectID: "proj-beta")
        otherProject.installProviders([local, secondary])
        XCTAssertEqual(otherProject.providerID, local.id)
        XCTAssertEqual(otherProject.modelID, local.models[0].id)

        // If the persisted model is no longer available, gracefully fall back to the default provider.
        let fallbackStore = WorkspaceStore(connection: connection, hostID: hostID, projectID: "proj-alpha")
        fallbackStore.installProviders([local])
        XCTAssertEqual(fallbackStore.providerID, local.id)
        XCTAssertEqual(fallbackStore.modelID, local.models[0].id)
    }

    func testMissingProviderKeyErrorNamesExactBotAndProvider() async throws {
        let hostID = UUID()
        defer { WorkspaceStore.clearPersistedState(forHostID: hostID) }

        var deepseek = try previewProvider()
        deepseek.id = "deepseek-keyed"
        deepseek.name = "DeepSeek"
        deepseek.authKind = "api_key"
        deepseek.hasApiKey = false
        deepseek.baseUrl = "https://api.deepseek.invalid/v1"
        deepseek.models[0].id = "deepseek-chat"

        let botJSON: [String: Any] = [
            "id": "analyst", "name": "财报分析师", "prompt": "分析财报", "skill": "",
            "providerId": deepseek.id, "baseUrl": deepseek.baseUrl, "modelId": "deepseek-chat",
            "thinking": "", "version": 1,
        ]
        let topicJSON: [String: Any] = [
            "id": "t1", "name": "财报私聊", "botId": "analyst", "teamId": "", "coordinator": "analyst",
            "members": [botJSON], "messages": [],
        ]
        let boardJSON: [String: Any] = [
            "projectId": "finance", "revision": 2, "supportsBotModels": true,
            "bots": [botJSON], "teams": [], "topics": [topicJSON],
            "runs": [], "memories": [], "routines": [], "delegations": [],
        ]
        let board = try JSONDecoder().decode(WorkspaceBoard.self, from: JSONSerialization.data(withJSONObject: boardJSON))
        let cache = SessionCacheStore(offlineCacheLimit: 100, inMemory: .init())
        let connection = ConnectionModel(cacheStoreOverride: cache)
        let store = WorkspaceStore(connection: connection, hostID: hostID, projectID: board.projectId, persistsLocalState: false)
        store.installProviders([deepseek])

        let analyst = try XCTUnwrap(board.bots.first)
        var send = WorkspaceCommand(.send)
        send.topicId = "t1"
        send.botId = analyst.id
        store.configure(&send, for: analyst)

        do {
            _ = try await store.authorizationForTesting(send, board: board)
            XCTFail("missing Keychain key must fail closed")
        } catch RACPClientError.server(let code, let message) {
            XCTAssertEqual(code, .providerSecretMissing)
            let detail = try XCTUnwrap(message)
            XCTAssertTrue(detail.contains("「财报分析师」"), detail)
            XCTAssertTrue(detail.contains("DeepSeek"), detail)
            XCTAssertTrue(detail.contains("缺少本机密钥"), detail)
        }

        let composerWarning = await store.missingKeyWarning(for: [store.chatModel(analyst)])
        let warningText = try XCTUnwrap(composerWarning)
        XCTAssertTrue(warningText.contains("「财报分析师」"), warningText)
        XCTAssertTrue(warningText.contains("DeepSeek"), warningText)
        XCTAssertTrue(warningText.contains("缺少本机密钥"), warningText)
    }

    func testEncryptedOfflineGoalSummaryPersistsAndFailsClosedAcrossDevices() async throws {
        let hostID = UUID()
        let binding = TaskBinding(hostID: hostID, serverID: "server-offline-test", deviceID: "phone-a")
        let inbox = WorkspaceInbox()
        defer { inbox.clear(hostID) }

        let board = try fixture(authorized: false)
        inbox.select(binding)
        inbox.recordGoals(from: board, binding: binding)
        await WorkspaceSummaryCache.flush()

        XCTAssertEqual(inbox.goalTitle(projectID: board.projectId, runID: "pending"), "整理试点通知，明确范围与启动日期。")

        let rawStored = try XCTUnwrap(UserDefaults.standard.string(forKey: WorkspaceSummaryCache.goalsKey(hostID)))
        XCTAssertTrue(rawStored.hasPrefix("enc:v1:"), "offline goal cache must be encrypted at rest")
        XCTAssertFalse(rawStored.contains("整理试点通知"), "plaintext task goal must never appear in UserDefaults")

        let restored = await WorkspaceSummaryCache.loadGoals(binding)
        XCTAssertEqual(restored[board.projectId]?["pending"], "整理试点通知，明确范围与启动日期。")

        let otherDevice = TaskBinding(hostID: hostID, serverID: "server-offline-test", deviceID: "phone-b")
        let blocked = await WorkspaceSummaryCache.loadGoals(otherDevice)
        XCTAssertTrue(blocked.isEmpty, "goals cached for another device must not be readable")

        inbox.clear(hostID)
        await WorkspaceSummaryCache.flush()
        XCTAssertNil(UserDefaults.standard.string(forKey: WorkspaceSummaryCache.goalsKey(hostID)))
    }

    func testPendingActionPersistenceAndPrivateChatVersionFallback() throws {
        let hostID = UUID()
        let projectID = "proj-pending"
        defer { WorkspaceStore.clearPersistedState(forHostID: hostID) }

        let board = try fixture(authorized: false)
        var send = WorkspaceCommand(.send)
        send.topicId = "chief"
        send.text = "请整理季度复盘要点"
        let summary = WorkspaceStore.describe(send, board: board)
        XCTAssertEqual(summary, "发送消息「请整理季度复盘要点」")

        WorkspaceStore.savePending(
            WorkspacePersistedPendingAction(command: send, expectedRevision: board.revision, summary: summary),
            hostID: hostID,
            projectID: projectID
        )
        let rawPending = try XCTUnwrap(UserDefaults.standard.string(forKey: WorkspaceStore.pendingActionDefaultsKey(hostID: hostID, projectID: projectID)))
        XCTAssertTrue(rawPending.hasPrefix("enc:v1:"), "pending action must be encrypted at rest")
        XCTAssertFalse(rawPending.contains("请整理季度复盘要点"), "pending message text must never appear in plaintext")

        let cache = SessionCacheStore(offlineCacheLimit: 100, inMemory: .init())
        let connection = ConnectionModel(cacheStoreOverride: cache)
        let reconnectedStore = WorkspaceStore(connection: connection, hostID: hostID, projectID: projectID)
        XCTAssertTrue(reconnectedStore.awaitingReceipt)
        XCTAssertEqual(reconnectedStore.pendingSummary, summary)
        XCTAssertEqual(reconnectedStore.pendingCommandKey, send.key)

        reconnectedStore.acknowledgeUnknown()
        XCTAssertFalse(reconnectedStore.awaitingReceipt)
        XCTAssertNil(WorkspaceStore.loadPending(hostID: hostID, projectID: projectID))

        // Bot version bump (e.g. after prompt/model edit) must reuse existing private chat instead of splitting.
        let editedChiefJSON: [String: Any] = [
            "id": "pi-chief", "name": "Pi", "prompt": "更新后的提示词", "skill": "",
            "modelId": "", "thinking": "", "version": 2,
        ]
        let editedChief = try JSONDecoder().decode(WorkspaceBoard.Bot.self, from: JSONSerialization.data(withJSONObject: editedChiefJSON))
        let matched = WorkspaceHome.matchingPrivateTopic(for: editedChief, in: board.topics)
        XCTAssertEqual(matched?.id, "chief", "editing a bot's prompt must not split its existing private chat")
    }

    private func previewProvider() throws -> RACPV2Provider {
        try JSONDecoder().decode(RACPV2Provider.self, from: Data(#"""
        {"id":"local","name":"本地模型","vendorKey":"local","type":"local","protocol":"local","baseUrl":"https://local.invalid",
         "authKind":"none","hasApiKey":false,"isDefault":true,"createdAt":"","updatedAt":"",
         "models":[{"id":"local-text","displayName":"本地文本模型","contextWindow":128000,"maxTokens":8192,"thinkingLevels":[],"supportsImages":false}]}
        """#.utf8))
    }

    func testFourUnlimitedTaskBudgetScreens() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let provider = try previewProvider()
        let unlimited = WorkspaceBoard.TaskBudget(maxRequests: 0, maxTokens: 0, maxSeconds: 0, unlimitedRepairs: true)
        for defaults in [WorkspaceBoard.TaskBudget(), unlimited] {
            let library = try fixture(authorized: false, shared: true, library: true, defaults: defaults)
            let store = WorkspaceStore(preview: library, providers: [])
            XCTAssertTrue(store.isLibrary)
            XCTAssertEqual(library.taskBudgetDefaults, defaults)
            XCTAssertTrue(library.requestedModels(for: .init(.taskBudgetDefaults)).isEmpty)
            let all = defaults == unlimited
            try await capture(all ? "defaults-unlimited" : "defaults", scene: scene, store: store,
                              style: all ? .dark : .light, destination: .taskBudgetDefaults)
        }
        let project = try fixture(authorized: false, shared: true, defaults: unlimited)
        let store = WorkspaceStore(preview: project, providers: [provider])
        var draft = WorkspaceTaskDraft(seed: .init(dispatch: "chief"), board: project, provider: provider, model: "local-text")
        XCTAssertTrue(draft.allUnlimited)
        draft.unlimitedRequests = false
        draft.requests = 24
        XCTAssertEqual(draft.command(provider: provider).maxRequests, 24)
        XCTAssertEqual(project.taskBudgetDefaults, unlimited)
        try await capture("single-task", scene: scene, store: store, budget: draft)
        store.open(.task("pending"))
        let run = try XCTUnwrap(project.runs.first)
        XCTAssertGreaterThanOrEqual(run.report.components(separatedBy: "不限").count, 5)
        XCTAssertTrue(run.canRepair)
        XCTAssertEqual(run.repairUsage, "7/不限")
        try await capture("task-usage", scene: scene, store: store)
    }

    func testProjectlessLibraryAndUnlimitedBudgetScreens() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let provider = try previewProvider()
        let library = try fixture(authorized: false, shared: true, library: true)
        let libraryStore = WorkspaceStore(preview: library, providers: [provider])
        XCTAssertTrue(libraryStore.isLibrary)
        XCTAssertTrue(libraryStore.routes.isEmpty)
        XCTAssertTrue(library.topics.isEmpty && library.runs.isEmpty)
        try await capture("library", scene: scene, store: libraryStore)
        libraryStore.open(.bot("writer"))
        try await capture("library-editor", scene: scene, store: libraryStore, style: .dark)
        let project = try fixture(authorized: false, shared: true)
        let store = WorkspaceStore(preview: project, providers: [provider])
        XCTAssertFalse(store.isLibrary)
        let draft = WorkspaceTaskDraft(seed: .init(runID: "pending"), board: project, provider: provider, model: "local-text")
        XCTAssertTrue(draft.unlimitedTokens)
        try await capture("budget", scene: scene, store: store, budget: draft)
        store.open(.task("pending"))
        try await capture("unlimited", scene: scene, store: store)
    }

    func testIndependentBotModelScreens() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        var local = try previewProvider()
        local.name = "本地推理"
        local.models[0].displayName = "基础模型"
        var remote = local
        remote.id = "remote"
        remote.name = "写作服务"
        remote.baseUrl = "https://writing.invalid"
        remote.models[0].id = "writer-pro"
        remote.models[0].displayName = "Writer Pro"
        remote.models[0].thinkingLevels = ["off", "low", "medium", "high"]
        let board = try fixture(authorized: false, dedicated: remote)
        let providers = [local, remote]
        let store = WorkspaceStore(preview: board, providers: providers)
        let writer = try XCTUnwrap(board.bots.first { $0.id == "writer" })
        XCTAssertEqual(AppModel.Root.workspace.title, "Bots")
        XCTAssertEqual(store.chatModelLabel(writer), "写作服务 · Writer Pro")
        XCTAssertEqual(store.chatModelShortLabel(writer), "Writer Pro")
        XCTAssertEqual(WorkspaceBotModelDraft().summary(in: providers), "跟随默认模型")
        var send = WorkspaceCommand(.send)
        send.topicId = "group"
        send.botId = writer.id
        store.configure(&send)
        XCTAssertEqual(board.requestedModels(for: send).map(\.providerId), [remote.id])
        send.botId = "fact"
        XCTAssertEqual(board.requestedModels(for: send).map(\.providerId), [local.id])
        XCTAssertEqual(board.requestedModels(for: .init(.plan, id: "pending")).map(\.providerId), [local.id])
        XCTAssertEqual(board.requestedModels(for: .init(.start, id: "pending")).map(\.providerId), [local.id, remote.id, local.id, local.id])
        XCTAssertTrue(board.requestedModels(for: .init(.bot, id: "writer")).isEmpty)
        let pages: [(String, WorkspaceRoute, UIUserInterfaceStyle)] = [
            ("model-editor", .bot("writer"), .light), ("model-new-bot", .bot(nil), .light),
            ("model-library", .library, .light), ("model-default", .bot("pi-chief"), .dark),
            ("model-chat", .topic("writer-chat"), .light), ("model-group", .topic("group"), .light),
            ("model-task", .compose(.init(teamID: "team", goal: "起草一份试点通知")), .dark)
        ]
        for (name, route, style) in pages {
            let snapshot = WorkspaceStore(preview: board, providers: providers)
            snapshot.open(route)
            try await capture(name, scene: scene, store: snapshot, style: style)
        }
    }

    func testChiefDesignAndScopedReviewScreens() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let provider = try previewProvider()
        let board = try fixture(authorized: false)
        let chief = try XCTUnwrap(board.topics.first { $0.id == "chief" })
        let group = try XCTUnwrap(board.topics.first { $0.id == "group" })
        XCTAssertTrue(chief.canDesignBot(in: board))
        XCTAssertNil(group.botDesignCommand(in: board, automatic: true))
        let create = try XCTUnwrap(chief.botDesignCommand(in: board, automatic: true))
        XCTAssertEqual(create.action, .designBot)
        XCTAssertEqual(create.topicId, chief.id)
        XCTAssertEqual(create.enabled, true)
        XCTAssertNil(create.text)
        XCTAssertEqual(chief.botDesignCommand(in: board, automatic: false)?.enabled, false)

        let ready = try fixture(authorized: false, design: "ready")
        var proposal = WorkspaceBotDesignDraft(design: try XCTUnwrap(ready.botDesign))
        XCTAssertNil(proposal.issue(board: ready, topic: chief))
        proposal.name = "Pi"
        XCTAssertNotNil(proposal.issue(board: ready, topic: chief))
        proposal.name = "我的财报助手"
        XCTAssertEqual(proposal.command().name, proposal.name)
        XCTAssertEqual(proposal.command().id, ready.botDesign?.id)
        let created = try fixture(authorized: false, design: "created")
        XCTAssertFalse(chief.canDesignBot(in: created))

        let preferences = try XCTUnwrap(board.reviewSettings)
        XCTAssertEqual(preferences.enabledBotCount, 2)
        XCTAssertEqual(preferences.enabledTeamCount, 1)
        XCTAssertEqual(preferences.preference(for: try XCTUnwrap(board.runs.first))?.canEvolve, true)
        XCTAssertEqual(preferences.bots["writer"]?.canEvolve, false)
        let active = try fixture(authorized: true)
        let target = WorkspaceReviewTarget.team(try XCTUnwrap(active.teams.first))
        let toggle = target.command(scope: "evolution", enabled: false, board: active)
        XCTAssertEqual(toggle.grantId, active.idleReview?.id)
        XCTAssertEqual(toggle.target, "team")
        XCTAssertEqual(toggle.id, "team")
        var limits = WorkspaceReviewLimits()
        XCTAssertNil(limits.command(for: active))
        XCTAssertEqual(limits.command(for: board)?.minutes, 60)
        limits.hours = 0
        limits.count = 0
        limits.unlimitedTokens = true
        let all = try XCTUnwrap(limits.command(for: board))
        XCTAssertEqual([all.minutes, all.count, all.maxTokens], [0, 0, 0])
        XCTAssertEqual(all.intervalMinutes, 15)
        let pages: [(String, WorkspaceBoard, WorkspaceRoute)] = [
            ("chief-create", board, .topic(chief.id)), ("chief-preview", ready, .topic(chief.id)),
            ("chief-created", created, .topic(chief.id)), ("review-scope", board, .reflection),
            ("review-bot", board, .bot("writer")), ("review-team", active, .team("team")), ("stock-templates", board, .templates)
        ]
        for (name, snapshot, route) in pages {
            let store = WorkspaceStore(preview: snapshot, providers: [provider])
            store.open(route)
            try await capture(name, scene: scene, store: store)
        }
        for (name, snapshot) in [("review-settings", board), ("review-unlimited", active)] {
            let store = WorkspaceStore(preview: snapshot, providers: [provider])
            try await capture(name, scene: scene, store: store, style: .dark, showConfiguration: true)
        }
    }

    func testInternalBotWorkflowScreens() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let provider = try previewProvider()
        let board = try fixture(authorized: true)
        let chief = try XCTUnwrap(board.topics.first { $0.botId == board.chiefId })
        let group = try XCTUnwrap(board.topics.first { !$0.isPrivate })
        let goal = try XCTUnwrap(group.messages.first?.text)
        let assigned = group.taskSeed(goal: goal, dispatch: "chief")
        let direct = group.taskSeed(goal: goal, dispatch: "direct", botID: "writer")
        let privateTask = chief.taskSeed(goal: goal, dispatch: "chief")
        for seed in [assigned, direct, privateTask] {
            var draft = WorkspaceTaskDraft(seed: seed, board: board, provider: provider, model: "local-text")
            draft.criteria = "覆盖试点范围和日期"
            XCTAssertNil(draft.issue(board: board, provider: provider))
            let command = draft.command(provider: provider)
            XCTAssertEqual(command.action, .draft)
            XCTAssertEqual(command.goal, goal)
            XCTAssertEqual(command.dispatch, seed.dispatch)
            XCTAssertEqual(command.botId, seed == direct ? "writer" : nil)
            XCTAssertEqual(command.teamId, seed == privateTask ? nil : group.teamId)
            XCTAssertEqual(command.topicId, seed == privateTask ? chief.id : group.id)
        }
        XCTAssertNil(chief.taskSeed(goal: goal).topicID)
        let pending = try XCTUnwrap(board.runs.first { $0.status == "approval" })
        XCTAssertEqual(pending.stateTitle, "待验收")
        XCTAssertTrue(pending.report.contains("撰写 · 写作助手"))
        XCTAssertTrue(pending.report.contains("独立验证 · 事实验证员"))
        XCTAssertTrue(pending.report.contains("只读审查 · 文字校对员"))
        let reviewed = try XCTUnwrap(board.runs.first { $0.reflection?.status == "ready" })
        let improved = try XCTUnwrap(board.runs.first { $0.sourceRunId == reviewed.id })
        XCTAssertEqual(improved.artifact, reviewed.reflection?.revision)
        XCTAssertNotEqual(improved.artifact, reviewed.artifact)
        XCTAssertEqual(improved.status, "draft")
        XCTAssertTrue(improved.path.isEmpty && improved.digest.isEmpty && improved.topicId.isEmpty)
        XCTAssertTrue(WorkspaceStarterTemplate.catalog.contains { $0.groups.isEmpty })
        XCTAssertTrue(WorkspaceStarterTemplate.catalog.contains { !$0.groups.isEmpty })
        for item in WorkspaceStarterTemplate.catalog {
            let archive = try item.encoded()
            let document = try XCTUnwrap(JSONSerialization.jsonObject(with: archive) as? [String: Any])
            XCTAssertEqual(document["format"] as? String, "pibot-team")
            XCTAssertEqual(document["version"] as? Int, 3)
            XCTAssertEqual(Set(document.keys), ["format", "version", "bots", "groups"])
            let bots = try XCTUnwrap(document["bots"] as? [[String: Any]])
            XCTAssertFalse(bots.isEmpty)
            for bot in bots { XCTAssertEqual(Set(bot.keys), ["ref", "name", "systemPrompt", "skillText"]) }
        }

        let pages: [(String, WorkspaceRoute?)] = [
            ("01-home", nil), ("02-chief", .topic(chief.id)), ("03-group", .topic(group.id)),
            ("04-direct", .compose(direct)), ("05-dispatch", .compose(assigned)),
            ("06-assignment", .task(pending.id)), ("07-idle-review", .reflection),
            ("08-reflection", .task(reviewed.id)), ("09-improvement", .task(improved.id)),
            ("10-templates", .templates)
        ]
        for (name, route) in pages {
            let store = WorkspaceStore(preview: board, providers: [provider])
            if let route { store.open(route) }
            try await capture(name, scene: scene, store: store)
            XCTAssertEqual(store.routes.last, route)
        }
        let setup = WorkspaceStore(preview: try fixture(authorized: false), providers: [provider])
        XCTAssertNil(setup.board?.idleReview)
        setup.open(.reflection)
        try await capture("11-idle-settings", scene: scene, store: setup, style: .dark)
    }

    func testWorkspacePageTapOutsideDismissesKeyboard() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        struct FormHarness: View {
            @State var name = ""
            var body: some View {
                WorkspacePage {
                    PIGroup("测试") {
                        TextField("名称", text: $name)
                            .padding(PISpacing.s16)
                    }
                    Text("空白说明区域")
                        .frame(maxWidth: .infinity, minHeight: 160)
                }
            }
        }
        let host = UIHostingController(rootView: FormHarness())
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        func firstTextField(in view: UIView) -> UITextField? {
            if let field = view as? UITextField { return field }
            for child in view.subviews {
                if let match = firstTextField(in: child) { return match }
            }
            return nil
        }
        let mounted = await waitUntil {
            window.layoutIfNeeded()
            return firstTextField(in: host.view) != nil
        }
        XCTAssertTrue(mounted)
        let field = try XCTUnwrap(firstTextField(in: host.view))
        XCTAssertTrue(field.becomeFirstResponder())
        XCTAssertTrue(field.isFirstResponder)

        let tap = try XCTUnwrap(host.view.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer }.first)
        XCTAssertFalse(tap.cancelsTouchesInView, "不得拦截按钮、开关或选择器点击")

        // 触发收起键盘回调（与用户点击非输入框区域一致）。
        _ = tap.delegate.map { _ in
            UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        }
        let resigned = await waitUntil { !field.isFirstResponder }
        XCTAssertTrue(resigned, "点击空白处后输入框必须失去焦点并收起键盘")
    }

    /// Render the real navigation destinations using a disconnected store and a temporary, non-key window.
    private func capture(_ name: String, scene: UIWindowScene, store: WorkspaceStore,
                         style: UIUserInterfaceStyle = .light, showConfiguration: Bool = false,
                         budget: WorkspaceTaskDraft? = nil, destination: WorkspaceRoute? = nil) async throws {
        XCTAssertFalse(store.current)
        let root = Group {
            if let budget {
                NavigationStack {
                    WorkspacePage {
                        WorkspaceTaskBudgetFields(draft: .constant(budget), supportsUnlimited: true,
                                                  supportsUnlimitedTaskBudget: store.board?.supportsUnlimitedTaskBudget == true,
                                                  defaults: store.board?.taskBudgetDefaults)
                    }
                    .navigationTitle(budget.editing ? "编辑任务" : "新建任务").navigationBarTitleDisplayMode(.inline)
                }
            } else if showConfiguration {
                NavigationStack { WorkspaceReflectionScreen(page: 1).navigationBarTitleDisplayMode(.inline) }.environment(store)
            } else { WorkspaceHome(preview: store, destination: destination) }
        }
        let host = UIHostingController(rootView: root.environment(\.locale, Locale(identifier: "zh_CN")))
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        func renderSnapshot() -> (image: UIImage, contrast: Int)? {
            window.layoutIfNeeded()
            host.view.layoutIfNeeded()
            guard host.view.bounds.width > 0, host.view.bounds.height > 0 else { return nil }
            let renderer = UIGraphicsImageRenderer(size: host.view.bounds.size)
            var drew = false
            let image = renderer.image { _ in
                drew = host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            guard drew, let pixels = image.cgImage,
                  let sample = CGContext(data: nil, width: 128, height: 256, bitsPerComponent: 8,
                                         bytesPerRow: 128, space: CGColorSpaceCreateDeviceGray(),
                                         bitmapInfo: CGImageAlphaInfo.none.rawValue),
                  let data = sample.data else { return nil }
            sample.draw(pixels, in: CGRect(x: 0, y: 0, width: 128, height: 256))
            let bytes = data.assumingMemoryBound(to: UInt8.self)
            let values = UnsafeBufferPointer(start: bytes, count: 128 * 256)
            let contrast = Int(values.max() ?? 0) - Int(values.min() ?? 0)
            return (image, contrast)
        }
        // Allow the navigation stack and chat scroll position to settle before capturing.
        var rendered: (image: UIImage, contrast: Int)?
        _ = await waitUntil(timeout: .seconds(2), pollInterval: .milliseconds(25)) {
            guard let snapshot = renderSnapshot(), snapshot.contrast > 60 else { return false }
            rendered = snapshot
            return true
        }
        let finalSnapshot = try XCTUnwrap(rendered ?? renderSnapshot(), name)
        let attachment = XCTAttachment(image: finalSnapshot.image)
        attachment.name = "workspace-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTAssertGreaterThan(finalSnapshot.contrast, 60, name)
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        pollInterval: Duration = .milliseconds(15),
        _ condition: () -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: pollInterval)
        }
        return condition()
    }

    private func fixture(authorized: Bool, design: String? = nil, dedicated: RACPV2Provider? = nil,
                         shared: Bool = false, library: Bool = false, defaults: WorkspaceBoard.TaskBudget? = nil) throws -> WorkspaceBoard {
        typealias Object = [String: Any]
        let now = Int(Date.now.timeIntervalSince1970 * 1000)
        let people = [("pi-chief", "Pi"), ("writer", "写作助手"), ("fact", "事实验证员"), ("review", "文字校对员")]
        var bots: [Object] = people.map { id, name in
            ["id": id, "name": name, "prompt": name, "skill": "", "modelId": "", "thinking": "", "version": 1]
        }
        if let dedicated {
            bots[1].merge(["modelId": dedicated.models[0].id, "providerId": dedicated.id, "baseUrl": dedicated.baseUrl,
                           "thinking": "high", "prompt": "按读者和场合拟写、润色文稿，保留原意与关键数据。"] as Object) { _, new in new }
        }
        func message(_ author: String, _ text: String, _ minutesAgo: Int) -> Object {
            ["id": "msg-\(minutesAgo)", "author": author, "text": text, "tokens": author == "user" ? 0 : 42,
             "at": now - minutesAgo * 60_000]
        }
        let goal = "整理试点通知，明确范围与启动日期。"
        let group: Object = ["id": "group", "name": "简报协作群", "botId": "", "teamId": "team", "coordinator": "pi-chief",
            "members": bots, "messages": [message("user", goal, 14), message("pi-chief", "我来分工，请先核对日期。", 13),
                message("fact", "通知原文为 1 月 8 日，范围是第一、第二分组。", 12)]]
        let chief: Object = ["id": "chief", "name": "Pi · 首席 Bot", "botId": "pi-chief", "teamId": "", "coordinator": "pi-chief",
            "members": [bots[0]], "messages": [message("user", "我想跟踪 A 股公司的财报。", 17),
                message("pi-chief", "你最关心哪些指标？", 16),
                message("user", "看经营现金流和利润是否匹配，附上数据出处。", 15),
                message("pi-chief", "我会统一报告期和单位，对比现金流和净利润。资料不全时标明缺口。", 11)]]
        let assignment: Object = ["writers": [["botId": "writer", "task": "撰写简短的试点通知"]], "testerId": "fact", "reviewerId": "review"]
        let criteria = ["明确试点范围", "标明启动日期"]
        let revision = "第一、第二分组将于 1 月 8 日启动试点。请两组负责人在启动前核对名单。"
        var pending: Object = [
            "id": "pending", "goal": goal, "originalGoal": goal, "criteria": criteria, "originalCriteria": criteria,
            "dispatch": "chief", "providerId": "local", "modelId": "local-text", "baseUrl": "https://local.invalid",
            "members": bots, "teamId": "team", "topicId": "group", "coordinator": "pi-chief", "assignment": assignment,
            "status": "approval", "stage": "review", "note": "通过验证与审查，等待你确认接收。", "path": "", "artifact": revision,
            "digest": "sample-delivery", "baseline": "document", "plan": "起草通知，逐项核对后交付。", "feedback": "", "routineId": "",
            "parallel": false, "automatic": false, "planOnly": false, "maxRequests": 15, "maxTokens": 64000, "maxSeconds": 900,
            "maxRepairs": 2, "taskRevision": 0, "attempt": 1, "repairs": 1, "requests": 7, "tokens": 4100, "elapsed": 34000,
            "createdAt": now - 600_000, "startedAt": 0
        ]
        pending["steps"] = ["test", "review"].enumerated().map { index, kind -> Object in
            ["id": kind, "kind": kind, "author": index == 0 ? "fact" : "review", "digest": "sample-delivery",
             "text": "通过", "at": now - (2 - index) * 60_000, "tokens": 175, "passed": true,
             "taskRevision": 0, "attempt": 1, "evidence": ["范围为第一、第二分组", "启动时间为 1 月 8 日"]]
        }
        var reviewed = pending
        reviewed["id"] = "source"
        reviewed["status"] = "accepted"
        reviewed["topicId"] = ""
        reviewed["createdAt"] = now - 7_200_000
        reviewed["artifact"] = "试点将于 1 月 8 日启动，范围为第一、第二分组。"
        reviewed["note"] = "已人工接收"
        reviewed["reflection"] = ["status": "ready", "at": now - 2_700_000, "tokens": 1300, "note": "",
            "analysis": "原稿没有说明准备工作。建议补充名单核对事项和责任人。",
            "lesson": "通知中列明时间、范围、责任人和准备事项。", "revision": revision] as Object
        var improved = pending
        improved.merge(["id": "improved", "sourceRunId": "source", "status": "draft", "stage": "plan", "digest": "",
                        "topicId": "", "note": "基于历史任务的改进草稿，尚未执行或验收。", "plan": "", "baseline": "",
                        "steps": [], "attempt": 0, "repairs": 0, "requests": 0, "tokens": 0, "elapsed": 0] as Object) { _, new in new }
        improved.removeValue(forKey: "assignment")
        var board: Object = ["projectId": "项目简报", "revision": 4, "chiefId": "pi-chief", "bots": bots,
            "teams": [["id": "team", "name": "简报协作组", "members": people.map { $0.0 }, "coordinator": "pi-chief", "version": 1] as Object],
            "topics": [group, chief], "runs": [improved, pending, reviewed], "routines": [], "memories": [], "delegations": []]
        board["supportsBotDesign"] = true
        if let dedicated {
            board["supportsBotModels"] = true
            var reply = message("writer", "我会先说明试点范围和启动时间，再列出各组的准备事项。", 3)
            reply["providerId"] = dedicated.id
            reply["modelId"] = dedicated.models[0].id
            reply["thinking"] = "high"
            let privateChat: Object = ["id": "writer-chat", "name": "写作助手", "botId": "writer", "teamId": "",
                "coordinator": "writer", "members": [bots[1]], "messages": [message("user", goal, 4), reply]]
            board["topics"] = [group, chief, privateChat]
        }
        board["supportsUnlimitedReview"] = true
        let on = ["review": true, "evolution": true]
        let off = ["review": false, "evolution": false]
        board["reviewSettings"] = ["bots": ["pi-chief": on, "writer": ["review": true, "evolution": false],
                                          "fact": off, "review": ["review": false, "evolution": true]], "teams": ["team": on]]
        if let design {
            var proposal: Object = ["id": "d", "topicId": "chief", "messageId": "msg-11", "status": design,
                "name": "现金流研究员", "prompt": "对照 A 股财报中的经营现金流和净利润，指出偏差并注明数据来源。",
                "skill": "统一报告期、单位和口径。缺少数据时标明缺口。", "tokens": 512, "note": ""]
            if design == "created" {
                proposal["createdBotId"] = "new"
                proposal["note"] = "已添加到当前项目。闲时复盘和持续进化默认关闭。"
                board["bots"] = bots + [["id": "new", "version": 1, "name": "现金流研究员", "prompt": proposal["prompt"]!,
                    "skill": "", "thinking": "", "modelId": ""] as Object]
            }
            board["botDesign"] = proposal
        }
        if authorized {
            board["idleReview"] = ["id": "preview", "providerId": "local", "modelId": "local-text", "baseUrl": "https://local.invalid",
                                   "remaining": 0, "unlimitedCount": true, "until": 0, "intervalMinutes": 15, "maxTokens": 0] as Object
        }
        if !authorized {
            board["runs"] = [pending, reviewed]
        }
        if shared {
            board["supportsBotModels"] = true
            board["sharedLibrary"] = true
            board["supportsUnlimitedTaskTokens"] = true
            pending["maxTokens"] = 0
            pending["tokens"] = 126000
            board["runs"] = [pending]
        }
        if let defaults {
            board["supportsUnlimitedTaskBudget"] = true
            board["supportsUnlimitedRepairs"] = true
            board["taskBudgetDefaults"] = ["maxRequests": defaults.maxRequests, "maxTokens": defaults.maxTokens,
                                           "maxSeconds": defaults.maxSeconds, "maxRepairs": defaults.maxRepairs,
                                           "unlimitedRepairs": defaults.unlimitedRepairs] as Object
            pending["maxRequests"] = defaults.maxRequests
            pending["maxTokens"] = defaults.maxTokens
            pending["maxSeconds"] = defaults.maxSeconds
            pending["maxRepairs"] = defaults.maxRepairs
            pending["unlimitedRepairs"] = defaults.unlimitedRepairs
            if defaults.unlimitedRepairs {
                pending["repairs"] = 7
                pending["attempt"] = 7
                pending["requests"] = 25
            }
            board["runs"] = [pending]
        }
        if library {
            board["projectId"] = WorkspaceBoard.libraryProjectID
            board["runs"] = [Object]()
            board["topics"] = [Object]()
        }
        return try JSONDecoder().decode(WorkspaceBoard.self, from: JSONSerialization.data(withJSONObject: board))
    }

    func testHomeTopicDeleteGuardsAndDeletedTopicTaskEditing() throws {
        let now = Int(Date.now.timeIntervalSince1970 * 1000)
        let provider = try previewProvider()
        let payload: [String: Any] = [
            "projectId": "p1",
            "revision": 2,
            "chiefId": "pi-chief",
            "bots": [
                ["id": "pi-chief", "name": "Pi", "prompt": "chief", "skill": "", "modelId": "", "thinking": "", "version": 1],
                ["id": "dev", "name": "开发助手", "prompt": "dev", "skill": "", "modelId": "", "thinking": "", "version": 1],
            ],
            "teams": [
                ["id": "team1", "name": "开发组", "members": ["pi-chief", "dev"], "coordinator": "pi-chief", "version": 1]
            ],
            "topics": [
                ["id": "t-normal", "name": "普通群聊", "botId": "", "teamId": "team1", "coordinator": "pi-chief",
                 "members": [["id": "pi-chief", "name": "Pi", "prompt": "chief", "skill": "", "modelId": "", "thinking": "", "version": 1]],
                 "messages": []],
                ["id": "t-design", "name": "首席私聊", "botId": "pi-chief", "teamId": "", "coordinator": "pi-chief",
                 "members": [["id": "pi-chief", "name": "Pi", "prompt": "chief", "skill": "", "modelId": "", "thinking": "", "version": 1]],
                 "messages": []],
                ["id": "t-routine", "name": "开发助手", "botId": "dev", "teamId": "", "coordinator": "dev",
                 "members": [["id": "dev", "name": "开发助手", "prompt": "dev", "skill": "", "modelId": "", "thinking": "", "version": 1]],
                 "messages": []],
                ["id": "t-reply", "name": "回复中对话", "botId": "dev", "teamId": "", "coordinator": "dev",
                 "members": [["id": "dev", "name": "开发助手", "prompt": "dev", "skill": "", "modelId": "", "thinking": "", "version": 1]],
                 "messages": [], "pending": "req-1"],
                ["id": "t-discuss", "name": "自由讨论中", "botId": "", "teamId": "team1", "coordinator": "pi-chief",
                 "members": [["id": "pi-chief", "name": "Pi", "prompt": "chief", "skill": "", "modelId": "", "thinking": "", "version": 1]],
                 "messages": [["id": "round-7", "author": "user", "text": "讨论问题", "at": now, "tokens": 0, "discussionId": "round-7"]],
                 "pending": "round-7"],
            ],
            "botDesign": [
                "id": "design-1", "topicId": "t-design", "messageId": "m1", "status": "ready",
                "name": "新助手", "prompt": "职责", "skill": "", "tokens": 100, "note": ""
            ],
            "routines": [
                [
                    "id": "r-solo", "name": "每日巡检", "enabled": true, "intervalMinutes": 1440,
                    "timeZone": "Asia/Shanghai", "nextAt": now + 3_600_000, "schedule": "daily",
                    "plan": [
                        "goal": "巡检", "criteria": [], "path": "", "teamId": "", "topicId": "t-routine",
                        "coordinator": "dev", "providerId": "local", "baseUrl": "https://local.invalid",
                        "modelId": "local-text", "dispatch": "direct", "botId": "dev",
                        "members": [["id": "dev", "name": "开发助手", "prompt": "dev", "skill": "", "modelId": "", "thinking": "", "version": 1]],
                        "parallel": false, "maxRequests": 15, "maxTokens": 64000, "maxSeconds": 900, "maxRepairs": 2
                    ]
                ]
            ],
            "runs": [
                [
                    "id": "run-orphaned", "goal": "原目标", "originalGoal": "原目标", "criteria": [], "originalCriteria": [],
                    "dispatch": "chief", "providerId": "local", "modelId": "local-text", "baseUrl": "https://local.invalid",
                    "members": [
                        ["id": "pi-chief", "name": "Pi", "prompt": "chief", "skill": "", "modelId": "", "thinking": "", "version": 1],
                        ["id": "dev", "name": "开发助手", "prompt": "dev", "skill": "", "modelId": "", "thinking": "", "version": 1]
                    ],
                    "teamId": "team1", "topicId": "deleted-topic-id", "coordinator": "pi-chief",
                    "status": "draft", "stage": "plan", "note": "", "path": "", "artifact": "",
                    "digest": "", "baseline": "", "plan": "", "feedback": "", "routineId": "",
                    "parallel": false, "automatic": false, "planOnly": false,
                    "maxRequests": 15, "maxTokens": 64000, "maxSeconds": 900, "maxRepairs": 2,
                    "taskRevision": 0, "attempt": 0, "repairs": 0, "requests": 0, "tokens": 0, "elapsed": 0,
                    "createdAt": now, "startedAt": 0, "steps": []
                ]
            ],
            "memories": [],
            "delegations": []
        ]
        let board = try JSONDecoder().decode(WorkspaceBoard.self, from: JSONSerialization.data(withJSONObject: payload))
        let topicByID = Dictionary(uniqueKeysWithValues: board.topics.map { ($0.id, $0) })

        XCTAssertEqual(WorkspaceHome.topicDeleteGuard(for: try XCTUnwrap(topicByID["t-normal"]), in: board), .allowed(discardsBotDesign: false))
        XCTAssertEqual(WorkspaceHome.topicDeleteGuard(for: try XCTUnwrap(topicByID["t-design"]), in: board), .allowed(discardsBotDesign: true))
        XCTAssertEqual(
            WorkspaceHome.topicDeleteGuard(for: try XCTUnwrap(topicByID["t-routine"]), in: board),
            .blockedBySoloRoutine(routineID: "r-solo", routineName: "每日巡检")
        )
        XCTAssertEqual(WorkspaceHome.topicDeleteGuard(for: try XCTUnwrap(topicByID["t-reply"]), in: board), .activeReply)
        XCTAssertEqual(
            WorkspaceHome.topicDeleteGuard(for: try XCTUnwrap(topicByID["t-discuss"]), in: board),
            .activeFreeDiscussion(roundID: "round-7")
        )

        // 删除源话题后，仍可编辑原先关联到该话题的任务配置且不携带失效的 topicId。
        var draft = WorkspaceTaskDraft(seed: .init(runID: "run-orphaned"), board: board, provider: provider, model: "local-text")
        draft.goal = "调整后的目标"
        draft.refreshMembers = true
        XCTAssertNil(draft.sourceTopic)
        XCTAssertNil(draft.linkedTopic)
        XCTAssertNil(draft.issue(board: board, provider: provider, providers: [provider], legacy: false))
        let editCommand = draft.command(provider: provider, board: board, legacy: false)
        XCTAssertNil(editCommand.topicId)
    }
}
#endif
