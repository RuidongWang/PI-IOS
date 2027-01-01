import Combine
import Foundation
import PIHistoryTestSupport
import XCTest
import PIiOSCore
import PIiOSNet

@testable import PI_IOS

@MainActor
final class ConnectionLifecycleTests: XCTestCase {
    func testWorkspaceInvalidationSeparatesCatalogModelAndBoardRefreshes() async {
        let connection = ConnectionModel()
        let client = makeDisconnectedClient()
        connection.installConnectionPiecesForTesting(oldClient: client, hostID: UUID())
        let generation = connection.currentConnectionGeneration
        var requests: [WorkspaceRefreshEvent] = []
        let subscription = connection.workspaceChanges.sink { requests.append($0) }
        var streamEvents: [WorkspaceStreamEvent] = []
        let streamSub = connection.workspaceStreamEvents.sink { streamEvents.append($0) }
        defer {
            subscription.cancel()
            streamSub.cancel()
            connection.cancelHostCatalogRefresh()
        }
        func change(_ entities: [String], projectId: String? = nil, reason: RACPHostChangeReason = .catalogChanged) -> RACPClientUpdate {
            var body: [String: JSONValue] = ["entities": .array(entities.map(JSONValue.string))]
            if let projectId { body["projectId"] = .string(projectId) }
            return .hostChanged(.init(reason: reason, kind: "host.changed", sessionId: nil, revision: nil, cursor: nil,
                                      payload: .object(["payload": .object(body)])))
        }
        await connection.apply(change(["workspace"], projectId: "proj-a"), client: client, generation: generation)
        XCTAssertEqual(connection.providerCatalogGeneration, 0)
        connection.session.modelAvailabilityCheck = (Date(), "old", 1, 1)
        await connection.apply(change(["providers"]), client: client, generation: generation)
        XCTAssertEqual(connection.providerCatalogGeneration, 1)
        XCTAssertNil(connection.session.modelAvailabilityCheck)
        await connection.apply(change(["workspace", "providers"], projectId: "proj-a"), client: client, generation: generation)
        XCTAssertEqual(requests, [
            WorkspaceRefreshEvent(scope: .board, projectID: "proj-a"),
            WorkspaceRefreshEvent(scope: .boardAndModels, projectID: nil),
            WorkspaceRefreshEvent(scope: .boardAndModels, projectID: nil),
        ])
        XCTAssertFalse(connection.hostCatalogRefreshPending)
        await connection.apply(change(["projects"]), client: client, generation: generation)
        XCTAssertTrue(connection.hostCatalogRefreshPending)
        connection.cancelHostCatalogRefresh()
        await connection.apply(change([], reason: .resyncRequired), client: client, generation: generation)
        XCTAssertTrue(connection.hostCatalogRefreshPending)
        XCTAssertEqual(requests.count, 4)
        XCTAssertEqual(requests.last, WorkspaceRefreshEvent(scope: .boardAndModels, projectID: nil))
        await connection.apply(change(["workspace"]), client: client, generation: generation - 1)
        XCTAssertEqual(requests.count, 4)

        let delta = WorkspaceStreamEvent.actorDelta(.init(
            projectId: "proj-a", runId: "run-1", topicId: "topic-1", stepId: "step-1", botId: "bot-1", delta: "hi"
        ))
        await connection.apply(.workspaceEvent(delta), client: client, generation: generation)
        XCTAssertEqual(streamEvents, [delta])
        XCTAssertEqual(requests.count, 4, "workspace stream events must not trigger board refresh requests")
    }

