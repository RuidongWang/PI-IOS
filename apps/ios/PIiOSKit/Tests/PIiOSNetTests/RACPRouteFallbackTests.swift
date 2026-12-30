import Foundation
import PIiOSCore
import PIHistoryTestSupport
import XCTest

@testable import PIiOSNet

final class RACPRouteFallbackTests: XCTestCase {
    func testBotsUsageRequiresCapabilityAndRejectsUnlabelledSessionPages() async throws {
        for supportsBots in [false, true] {
            let socket = ScriptedSocket()
            socket.duplicateTask = false
            socket.botsTokenUsage = supportsBots
            let client = makeClient(factory: ScriptedFactory(results: [.success(RACPConnection(socket: socket, route: .direct))]))
            await client.start()
            do {
                _ = try await waitForStatus(client) { $0.phase == .online(.direct) }
                do {
                    // The scripted host returns the ordinary session ledger even for a Bots request.
                    _ = try await client.tokenUsage(after: nil, source: .bots)
                    XCTFail("Session samples must never be attributed to Bots")
                } catch RACPClientError.server(.capabilityUnavailable, _) {
                    XCTAssertFalse(supportsBots)
                } catch RACPClientError.protocolMismatch {
                    XCTAssertTrue(supportsBots)
                }
                XCTAssertEqual(socket.methods.filter { $0 == "usage/tokens" }.count, supportsBots ? 1 : 0)
                let sessions = try await client.tokenUsage(after: nil)
                XCTAssertEqual(sessions.entries.first?.tokens?.total, 25)
                XCTAssertNil(sessions.entries.first?.source)
            } catch {
                await client.stop()
                throw error
            }
            await client.stop()
        }
    }

    func testRepairHistoryRejectsWrongTaskAndLegacyHostsNeverReceiveUnlimitedFlag() async throws {
        let socket = ScriptedSocket()
        socket.workspaceHistory = true
        let client = makeClient(factory: ScriptedFactory(results: [.success(RACPConnection(socket: socket, route: .direct))]))
        await client.start()
        do {
            _ = try await waitForStatus(client) { $0.phase == .online(.direct) }
            let legacy = try await client.workspace(projectID: "project")
            XCTAssertNil(legacy.supportsUnlimitedRepairs)
            var change = WorkspaceCommand(.edit, id: "run")
            change.setBudget(.init(unlimitedRepairs: true))
            do {
                _ = try await client.applyWorkspace(change, to: legacy)
                XCTFail("An old host must not receive the new budget flag")
            } catch RACPClientError.server(.capabilityUnavailable, _) {}
            XCTAssertFalse(socket.methods.contains("workspace/apply"))
            let page = try await client.earlierWorkspaceSteps(projectID: "project", runID: "run", before: 1)
            XCTAssertEqual(page.map(\.id), ["first"])
            do {
                _ = try await client.earlierWorkspaceSteps(projectID: "project", runID: "other", before: 1)
                XCTFail("Another task's evidence must not be displayed")
            } catch RACPClientError.malformedFrame {}
        } catch {
            await client.stop()
            throw error
        }
        await client.stop()
    }

    func testExpiredPageRestartsOnceWithoutMixingSnapshots() async throws {
        let socket = ScriptedSocket()
        socket.incompleteCatalog = false
        socket.duplicateTask = false
        socket.expiredPages = ["session/list": 1, "turn/list": 2]
        let client = makeClient(factory: ScriptedFactory(results: [.success(RACPConnection(socket: socket, route: .direct))]))
        await client.start()
        do {
            _ = try await waitForStatus(client) { $0.phase == .online(.direct) }
            let sessions = try await client.listSessions()
            XCTAssertEqual(sessions.map(\.id), ["one", "two"])
            XCTAssertEqual(socket.methods.filter { $0 == "session/list" }.count, 4)
            do {
                _ = try await client.taskHistory()
                XCTFail("A second expiration must be surfaced to the caller")
            } catch RACPClientError.server(.cursorExpired, _) {}
            XCTAssertEqual(socket.methods.filter { $0 == "turn/list" }.count, 4)
            socket.expiredPages = ["turn/list": 1]
            let tasks = try await client.taskHistory()
            XCTAssertEqual(tasks.turns.map(\.id), ["first", "second"])
            XCTAssertEqual(tasks.retention, 1000)
            XCTAssertEqual(socket.methods.filter { $0 == "turn/list" }.count, 8)
            XCTAssertFalse(socket.methods.contains("turn/start"))
        } catch {
            await client.stop()
            throw error
        }
        await client.stop()
    }

    func testPagedCatalogOnlyReturnsCompleteDistinctSessions() async {
        for duplicate in [false, true] {
            let sessions = ScriptedSocket()
            sessions.incompleteCatalog = duplicate
            await checkPages(on: sessions, duplicate: duplicate, method: "session/list") { client in
                let page = try await client.listSessions()
                XCTAssertEqual(page.map(\.id), ["one", "two"])
            }

            let tasks = ScriptedSocket()
            tasks.duplicateTask = duplicate
            await checkPages(on: tasks, duplicate: duplicate, method: "turn/list") { client in
                let page = try await client.taskHistory()
                XCTAssertEqual(page.turns.map(\.id), ["first", "second"])
            }
        }
    }

    private func checkPages(
        on socket: ScriptedSocket, duplicate: Bool, method: String, fetch: (RACPClient) async throws -> Void
    ) async {
        let factory = ScriptedFactory(results: [.success(RACPConnection(socket: socket, route: .direct))])
        let client = makeClient(factory: factory)
        let label = "\(method), duplicate=\(duplicate)"
        await client.start()
        do {
            _ = try await waitForStatus(client) { $0.phase == .online(.direct) }
            do {
                try await fetch(client)
                XCTAssertFalse(duplicate, label)
            } catch RACPClientError.protocolMismatch {
                XCTAssertTrue(duplicate, label)
            }
            XCTAssertEqual(socket.methods.filter { $0 == method }.count, 2, label)
            if method == "turn/list" {
                do {
                    let usage = try await client.tokenUsage(after: nil)
                    XCTAssertFalse(duplicate)
                    XCTAssertEqual(usage.entries.first?.tokens?.total, 25)
                    let more = try await client.tokenUsage(after: usage.cursor)
                    XCTAssertEqual(more.cursor, usage.cursor)
                    XCTAssertTrue(more.entries.isEmpty && !more.hasMore)
                } catch RACPClientError.protocolMismatch {
                    XCTAssertTrue(duplicate)
                }
                let receipt = try await client.lookupSubmission(sessionID: "one", key: "original")
                XCTAssertNil(receipt, label)
                XCTAssertFalse(socket.methods.contains("turn/start"), label)
            }
        } catch {
            XCTFail("\(label): \(error)")
        }
        await client.stop()
    }

