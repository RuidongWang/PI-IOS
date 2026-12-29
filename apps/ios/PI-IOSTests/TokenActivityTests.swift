import Foundation
import PIiOSCore
import PIiOSNet
import PIHistoryTestSupport
import XCTest
@testable import PI_IOS

final class TokenActivityTests: XCTestCase {
    private func turn(_ id: String, session: String = "a", at timestamp: String, total: Int,
                      status: String = "completed", partial: Bool = false) throws -> RACPTurnRef {
        try RACPTurnRef.decoded(from: .object([
            "id": .string(id), "sessionId": .string(session), "status": .string(status),
            "settledAt": .string(timestamp),
            "progress": .object([
                "phase": .string("running"), "requests": .number(1), "missingUsage": .bool(partial),
                "sessionTokens": .number(800_000),
                "tokens": .object(["input": .number(10), "output": .number(3), "cacheRead": .number(5),
                                   "cacheWrite": .number(2), "total": .integer(Int64(total))])
            ])
        ]))
    }

    @MainActor
    func testUsageTracksTurnsOnceAcrossSyncRestartAndCalendarBoundaries() async {
        XCTAssertNoThrow(try checkTokenActivityTracksReportedTurnsAcrossSyncAndCalendarBoundaries())
        await assertAsyncNoThrow(checkUsageSurvivesDeletionRestartAndDuplicateTerminalEvents)
    }

    private func checkTokenActivityTracksReportedTurnsAcrossSyncAndCalendarBoundaries() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let now = try Date("2024-03-12T11:00:00Z", strategy: .iso8601)
        let binding = TaskBinding(hostID: UUID(), serverID: "server", deviceID: "device")
        var index = TaskIndex(binding: binding)
        func activity() -> TokenActivity { TokenActivity(samples: index.usage.values, now: now, timeZone: zone) }
        let prior = try turn("old", at: "2023-12-31T15:59:59.999Z", total: 80)
        XCTAssertEqual(TokenSample(prior)?.digest, "cba06b5736faf67e54b07b561eae94395e774c517a7d910a54369e1263ccfbd4")
        let first = try turn("first", session: "b", at: "2023-12-31T16:00:00Z", total: 25)
        let failed = try turn("failed", at: "2024-01-01T04:20:00Z", total: 20, status: "failed", partial: true)
        let monday = try turn("next", at: "2024-01-07T16:10:00Z", total: 35)
        let missing = try turn("missing", at: "2024-01-07T16:20:00Z", total: 0)
        var running = try turn("pending", at: "2024-01-09T00:00:00Z", total: 90, status: "running")
        let page = [prior, first, failed, monday, missing, running]
        index.reconcile(page, retention: 5)
        index.reconcile(page, retention: 5)
        index.merge(first)
        let stats = activity()
        XCTAssertEqual(stats.years, [2024, 2023])
        XCTAssertEqual(stats.total.total, 160)
        XCTAssertEqual(stats.activeDays, 3)
        XCTAssertEqual(stats.total.missing, 1)
        XCTAssertEqual(stats.total.partial, 1)
        let year = stats.periods(in: 2024)
        XCTAssertEqual(year.days.count, 72)
        XCTAssertEqual(year.days[0].usage.total, 45)
        XCTAssertEqual(year.days[0].usage.input, 20)
        XCTAssertEqual(year.days[0].usage.output, 6)
        XCTAssertEqual(year.days[0].usage.cacheRead, 10)
        XCTAssertEqual(year.days[0].usage.cacheWrite, 4)
        XCTAssertEqual(year.weeks[0].usage.total, 45)
        XCTAssertEqual(year.weeks[1].usage.total, 35)
        XCTAssertEqual(year.cumulative[0].usage.total, 125)
        XCTAssertEqual(year.cumulative.last?.usage, stats.total)
        XCTAssertEqual(stats.periods(in: 2023).days.count, 365)

        // 旧索引没有用量记录。首次合并时，即使有任务已经滚出保留窗口也要先补齐。
        var legacy = TaskIndex(binding: binding)
        legacy.turns = page
        let oldData = try JSONEncoder().encode(legacy)
        index = try JSONDecoder().decode(TaskIndex.self, from: oldData)
        XCTAssertTrue(index.usage.isEmpty)
        running.status = "interrupted"
        let next = [first, failed, monday, missing, running]
        index.reconcile(next, retention: 5)
        index.reconcile(next, retention: 5)
        XCTAssertNil(index.turn(prior.id))
        XCTAssertEqual(activity().total.total, 250)
        index.merge(prior)
        XCTAssertEqual(activity().total.total, 250)
        index.reconcile(next, retention: 5)
        index.remove([Data("a".utf8)])
        XCTAssertEqual(activity().total.total, 250)
        XCTAssertEqual(activity().years, [2024, 2023])
        index.reconcile([], retention: 5)
        XCTAssertTrue(index.turns.isEmpty)
        XCTAssertEqual(activity().total.total, 250)