    func testOnlyCurrentValidationMayCommitOrRestoreRouteTrust() async {
        await checkLatePortFailureCannotDisconnectReplacementHost()
        await checkForegroundCatalogReusesFreshRestoreSnapshotAndRejectsStaleGenerations()
        checkLocalBacklogKeepsReconnectHintWithoutDisplayingRemoteText()
        await assertAsyncNoThrow(checkDisconnectInvalidatesActiveAndCandidateBeforeDelayedFlush)
        await checkCandidateFailureDoesNotForceDroppedOldClientOnline()
        await assertAsyncNoThrow(checkCancellationAfterCandidatePointerExchangeCannotRestoreOnline)
        await checkOldSSHFailureBeforePromotionBlocksCandidate()
        await assertAsyncNoThrow(checkPromotingDirectReplacesPendingSSHCatalogRefresh)
        await assertAsyncNoThrow(checkRetryBootstrapDirectDoesNotRunInstallOrPair)
        await assertAsyncNoThrow(checkDirectPinIsCommittedOnlyAfterValidationAndFailurePreservesOldPin)
        await assertAsyncNoThrow(checkDiscardedDirectRetryCannotOverwriteTheSavedPin)
        await assertAsyncNoThrow(checkDirectEndpointChangeRequiresReconnectAndSSHOnlyClearsTrustBeforeClose)
        await checkLeavingPendingDirectClearsOnlyMatchingTrustWithoutConfirmingSSHOnly()
    }

    private func checkLatePortFailureCannotDisconnectReplacementHost() async {
        let model = ConnectionModel()
        let first = UUID(), second = UUID()
        model.cacheHostID = first
        let stale = await model.portForConnection(hostID: first, intent: model.connectionIntentGeneration) {
            model.connectionIntentGeneration += 1
            model.cacheHostID = second
            model.state = .online
            return nil
        }
        XCTAssertNil(stale)
        XCTAssertTrue(model.state.isOnline)
        _ = await model.portForConnection(hostID: second, intent: model.connectionIntentGeneration) { nil }
        XCTAssertFalse(model.state.isOnline)
    }

    private func checkLocalBacklogKeepsReconnectHintWithoutDisplayingRemoteText() {
        let local = ConnectionModel.sanitizedForDisplay(.updateBacklog)
        XCTAssertFalse(local.isOnline)
        XCTAssertEqual(local.detail, "更新积压，请重新连接以同步会话。")
        let remote = ConnectionModel.sanitizedForDisplay(.offline(reason: "private upstream detail"))
        XCTAssertNotEqual(remote.detail, "private upstream detail")
        XCTAssertNotEqual(remote.detail, local.detail)
    }

    private func checkForegroundCatalogReusesFreshRestoreSnapshotAndRejectsStaleGenerations() async {
        let model = ConnectionModel()
        let host = makeHost()
        let client = makeDisconnectedClient()
        model.installConnectionPiecesForTesting(oldClient: client, hostID: host.id)
        let generation = model.currentConnectionGeneration
        let resumeStartedAt = ContinuousClock.now

        await model.apply(.state(.handshaking), client: client, generation: generation)
        await model.apply(.hostSnapshot(projects: [], sessions: []), client: client, generation: generation)
        await model.apply(.state(.online), client: client, generation: generation)
        XCTAssertNil(model.catalogRefreshTask)
        let reusedSnapshot = await model.refreshRemote(timeout: 0.1, freshSince: resumeStartedAt)
        XCTAssertTrue(reusedSnapshot)

        let laterResume = ContinuousClock.now
        let staleSnapshot = await model.refreshRemote(timeout: 0.1, freshSince: laterResume)
        XCTAssertFalse(staleSnapshot)
        XCTAssertTrue(model.hasLoadedCatalog)

        model.connectionGeneration += 1
        await model.apply(.hostSnapshot(projects: [], sessions: []), client: client, generation: generation)
        XCTAssertFalse(model.hasCurrentCatalog(since: resumeStartedAt))
    }

    private func checkDisconnectInvalidatesActiveAndCandidateBeforeDelayedFlush() async throws {
        let model = ConnectionModel()
        let host = makeHost()
        let oldClient = makeDisconnectedClient()
        let candidate = makeDisconnectedClient()
        model.installConnectionPiecesForTesting(
            oldClient: oldClient,
            candidate: candidate,
            hostID: host.id
        )
        model.disconnectFlushDelayForTesting = 0.2
        let generation = model.connectionGenerationForTesting

        let disconnect = Task { await model.disconnect() }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(model.activeClient)
        XCTAssertNil(model.candidateClientForTesting)
        XCTAssertEqual(model.connectionGenerationForTesting, generation + 1)
        XCTAssertFalse(model.state.isOnline)
        XCTAssertEqual(model.connectionStatus.phase, .offline)
        await disconnect.value
    }

