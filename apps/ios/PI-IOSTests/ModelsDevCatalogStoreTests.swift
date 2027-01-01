import Foundation
import PIHistoryTestSupport
import XCTest
import PIiOSCore
import PIiOSNet
@testable import PI_IOS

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
    func testRefreshAndResetKeepTheLastUsableDiskOrBundledCatalog() async {
        await checkMissingOrInvalidCacheUsesBundledCatalogWithAppropriateWarning()
        await assertAsyncNoThrow(checkRefreshAndResetKeepDiskAndLiveCatalogInSync)
        await checkFailedRefreshPreservesCatalogAndRejectsEmptyCache()
    }

    @MainActor
    private func checkMissingOrInvalidCacheUsesBundledCatalogWithAppropriateWarning() async {
        for corrupt in [false, true] {
            await assertAsyncNoThrow {
                let directory = try self.makeTemporaryDirectory()
                defer { try? FileManager.default.removeItem(at: directory) }
                if corrupt {
                    try Data("not-json".utf8).write(to: directory.appendingPathComponent(Self.cacheFileName))
                }
                let store = ModelsDevCatalogStore(cacheDirectory: directory, bundledData: Self.bundledData)
                await store.loadIfNeeded()
                XCTAssertEqual(store.snapshot.source, .bundled)
                XCTAssertEqual(store.snapshot.providerCount, 1)
                XCTAssertEqual(store.snapshot.modelCount, 1)
                XCTAssertNotNil(store.catalog.match(modelId: "example-chat"))
                if corrupt {
                    XCTAssertTrue(store.snapshot.warning?.contains("缓存不可用") == true)
                } else {
                    XCTAssertNil(store.snapshot.warning)
                }
            }
        }
    }

    @MainActor
    private func checkRefreshAndResetKeepDiskAndLiveCatalogInSync() async throws {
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

        try await store.resetToBundled()

        XCTAssertEqual(store.snapshot.source, .bundled)
        XCTAssertEqual(store.snapshot.providerCount, 1)
        XCTAssertNotNil(store.catalog.match(modelId: "example-chat"))
        XCTAssertNil(store.catalog.match(modelId: "example-downloaded"))
        for name in [Self.cacheFileName, Self.metadataFileName] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path), name)
        }
    }

    @MainActor
    private func checkFailedRefreshPreservesCatalogAndRejectsEmptyCache() async {
        let cases: [(Data, Int, ModelsDevCatalogStoreError)] = [
            (Data(), 503, .httpStatus(503)), (Data("{}".utf8), 200, .emptyCatalog),
        ]
        for (body, status, expected) in cases {
            await assertAsyncNoThrow {
                let directory = try self.makeTemporaryDirectory()
                defer { try? FileManager.default.removeItem(at: directory) }
                let store = ModelsDevCatalogStore(
                    cacheDirectory: directory, bundledData: Self.bundledData,
                    http: StubHTTP(result: .success((body, status)))
                )
                await store.loadIfNeeded()
                do {
                    try await store.refresh()
                    XCTFail("Expected \(expected)")
                } catch let error as ModelsDevCatalogStoreError {
                    XCTAssertEqual(error, expected)
                }
                XCTAssertEqual(store.snapshot.source, .bundled)
                XCTAssertNotNil(store.catalog.match(modelId: "example-chat"))
                XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(Self.cacheFileName).path))
            }
        }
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
