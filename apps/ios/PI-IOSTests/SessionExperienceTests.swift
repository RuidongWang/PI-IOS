import Foundation
import Observation
import PIHistoryTestSupport
import XCTest
import PIiOSCore
import PIiOSNet
@testable import PI_IOS

@MainActor
final class SessionExperienceTests: XCTestCase {
    func testSessionNavigationAndTaskDeliveryRespectHostAndSelectionChanges() async {
        await checkResumingAndSwitchingSessionsClearFeedbackAndFlushOnlyPendingWrites()
        await assertAsyncNoThrow(checkProjectNavigationCoalescesWritesAndActivityOnlyUpdatesTheCatalog)
        await assertAsyncNoThrow(checkHostActivityUpdatesUnattachedRowsAndDoesNotResurrectDeletedSessions)
        await assertAsyncNoThrow(checkDefaultsPersistPerHostAndAutomaticRequiresAnAllowedPolicy)
        await assertAsyncNoThrow(checkTaskReceiptSurvivesReopenAndRebindingCannotReadIt)
        await assertAsyncNoThrow(checkTaskResultsRejectStaleEventsAndKeepHostsSeparate)
    }

    private func checkResumingAndSwitchingSessionsClearFeedbackAndFlushOnlyPendingWrites() async {
        var current = host("A", current: true)
        XCTAssertEqual(LandingRule.initialRoot(hosts: [current], resumableSession: true), .settings)
        current.pairedAt = Date()
        current.tunnelUpAt = Date()
        XCTAssertEqual(LandingRule.initialRoot(hosts: [current]), .projects)
        XCTAssertEqual(LandingRule.initialRoot(hosts: [current], resumableSession: true), .conversation)
        let connection = makeConnection()
        let session = connection.session
        session.installViewForTesting(.empty, sessionId: "one")
        session.notice = "已中止"
        session.lastError = "原会话失败"
        session.installViewForTesting(.empty, sessionId: "two")
        XCTAssertNil(session.notice)
        XCTAssertNil(session.lastError)

        var flushes = 0
        connection.beforeCacheFlushHookForTesting = { flushes += 1 }
        await session.onSessionWillChange?()
        XCTAssertEqual(flushes, 0)
        connection.sessionCacheWritePending = true
        await session.onSessionWillChange?()
        XCTAssertEqual(flushes, 1)
    }

    func testPersistentDefaultsPersistPerHostAndResolveForSelection() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("state.json")
        let hostA = host("A", current: true), hostB = host("B", current: false)
        let providerA = provider(hostA.id, defaultModelID: nil)
        let connection = makeConnection()
        let model = AppModel(seed: PersistedState(hosts: [hostA, hostB], modelProviders: [providerA]),
                             stateFileURL: url, connectionOverride: connection)
        connection.info = RACPServerInfo(
            protocolVersion: "2.0.0", serverName: "test", serverVersion: "test",
            hostId: "fixture", connectionId: "test", roles: ["owner"],
            capabilities: .object([
                "persistentMode": .bool(true), "persistentEditing": .bool(true),
                "persistentAutoPlan": .bool(true), "persistentUnlimitedBudget": .bool(true)
            ])
        )
        let defaults = PersistentDefaults(
            budget: RACPTurnBudget(maxRequests: 0, maxTokens: 5000),
            plannerModelId: "model", review: false, reviewModelId: "model",
            textOnly: true, nativeReasoning: true, adaptiveThinking: false,
            acceptanceCriteria: [" tests pass "], requiredText: ["done"]
        )
        XCTAssertTrue(model.setPersistentDefaults(defaults, hostID: hostA.id))
        XCTAssertFalse(model.setPersistentDefaults(defaults, hostID: hostB.id))
        let persisted = StateFile.load(from: url).state
        let stored = try XCTUnwrap(persisted.hosts.first(where: { $0.id == hostA.id })?.persistentDefaults)
        XCTAssertEqual(stored.budget, RACPTurnBudget(maxRequests: 0, maxTokens: 5000))
        XCTAssertEqual(stored.plannerModelId, "model")
        XCTAssertEqual(stored.review, false)
        XCTAssertNil(stored.reviewModelId)
        XCTAssertEqual(stored.textOnly, true)
        XCTAssertEqual(stored.nativeReasoning, true)
        XCTAssertEqual(stored.adaptiveThinking, false)
        XCTAssertEqual(stored.acceptanceCriteria, ["tests pass"])
        XCTAssertEqual(stored.requiredText, ["done"])
        XCTAssertNil(persisted.hosts.first(where: { $0.id == hostB.id })?.persistentDefaults)