    private func checkCandidateFailureDoesNotForceDroppedOldClientOnline() async {
        let model = ConnectionModel()
        let host = makeHost()
        let oldClient = makeDisconnectedClient()
        let candidate = makeDisconnectedClient()
        model.installConnectionPiecesForTesting(
            oldClient: oldClient,
            candidate: candidate,
            hostID: host.id
        )
        // The real old client is already offline, while the stale UI says online.
        let stream = AsyncStream<RACPClientUpdate> { continuation in
            continuation.yield(.state(.online))
            continuation.finish()
        }
        await model.runDirectCandidateForTesting(candidate: candidate, stream: stream, record: host)
        XCTAssertFalse(model.state.isOnline)
        XCTAssertEqual(model.connectionStatus.phase, .offline)
        await oldClient.stop()
        await candidate.stop()
    }

    private func checkCancellationAfterCandidatePointerExchangeCannotRestoreOnline() async throws {
        let model = ConnectionModel()
        let host = makeHost()
        let oldClient = makeDisconnectedClient()
        let candidate = makeDisconnectedClient()
        await oldClient.setOnlineForTesting()
        await candidate.setOnlineForTesting(route: .direct)
        model.installConnectionPiecesForTesting(oldClient: oldClient, candidate: candidate, hostID: host.id)
        model.skipCandidateRestoreForTesting = true
        model.candidatePostPromotionDelayForTesting = 0.2
        let task = Task {
            await model.runDirectCandidateForTesting(
                candidate: candidate,
                stream: onlineStream(),
                record: host
            )
        }
        try await Task.sleep(for: .milliseconds(50))
        await model.disconnect()
        await task.value
        XCTAssertNil(model.activeClient)
        XCTAssertFalse(model.state.isOnline)
        XCTAssertEqual(model.connectionStatus.phase, .offline)
    }

    private func checkOldSSHFailureBeforePromotionBlocksCandidate() async {
        let model = ConnectionModel()
        let host = makeHost()
        let oldClient = makeDisconnectedClient()
        let candidate = makeDisconnectedClient()
        await oldClient.setOnlineForTesting()
        await candidate.setOnlineForTesting(route: .direct)
        model.installConnectionPiecesForTesting(oldClient: oldClient, candidate: candidate, hostID: host.id)
        model.skipCandidateRestoreForTesting = true
        model.beforeOldStatusCheckForTesting = {
            await oldClient.setOfflineForTesting()
        }
        await model.runDirectCandidateForTesting(
            candidate: candidate,
            stream: onlineStream(),
            record: host
        )
        XCTAssertFalse(model.state.isOnline)
        await oldClient.stop()
        await candidate.stop()
    }

    private func checkPromotingDirectReplacesPendingSSHCatalogRefresh() async throws {
        let model = ConnectionModel()
        let host = makeHost()
        let ssh = makeDisconnectedClient()
        let candidate = makeDisconnectedClient()
        await ssh.setOnlineForTesting()
        await candidate.setOnlineForTesting(route: .direct)
        model.installConnectionPiecesForTesting(oldClient: ssh, candidate: candidate, hostID: host.id)
        model.skipCandidateRestoreForTesting = true

        var oldRefresh: Task<Void, Never>?
        model.onDirectVerified = { [weak model] _, _, _ in
            guard let model else { return false }
            model.scheduleHostCatalogRefresh(client: ssh, generation: model.currentConnectionGeneration)
            oldRefresh = model.hostCatalogRefreshTask
            return true
        }

        await model.runDirectCandidateForTesting(candidate: candidate, stream: onlineStream(), record: host)
        XCTAssertTrue(model.activeClient === candidate)
        let previousTask = try XCTUnwrap(oldRefresh)
        XCTAssertTrue(previousTask.isCancelled)
        let directRefresh = try XCTUnwrap(model.hostCatalogRefreshTask)
        await directRefresh.value
        // The test client has no socket, so the attempted refresh reports an error and drains its queue.
        XCTAssertNotNil(model.catalogError)
        XCTAssertNil(model.hostCatalogRefreshTask)
        XCTAssertFalse(model.hostCatalogRefreshPending)
        await model.disconnect()
    }

