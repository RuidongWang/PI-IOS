import Foundation
import PIHistoryTestSupport
import XCTest
import PIiOSCore
@testable import PIiOSNet

final class ModelsDevCatalogStoreTests: XCTestCase {
    private static let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
    private static let cacheFileName = "models.dev.api.json"
    private static let metadataFileName = "models.dev.api.meta.json"

    private static let bundledData = Data(
        """
        {
          "example": {
            "name": "Example",
            "models": {
              "example-chat": {
                "id": "example-chat",
                "name": "Example Chat",
                "reasoning": true,
                "reasoning_options": [{"type": "effort", "values": ["none", "high"]}],
                "limit": {"context": 32000, "output": 4096},
                "modalities": {"input": ["text", "image"], "output": ["text"]}
              }
            }
          }
        }
        """.utf8
    )

    private static let downloadedData = Data(
        """
        {
          "example": {
            "name": "Example",
            "models": {
              "example-downloaded": {
                "id": "example-downloaded",
                "name": "Example Downloaded",
                "reasoning": true,
                "reasoning_options": [{"type": "effort", "values": ["none", "high"]}],
                "limit": {"context": 64000, "output": 8192},
                "modalities": {"input": ["text", "image", "pdf"], "output": ["text"]}
              }
            }
          }
        }
        """.utf8
    )

    @MainActor
    func testMissingOrInvalidCacheUsesBundledCatalogWithAppropriateWarning() async {
        await assertAsyncNoThrow(checkLoadsBundledCatalogWhenNoCacheExists)
        await assertAsyncNoThrow(checkInvalidCacheFallsBackToBundledWithWarning)
    }

    @MainActor
    private func checkLoadsBundledCatalogWhenNoCacheExists() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = ModelsDevCatalogStore(
            cacheDirectory: directory,
            bundledData: Self.bundledData
        )
        await store.loadIfNeeded()