    func testRoutePromotionRestoresTheSessionAndProtectsBusinessRequests() async {
        await assertAsyncNoThrow(checkSessionCreateSendsTheSameOperationKeyOnRetry)
        await assertAsyncNoThrow(checkReadHistoryTextReassemblesUTF8AcrossChunks)
        await assertAsyncNoThrow(checkProviderDiscoveryErrorPreservesUpstreamHTTPStatus)
        await assertAsyncNoThrow(checkBootstrapDeviceIdentityUsesAuthenticatedPingHostID)
        XCTAssertNoThrow(try checkInitializeResultDecodesPiVersionFromAdaptor())
        await assertAsyncNoThrow(checkPromotionFenceBlocksBusinessWriteButKeepsReadOnlyPing)
        await assertAsyncNoThrow(checkRecoveryContextAppliesSnapshotAndFinalReplayUsesC1Cursor)
        await assertAsyncNoThrow(checkIncompleteHostReplayLoadsDirectorySnapshotBeforeOnline)
        await assertAsyncNoThrow(checkDirectSuccessRestoresBeforeOnlineAndNeverCallsSSHFactory)
    }

    private func checkSessionCreateSendsTheSameOperationKeyOnRetry() async throws {
        let socket = ScriptedSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: nil)
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }

        let draft = RACPSessionCreateParams(projectId: "project-1", providerId: "provider-1")
        let first = try await client.createSession(draft, idempotencyKey: "create-attempt")
        let retry = try await client.createSession(draft, idempotencyKey: "create-attempt")
        XCTAssertEqual(first.id, retry.id)
        XCTAssertEqual(socket.sessionCreateKeys, ["create-attempt", "create-attempt"])
        await client.stop()
    }

    private func checkReadHistoryTextReassemblesUTF8AcrossChunks() async throws {
        let original = String(repeating: "a", count: 65_535) + "🧪历史"
        let socket = ScriptedSocket()
        socket.historyText = Data(original.utf8)
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: nil)
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }

        let text = try await client.readHistoryText(
            sessionId: "session_1", itemId: "large_item", byteLength: original.utf8.count
        )
        XCTAssertEqual(text, original)
        XCTAssertEqual(socket.methods.filter { $0 == "session/history" }.count, 2)
        await client.stop()
    }

    private func checkBootstrapDeviceIdentityUsesAuthenticatedPingHostID() async throws {
        let socket = ScriptedSocket()
        socket.pingHostID = "host_1"
        let client = RACPClient(
            testingSocket: socket,
            subscriptionId: nil,
            subscribedSessionId: nil
        )
        let pump = socket.forwardInbound(to: client)
        let identity = try await client.verifyDeviceIdentityForTesting()
        pump.cancel()
        XCTAssertEqual(identity.adaptorHostId, "host_1")
        XCTAssertEqual(identity.serverInfo.hostId, "initialize-untrusted")
        await client.stop()
    }

    private func checkInitializeResultDecodesPiVersionFromAdaptor() throws {
        let payload = Data("""
        {
          "protocolVersion": "2.0.0",
          "server": {
            "name": "pi-adaptor",
            "version": "0.0.9",
            "hostId": "host-1",
            "piVersion": " 1.6.0 "
          },
          "connectionId": "conn-1",
          "policy": {"allowedPermissionModes":["ask","unknown","auto"],"allowedSessionModes":["agent"]},
          "roles": ["owner"]
        }
        """.utf8)
        let info = try JSONDecoder().decode(RACPInitializeResult.self, from: payload).serverInfo()
        XCTAssertEqual(info.serverName, "pi-adaptor")
        XCTAssertEqual(info.serverVersion, "0.0.9")
        XCTAssertEqual(info.piVersion, "1.6.0")
        XCTAssertEqual(info.allowedPermissionModes, [.ask, .auto])
        XCTAssertEqual(info.allowedSessionModes, [.agent])

        let emptyPiPayload = Data("""
        {
          "protocolVersion": "2.0.0",
          "server": {
            "name": "pi-adaptor",
            "version": "0.0.8",
            "hostId": "host-1",
            "piVersion": "   "
          }
        }
        """.utf8)
        let emptyInfo = try JSONDecoder().decode(RACPInitializeResult.self, from: emptyPiPayload).serverInfo()
        XCTAssertNil(emptyInfo.piVersion)
        XCTAssertEqual(emptyInfo.allowedPermissionModes, [.ask])
        XCTAssertEqual(emptyInfo.allowedSessionModes, [.agent])
    }

    private func checkPromotionFenceBlocksBusinessWriteButKeepsReadOnlyPing() async throws {
        let socket = ScriptedSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: nil)
        let pump = socket.forwardInbound(to: client)
        await client.setPromotionFenced(true)
        let status = await client.connectionStatus()
        XCTAssertTrue(status.promotionFenced)
        do {
            _ = try await client.startTurn(
                sessionId: "session_1",
                text: "blocked",
                admission: nil,
                idempotencyKey: "turn_key"
            )
            XCTFail("fence 期间不得发送业务写")
        } catch {}
        try await client.ping()
        XCTAssertFalse(socket.methods.contains("turn/start"))
        XCTAssertTrue(socket.methods.contains("connection/ping"))
        await client.setPromotionFenced(false)
        await client.stop()
        pump.cancel()
    }

    private func checkRecoveryContextAppliesSnapshotAndFinalReplayUsesC1Cursor() async throws {
        let socket = ScriptedSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: nil)
        let summary = try JSONDecoder().decode(
            RACPSessionSummary.self,
            from: Data("{\"id\":\"session_1\"}".utf8)
        )
        let snapshot = RACPSnapshot(
            cursor: RACPCursor(epoch: "epoch_1", sequence: 7),
            revision: 3,
            items: [],
            activeItems: [],
            queuedTurns: [],
            pendingApprovals: [],
            hasMoreHistory: false
        )
        let context = RACPRecoveryContext(
            hostCursor: RACPCursor(epoch: "epoch_1", sequence: 7),
            sessionId: "session_1",
            sessionSummary: summary,
            snapshot: snapshot,
            replayComplete: true
        )
        let pump = socket.forwardInbound(to: client)
        let view = try await client.restoreRecoveryContext(context)
        pump.cancel()
        XCTAssertEqual(view.cursor, snapshot.cursor)
        XCTAssertEqual(view.summary, summary)
        XCTAssertEqual(socket.subscriptionAfterCursors, ["epoch_1:7", "epoch_1:7"])
        await client.stop()
    }

    private func checkProviderDiscoveryErrorPreservesUpstreamHTTPStatus() async throws {
        let socket = ScriptedSocket()
        socket.discoveryUpstreamStatus = 429
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: nil)
        let pump = socket.forwardInbound(to: client)
        do {
            let _: JSONValue = try await client.request(
                .providerDiscover,
                params: .object([:])
            )
            XCTFail("应返回上游错误")
        } catch let error as RACPProviderDiscoveryError {
            XCTAssertEqual(error.code, "UPSTREAM_UNAVAILABLE")
            XCTAssertEqual(error.upstreamStatus, 429)
        }
        await client.stop()
        pump.cancel()
    }

    private func checkIncompleteHostReplayLoadsDirectorySnapshotBeforeOnline() async throws {
        let socket = ScriptedSocket()
        socket.hostReplayComplete = false
        let factory = ScriptedFactory(results: [.success(RACPConnection(socket: socket, route: .direct))])
        let client = makeClient(factory: factory)
        let updates = await client.start()
        _ = try await waitForStatus(client) { $0.phase == .online(.direct) }
        await client.stop()

        var catalogUpdates: [String] = []
        for await update in updates {
            switch update {
            case .hostCatalogLoading(let stage): catalogUpdates.append(stage.rawValue)
            case .hostSnapshot: catalogUpdates.append("snapshot")
            case .state(.online): catalogUpdates.append("online")
            default: break
            }
        }
        XCTAssertEqual(catalogUpdates, ["project/list", "session/list", "snapshot", "online"])
        let subscribeIndex = try XCTUnwrap(socket.methods.firstIndex(of: "events/subscribe"))
        let projectsIndex = try XCTUnwrap(socket.methods.firstIndex(of: "project/list"))
        let sessionsIndex = try XCTUnwrap(socket.methods.firstIndex(of: "session/list"))
        XCTAssertLessThan(subscribeIndex, projectsIndex)
        XCTAssertLessThan(projectsIndex, sessionsIndex)
    }

    private func checkDirectSuccessRestoresBeforeOnlineAndNeverCallsSSHFactory() async throws {
        let socket = ScriptedSocket()
        let factory = ScriptedFactory(results: [.success(RACPConnection(socket: socket, route: .direct))])
        let client = makeClient(factory: factory)
        await client.start()

        let status = try await waitForStatus(client) { $0.phase == .online(.direct) }
        XCTAssertEqual(status.activeRoute, .direct)
        XCTAssertEqual(factory.routes(), [.direct])
        XCTAssertTrue(socket.methods.contains("connection/ping"))
        XCTAssertTrue(socket.methods.contains("events/subscribe"))
        XCTAssertLessThan(
            try XCTUnwrap(socket.methods.firstIndex(of: "connection/ping")),
            try XCTUnwrap(socket.methods.firstIndex(of: "events/subscribe"))
        )
        XCTAssertNil(status.directFailure)
        XCTAssertNil(status.sshFailure)

        await client.stop()
        XCTAssertEqual(socket.closeCount, 1)
    }

    func testRouteChangesRespectSSHIntentFailureCategoryAndRetryBudget() async {
        await checkDirectTransportOrBudgetFailureStartsOneSSHRouteEvenIfCloseHangs()
        await checkTrustAuthCapabilityAndBusinessFailuresNeverFallBack()
        await assertAsyncNoThrow(checkSSHBackoffRetriesStayOnSSHWithinSameIntent)
        await assertAsyncNoThrow(checkSSHGracefulPeerCloseReconnectsInsteadOfStopping)
        await assertAsyncNoThrow(checkSSHOnlySkipsDirect)
        await assertAsyncNoThrow(checkAbandonedStalledSendAfterOnlineReconnectsAndKeepsStatusStreamAlive)
        await assertAsyncNoThrow(checkDirectSuccessNeedsNoSSHConfiguration)
        await assertAsyncNoThrow(checkPromotedDirectCandidateInheritsSSHConfigurationForFallback)
        await assertAsyncNoThrow(checkFallbackWithoutSSHConfigurationKeepsExplicitSSHFailure)
    }

    private func checkDirectTransportOrBudgetFailureStartsOneSSHRouteEvenIfCloseHangs() async {
        XCTAssertEqual(RACPConnectionBudgets.default.directConnect, 8)
        XCTAssertEqual(RACPConnectionBudgets.default.sshConnect, 20)
        XCTAssertEqual(RACPConnectionBudgets.default.restore, 30)
        await assertAsyncNoThrow(checkDirectTransportFailureFallsBackExactlyOnce)
        await assertAsyncNoThrow(checkDirectBudgetCancelsSocketAndStartsOnlyOneSSHRoute)
        await assertAsyncNoThrow(checkHangingCloseDoesNotBlockSSHFallback)
    }

    private func checkDirectTransportFailureFallsBackExactlyOnce() async throws {
        let ssh = ScriptedSocket()
        let factory = ScriptedFactory(results: [
            .failure(RACPConnectionError(category: .tcp)),
            .success(RACPConnection(socket: ssh, route: .ssh)),
        ])
        let client = makeClient(factory: factory)
        await client.start()

        let status = try await waitForStatus(client) { $0.phase == .online(.ssh) }
        XCTAssertEqual(factory.routes(), [.direct, .ssh])
        XCTAssertEqual(status.directFailure?.category, .tcp)
        XCTAssertEqual(status.activeRoute, .ssh)
        await client.stop()
    }

    private func checkTrustAuthCapabilityAndBusinessFailuresNeverFallBack() async {
        let identity = ScriptedSocket()
        identity.pingHostID = "different_host"
        let unauthorized = ScriptedSocket()
        unauthorized.pingErrorCode = "UNAUTHORIZED"
        let restore = ScriptedSocket()
        restore.subscribeErrorCode = "INVALID_ARGUMENT"
        let failures: [(Result<RACPConnection, Error>, ConnectionFailureCategory)] = [
            (.failure(RACPConnectionError(category: .tlsTrust)), .tlsTrust),
            (.success(RACPConnection(socket: identity, route: .direct)), .hostIdentity),
            (.success(RACPConnection(socket: unauthorized, route: .direct)), .authentication),
            (.success(RACPConnection(socket: restore, route: .direct)), .validation),
        ]
        for (result, expected) in failures {
            let factory = ScriptedFactory(results: [result])
            let client = makeClient(factory: factory)
            await client.start()
            do {
                let status = try await waitForStatus(client) { $0.phase == .failed }
                XCTAssertEqual(status.directFailure?.category, expected)
                XCTAssertEqual(factory.routes(), [.direct], "\(expected)")
            } catch {
                XCTFail("\(expected): \(error)")
            }
            await client.stop()
        }
        XCTAssertFalse(identity.methods.contains("events/subscribe"))
        await assertAsyncNoThrow(checkDeviceRevokedCloseEndsWithoutSSHFallback)
        await assertAsyncNoThrow(checkDirectCapabilityMissingStopsBeforePingAndRestore)
    }

    private func checkDirectBudgetCancelsSocketAndStartsOnlyOneSSHRoute() async throws {
        let stalled = ScriptedSocket()
        stalled.ignorePing = true
        let ssh = ScriptedSocket()
        let factory = ScriptedFactory(results: [
            .success(RACPConnection(socket: stalled, route: .direct)),
            .success(RACPConnection(socket: ssh, route: .ssh)),
        ])
        let budgets = RACPConnectionBudgets(directConnect: 0.05, sshConnect: 1, restore: 1)
        let client = makeClient(factory: factory, budgets: budgets)
        await client.start()

        let status = try await waitForStatus(client) { $0.phase == .online(.ssh) }
        XCTAssertEqual(factory.routes(), [.direct, .ssh])
        XCTAssertEqual(stalled.closeCount, 1)
        // 预算耗尽（尚未得到 tlsTrust/auth/hostIdentity 等确定结论）必须归类 connectTimeout。
        XCTAssertEqual(status.directFailure?.category, .connectTimeout)
        await client.stop()
    }

    /// S3：失败路径的 teardown 必须是有界的。旧 socket 的 `close()` 只要卡住
    /// （NIO 的 `EventLoopFuture.get()` 不响应取消），重连循环也不能被它拖住。
    private func checkHangingCloseDoesNotBlockSSHFallback() async throws {
        let hanging = ScriptedSocket()
        hanging.hangOnClose = true
        let ssh = ScriptedSocket()
        let factory = ScriptedFactory(results: [
            .success(RACPConnection(socket: hanging, route: .direct)),
            .success(RACPConnection(socket: ssh, route: .ssh)),
        ])
        let client = makeClient(factory: factory)
        await client.start()

        _ = try await waitForStatus(client) { $0.phase == .online(.direct) }
        hanging.terminate(closeCode: 1006, reason: "")

        // 1s 有界关闭 + 立即回退；若 teardown 无限等待，这里会超时失败。
        let status = try await waitForStatus(client, timeout: 3) { $0.phase == .online(.ssh) }
        XCTAssertEqual(factory.routes(), [.direct, .ssh])
        XCTAssertEqual(status.activeRoute, .ssh)
        await client.stop()
    }

    private func checkSSHBackoffRetriesStayOnSSHWithinSameIntent() async throws {
        let ssh = ScriptedSocket()
        let factory = ScriptedFactory(results: [
            .failure(RACPConnectionError(category: .socketInterrupted)),
            .failure(RACPConnectionError(category: .tcp)),
            .success(RACPConnection(socket: ssh, route: .ssh)),
        ])
        let client = makeClient(
            factory: factory,
            backoff: ReconnectBackoff(schedule: [0.001, 0.001], maximumDelay: 0.001)
        )
        await client.start()

        let status = try await waitForStatus(client) { $0.phase == .online(.ssh) }
        XCTAssertEqual(factory.routes(), [.direct, .ssh, .ssh])
        XCTAssertEqual(status.directFailure?.category, .socketInterrupted)
        await client.stop()
    }

    private func checkDeviceRevokedCloseEndsWithoutSSHFallback() async throws {
        let direct = ScriptedSocket()
        let factory = ScriptedFactory(results: [.success(RACPConnection(socket: direct, route: .direct))])
        let client = makeClient(factory: factory)
        await client.start()
        _ = try await waitForStatus(client) { $0.phase == .online(.direct) }

        direct.terminate(closeCode: 1008, reason: "device revoked")
        let status = try await waitForStatus(client) { $0.phase == .failed }
        XCTAssertEqual(status.directFailure?.category, .deviceRevoked)
        XCTAssertEqual(factory.routes(), [.direct])
        await client.stop()
    }

    private func checkDirectCapabilityMissingStopsBeforePingAndRestore() async throws {
        let direct = ScriptedSocket()
        direct.directTransportCapability = nil
        let factory = ScriptedFactory(results: [.success(RACPConnection(socket: direct, route: .direct))])
        let client = makeClient(factory: factory)
        await client.start()
        let status = try await waitForStatus(client) { $0.phase == .failed }
        XCTAssertEqual(status.directFailure?.category, .protocol)
        XCTAssertEqual(factory.routes(), [.direct])
        XCTAssertFalse(direct.methods.contains("connection/ping"))
        XCTAssertFalse(direct.methods.contains("events/subscribe"))
        await client.stop()
    }

    private func checkSSHGracefulPeerCloseReconnectsInsteadOfStopping() async throws {
        let first = ScriptedSocket()
        let second = ScriptedSocket()
        let factory = ScriptedFactory(results: [
            .success(RACPConnection(socket: first, route: .ssh)),
            .success(RACPConnection(socket: second, route: .ssh)),
        ])
        let client = makeClient(factory: factory, preference: .sshOnly)
        await client.start()
        let firstStatus = try await waitForStatus(client) { $0.phase == .online(.ssh) }
        let firstGeneration = try XCTUnwrap(firstStatus.activeGeneration)

        // 代理、sshd 或服务进程都可以用 1000 正常结束一条 WebSocket；
        // 这不是用户主动 stop，必须保留同一个连接意图并自动恢复。
        first.terminate(closeCode: 1000, reason: "")

        // 状态流与锁保护的路由记录分别跨 actor 读取；online 快照到达时，
        // 同代 establish 的调用方可能尚未把新连接记录同步给测试线程。
        // 把两个条件放在同一个轮询中，避免成功重连后的瞬时 [.ssh] 造成假失败。
        var status = await client.connectionStatus()
        var routes = factory.routes()
        let deadline = ContinuousClock.now + .seconds(2)
        while (status.phase != .online(.ssh)
               || status.activeGeneration == firstGeneration
               || routes != [.ssh, .ssh]), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            status = await client.connectionStatus()
            routes = factory.routes()
        }
        XCTAssertEqual(status.activeGeneration != firstGeneration, true, "最后状态：\(status)")
        XCTAssertEqual(status.phase, .online(.ssh))
        XCTAssertEqual(routes, [.ssh, .ssh])
        XCTAssertEqual(status.sshFailure?.category, .socketInterrupted)
        await client.stop()
    }

    private func checkSSHOnlySkipsDirect() async throws {
        let ssh = ScriptedSocket()
        let factory = ScriptedFactory(results: [.success(RACPConnection(socket: ssh, route: .ssh))])
        let client = makeClient(factory: factory, preference: .sshOnly)
        await client.start()
        _ = try await waitForStatus(client) { $0.phase == .online(.ssh) }
        XCTAssertEqual(factory.routes(), [.ssh])
        await client.stop()
    }

    private func checkAbandonedStalledSendAfterOnlineReconnectsAndKeepsStatusStreamAlive() async throws {
        let first = ScriptedSocket()
        let second = ScriptedSocket()
        let factory = ScriptedFactory(results: [
            .success(RACPConnection(socket: first, route: .ssh)),
            .success(RACPConnection(socket: second, route: .ssh)),
        ])
        let client = makeClient(factory: factory, preference: .sshOnly)
        let recorder = ConnectionStatusRecorder()
        let statusStream = await client.statusStream()
        let collector = Task {
            for await status in statusStream {
                recorder.record(status)
            }
            recorder.markFinished()
        }

        await client.start()
        let firstStatus = try await waitForStatus(client) { $0.phase == .online(.ssh) }
        let firstGeneration = try XCTUnwrap(firstStatus.activeGeneration)

        // Once online, make the next write hang like an uncooperative NIO
        // future. The request deadline must abandon it and recycle only the
        // owning socket, then the loop must reconnect instead of terminating
        // the state stream as a local cancel.
        first.stallSends()
        let request = Task { () -> JSONValue in
            try await client.request(
                .providerList,
                params: .object([:]),
                timeout: 0.2
            )
        }
        await fulfillment(of: [first.stalledSendStarted], timeout: 2)
        do {
            _ = try await request.value
            XCTFail("the stalled send must settle through the request deadline")
        } catch let error as RACPClientError {
            XCTAssertEqual(error, .timedOut("provider/list"))
        }

        var status = await client.connectionStatus()
        let deadline = ContinuousClock.now + .seconds(3)
        while (status.phase != .online(.ssh)
               || status.activeGeneration == firstGeneration
               || factory.routes() != [.ssh, .ssh]), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            status = await client.connectionStatus()
        }
        XCTAssertEqual(status.phase, .online(.ssh), "最后状态：\(status)")
        XCTAssertNotEqual(status.activeGeneration, firstGeneration)
        XCTAssertEqual(factory.routes(), [.ssh, .ssh])

        let statuses = recorder.snapshot
        XCTAssertFalse(
            recorder.finished,
            "the abandoned send must not finish the state stream"
        )
        XCTAssertEqual(
            statuses.filter { $0.phase == .online(.ssh) }.count,
            2,
            "expected a second online milestone on the same live stream: \(statuses.map(\.phase))"
        )
        XCTAssertTrue(statuses.map(\.phase).contains { phase in
            if case .reconnecting = phase { return true }
            return false
        })
        XCTAssertFalse(statuses.contains { status in
            if case .failed = status.phase { return true }
            return false
        })

        await client.stop()
        await collector.value
        XCTAssertTrue(recorder.finished, "stop must be the only stream termination")
    }

    private func checkDirectSuccessNeedsNoSSHConfiguration() async throws {
        let direct = ScriptedSocket()
        let factory = ScriptedFactory(results: [.success(RACPConnection(socket: direct, route: .direct))])
        let client = makeClient(factory: factory, includeSSH: false)
        await client.start()
        _ = try await waitForStatus(client) { $0.phase == .online(.direct) }
        XCTAssertEqual(factory.routes(), [.direct])
        await client.stop()
    }

    private func checkPromotedDirectCandidateInheritsSSHConfigurationForFallback() async throws {
        let sshSource = makeClient(
            factory: ScriptedFactory(results: [.success(RACPConnection(socket: ScriptedSocket(), route: .ssh))]),
            preference: .sshOnly
        )
        await sshSource.start()
        let sourceStatus = try await waitForStatus(sshSource) { $0.phase == .online(.ssh) }
        let sourceGeneration = try XCTUnwrap(sourceStatus.activeGeneration)

        let direct = ScriptedSocket()
        let fallback = ScriptedSocket()
        let factory = ScriptedFactory(results: [
            .success(RACPConnection(socket: direct, route: .direct)),
            .success(RACPConnection(socket: fallback, route: .ssh)),
        ])
        let candidate = makeClient(factory: factory, includeSSH: false)
        await candidate.start()
        _ = try await waitForStatus(candidate) { $0.phase == .online(.direct) }
        let wrongGeneration = await candidate.adoptSSHFallback(from: sshSource, generation: UUID())
        XCTAssertNil(wrongGeneration)
        let before = await candidate.configuration
        XCTAssertNil(before.ssh)
        XCTAssertNil(before.hostPort)
        let promoted = await candidate.adoptSSHFallback(from: sshSource, generation: sourceGeneration)
        XCTAssertEqual(promoted?.activeRoute, .direct)
        let after = await candidate.configuration
        XCTAssertEqual(after.ssh?.host, "unused.invalid")
        XCTAssertEqual(after.hostPort, 1)
        await sshSource.stop()

        direct.terminate(closeCode: 1006, reason: "")
        let recovered = try await waitForStatus(candidate) { $0.phase == .online(.ssh) }
        XCTAssertEqual(recovered.activeRoute, .ssh)
        XCTAssertEqual(factory.routes(), [.direct, .ssh])
        await candidate.stop()
    }

    private func checkFallbackWithoutSSHConfigurationKeepsExplicitSSHFailure() async throws {
        let factory = DirectFailLiveSSHFactory()
        let client = makeClient(factory: factory, includeSSH: false)
        await client.start()
        let status = try await waitForStatus(client) { $0.phase == .failed }
        XCTAssertEqual(factory.routes(), [.direct, .ssh])
        XCTAssertEqual(status.directFailure?.category, .tcp)
        XCTAssertEqual(status.sshFailure?.category, .configuration)
        await client.stop()
    }

    func testHandshakeSendsV2InitializeContract() async throws {
        let host = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../pi-adaptor").standardizedFileURL
        try XCTSkipUnless(FileManager.default.fileExists(atPath: host.appendingPathComponent("package.json").path),
                          "Host contract requires the pi-adaptor submodule")
        let data = try Data(contentsOf: host.appendingPathComponent("docs/api/pi-adaptor.schema.json"))
        let schema = try JSONDecoder().decode(JSONValue.self, from: data)
        let defs = try XCTUnwrap(schema.value(at: ["$defs"])?.objectValue)
        let paramsSchema = try XCTUnwrap(defs["params_initialize"])
        let clientSchema = try XCTUnwrap(paramsSchema.value(at: ["properties", "client"]))

        let socket = ScriptedSocket()
        let client = RACPClient(testingSocket: socket, subscriptionId: nil, subscribedSessionId: nil)
        let pump = socket.forwardInbound(to: client)
        defer { pump.cancel() }
        try await client.handshake()
        await client.stop()

        func checkKeys(_ object: JSONValue, against definition: JSONValue) throws {
            let keys = Set(try XCTUnwrap(object.objectValue).keys)
            let required = try XCTUnwrap(definition.value(at: ["required"])?.arrayValue).map { try XCTUnwrap($0.stringValue) }
            XCTAssertEqual(Set(required).subtracting(keys), [], "Missing required fields")
            if definition.value(at: ["additionalProperties"]) == .bool(false) {
                let allowed = try XCTUnwrap(definition.value(at: ["properties"])?.objectValue).keys
                XCTAssertEqual(keys.subtracting(allowed), [], "Unexpected fields")
            }
        }
        let frame = try JSONDecoder().decode(JSONValue.self, from: XCTUnwrap(socket.initializeRequest))
        let params = try XCTUnwrap(frame.value(at: ["params"]))
        let info = try XCTUnwrap(params.value(at: ["client"]))
        try checkKeys(params, against: paramsSchema)
        try checkKeys(info, against: clientSchema)
        XCTAssertEqual(frame.value(at: ["jsonrpc"]), defs["jsonRpc"]?.value(at: ["const"]))
        let version = try XCTUnwrap(defs["result_initialize"]?.value(at: ["properties", "protocolVersion", "const"]))
        XCTAssertEqual(params.value(at: ["protocolVersion"]), version)
        let expected = RACPClientInfo(version: await client.configuration.clientVersion)
        XCTAssertEqual(try RACPClientInfo.decoded(from: info), expected)
        let capabilities = try info.value(at: ["capabilities"]).map { try RACPClientCapabilities.decoded(from: $0) }
        XCTAssertEqual(capabilities, .p0)
        XCTAssertEqual(socket.methods, ["connection/initialize", "notifications/initialized"])

        let fixtures = try Data(contentsOf: host.appendingPathComponent("docs/api/pi-adaptor.golden.json"))
        let golden = try JSONDecoder().decode(JSONValue.self, from: fixtures)
        let expectedNotification = try XCTUnwrap(golden.value(at: ["notifications"])?.arrayValue?.first {
            $0.value(at: ["method"]) == .string("notifications/initialized")
        })
        let notification = try JSONDecoder().decode(JSONValue.self, from: XCTUnwrap(socket.initializedNotification))
        try checkKeys(notification, against: XCTUnwrap(defs["initializedNotification"]))
        XCTAssertEqual(notification, expectedNotification)
    }

    private func makeClient(
        factory: any RACPConnectionFactory,
        budgets: RACPConnectionBudgets = .default,
        backoff: ReconnectBackoff = ReconnectBackoff(schedule: [0.001], maximumDelay: 0.001),
        preference: ConnectionPreference = .directPreferred,
        includeSSH: Bool = true
    ) -> RACPClient {
        let ssh = includeSSH ? SSHConnectionRequest(
            host: "unused.invalid",
            port: 22,
            username: "unused",
            credential: .password("unused"),
            pinnedHostKey: nil
        ) : nil
        let configuration = RACPConfiguration(
            ssh: ssh,
            hostPort: includeSSH ? 1 : nil,
            deviceToken: "pdt2.test",
            connectionPreference: preference,
            direct: DirectRACPConfiguration(
                endpoint: URL(string: "wss://localhost:9443/v1/racp/ws")!,
                certificateSHA256: String(repeating: "a", count: 64),
                adaptorHostId: "host_1"
            )
        )
        return RACPClient(
            configuration: configuration,
            connectionFactory: factory,
            budgets: budgets,
            backoff: backoff
        )
    }

    private func waitForStatus(
        _ client: RACPClient,
        timeout: TimeInterval = 2,
        predicate: (ConnectionStatus) -> Bool
    ) async throws -> ConnectionStatus {
        let deadline = ContinuousClock.now + .seconds(timeout)
        var status = await client.connectionStatus()
        while !predicate(status), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            status = await client.connectionStatus()
        }
        XCTAssertTrue(predicate(status), "最后状态：\(status)")
        return status
    }
}