    func testChangingDirectPinDuringRetryKeepsSSH() async throws {
        let host = makeHost()
        let model = ConnectionModel()
        let ssh = makeDisconnectedClient()
        let candidate = makeDisconnectedClient()
        let pin = DirectTLSTrustPin(
            hostId: "host_1",
            certificateSHA256: String(repeating: "a", count: 64),
            authorizedAt: Date()
        )
        defer { KeychainStore.deleteDirectTLSTrustPin(hostID: host.id) }
        guard KeychainStore.saveDirectTLSTrustPin(pin, hostID: host.id) else {
            throw XCTSkip("模拟器 Keychain 不可写")
        }
        await ssh.setOnlineForTesting()
        await candidate.setOnlineForTesting(route: .direct)
        model.installConnectionPiecesForTesting(oldClient: ssh, candidate: candidate, hostID: host.id)
        model.skipCandidateRestoreForTesting = true
        model.beforeOldStatusCheckForTesting = {
            XCTAssertTrue(KeychainStore.deleteDirectTLSTrustPin(hostID: host.id))
        }
        model.onDirectVerified = { _, _, _ in
            XCTFail("已失效的直连证书不得启用直连")
            return true
        }

        await model.runDirectCandidateForTesting(candidate: candidate, stream: onlineStream(), record: host)
        XCTAssertTrue(model.activeClient === ssh)
        XCTAssertEqual(model.connectionStatus.phase, .online(.ssh))
        XCTAssertNil(model.candidateClientForTesting)
        await model.disconnect()
    }

    func testSSHOnlySelectionDuringBootstrapVerificationKeepsOldDirectPin() async throws {
        let host = makeHost()
        let model = ConnectionModel()
        let original = DirectTLSTrustPin(
            hostId: "host_1",
            certificateSHA256: String(repeating: "a", count: 64),
            authorizedAt: Date()
        )
        defer {
            KeychainStore.deleteDirectTLSTrustPin(hostID: host.id)
            KeychainStore.deleteDeviceToken(hostID: host.id, legacyAccount: "", deleteLegacy: false)
        }
        guard KeychainStore.saveDirectTLSTrustPin(original, hostID: host.id),
              KeychainStore.savePairing(deviceId: "device_1", deviceToken: "pdt" + "2.lifecycle-test", hostID: host.id) else {
            throw XCTSkip("模拟器 Keychain 不可写")
        }
        model.bootstrapDirectValidationHandlerForTesting = {
            model.directPreferenceRevisions[host.id, default: 0] += 1
            return (true, nil)
        }
        let result = await model.attemptBootstrapDirectForTesting(
            record: host,
            endpoint: try XCTUnwrap(host.directEndpoint),
            trust: try makeTrust(hostId: "host_1", pin: String(repeating: "b", count: 64)),
            expectedHostId: "host_1"
        )
        XCTAssertFalse(result.verified)
        XCTAssertEqual(KeychainStore.loadDirectTLSTrustPin(hostID: host.id), original)
    }

    private func checkRetryBootstrapDirectDoesNotRunInstallOrPair() async throws {
        let model = ConnectionModel()
        let host = makeHost()
        let outcome = makeInstallOutcome(host: host)
        let trust = try makeTrust(hostId: "host_1", pin: String(repeating: "a", count: 64))
        model.installBootstrapRetryOutcomeForTesting(
            hostID: host.id,
            outcome: outcome,
            trust: trust
        )
        var calls = 0
        model.retryBootstrapDirectHandlerForTesting = { record, candidateTrust, expectedHostId in
            calls += 1
            XCTAssertEqual(record.id, host.id)
            XCTAssertEqual(candidateTrust, trust)
            XCTAssertEqual(expectedHostId, "host_1")
            return (true, nil)
        }
        var events: [String] = []
        model.clearDirectTrustExecutorForTesting = { attemptId in
            events.append("clear:\(attemptId)")
        }
        model.transportCloseExecutorForTesting = {
            events.append("close")
        }
        let result = await model.retryBootstrapDirect(record: host, attemptId: outcome.attemptId)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(model.installAdaptorCallCountForTesting, 0)
        XCTAssertEqual(result?.directVerified, true)
        XCTAssertEqual(events, ["clear:\(outcome.attemptId)", "close"])
    }