        connection.session.selectedProviderId = "provider"
        connection.session.selectedModelId = "model"
        let resolved = model.resolvedPersistentDefaults(for: connection.session)
        XCTAssertEqual(resolved.options.plannerModelId, "model")
        XCTAssertEqual(resolved.options.review, false)
        XCTAssertNil(resolved.options.reviewModelId)
        XCTAssertEqual(resolved.options.textOnly, true)
        XCTAssertNil(resolved.options.nativeReasoning, "chat_completions does not support native persistent reasoning")
        XCTAssertEqual(resolved.options.adaptiveThinking, false)
        XCTAssertEqual(resolved.budget, RACPTurnBudget(maxRequests: 0, maxTokens: 5000))

        connection.info = RACPServerInfo(
            protocolVersion: "2.0.0", serverName: "test", serverVersion: "test",
            hostId: "fixture", connectionId: "test", roles: ["owner"],
            capabilities: .object(["persistentMode": .bool(true), "persistentAutoPlan": .bool(true)])
        )
        XCTAssertEqual(model.resolvedPersistentDefaults(for: connection.session).budget,
                       RACPTurnBudget(maxTokens: 5000), "legacy hosts drop unlimited limits")
        connection.session.selectedProviderId = "other-provider"
        XCTAssertNil(model.resolvedPersistentDefaults(for: connection.session).options.plannerModelId)