private final class DirectFailLiveSSHFactory: RACPConnectionFactory, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedRoutes: [ConnectionRoute] = []
    private let live = LiveRACPConnectionFactory()

    func makeConnection(
        route: ConnectionRoute,
        configuration: RACPConfiguration,
        confirmer: any HostKeyConfirming,
        suppliedTransport: SSHTransport?
    ) async throws -> RACPConnection {
        lock.lock()
        recordedRoutes.append(route)
        lock.unlock()
        if route == .direct { throw RACPConnectionError(category: .tcp) }
        return try await live.makeConnection(
            route: route,
            configuration: configuration,
            confirmer: confirmer,
            suppliedTransport: suppliedTransport
        )
    }

    func routes() -> [ConnectionRoute] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRoutes
    }
}

private final class ScriptedFactory: RACPConnectionFactory, @unchecked Sendable {
    private let lock = NSLock()
    private var results: [Result<RACPConnection, Error>]
    private var recordedRoutes: [ConnectionRoute] = []

    init(results: [Result<RACPConnection, Error>]) {
        self.results = results
    }

    func makeConnection(
        route: ConnectionRoute,
        configuration: RACPConfiguration,
        confirmer: any HostKeyConfirming,
        suppliedTransport: SSHTransport?
    ) async throws -> RACPConnection {
        lock.lock()
        recordedRoutes.append(route)
        guard !results.isEmpty else {
            lock.unlock()
            throw RACPConnectionError(category: .internal)
        }
        let result = results.removeFirst()
        lock.unlock()
        return try result.get()
    }