    private func checkDirectPinIsCommittedOnlyAfterValidationAndFailurePreservesOldPin() async throws {
        let model = ConnectionModel()
        let host = makeHost()
        defer {
            KeychainStore.deleteDirectTLSTrustPin(hostID: host.id)
            KeychainStore.deleteDeviceToken(hostID: host.id, legacyAccount: "", deleteLegacy: false)
        }
        XCTAssertTrue(KeychainStore.savePairing(deviceId: "device_1", deviceToken: "pdt" + "2.lifecycle-test", hostID: host.id))
        let oldPin = DirectTLSTrustPin(
            hostId: "host_1",
            certificateSHA256: String(repeating: "a", count: 64),
            authorizedAt: Date(timeIntervalSince1970: 1)
        )
        XCTAssertTrue(KeychainStore.saveDirectTLSTrustPin(oldPin, hostID: host.id))
        let newTrust = try makeTrust(hostId: "host_1", pin: String(repeating: "b", count: 64))

        model.bootstrapDirectValidationHandlerForTesting = { (false, "tlsTrust") }
        _ = await model.attemptBootstrapDirectForTesting(
            record: host,
            endpoint: host.directEndpoint ?? "",
            trust: newTrust,
            expectedHostId: "host_1"
        )
        XCTAssertEqual(KeychainStore.loadDirectTLSTrustPin(hostID: host.id), oldPin)

        model.bootstrapDirectValidationHandlerForTesting = { (true, nil) }
        _ = await model.attemptBootstrapDirectForTesting(
            record: host,
            endpoint: host.directEndpoint ?? "",
            trust: newTrust,
            expectedHostId: "host_1"
        )
        XCTAssertEqual(
            KeychainStore.loadDirectTLSTrustPin(hostID: host.id)?.certificateSHA256,
            String(repeating: "b", count: 64)
        )
    }

    private func checkDirectEndpointChangeRequiresReconnectAndSSHOnlyClearsTrustBeforeClose() async throws {
        let record = makeHost()
        var changed = HostDraft(record: record)
        changed.directEndpoint = "wss://changed.example:9443/v1/racp/ws"
        XCTAssertTrue(HostValidator.directConfigurationChanged(record, changed))
        let unchanged = HostDraft(record: record)
        XCTAssertFalse(HostValidator.directConfigurationChanged(record, unchanged))

        let model = ConnectionModel()
        let outcome = makeInstallOutcome(host: record)
        model.installBootstrapRetryOutcomeForTesting(hostID: record.id, outcome: outcome, trust: nil)
        var events: [String] = []
        model.clearDirectTrustExecutorForTesting = { attemptId in
            events.append("clear:\(attemptId)")
        }
        model.transportCloseExecutorForTesting = {
            events.append("close")
        }
        await model.completeInstallSSHOnly(hostID: record.id, attemptId: outcome.attemptId)
        XCTAssertEqual(events, ["clear:\(outcome.attemptId)", "close"])
    }

