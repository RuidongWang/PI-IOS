import Foundation
import XCTest
@testable import PIiOSCore

final class TurnReportTests: XCTestCase {
    func testExecutionSuccessDoesNotProveTestsPassedOrPermitAnotherTurn() throws {
        let failed = #"{"turn":{"id":"first","sessionId":"same","status":"completed"},"state":"ready","evidence":{"coverage":"partial","files":[{"path":"src/main.ts","kind":"modified"}],"verification":{"status":"failed","passed":2,"failed":1,"skipped":0,"suites":1}}}"#
        func decode(_ json: String) throws -> TurnReport { try JSONDecoder().decode(TurnReport.self, from: Data(json.utf8)) }
        let report = try decode(failed)
        XCTAssertTrue(report.turn.canAccept)
        XCTAssertTrue(report.valid(sessionID: "same", turnID: "first"))
        XCTAssertEqual(report.evidence?.verification.status, .failed)
        XCTAssertFalse(report.valid(sessionID: "same", turnID: "second"))
        XCTAssertFalse(report.valid(sessionID: "other", turnID: "first"))
        for invalid in [failed.replacingOccurrences(of: "src/main.ts", with: "../key"),
                        failed.replacingOccurrences(of: "\"status\":\"failed\"", with: "\"status\":\"passed\""),
                        failed.replacingOccurrences(of: "completed", with: "running")] {
            XCTAssertFalse(try decode(invalid).valid(sessionID: "same", turnID: "first"))
        }
    }
}
