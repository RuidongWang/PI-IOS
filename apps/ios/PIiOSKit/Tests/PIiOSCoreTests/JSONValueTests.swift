import Foundation
import XCTest
@testable import PIiOSCore

final class JSONValueTests: XCTestCase {
    func testGenericDecodingPreservesWireBytesKeysAndIntegerPrecision() {
        checkWireEqualityComparesAllStringAndKeyBytes()
        XCTAssertNoThrow(try checkWireIntegersRetainTheirOriginalValueAcrossGenericDecoding())
    }

    private func checkWireEqualityComparesAllStringAndKeyBytes() {
        let decomposed = "e\u{0301}"
        let composed = "\u{00e9}"
        XCTAssertNotEqual(JSONValue.string(decomposed), .string(composed))
        XCTAssertNotEqual(JSONValue.object([decomposed: .null]), .object([composed: .null]))
        XCTAssertNotEqual(
            JSONValue.object(["command": .array([.string(decomposed)])]),
            .object(["command": .array([.string(composed)])])
        )

        let prefix = String(repeating: "0123456789abcdef", count: 4_096) + "\u{0000}"
        let output = prefix + "a\u{0301}\u{0327}"
        let reordered = prefix + "a\u{0327}\u{0301}"
        let value = JSONValue.string(output)

        XCTAssertEqual(value, .string(output))
        XCTAssertEqual(value, .string(String(decoding: Array(output.utf8), as: UTF8.self)))
        XCTAssertNotEqual(value, .string(reordered))
        XCTAssertNotEqual(value, .string(prefix))
        XCTAssertEqual(JSONValue.string(""), .string(""))
    }

    private func checkWireIntegersRetainTheirOriginalValueAcrossGenericDecoding() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        let integers: [Int64] = [
            9_007_199_254_740_991, 9_007_199_254_740_992, 9_007_199_254_740_993,
            .max - 1_023, .max, .min, .min + 1,
        ]
        for integer in integers {
            let cursor = "{\"epoch\":\"epoch\",\"sequence\":\(integer)}"
            let value = try decoder.decode(JSONValue.self, from: Data(cursor.utf8))
            XCTAssertEqual(value.value(at: ["sequence"])?.intValue, Int(integer), cursor)
            XCTAssertEqual(try RACPCursor.decoded(from: value).sequence, Int(integer), cursor)
            XCTAssertTrue(String(decoding: try encoder.encode(value), as: UTF8.self).contains(":\(integer)"))
            XCTAssertEqual(try decoder.decode(JSONValue.self, from: encoder.encode(value)), value)
        }
        let ordinary = try decoder.decode(JSONValue.self, from: Data("[true,1,1.5]".utf8))
        XCTAssertEqual(ordinary, .array([.bool(true), .number(1), .number(1.5)]))
        XCTAssertEqual(JSONValue.integer(1), .number(1))
        XCTAssertNotEqual(JSONValue.integer(9_007_199_254_740_993), .number(9_007_199_254_740_992))
    }
}
