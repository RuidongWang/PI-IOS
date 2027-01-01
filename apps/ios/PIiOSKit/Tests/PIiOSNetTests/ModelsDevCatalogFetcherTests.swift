import Foundation
import PIHistoryTestSupport
import XCTest
import PIiOSCore
@testable import PIiOSNet

final class ModelsDevCatalogFetcherTests: XCTestCase {
    private static let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    private static let validData = Data(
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

    func testFetchReturnsParsedCatalogAndMetadataOnHTTP200() async throws {
        let fetcher = ModelsDevCatalogFetcher(
            http: StubHTTP(result: .success((Self.validData, 200))),
            now: { Self.fixedDate }
        )
        let result = try await fetcher.fetch()
        XCTAssertEqual(result.data, Self.validData)
        XCTAssertEqual(result.catalog.providerCount, 1)
        XCTAssertEqual(result.catalog.modelCount, 1)
        XCTAssertNotNil(result.catalog.match(modelId: "example-downloaded"))
        XCTAssertEqual(
            result.metadata,
            ModelsDevCatalogMetadata(
                updatedAt: Self.fixedDate,
                providerCount: 1,
                modelCount: 1,
                sourceURL: ModelsDevCatalogFetcher.remoteURL.absoluteString
            )
        )
    }

    func testFetchMapsHTTPValidationAndTransportErrors() async {
        let responseCases: [(Data, Int, ModelsDevCatalogFetchError)] = [
            (Data(), 503, .httpStatus(503)),
            (Data("{}".utf8), 200, .emptyCatalog),
            (Data("not-json".utf8), 200, .invalidCatalog),
        ]
        for (body, status, expected) in responseCases {
            let fetcher = ModelsDevCatalogFetcher(http: StubHTTP(result: .success((body, status))))
            do {
                _ = try await fetcher.fetch()
                XCTFail("Expected \(expected)")
            } catch let error as ModelsDevCatalogFetchError {
                XCTAssertEqual(error, expected)
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }

        let transportCases: [(ModelsDevCatalogHTTPError, ModelsDevCatalogFetchError)] = [
            (.timedOut, .timedOut),
            (.cancelled, .cancelled),
            (.network, .network),
            (.invalidResponse, .invalidResponse),
        ]
        for (httpError, expected) in transportCases {
            let fetcher = ModelsDevCatalogFetcher(http: StubHTTP(result: .failure(httpError)))
            do {
                _ = try await fetcher.fetch()
                XCTFail("Expected \(expected)")
            } catch let error as ModelsDevCatalogFetchError {
                XCTAssertEqual(error, expected)
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
    }
}

private struct StubHTTP: ModelsDevCatalogHTTP {
    let result: Result<(Data, Int), ModelsDevCatalogHTTPError>

    func data(for url: URL) async throws -> (Data, Int) {
        try result.get()
    }
}