        // 夏令时切换周仍有七个自然日，累计不能因超出单个 Int 发生溢出。
        let pacific = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        index = TaskIndex(binding: binding)
        index.merge(try turn("before", at: "2024-03-10T09:30:00Z", total: Int.max))
        index.merge(try turn("after", at: "2024-03-11T06:30:00Z", total: 25))
        let local = TokenActivity(samples: index.usage.values, now: now, timeZone: pacific)
        XCTAssertEqual(local.activeDays, 1)
        XCTAssertEqual(local.total.total, Decimal(Int.max) + 25)
        XCTAssertEqual(local.periods(in: 2024).days.count, 72)
    }

    @MainActor
    private func checkUsageSurvivesDeletionRestartAndDuplicateTerminalEvents() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("cache.sqlite")
        let binding = TaskBinding(hostID: UUID(), serverID: "server", deviceID: "paired")
        let store = SessionCacheStore(offlineCacheLimit: 20, fileURL: url, beforeHydratePublish: {})
        let connection = ConnectionModel(cacheStoreOverride: store)
        let host = HostRecord(id: binding.hostID, name: "test", host: "fixture.invalid", port: 22,
                              username: "fixture", authKind: .password, createdAt: .now, isCurrent: true)
        let seed = PersistedState(hosts: [host], sessionBindings: [
            .init(hostID: binding.hostID, sessionID: "second", projectID: "project")
        ])
        let app = AppModel(seed: seed, stateFileURL: directory.appendingPathComponent("state.json"), connectionOverride: connection)
        let client = makeDisconnectedClient()
        connection.installConnectionPiecesForTesting(oldClient: client, hostID: binding.hostID)
        connection.info = RACPServerInfo(protocolVersion: "2.0.0", serverName: "test", serverVersion: "1",
                                         hostId: binding.serverID, connectionId: "connection", roles: ["owner"])
        connection.tasks.binding = binding
        let completed = try turn("private-turn", session: "private-session", at: "2024-03-10T12:00:00Z", total: 70)
        let raw = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(completed))
        let event = RACPEvent(sequence: 123, payload: .object([
            "kind": .string("turn.completed"), "turnId": .string(completed.id),
            "sessionId": .string("private-session"), "payload": .object(["turn": raw])
        ]))
        let generation = connection.currentConnectionGeneration
        await connection.apply(.event(event), client: client, generation: generation - 1)
        XCTAssertNil(connection.tasks.index)
        await connection.apply(.event(event), client: client, generation: generation)
        XCTAssertEqual(connection.tasks.index?.usage.count, 1)
        let sample = try XCTUnwrap(TokenSample(completed))
        let epoch = UUID()
        let page = try TokenUsagePage.decoded(from: .object([
            "epoch": .string(epoch.uuidString), "after": .number(0), "hasMore": .bool(false),
            "entries": .array([try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(sample))])
        ]))
        let other = try turn("other", session: "second", at: "2024-03-10T13:00:00Z", total: 30, status: "failed")
        let saved = try await store.worker.taskIndex(binding) { index in
            index.reconcile([completed, other], retention: 1000)
            index.applyUsage(page)
            index.applyUsage(page)
        }
        connection.tasks.publish(saved)
        connection.removeCachedSessions(["private-session"], hostID: binding.hostID)
        XCTAssertTrue(app.deleteProjectLocally(hostID: binding.hostID, projectID: "project", name: "Test"))
        XCTAssertTrue(connection.tasks.index?.turns.isEmpty == true)
        await connection.apply(.event(event), client: client, generation: generation)
        let late = try turn("private-turn", session: "private-session", at: "2024-03-10T12:00:00Z", total: 20, partial: true)
        _ = try await store.worker.taskIndex(binding) { $0.recordUsage(late) }
        let reopened = SessionCacheStore(offlineCacheLimit: 20, fileURL: url, beforeHydratePublish: {})
        let recovered = try await reopened.worker.taskIndex(binding)
        XCTAssertTrue(recovered.turns.isEmpty)
        XCTAssertEqual(recovered.usageCursor?.epoch, epoch)
        XCTAssertEqual(recovered.usageCursor?.after, 1)
        func total(_ index: TaskIndex) async throws -> Decimal {
            try await reopened.worker.tokenActivity(index, now: .now, timeZone: .current).total.total
        }
        let amount = try await total(recovered)
        XCTAssertEqual(amount, 100)
        let payload = String(decoding: try JSONEncoder().encode(recovered), as: UTF8.self)
        XCTAssertFalse(payload.contains("private-session") || payload.contains("private-turn"))
        let foreign = TaskBinding(hostID: binding.hostID, serverID: binding.serverID, deviceID: "other")
        let isolated = try await reopened.worker.taskIndex(foreign)
        let otherDevice = try await total(isolated)
        XCTAssertEqual(otherDevice, 0)
        reopened.removeHost(binding.hostID)
        let cleared = try await reopened.worker.taskIndex(binding)
        let afterRemoval = try await total(cleared)
        XCTAssertEqual(afterRemoval, 0)
    }
}