        XCTAssertEqual(store.snapshot.source, .bundled)
        XCTAssertEqual(store.snapshot.providerCount, 1)
        XCTAssertEqual(store.snapshot.modelCount, 1)
        XCTAssertNil(store.snapshot.warning)
        XCTAssertNotNil(store.catalog.match(modelId: "example-chat"))
    }

    @MainActor
    func testRefreshAndResetKeepDiskAndLiveCatalogInSync() async {
        await assertAsyncNoThrow(checkRefreshWritesCacheAndReplacesLiveCatalog)
        await assertAsyncNoThrow(checkResetToBundledRemovesDownloadedCache)
    }

    @MainActor
    private func checkRefreshWritesCacheAndReplacesLiveCatalog() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = ModelsDevCatalogStore(
            cacheDirectory: directory,
            bundledData: Self.bundledData,
            http: StubHTTP(result: .success((Self.downloadedData, 200))),
            now: { Self.fixedDate }
        )
        await store.loadIfNeeded()
        try await store.refresh()

        XCTAssertEqual(store.snapshot.source, .downloaded)
        XCTAssertEqual(store.snapshot.updatedAt, Self.fixedDate)
        XCTAssertEqual(store.snapshot.providerCount, 1)
        XCTAssertEqual(store.snapshot.modelCount, 1)
        XCTAssertNotNil(store.catalog.match(modelId: "example-downloaded"))
        XCTAssertNil(store.catalog.match(modelId: "example-chat"))

        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent(Self.cacheFileName).path
            )
        )
        let metadataURL = directory.appendingPathComponent(Self.metadataFileName)
        let metadata = try JSONDecoder.iso8601.decode(
            ModelsDevCatalogMetadata.self,
            from: Data(contentsOf: metadataURL)
        )
        XCTAssertEqual(metadata.updatedAt, Self.fixedDate)
        XCTAssertEqual(metadata.providerCount, 1)
        XCTAssertEqual(metadata.modelCount, 1)
        XCTAssertEqual(metadata.sourceURL, ModelsDevCatalogStore.remoteURL.absoluteString)

        let reloaded = ModelsDevCatalogStore(
            cacheDirectory: directory,
            bundledData: Self.bundledData
        )
        await reloaded.loadIfNeeded()
        XCTAssertEqual(reloaded.snapshot.source, .downloaded)
        XCTAssertEqual(reloaded.snapshot.updatedAt, Self.fixedDate)
        XCTAssertNotNil(reloaded.catalog.match(modelId: "example-downloaded"))
    }

    @MainActor
    private func checkInvalidCacheFallsBackToBundledWithWarning() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data("not-json".utf8).write(
            to: directory.appendingPathComponent(Self.cacheFileName)
        )

        let store = ModelsDevCatalogStore(
            cacheDirectory: directory,
            bundledData: Self.bundledData
        )
        await store.loadIfNeeded()

        XCTAssertEqual(store.snapshot.source, .bundled)
        XCTAssertTrue(store.snapshot.warning?.contains("缓存不可用") == true)
        XCTAssertNotNil(store.catalog.match(modelId: "example-chat"))
    }

    @MainActor
    func testFailedRefreshPreservesCatalogAndRejectsEmptyCache() async {
        await assertAsyncNoThrow(checkHTTPFailureKeepsExistingCatalog)
        await assertAsyncNoThrow(checkEmptyCatalogIsRejectedWithoutWritingCache)
    }

    @MainActor
    private func checkHTTPFailureKeepsExistingCatalog() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = ModelsDevCatalogStore(
            cacheDirectory: directory,
            bundledData: Self.bundledData,
            http: StubHTTP(result: .success((Data(), 503)))
        )
        await store.loadIfNeeded()

        do {
            try await store.refresh()
            XCTFail("503 应失败")
        } catch let error as ModelsDevCatalogStoreError {
            XCTAssertEqual(error, .httpStatus(503))
        }

        XCTAssertEqual(store.snapshot.source, .bundled)
        XCTAssertNotNil(store.catalog.match(modelId: "example-chat"))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent(Self.cacheFileName).path
            )
        )
    }

    @MainActor
    private func checkEmptyCatalogIsRejectedWithoutWritingCache() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = ModelsDevCatalogStore(
            cacheDirectory: directory,
            bundledData: Self.bundledData,
            http: StubHTTP(result: .success((Data("{}".utf8), 200)))
        )
        await store.loadIfNeeded()

        do {
            try await store.refresh()
            XCTFail("空目录应失败")
        } catch let error as ModelsDevCatalogStoreError {
            XCTAssertEqual(error, .emptyCatalog)
        }

        XCTAssertEqual(store.snapshot.source, .bundled)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent(Self.cacheFileName).path
            )
        )
    }

    @MainActor
    private func checkResetToBundledRemovesDownloadedCache() async throws {
        let directory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = ModelsDevCatalogStore(
            cacheDirectory: directory,
            bundledData: Self.bundledData,
            http: StubHTTP(result: .success((Self.downloadedData, 200)))
        )
        await store.loadIfNeeded()
        try await store.refresh()
        XCTAssertEqual(store.snapshot.source, .downloaded)

        try await store.resetToBundled()

        XCTAssertEqual(store.snapshot.source, .bundled)
        XCTAssertEqual(store.snapshot.providerCount, 1)
        XCTAssertNotNil(store.catalog.match(modelId: "example-chat"))
        XCTAssertNil(store.catalog.match(modelId: "example-downloaded"))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent(Self.cacheFileName).path
            )
        )
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent(Self.metadataFileName).path
            )
        )
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ModelsDevCatalogStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

private struct StubHTTP: ModelsDevCatalogHTTP {
    let result: Result<(Data, Int), ModelsDevCatalogHTTPError>

    func data(for url: URL) async throws -> (Data, Int) {
        try result.get()
    }
}

private extension JSONDecoder {
    static var iso8601: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