    private func checkLeavingPendingDirectClearsOnlyMatchingTrustWithoutConfirmingSSHOnly() async {
        let record = makeHost()
        let model = ConnectionModel()
        let outcome = makeInstallOutcome(host: record)
        model.installBootstrapRetryOutcomeForTesting(hostID: record.id, outcome: outcome, trust: nil)
        var events: [String] = []
        model.clearDirectTrustExecutorForTesting = { events.append("clear:\($0)") }
        model.transportCloseExecutorForTesting = { events.append("close") }

        let stale = await model.discardBootstrapDirect(hostID: record.id, attemptId: "older-attempt")
        XCTAssertFalse(stale)
        XCTAssertTrue(events.isEmpty)
        let discarded = await model.discardBootstrapDirect(hostID: record.id, attemptId: outcome.attemptId)
        XCTAssertTrue(discarded)
        XCTAssertEqual(events, ["clear:\(outcome.attemptId)", "close"])
        XCTAssertEqual(model.installOutcome(hostID: record.id, attemptId: outcome.attemptId)?.requiresSSHOnlyConfirmation, true)
    }

    private func checkDiscardedDirectRetryCannotOverwriteTheSavedPin() async throws {
        let record = makeHost()
        let model = ConnectionModel()
        let outcome = makeInstallOutcome(host: record)
        let pin = DirectTLSTrustPin(hostId: "host_1", certificateSHA256: String(repeating: "a", count: 64), authorizedAt: Date())
        let trust = try makeTrust(hostId: "host_1", pin: String(repeating: "b", count: 64))
        defer {
            KeychainStore.deleteDirectTLSTrustPin(hostID: record.id)
            KeychainStore.deleteDeviceToken(hostID: record.id, legacyAccount: "", deleteLegacy: false)
        }
        XCTAssertTrue(KeychainStore.saveDirectTLSTrustPin(pin, hostID: record.id))
        XCTAssertTrue(KeychainStore.savePairing(deviceId: "device_1", deviceToken: "pdt" + "2.lifecycle-test", hostID: record.id))
        model.installBootstrapRetryOutcomeForTesting(hostID: record.id, outcome: outcome, trust: trust)
        model.bootstrapDirectValidationHandlerForTesting = {
            await model.discardBootstrapDirect(hostID: record.id, attemptId: outcome.attemptId)
            return (true, nil)
        }

        let result = await model.retryBootstrapDirect(record: record, attemptId: outcome.attemptId)
        XCTAssertNil(result)
        XCTAssertEqual(KeychainStore.loadDirectTLSTrustPin(hostID: record.id), pin)
    }

    private func onlineStream() -> AsyncStream<RACPClientUpdate> {
        AsyncStream { continuation in
            continuation.yield(.state(.online))
            continuation.finish()
        }
    }

    private func makeTrust(hostId: String, pin: String) throws -> BootstrapDirectTrust {
        let json = "{\"schemaVersion\":1,\"attemptId\":\"attempt_1\",\"hostId\":\"\(hostId)\",\"certificateSha256\":\"\(pin)\",\"notBefore\":\"2026-01-01T00:00:00Z\",\"notAfter\":\"2099-01-01T00:00:00Z\"}"
        return try BootstrapDirectTrust.parse(data: Data(json.utf8), expectedAttemptId: "attempt_1")
    }

    private func makeInstallOutcome(host: HostRecord) -> AdaptorInstallRunOutcome {
        let state = BootstrapStateFile(
            attemptId: "attempt_1",
            step: .done,
            status: .ok,
            host: BootstrapHostInfo(platform: "linux", arch: "arm64"),
            artifact: nil,
            service: nil,
            error: nil,
            updatedAt: "2026-01-01T00:00:00Z"
        )
        return AdaptorInstallRunOutcome(
            result: .failed(BootstrapRunFailure(state: state, code: .unitFailed)),
            releaseVersion: "1",
            attemptId: "attempt_1",
            releaseSource: nil,
            adaptorHostId: "host_1",
            directEndpoint: host.directEndpoint,
            directVerified: false,
            directError: "tlsTrust",
            requiresSSHOnlyConfirmation: true
        )
    }

    private func makeHost() -> HostRecord {
        HostRecord(
            id: UUID(),
            name: "Lifecycle",
            host: "localhost",
            port: 22,
            username: "pi",
            authKind: .password,
            createdAt: Date(),
            isCurrent: true,
            pairedAt: Date(),
            hostPort: 1,
            directEndpoint: "wss://localhost:9443/v1/racp/ws",
            adaptorHostId: "host_1"
        )
    }
}
