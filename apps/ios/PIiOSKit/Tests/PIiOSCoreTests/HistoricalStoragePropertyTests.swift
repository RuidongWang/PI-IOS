import PIHistoryTestSupport
import XCTest
@testable import PIiOSCore

final class HistoricalStoragePropertyTests: XCTestCase {
    private let hosts = [
        UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
        UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
    ]

    func testCacheRetainsCompleteNewestTurnsAndIsolatesReusedIdentifiers() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let limit = random.int(in: 1...5)
            let count = limit + random.int(in: 1...8)
            let sessionID = "session|:\(trial.index)"
            var entries: [OfflineSessionCacheEntry] = []
            var expectedByHost: [UUID: Set<String>] = [:]
            for (hostIndex, host) in hosts.enumerated() {
                let legacy = random.bool()
                for turn in 0..<count {
                    let width = random.int(in: 2...8)
                    for ordinal in 0..<width {
                        let id = "turn:\(turn)|item:\(ordinal)"
                        let text = "host \(hostIndex), \(id)"
                        let offset = turn * 10 + ordinal
                        let entry = OfflineSessionCacheEntry(id: id, sessionId: sessionID, hostID: host, text: text,
                            createdAt: Date(timeIntervalSince1970: Double(offset)), role: ordinal == 0 ? "user" : "assistant",
                            sequence: offset, turnId: legacy ? nil : "turn-\(turn)")
                        var old = entry
                        old.text = "outdated"
                        old.createdAt = old.createdAt.addingTimeInterval(-1)
                        if random.bool() { entries.append(old) }
                        entries.append(entry)
                        if turn >= count - limit { expectedByHost[host, default: []].insert(text) }
                    }
                }
            }
            if random.bool() { entries.reverse() }
            let kept = OfflineSessionCachePolicy.prunedEntries(entries, offlineCacheLimit: limit)
            for host in hosts {
                let observed = OfflineSessionCachePolicy.cachedEntries(kept, hostID: host, sessionID: sessionID)
                XCTAssertEqual(Set(observed.map(\.text)), expectedByHost[host], trial.label)
                XCTAssertEqual(observed.count, expectedByHost[host]?.count, trial.label)
                XCTAssertEqual(Set(observed.compactMap(\.turnId)).count, limit, trial.label)
            }
            XCTAssertTrue(OfflineSessionCachePolicy.cachedEntries(kept, hostID: nil, sessionID: sessionID).isEmpty, trial.label)
        }
    }

    func testLegacyMigrationReopensDurablyAndDeletesOnlyTheSelectedHost() throws {
        let run = try HistoryStressRun()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for trial in run.trials {
            var random = trial.random
            let directory = root.appendingPathComponent("\(trial.index)")
            let legacy = directory.appendingPathComponent("session-cache.json")
            let sqlite = directory.appendingPathComponent("cache.sqlite")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var original = OfflineSessionCacheSnapshot()
            let sessionID = "shared:\(random.int(in: 0...15))"
            for host in hosts {
                let stamp = Date(timeIntervalSince1970: Double(random.int(in: 100...800)))
                original.sessions.append(.init(hostID: host, id: sessionID, title: "title \(host)", projectID: "project",
                    mode: nil, permissionMode: nil, modelID: nil, providerID: nil, epoch: "epoch", sequence: 1, updatedAt: stamp))
                original.cursors.append(.init(hostID: host, sessionId: sessionID, epoch: "epoch", sequence: 1, updatedAt: stamp))
                original.drafts.append(.init(hostID: host, sessionId: sessionID, text: "unsent \(host)", idempotencyKey: "draft \(host)", updatedAt: stamp))
                original.approvals.append(.init(id: "approval", sessionId: sessionID, hostID: host, payload: .object(["title": .string("review")]),
                    revision: 1, status: "pending", decision: nil, createdAt: stamp))
                for index in 0..<random.int(in: 1...8) {
                    original.entries.append(.init(id: "item|\(index)", sessionId: sessionID, hostID: host,
                        text: "body \(host) \(index) 中文", createdAt: stamp.addingTimeInterval(Double(index)), role: "user"))
                }
            }
            do {
                try OfflineSessionCacheFile.save(.init(snapshot: original), to: legacy)
                _ = try OfflineSessionCacheSQLite.migrateLegacyJSON(from: legacy, to: sqlite)
                let migrated = try OfflineSessionCacheSQLite.migrateLegacyJSON(from: legacy, to: sqlite)
                XCTAssertFalse(FileManager.default.fileExists(atPath: legacy.path), trial.label)
                for host in hosts {
                    XCTAssertEqual(migrated.cachedSession(hostID: host, sessionID: sessionID), original.cachedSession(hostID: host, sessionID: sessionID), trial.label)
                    XCTAssertEqual(migrated.cachedSessionMetadata(hostID: host, sessionID: sessionID), original.cachedSessionMetadata(hostID: host, sessionID: sessionID), trial.label)
                }
                let removedIndex = random.int(in: 0...1)
                let survivor = hosts[1 - removedIndex]
                let database = try OfflineSessionCacheSQLite(url: sqlite)
                let noOp = try database.saveChanges(from: migrated, to: migrated)
                XCTAssertEqual(noOp.transactionCount, 0, trial.label)
                try database.removeHost(hosts[removedIndex])
                let reopened = try OfflineSessionCacheSQLite(url: sqlite).loadSnapshot()
                XCTAssertTrue(reopened.sessionIDs(hostID: hosts[removedIndex]).isEmpty, trial.label)
                XCTAssertEqual(reopened.cachedSession(hostID: survivor, sessionID: sessionID), original.cachedSession(hostID: survivor, sessionID: sessionID), trial.label)
                XCTAssertEqual(reopened.cachedSessionMetadata(hostID: survivor, sessionID: sessionID), original.cachedSessionMetadata(hostID: survivor, sessionID: sessionID), trial.label)
            } catch { XCTFail("\(trial.label) migration: \(error)"); return }
        }
    }

    func testRetriesAndLateAcknowledgementsKeepDurableIntentAndAdmissionIsolated() throws {
        let run = try HistoryStressRun()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for trial in run.trials {
            var random = trial.random
            let url = root.appendingPathComponent("\(trial.index).json")
            let text = "unsent-\(random.int(in: 0...99999))-🌿"
            let ids = [
                SessionRequestIdentity(hostID: "a|b", sessionID: "c", action: .turn(text: text)),
                SessionRequestIdentity(hostID: "a", sessionID: "b|c", action: .turn(text: text)),
                SessionRequestIdentity(hostID: "a|b", sessionID: "c", action: .turnAttachments(text: text, attachmentIds: ["a", "b"])),
            ]
            let admission: RACPTurnAdmission? = random.bool() ? .queue : nil
            do {
                let store = SessionRequestKeyStore(fileURL: url)
                let attempts = try ids.map { try store.prepare($0, admission: admission) }
                XCTAssertEqual(Set(attempts.map(\.idempotencyKey)).count, ids.count, trial.label)
                let restarted = SessionRequestKeyStore(fileURL: url)
                let target = random.int(in: 0...(ids.count - 1))
                for index in ids.indices {
                    let retried = try restarted.prepareSubmission(ids[index], admission: admission == nil ? .queue : nil)
                    XCTAssertTrue(retried.isRetry, trial.label)
                    XCTAssertEqual(retried.attempt, attempts[index], trial.label)
                }
                try restarted.acknowledge(attempts[target])
                let replacement = try store.prepareSubmission(ids[target], admission: admission)
                XCTAssertFalse(replacement.isRetry, trial.label)
                XCTAssertNotEqual(replacement.attempt.idempotencyKey, attempts[target].idempotencyKey, trial.label)
                try restarted.acknowledge(attempts[target])
                for index in ids.indices {
                    XCTAssertEqual(try restarted.prepare(ids[index]), index == target ? replacement.attempt : attempts[index], trial.label)
                }
                let persisted = try String(contentsOf: url, encoding: .utf8)
                XCTAssertFalse(persisted.contains(text), trial.label)
            } catch { XCTFail("\(trial.label) pending request: \(error)"); return }
        }
    }

    func testLogEnableFilterAndRestartPreserveExactlyTheAcceptedMessages() throws {
        let run = try HistoryStressRun()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        for trial in run.trials {
            var random = trial.random
            let directory = root.appendingPathComponent("\(trial.index)")
            let levels: [PILogLevel] = [.debug, .info, .warn]
            var logger = PILogger(directoryURL: directory)
            var expected: [String] = []
            let count = trial.index == 0 ? 65 : random.int(in: 10...65)
            for step in 0..<count {
                let enabled = step == 0 || (step > 1 && random.bool())
                let threshold = step == 0 ? 0 : random.int(in: 0...2)
                let level = random.int(in: 0...2)
                let message = "record-\(step)-\(trial.index)"
                logger.configure(.init(isEnabled: enabled, level: levels[threshold], timeFormat: random.pick(PILogTimeFormat.allCases)))
                logger.log(level: levels[level], category: "History", message: message)
                if enabled && level >= threshold { expected.append(message) }
                if step == count / 2 {
                    logger.flushSync()
                    logger = PILogger(directoryURL: directory)
                }
            }
            logger.flushSync()
            let rows = logger.storedRecords()
            XCTAssertEqual(rows.map(\.message), expected, trial.label)
            let merged = PILogRecordMerge.merge(stored: rows, recent: logger.recentRecords())
            XCTAssertEqual(merged.map(\.message), expected, trial.label)
            XCTAssertEqual(Set(merged.map(\.id)).count, expected.count, trial.label)
        }
    }
}
