import Foundation
import PIHistoryTestSupport
import XCTest

@testable import PIiOSCore

final class OfflineSessionCacheCipherTests: XCTestCase {
    func testHistoricalFailureAtAnyDraftSealRollsBackTheWholeBatch() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let host = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
        for trial in try HistoryStressRun().trials {
            var random = trial.random
            let count = random.int(in: 1...6)
            let failure = random.pick([1, count, random.int(in: 1...count)])
            var pendingFailure: Int?
            var calls = 0
            let url = directory.appendingPathComponent("\(trial.index).sqlite")
            let database = try OfflineSessionCacheSQLite(url: url) { text in
                calls += 1
                if calls == pendingFailure { return try OfflineCacheCipher.seal(text, key: nil) }
                return try OfflineCacheCipher.seal(text)
            }
            let original = OfflineSessionCacheSnapshot(drafts: (0..<count).map { index in
                OfflineSessionDraft(hostID: host, sessionId: "session-\(index)", text: "original-\(index)",
                                    idempotencyKey: "key-\(index)", updatedAt: Date(timeIntervalSince1970: Double(index)))
            })
            try database.save(original)
            var changed = original
            for index in changed.drafts.indices { changed.drafts[index].text = "new-\(trial.index)-\(index)-🟢" }
            calls = 0
            pendingFailure = failure
            let evidence = "\(trial.label) failed draft=\(failure)/\(count)"
            XCTAssertThrowsError(try database.saveChanges(from: original, to: changed), evidence) { error in
                XCTAssertEqual(error as? OfflineCacheEncryptionError, .unavailable, evidence)
            }
            func ordered(_ drafts: [OfflineSessionDraft]) -> [OfflineSessionDraft] {
                drafts.sorted { $0.sessionId < $1.sessionId }
            }
            XCTAssertEqual(try ordered(OfflineSessionCacheSQLite(url: url).loadSnapshot().drafts), ordered(original.drafts), evidence)
            pendingFailure = nil
            _ = try database.saveChanges(from: original, to: changed)
            XCTAssertEqual(try ordered(OfflineSessionCacheSQLite(url: url).loadSnapshot().drafts), ordered(changed.drafts), evidence)
        }
    }
}

extension OfflineSessionCacheFileTests {
    func checkOptionalAndLegacyTextRoundTripsWithoutExposingUnreadableCiphertext() {
        do {
            let secret = "构建日志里有敏感路径 /Users/me/secret"
            let sealed = try OfflineCacheCipher.seal(secret)
            XCTAssertTrue(sealed.hasPrefix("enc:v1:"))
            XCTAssertEqual(OfflineCacheCipher.open(sealed), secret)

            // 没有前缀的旧行必须按明文读回，保证旧缓存升级后仍可读。
            XCTAssertEqual(OfflineCacheCipher.open("legacy plaintext"), "legacy plaintext")

            XCTAssertNotEqual(sealed, secret)
        } catch {
            XCTFail("RoundTripsTextIncludingLegacyPlaintext: \(error)")
        }

        XCTAssertNil(try OfflineCacheCipher.seal(optional: nil))
        XCTAssertNil(OfflineCacheCipher.open(optional: nil))
        XCTAssertEqual(OfflineCacheCipher.open(optional: try OfflineCacheCipher.seal(optional: "t")), "t")

        // 结构像密文但无法解开：不得把密文当正文暴露出来。
        XCTAssertEqual(OfflineCacheCipher.open("enc:v1:not-valid-base64!!"), "")
        XCTAssertNil(OfflineCacheCipher.openOrNil("enc:v1:not-valid-base64!!"))
        XCTAssertEqual(OfflineCacheCipher.openOrNil("legacy plaintext"), "legacy plaintext")
    }

    func checkEncryptionFailureRollsBackAndCanRetry() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        var keyUnavailable = false
        let database = try OfflineSessionCacheSQLite(url: url) { text in
            if keyUnavailable { return try OfflineCacheCipher.seal(text, key: nil) }
            return try OfflineCacheCipher.seal(text)
        }
        let host = UUID()
        let original = OfflineSessionCacheSnapshot(drafts: [
            .init(hostID: host, sessionId: "session", text: "saved", idempotencyKey: "old", updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        ])
        try database.save(original)
        var changed = original
        changed.drafts[0].text = "sensitive replacement"
        keyUnavailable = true
        XCTAssertThrowsError(try database.saveChanges(from: original, to: changed)) {
            XCTAssertEqual($0 as? OfflineCacheEncryptionError, .unavailable)
        }
        XCTAssertEqual(try database.loadSnapshot(), original)
        keyUnavailable = false
        _ = try database.saveChanges(from: original, to: changed)
        XCTAssertEqual(try database.loadSnapshot(), changed)
    }
}