    func routes() -> [ConnectionRoute] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRoutes
    }
}

private final class ConnectionStatusRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var statuses: [ConnectionStatus] = []
    private var didFinish = false

    func record(_ status: ConnectionStatus) {
        lock.withLock { statuses.append(status) }
    }

    func markFinished() {
        lock.withLock { didFinish = true }
    }

    var snapshot: [ConnectionStatus] {
        lock.withLock { statuses }
    }

    var finished: Bool {
        lock.withLock { didFinish }
    }
}

private final class ScriptedSocket: RACPSocket, @unchecked Sendable {
    let inbound: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let termination = RACPSocketTerminationState()
    private let lock = NSLock()
    private var closed = false
    private var closeCalls = 0
    private var stallNextSend = false
    private var stalledSendContinuation: CheckedContinuation<Void, Error>?
    private var stalledSendReleased = false
    let stalledSendStarted = XCTestExpectation(description: "stalled send started")

    var pingHostID = "host_1"
    var pingErrorCode: String?
    var subscribeErrorCode: String?
    var hostReplayComplete = true
    var incompleteCatalog: Bool?
    var duplicateTask: Bool?
    var botsTokenUsage = false
    var workspaceHistory = false
    var expiredPages: [String: Int] = [:]
    var historyText: Data?
    var discoveryUpstreamStatus: Int?
    var directTransportCapability: Bool? = true
    var ignorePing = false
    /// 模拟“关闭永不返回”：NIO 的 EventLoopFuture.get() 不响应 Swift 任务取消。
    var hangOnClose = false
    private(set) var methods: [String] = []
    private(set) var initializeRequest: Data?
    private(set) var initializedNotification: Data?
    private(set) var sessionCreateKeys: [String] = []
    private(set) var subscriptionAfterCursors: [String] = []

