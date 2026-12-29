import XCTest
@testable import PIiOSCore

final class HostV2WireTests: XCTestCase {
    func testProviderTurnAndExtensionSnapshotsDecodeAcrossWireVersions() {
        XCTAssertNoThrow(try checkProviderDecodesMaskedProtocolField())
        XCTAssertNoThrow(try checkTurnStartDefaultsAcceptedForV2AndHonoursExplicitV1Value())
        XCTAssertNoThrow(try checkSnapshotStateAndHistoryDistinguishUnrunUnknownAndCurrentTurns())
    }

    private func checkProviderDecodesMaskedProtocolField() throws {
        let json = """
        {
          "id":"p1","name":"Mock","vendorKey":"mock","type":"openai_compatible",
          "protocol":"openai_completions","baseUrl":"https://example.com/v1",
          "authKind":"api_key","hasApiKey":true,"apiKeyMask":"sk-…1234",
          "isDefault":true,"models":[],"createdAt":"2026-01-01T00:00:00Z",
          "updatedAt":"2026-01-01T00:00:00Z"
        }
        """
        let provider = try JSONDecoder().decode(RACPV2Provider.self, from: Data(json.utf8))
        XCTAssertEqual(provider.protocolName, "openai_completions")
        XCTAssertEqual(provider.apiKeyMask, "sk-…1234")
        XCTAssertTrue(provider.hasApiKey)
    }

    func testMethodInventoryIncludesEveryV2Family() throws {
        let api = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../pi-adaptor/docs/api").standardizedFileURL
        guard FileManager.default.fileExists(atPath: api.path) else {
            throw XCTSkip("Host contract requires the pi-adaptor submodule")
        }
        typealias Object = [String: Any]
        func document(_ name: String) throws -> Object {
            let data = try Data(contentsOf: api.appendingPathComponent("pi-adaptor.\(name).json"))
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? Object)
        }
        func method(_ definition: Object) throws -> String {
            let properties = try XCTUnwrap(definition["properties"] as? [String: Object])
            return try XCTUnwrap(properties["method"]?["const"] as? String)
        }
        let defs = try XCTUnwrap(document("schema")["$defs"] as? [String: Object])
        let requests = try XCTUnwrap(defs["request"]?["oneOf"] as? [Object]).map(method)
        let examples = try XCTUnwrap(document("golden")["requests"] as? [Object])
        let golden = try examples.map { try XCTUnwrap($0["method"] as? String) }
        XCTAssertEqual(requests.sorted(), golden.sorted())
        XCTAssertEqual(requests.count, Set(requests).count)

        let initialized = try method(XCTUnwrap(defs["initializedNotification"]))
        // HostService also dispatches this optional method outside the request union.
        let expected = Set(requests).union([initialized, "session/suggest-title"])
        XCTAssertEqual(RACPMethod.allCases.map(\.rawValue).sorted(), expected.sorted())
    }

    /// v2 `turn/start` 的冻结响应体只有 `turn`（见 golden），不带 v1 的 `accepted`。
    /// 客户端必须容忍缺失字段，否则发送会以 “数据丢失” 的 DecodingError 失败。
    private func checkTurnStartDefaultsAcceptedForV2AndHonoursExplicitV1Value() throws {
        let json = """
        {"turn":{"id":"t1","sessionId":"s1","status":"running"}}
        """
        let result = try JSONDecoder().decode(RACPTurnStartResult.self, from: Data(json.utf8))
        XCTAssertTrue(result.accepted)
        XCTAssertEqual(result.turn.id, "t1")
        XCTAssertEqual(result.turn.status, "running")
        // v1 旧 PI-adaptor 仍会带 `accepted`，显式值必须被尊重。
        let legacy = """
        {"accepted":false,"turn":{"id":"t2"}}
        """
        let rejected = try JSONDecoder().decode(RACPTurnStartResult.self, from: Data(legacy.utf8))
        XCTAssertFalse(rejected.accepted)
        XCTAssertEqual(rejected.turn.id, "t2")
    }
}