        let serverDefault = PersistentDefaults(review: true, textOnly: false, nativeReasoning: false, adaptiveThinking: true)
        XCTAssertTrue(serverDefault.isEmpty)
        XCTAssertTrue(model.setPersistentDefaults(serverDefault, hostID: hostA.id))
        XCTAssertNil(StateFile.load(from: url).state.hosts.first(where: { $0.id == hostA.id })?.persistentDefaults)
    }

    private func checkTaskReceiptSurvivesReopenAndRebindingCannotReadIt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("cache.sqlite")
        let binding = TaskBinding(hostID: UUID(), serverID: "server", deviceID: "paired-device")
        let keys = SessionRequestKeyStore(fileURL: directory.appendingPathComponent("requests"))
        let identity = SessionRequestIdentity(hostID: "server", sessionID: "one", action: .turn(text: "test draft"))
        let attempt = try keys.prepare(identity)
        let first = SessionCacheStore(offlineCacheLimit: 10, fileURL: url, beforeHydratePublish: {})
        _ = try await first.worker.taskIndex(binding) { index in
            index.submissions.append(.init(sessionID: "one", attempt: attempt, created: Date()))
        }
        let second = SessionCacheStore(offlineCacheLimit: 10, fileURL: url, beforeHydratePublish: {})
        let recovered = try await second.worker.taskIndex(binding)
        XCTAssertEqual(recovered.submissions.first?.attempt, attempt)
        XCTAssertEqual(try keys.prepare(identity), attempt)
        let turn = try RACPTurnRef.decoded(from: .object(["id": .string("turn1"), "sessionId": .string("one"), "status": .string("completed")]))
        let saved = try await second.worker.taskIndex(binding) { index in
            index.finishSubmission(attempt.idempotencyKey, turn: turn)
            index.accepted.insert(Data(turn.id.utf8))
            var stale = turn
            stale.status = "running"
            index.reconcile([stale], retention: 1000)
        }
        XCTAssertTrue(saved.submissions.isEmpty)
        XCTAssertEqual(saved.turns.first?.status, "completed")
        let rebound = TaskBinding(hostID: binding.hostID, serverID: "server", deviceID: "other")
        let foreign = try await second.worker.taskIndex(rebound)
        XCTAssertTrue(foreign.turns.isEmpty)
        let reloaded = try await first.worker.taskIndex(binding)
        XCTAssertTrue(reloaded.accepted.contains(Data(turn.id.utf8)))
        first.removeSessions(hostID: binding.hostID, sessionIDs: ["one"])
        let deleted = try await first.worker.taskIndex(binding)
        XCTAssertTrue(deleted.turns.isEmpty && deleted.accepted.isEmpty)
    }

    private func checkTaskResultsRejectStaleEventsAndKeepHostsSeparate() async throws {
        let connection = makeConnection()
        let client = makeDisconnectedClient()
        let firstHost = UUID(), secondHost = UUID()
        connection.installConnectionPiecesForTesting(oldClient: client, hostID: firstHost)
        let generation = connection.currentConnectionGeneration
        func result(_ turn: String, status: String) -> RACPClientUpdate {
            .event(RACPEvent(sequence: 1, payload: .object([
                "kind": .string("turn.\(status)"), "sessionId": .string("one"),
                "payload": .object(["turn": .object([
                    "id": .string(turn), "sessionId": .string("one"), "status": .string(status),
                    "settledAt": .string("2026-12-16T09:00:00.000Z")
                ])])
            ])))
        }
        await connection.apply(result("stale", status: "failed"), client: client, generation: generation - 1)
        await connection.apply(result("not-settled", status: "started"), client: client, generation: generation)
        await connection.apply(result("first", status: "completed"), client: client, generation: generation)
        await connection.apply(result("second", status: "failed"), client: client, generation: generation)
        await connection.apply(result("first", status: "completed"), client: client, generation: generation)
        XCTAssertEqual(connection.catalog.recentTasks.map(\.outcome), [.failed, .completed])
        XCTAssertNotNil(connection.catalog.recentTasks.first?.settledAt)
        connection.setCacheHostID(secondHost)
        await connection.apply(result("first", status: "completed"), client: client, generation: generation)
        XCTAssertEqual(connection.catalog.recentTasks.map(\.hostID), [secondHost, firstHost, firstHost])
        connection.removeCachedSessions(["one"], hostID: firstHost)
        XCTAssertEqual(connection.catalog.recentTasks.map(\.hostID), [secondHost])
        connection.removeCachedHost(secondHost)
        XCTAssertTrue(connection.catalog.recentTasks.isEmpty)
    }

    func testActiveTasksAreHostScopedAndPrioritizeApprovalsAcrossProjects() throws {
        let current = host("A", current: true)
        let connection = makeConnection()
        let statuses = ["queued", "idle", "running", "waiting_approval", "running"]
        let bindings = statuses.indices.map { index in
            StoredSessionBinding(hostID: current.id, sessionID: String(index), projectID: String(index), isArchived: index == 4)
        }
        let model = AppModel(seed: PersistedState(hosts: [current], sessionBindings: bindings), connectionOverride: connection)
        connection.onCatalogChange = nil
        connection.state = .online
        connection.sessions = try statuses.indices.map { index in
            try summary(String(index), fields: ["status": .string(statuses[index]), "projectId": .string(String(index))])
        }
        XCTAssertEqual(model.activeTasks(hostID: current.id).map(\.session.id), ["3", "2", "0"])
        XCTAssertTrue(model.activeTasks(hostID: UUID()).isEmpty)
        connection.state = .offline(reason: nil)
        XCTAssertTrue(model.activeTasks(hostID: current.id).isEmpty)
    }

    private func checkProjectNavigationCoalescesWritesAndActivityOnlyUpdatesTheCatalog() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("state.json")
        let current = host("A", current: true)
        let other = host("B", current: false)
        var seed = PersistedState(hosts: [current, other], sessionBindings: [
            .init(hostID: other.id, sessionID: "one", projectID: "project", isArchived: true),
            .init(hostID: current.id, sessionID: "one", projectID: "project", titleOverride: "Local"),
            .init(hostID: current.id, sessionID: "two", projectID: "project", isArchived: true),
            .init(hostID: current.id, sessionID: "gone", projectID: "project", isDeleted: true),
        ])
        for index in seed.sessionBindings.indices {
            seed.sessionBindings[index].lastActivityAt = Date(timeIntervalSince1970: 1_720_000_000)
            seed.sessionBindings[index].updatedAt = Date(timeIntervalSince1970: 1_720_000_000)
        }
        let connection = makeConnection()
        let model = AppModel(seed: seed, stateFileURL: url, connectionOverride: connection)
        let client = makeDisconnectedClient()
        connection.installConnectionPiecesForTesting(oldClient: client, hostID: current.id)
        connection.sessions = try ["one", "two", "gone"].map {
            try summary($0, fields: ["projectId": .string("project"), "status": .string("running")])
        }
        let initial = try XCTUnwrap(model.projectSessions()["project"])
        XCTAssertEqual(initial.all.map(\.id), ["one", "two"])
        XCTAssertEqual(initial.visible.map(\.id), ["one"])
        XCTAssertEqual(initial.runningCount, 1)

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.lock(); value += 1; lock.unlock() }
            var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        }
        let notifications = Counter()
        withObservationTracking {
            _ = connection.state
            _ = connection.hasLoadedCatalog
            _ = connection.info
            _ = connection.lastError
            _ = connection.projects
        } onChange: {
            notifications.increment()
        }
        var catalogChanges = 0
        let merge = connection.onCatalogChange
        connection.onCatalogChange = {
            catalogChanges += 1
            merge?()
        }
        await connection.apply(activity("one", status: "queued"), client: client,
                               generation: connection.currentConnectionGeneration)
        XCTAssertEqual(notifications.count, 0)
        XCTAssertEqual(catalogChanges, 0)
        XCTAssertEqual(model.projectSessions()["project"]?.pendingCount, 1)
        XCTAssertEqual(model.sessionBinding(hostID: current.id, sessionID: "one")?.titleOverride, "Local")

        model.rememberProject("first")
        model.rememberProject("project")
        model.selectCachedSession(hostID: current.id, sessionID: "one")
        model.toggleProjectGroup(hostID: current.id, projectID: "project")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertTrue(model.automaticStatePersistencePending)
        let write = try XCTUnwrap(model.automaticStatePersistenceTask)
        await write.value
        XCTAssertEqual(model.persistenceGeneration, 1)
        XCTAssertNil(model.automaticStatePersistenceTask)
        let state = StateFile.load(from: url).state
        XCTAssertEqual(state.lastSessionByHost[current.id.uuidString], "one")
        XCTAssertEqual(state.lastProjectByHost[current.id.uuidString], "project")
        XCTAssertEqual(state.collapsedProjectGroups, ["\(current.id.uuidString):project"])
        XCTAssertEqual(state.sessionBindings, seed.sessionBindings)

        model.rememberProjectBrowserPath(hostID: current.id, path: "/work")
        let saved = await model.flushPersistentState()
        XCTAssertTrue(saved)
        XCTAssertEqual(StateFile.load(from: url).state.projectBrowserPaths[current.id.uuidString], "/work")
    }

    private func checkHostActivityUpdatesUnattachedRowsAndDoesNotResurrectDeletedSessions() async throws {
        let connection = makeConnection()
        let client = makeDisconnectedClient()
        connection.installConnectionPiecesForTesting(oldClient: client, hostID: UUID())
        let generation = connection.currentConnectionGeneration
        let first = try summary("first", fields: ["status": .string("idle")])
        let second = try summary("second", fields: ["status": .string("idle")])
        connection.sessions = [first, second]
        connection.catalogLoadStage = .sessions

        await connection.apply(activity("second", status: "waiting_approval", turnID: "turn"), client: client, generation: generation)
        XCTAssertEqual(connection.sessionListStatus(connection.sessions[0]), .idle)
        XCTAssertEqual(connection.sessionListStatus(connection.sessions[1]), .pending)
        XCTAssertNil(connection.session.attachedSessionId)
        XCTAssertNil(connection.hostCatalogRefreshTask)
        XCTAssertEqual(connection.sessionsMergingActivity([first, second])[1].activeTurnId, "turn")
        XCTAssertEqual(connection.sessionsMergingActivity([first]), [first], "An event must not recreate a deleted row")

        await connection.apply(activity("second", status: "idle"), client: client, generation: generation)
        XCTAssertNil(connection.sessions[1].activeTurnId)
        XCTAssertEqual(connection.sessionListStatus(connection.sessions[1]), .idle)
        await connection.apply(activity("second", status: "running", turnID: "stale"), client: client, generation: generation - 1)
        XCTAssertEqual(connection.sessionListStatus(connection.sessions[1]), .idle)

        let legacy = try summary("legacy", fields: ["activeTurnId": .string("turn")])
        XCTAssertEqual(connection.sessionListStatus(legacy), .running)
        connection.state = .offline(reason: nil)
        XCTAssertEqual(connection.sessionListStatus(legacy), .offline)
    }

    private func checkDefaultsPersistPerHostAndAutomaticRequiresAnAllowedPolicy() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("state.json")
        let hostA = host("A", current: true), hostB = host("B", current: false)
        let providerA = provider(hostA.id, defaultModelID: nil), providerB = provider(hostB.id, defaultModelID: "model")
        let connection = makeConnection()
        let model = AppModel(seed: PersistedState(hosts: [hostA, hostB], modelProviders: [providerA, providerB]),
                             stateFileURL: url, connectionOverride: connection)
        connection.state = .online
        XCTAssertEqual(model.newSessionPermissionMode, .ask)
        XCTAssertFalse(model.setDefaultSessionPermission(.auto, hostID: hostA.id))
        var info = RACPServerInfo(protocolVersion: "2.0.0", serverName: "test", serverVersion: "test",
                                  hostId: "fixture", connectionId: "test", roles: ["owner"])
        info.allowedPermissionModes = [.ask, .auto]
        connection.info = info
        XCTAssertTrue(model.setDefaultSessionPermission(.auto, hostID: hostA.id))
        XCTAssertEqual(model.newSessionPermissionMode, .auto)
        XCTAssertFalse(model.setDefaultSessionPermission(.auto, hostID: hostB.id))
        XCTAssertTrue(model.setDefaultSessionModel(providerID: "provider", modelID: "model", hostID: hostA.id))
        XCTAssertFalse(model.setDefaultSessionModel(providerID: "provider", modelID: "missing", hostID: hostA.id))
        XCTAssertEqual(model.defaultModelSelectionForNewSession?.modelId, "model")

        let persisted = StateFile.load(from: url).state
        XCTAssertEqual(persisted.hosts.first(where: { $0.id == hostA.id })?.defaultSessionPermission, .auto)
        XCTAssertNil(persisted.hosts.first(where: { $0.id == hostB.id })?.defaultSessionPermission)
        XCTAssertEqual(persisted.modelProviders.first(where: { $0.hostID == hostA.id })?.defaultModelId, "model")
        XCTAssertEqual(persisted.modelProviders.first(where: { $0.hostID == hostB.id }), providerB)
        info.applyCeilingToPairedDevices = true
        info.remoteMaxPermissionMode = "ask"
        connection.info = info
        XCTAssertEqual(model.newSessionPermissionMode, .ask)
        XCTAssertEqual(model.currentHost?.defaultSessionPermission, .auto, "A temporary policy restriction must not erase the preference")
    }

    private func activity(_ id: String, status: String, turnID: String? = nil) -> RACPClientUpdate {
        .hostChanged(RACPHostChange(reason: .sessionActivityChanged, kind: "session.activity.changed", sessionId: id,
            revision: nil, cursor: nil, payload: .object(["payload": .object([
                "status": .string(status), "activeTurnId": turnID.map(JSONValue.string) ?? .null,
            ])])))
    }

    private func summary(_ id: String, fields: [String: JSONValue]) throws -> RACPSessionSummary {
        var body = fields
        body["id"] = .string(id)
        return try RACPSessionSummary.decoded(from: .object(body))
    }

    private func makeConnection() -> ConnectionModel {
        ConnectionModel(cacheStoreOverride: SessionCacheStore(offlineCacheLimit: 200, inMemory: OfflineSessionCacheSnapshot()))
    }

    private func host(_ name: String, current: Bool) -> HostRecord {
        HostRecord(id: UUID(), name: name, host: "fixture.invalid", port: 22, username: "fixture",
                   authKind: .privateKey, createdAt: Date(), isCurrent: current)
    }

    private func provider(_ hostID: UUID, defaultModelID: String?) -> StoredModelProvider {
        StoredModelProvider(providerId: "provider", hostID: hostID, name: "Fixture", baseURL: "https://fixture.invalid",
                            apiStyle: "chat_completions", models: [StoredModelBinding(spec: ProviderModelSpec(
                                id: "model", contextWindow: 4096, maxTokens: 1024, thinkingLevels: []
                            ))], defaultModelId: defaultModelID, importedAt: Date(timeIntervalSince1970: 0))
    }
}
