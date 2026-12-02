import CryptoKit
import Foundation
import PIHistoryTestSupport
import PIiOSCore
import PIiOSNet
import XCTest
@testable import PI_IOS

@MainActor
final class HistoricalAppStateTests: XCTestCase {
    private let hostIDs = [UUID(uuidString: "00000000-0000-4000-8000-000000000010")!,
                           UUID(uuidString: "00000000-0000-4000-8000-000000000020")!]

    func testOutOfOrderDraftsRespectHostDeletionAndConnectionGenerations() async throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let cache = SessionCacheStore(offlineCacheLimit: 200, inMemory: .init())
            let client = UUID(uuidString: "00000000-0000-4000-8000-000000000030")!
            let hosts = hostIDs
            let session = "shared-\(trial.index)"
            var expected: [UUID: String] = [:]
            var generation = 0
            for step in 0..<10 {
                let host = hosts[step < 2 ? step : random.int(in: 0...1)]
                generation += 1
                cache.updateContext(clientID: client, generation: generation, hostID: host, sessionID: session, active: true)
                let lease = OfflineSessionCacheWriteLease(clientID: client, connectionGeneration: generation, hostID: host, sessionID: session)
                let count = random.int(in: 2...6)
                var permits = try (0..<count).map { _ in try XCTUnwrap(cache.permit(for: lease, draft: true), trial.label) }
                var texts = (0..<count).map { "\(trial.index)-\(step)-\($0) 🧪" }
                let scenario = step < 2 ? 0 : (step < 7 ? step - 2 : random.int(in: 0...4))
                let label = "\(trial.label) step=\(step) scenario=\(scenario) permits=\(count)"
                switch scenario {
                case 0:
                    expected[host] = texts.last
                case 1:
                    cache.abandon(permits.removeLast())
                    texts.removeLast()
                    expected[host] = texts.last
                case 2:
                    cache.updateContext(clientID: client, generation: generation + 1, hostID: host, sessionID: session, active: true)
                case 3:
                    cache.removeSessions(hostID: host, sessionIDs: [session])
                    expected[host] = nil
                default:
                    cache.updateContext(clientID: client, generation: generation, hostID: host, sessionID: "other", active: true)
                    expected[host] = texts.last
                }
                var pending = Array(permits.indices)
                while !pending.isEmpty {
                    let index = pending.remove(at: random.int(in: 0...pending.count - 1))
                    cache.saveDraft(sessionID: session, hostID: host, text: texts[index], idempotencyKey: texts[index], permit: permits[index])
                }
                guard case .committed = await cache.flush() else { return XCTFail("draft barrier failed: \(label)") }
                for knownHost in hosts {
                    let draft = cache.cachedSession(hostID: knownHost, sessionID: session)?.draft
                    XCTAssertEqual(draft?.text, expected[knownHost], label)
                    XCTAssertEqual(draft?.idempotencyKey, expected[knownHost], label)
                }
            }
        }
    }

    func testDeletedSessionOrProjectCannotReappearThroughLateScrollWrites() async throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let stateURL = directory.appendingPathComponent(StateFile.fileName)
            let host = hostIDs[0], otherHost = hostIDs[1]
            let session = "shared-\(random.int(in: 0...1024))"
            let project = "project-\(random.int(in: 0...16))"
            let now = Date(timeIntervalSince1970: TimeInterval(random.int(in: 1...100_000)))
            let hosts = [host, otherHost].map {
                HostRecord(id: $0, name: "fixture", host: "fixture.invalid", port: 22, username: "fixture",
                           authKind: .password, createdAt: now, isCurrent: $0 == host)
            }
            let bindings = hosts.map {
                StoredSessionBinding(hostID: $0.id, sessionID: session, projectID: project, titleOverride: "title",
                                     messageCount: random.int(in: 1...1000), isPinned: true, pinOrder: 3,
                                     lastOpenedAt: now, lastActivityAt: now, lastKnownRevision: 42, isUnread: true, updatedAt: now)
            }
            let state = PersistedState(hosts: hosts, lastSessionId: session, lastProjectId: project,
                                       sessionBindings: bindings, lastSessionByHost: [host.uuidString: session, otherHost.uuidString: session])
            let connection = ConnectionModel(cacheStoreOverride: SessionCacheStore(offlineCacheLimit: 200, inMemory: .init()))
            let app = AppModel(seed: state, stateFileURL: stateURL, connectionOverride: connection)
            let count = random.int(in: 4...12)
            let deleteAt = random.int(in: 1...count - 2)
            var otherPosition: ConversationReadingPosition?
            for step in 0..<count {
                let item = "row-\(step)-\(random.int(in: 0...100))"
                let nearBottom = random.bool()
                app.rememberReadingPosition(hostID: host, sessionID: session, lastVisibleItemID: item, isNearBottom: nearBottom)
                app.rememberReadingPosition(hostID: otherHost, sessionID: session, lastVisibleItemID: " \(item) ", isNearBottom: nearBottom)
                otherPosition = .init(lastVisibleItemID: item, isNearBottom: nearBottom)
                if step == deleteAt {
                    if trial.index.isMultiple(of: 2) {
                        app.deleteSessionLocally(hostID: host, sessionID: session)
                    } else {
                        XCTAssertTrue(app.deleteProjectLocally(hostID: host, projectID: project, name: "fixture"), trial.label)
                    }
                }
            }
            let saved = await app.flushPersistentState()
            XCTAssertTrue(saved, trial.label)
            let persisted = StateFile.load(from: stateURL).state
            let tombstone = try XCTUnwrap(persisted.sessionBindings.first { $0.hostID == host && $0.sessionID == session }, trial.label)
            XCTAssertTrue(tombstone.isDeleted && tombstone.isArchived, trial.label)
            XCTAssertFalse(tombstone.isUnread || tombstone.isPinned, trial.label)
            XCTAssertNil(tombstone.titleOverride, trial.label)
            XCTAssertNil(tombstone.messageCount, trial.label)
            XCTAssertNil(tombstone.lastKnownRevision, trial.label)
            XCTAssertNil(tombstone.pinOrder, trial.label)
            XCTAssertNil(tombstone.lastOpenedAt, trial.label)
            XCTAssertNil(persisted.lastSessionByHost[host.uuidString], trial.label)
            XCTAssertEqual(persisted.lastSessionByHost[otherHost.uuidString], session, trial.label)
            XCTAssertEqual(persisted.sessionBindings.first { $0.hostID == otherHost }, bindings[1], trial.label)
            let positions = try XCTUnwrap(ReadingPositionStore.load(from: app.readingPositionsFileURL), trial.label)
            XCTAssertNil(positions[host.uuidString]?[session], trial.label)
            XCTAssertEqual(positions[otherHost.uuidString]?[session], otherPosition, trial.label)
        }
    }

    func testStalePortChecksCannotPublishAfterANewConnectionIntent() async throws {
        let run = try HistoryStressRun()
        let model = ConnectionModel(cacheStoreOverride: SessionCacheStore(offlineCacheLimit: 200, inMemory: .init()))
        let hosts = hostIDs
        for trial in run.trials {
            var random = trial.random
            for step in 0..<12 {
                let selected = random.int(in: 0...1)
                let host = hosts[selected]
                let intent = random.int(in: 0...100_000)
                let replaceHost = step < 4 ? step.isMultiple(of: 2) : random.bool()
                let supersede = step < 4 ? step >= 2 : random.bool()
                let sampledPort = random.int(in: 1...65_535)
                let port: Int? = step < 4 || random.bool() ? nil : random.pick([1, 22, 65_535, sampledPort])
                model.cacheHostID = host
                model.connectionIntentGeneration = intent
                model.state = .online
                let result = await model.portForConnection(hostID: host, intent: intent) {
                    if replaceHost { model.cacheHostID = hosts[1 - selected] }
                    if supersede { model.connectionIntentGeneration += 1 }
                    return port
                }
                let current = !replaceHost && !supersede
                let label = "\(trial.label) step=\(step) hostReplaced=\(replaceHost) intentExpired=\(supersede)"
                XCTAssertEqual(result, current ? port : nil, label)
                XCTAssertEqual(model.state.isOnline, !current || port != nil, label)
            }
        }
    }

    func testFrozenSendsAndLateCancellationsCannotReplaceTheLatestSelection() async throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let controller = SessionController(requestKeys: SessionRequestKeyStore(fileURL: nil))
            let original = "origin-\(trial.index)"
            var snapshot = RACPSessionView.empty
            snapshot.sessionId = original
            controller.bind(client: nil, online: true)
            controller.installViewForTesting(snapshot, sessionId: original)
            controller.draftText = "draft-\(random.int(in: 0...9999))"
            let intent = try XCTUnwrap(controller.makeSendIntent(), trial.label)
            let count = random.int(in: 2...14)
            var destinations: [String] = []
            for step in 0..<count {
                let destination = "destination-\(step)-\(random.int(in: 0...1000))"
                controller.prepareToOpen(sessionId: destination)
                if !destinations.isEmpty {
                    controller.cancelPendingAttach(for: random.pick(destinations))
                }
                destinations.append(destination)
                XCTAssertEqual(controller.openingSessionID, destination, trial.label)
                XCTAssertTrue(controller.isAttaching, trial.label)
                XCTAssertFalse(controller.canInterrupt, trial.label)
                XCTAssertFalse(controller.sendAdmission.isAllowed, trial.label)
            }
            let newestDraft = "latest-\(random.int(in: 0...9999))"
            controller.draftText = newestDraft
            await controller.send(expected: intent)
            XCTAssertEqual(controller.draftText, newestDraft, trial.label)
            XCTAssertTrue(controller.notice?.contains("本次发送已取消") == true, trial.label)
            XCTAssertEqual(controller.openingSessionID, destinations.last, trial.label)
            controller.cancelPendingAttach(for: destinations.last)
            XCTAssertFalse(controller.isAttaching, trial.label)
            XCTAssertNil(controller.openingSessionID, trial.label)
        }
    }

    func testAttachmentShortReadsDeliverOriginalBytesOrAClassifiedFailure() async throws {
        let run = try HistoryStressRun()
        let loader = AttachmentImageLoader()
        for trial in run.trials {
            var random = trial.random
            let size = trial.index == 0 ? 0 : random.int(in: 3...1536)
            let data = Data((0..<size).map { _ in UInt8(random.int(in: 0...255)) })
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            let partSize = random.int(in: 1...max(1, size / 3))
            let scenario = trial.index % 4
            let attachment = RACPV2Attachment(id: "item-\(trial.index)", sessionId: "session", kind: "input",
                                              fileName: "fixture.png", mimeType: "image/png", byteLength: size,
                                              sha256: scenario == 3 ? String(repeating: "0", count: 64) : digest,
                                              state: "ready", createdAt: "2026-01-01T00:00:00Z")
            let expectedErrors: [AttachmentImageError?] = [nil, .invalidMetadata, .invalidChunk, .invalidDigest]
            let label = "\(trial.label) scenario=\(scenario) size=\(size) chunk=\(partSize)"
            do {
                let result = try await loader.original(attachment: attachment) { offset, length in
                    guard offset >= 0, offset <= size, length > 0 else { throw AttachmentImageError.invalidMetadata }
                    let end = min(size, offset + min(length, partSize))
                    var returned = attachment
                    if scenario == 1 && offset > 0 { returned.sessionId = "other" }
                    return .init(attachment: returned, dataBase64: data.subdata(in: offset..<end).base64EncodedString(),
                                 eof: end == size || (scenario == 2 && offset == 0))
                }
                XCTAssertNil(expectedErrors[scenario], label)
                XCTAssertEqual(result, data, label)
            } catch {
                XCTAssertNotNil(expectedErrors[scenario], label)
                XCTAssertEqual(error as? AttachmentImageError, expectedErrors[scenario], label)
            }
        }
    }
}