    init() {
        var sink: AsyncStream<Data>.Continuation!
        inbound = AsyncStream { sink = $0 }
        continuation = sink
    }

    var closeCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return closeCalls
    }

    var terminationError: RACPSocketTermination {
        get async { await termination.wait() }
    }

    func send(text: String) async throws {
        guard let data = text.data(using: .utf8),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let method = object["method"] as? String
        else { return }
        lock.withLock {
            methods.append(method)
            if method == "connection/initialize" { initializeRequest = data }
            if method == "notifications/initialized" { initializedNotification = data }
        }
        if consumeStall() {
            stalledSendStarted.fulfill()
            try await withCheckedThrowingContinuation { continuation in
                let resumeNow = lock.withLock { () -> Bool in
                    if stalledSendReleased { return true }
                    stalledSendContinuation = continuation
                    return false
                }
                if resumeNow { continuation.resume(returning: ()) }
            }
            return
        }
        guard let id = object["id"] else { return }
        if method == "connection/ping" {
            if ignorePing { return }
            if let pingErrorCode {
                yieldError(id: id, code: pingErrorCode)
            } else {
                yieldResult(id: id, result: [
                    "ok": true,
                    "pong": true,
                    "serverTime": "2026-11-05T00:00:00.000Z",
                    "hostId": pingHostID,
                ])
            }
            return
        }
        if method == "connection/initialize" {
            var capabilities: [String: Any] = [:]
            if workspaceHistory { capabilities["workspace"] = true }
            if botsTokenUsage { capabilities["botsTokenUsage"] = true }
            if incompleteCatalog != nil { capabilities["sessionPagination"] = true }
            if duplicateTask != nil {
                capabilities["taskHistory"] = true
                capabilities["tokenUsage"] = true
            }
            if let directTransportCapability {
                capabilities["directTransport"] = directTransportCapability
            }
            yieldResult(id: id, result: [
                "protocolVersion": "2.0.0",
                "server": ["name": "test", "version": "1", "hostId": duplicateTask == nil ? "untrusted-initialize-id" : pingHostID],
                "connectionId": "connection_1",
                "principal": ["roles": ["owner"]],
                "capabilities": capabilities,
            ])
            return
        }
        if workspaceHistory, method == "workspace/read" {
            yieldResult(id: id, result: ["projectId": "project", "revision": 1, "supportsUnlimitedTaskBudget": true,
                                        "bots": [], "teams": [], "topics": [], "runs": [], "memories": [], "routines": [], "delegations": []])
            return
        }
        if workspaceHistory, method == "workspace/steps", let params = object["params"] as? [String: Any] {
            XCTAssertEqual(params["projectId"] as? String, "project")
            XCTAssertEqual(params["before"] as? Int, 1)
            let step: [String: Any] = ["id": "first", "kind": "plan", "author": "dev", "digest": "digest", "text": "Plan",
                                       "taskRevision": 0, "attempt": 0, "at": 1, "tokens": 2, "passed": true, "evidence": []]
            yieldResult(id: id, result: ["projectId": "project", "runId": "run", "before": 1, "steps": [step]])
            return
        }
        if method == "provider/discover", let discoveryUpstreamStatus {
            yieldError(id: id, code: "UPSTREAM_UNAVAILABLE", upstreamStatus: discoveryUpstreamStatus)
            return
        }
        if method == "events/subscribe" {
            let params = object["params"] as? [String: Any]
            let after = params?["after"] as? [String: Any]
            let cursor = after.map {
                "\($0["epoch"] as? String ?? "?"):\($0["sequence"] as? Int ?? -1)"
            } ?? "nil"
            lock.lock()
            subscriptionAfterCursors.append(cursor)
            lock.unlock()
            if let subscribeErrorCode {
                yieldError(id: id, code: subscribeErrorCode)
            } else {
                yieldResult(id: id, result: [
                    "subscriptionId": "sub_1",
                    "replayComplete": hostReplayComplete,
                    "starting": ["epoch": "epoch_1", "sequence": 0],
                ])
            }
            return
        }
        if method == "project/list" {
            yieldResult(id: id, result: ["projects": []])
            return
        }
        if let remaining = expiredPages[method], remaining > 0, let params = object["params"] as? [String: Any] {
            if params["cursor"] != nil {
                expiredPages[method] = remaining - 1
                yieldError(id: id, code: "CURSOR_EXPIRED")
            } else if method == "session/list" {
                yieldResult(id: id, result: ["sessions": [["id": "obsolete"]], "total": 7, "nextCursor": "second"])
            } else {
                yieldResult(id: id, result: ["turns": [["id": "obsolete", "sessionId": "one", "status": "completed"]],
                                              "total": 8, "retention": 50, "nextCursor": "next"])
            }
            return
        }
        if method == "turn/list", let duplicateTask, let params = object["params"] as? [String: Any] {
            let first = params["cursor"] == nil
            var page: [String: Any] = ["turns": [["id": first || duplicateTask ? "first" : "second", "sessionId": "one", "status": "completed"]],
                                       "total": 2, "retention": 1000]
            if first { page["nextCursor"] = "next" }
            yieldResult(id: id, result: page)
            return
        }
        if method == "usage/tokens", let duplicateTask, let params = object["params"] as? [String: Any] {
            let epoch = "3a5f7c71-b92a-496b-8562-49bd03fd3516"
            let entry: [String: Any] = ["digest": String(repeating: "a", count: 64), "settledAt": "2026-12-17T09:15:10Z",
                                        "partial": false, "tokens": ["input": 17, "output": 5, "cacheRead": 3, "cacheWrite": 0, "total": 25]]
            let first = params["after"] == nil
            if !first {
                XCTAssertEqual(params["after"] as? Int, 1)
                XCTAssertEqual(params["epoch"] as? String, epoch)
            }
            yieldResult(id: id, result: ["epoch": epoch, "after": first ? 0 : 1, "hasMore": first,
                                         "entries": duplicateTask ? [entry, entry] : first ? [entry] : []])
            return
        }
        if method == "turn/lookup" {
            yieldResult(id: id, result: ["turn": NSNull()])
            return
        }
        if method == "session/list" {
            if let incompleteCatalog, let params = object["params"] as? [String: Any], params["limit"] as? Int == 200 {
                if params["cursor"] as? String == "second" {
                    yieldResult(id: id, result: ["sessions": [["id": incompleteCatalog ? "one" : "two"]], "total": 2])
                } else {
                    yieldResult(id: id, result: ["sessions": [["id": "one"]], "total": 2, "nextCursor": "second"])
                }
                return
            }
            yieldResult(id: id, result: ["sessions": []])
            return
        }
        if method == "session/create",
           let params = object["params"] as? [String: Any],
           let context = params["context"] as? [String: Any],
           let operationKey = context["idempotencyKey"] as? String {
            lock.withLock { sessionCreateKeys.append(operationKey) }
            yieldResult(id: id, result: ["session": ["id": "created-session"]])
            return
        }
        if method == "session/history", let historyText,
           let params = object["params"] as? [String: Any],
           let range = params["textRange"] as? [String: Any],
           range["itemId"] as? String == "large_item",
           let offset = range["offset"] as? Int, (0..<historyText.count).contains(offset) {
            let chunk = historyText[offset..<min(offset + 64 * 1024, historyText.count)]
            yieldResult(id: id, result: [
                "items": [], "hasMore": false, "revision": 1,
                "textChunk": ["dataBase64": chunk.base64EncodedString(), "totalBytes": historyText.count],
            ])
            return
        }
        yieldResult(id: id, result: [:])
    }

    func close() async {
        if hangOnClose {
            try? await Task.sleep(for: .seconds(30))
            return
        }
        await finish(RACPSocketTermination(closeCode: 1000, reason: "", category: .canceled))
    }

    func abort(_ termination: RACPSocketTermination) async {
        await finish(termination)
    }

    func waitUntilClosed() async {
        _ = await terminationError
    }

    /// Turns the next send into an uncooperative write, like a NIO future that
    /// ignores task cancellation. Only abort/close can release it.
    func stallSends() {
        lock.withLock { stallNextSend = true }
    }

    func terminate(closeCode: Int, reason: String) {
        continuation.finish()
        termination.finish(RACPSocketTermination(closeCode: closeCode, reason: reason))
    }

    private func consumeStall() -> Bool {
        lock.withLock { () -> Bool in
            guard stallNextSend else { return false }
            stallNextSend = false
            return true
        }
    }

    private func finish(_ termination: RACPSocketTermination) async {
        let (shouldFinish, waiter) = lock.withLock { () -> (Bool, CheckedContinuation<Void, Error>?) in
            guard !closed else { return (false, nil) }
            closed = true
            closeCalls += 1
            stalledSendReleased = true
            let waiter = stalledSendContinuation
            stalledSendContinuation = nil
            return (true, waiter)
        }
        guard shouldFinish else { return }
        waiter?.resume(returning: ())
        continuation.finish()
        self.termination.finish(termination)
    }

    private func yieldResult(id: Any, result: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": id, "result": result,
        ]) else { return }
        continuation.yield(data)
    }

    private func yieldError(id: Any, code: String, upstreamStatus: Int? = nil) {
        var details: [String: Any] = ["code": code]
        if let upstreamStatus { details["upstreamStatus"] = upstreamStatus }
        guard let data = try? JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "id": id,
            "error": ["code": code, "message": "fixed test error", "data": details],
        ]) else { return }
        continuation.yield(data)
    }
}
