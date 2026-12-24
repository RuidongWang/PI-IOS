import Foundation
import XCTest
@testable import PIiOSCore

final class BootstrapDirectTrustTests: XCTestCase {
    func testDirectTrustReadValidationAndCleanupAreAttemptScoped() throws {
        do {
            let trust = try BootstrapDirectTrust.parse(
                data: Data(validJSON.utf8),
                expectedAttemptId: "boot_test"
            )
            XCTAssertEqual(trust.schemaVersion, 1)
            XCTAssertEqual(trust.hostId, "host_uuid")
            XCTAssertEqual(trust.certificateSHA256, String(repeating: "a", count: 64))
            XCTAssertEqual(trust.attemptId, "boot_test")
            XCTAssertLessThan(trust.notBefore, trust.notAfter)
        } catch {
            XCTFail("ValidTrustMetadataParsesStrictly: \(error)")
        }

        let invalid: [(String, Data)] = [
            ("fingerprint", Data(validJSON.replacingOccurrences(of: String(repeating: "a", count: 64), with: "ABC").utf8)),
            ("extra field", Data(validJSON.replacingOccurrences(
                of: "\"schemaVersion\":1,", with: "\"schemaVersion\":1,\"endpoint\":\"wss://untrusted\","
            ).utf8)),
            ("boolean schema", Data(validJSON.replacingOccurrences(of: "\"schemaVersion\":1", with: "\"schemaVersion\":true").utf8)),
            ("oversized", Data(repeating: 0x20, count: 4097)),
            ("invalid UTF-8", Data([0xFF])),
        ]
        XCTAssertThrowsError(try BootstrapDirectTrust.parse(data: Data(validJSON.utf8), expectedAttemptId: "older_attempt"))
        for (reason, data) in invalid {
            XCTAssertThrowsError(try BootstrapDirectTrust.parse(data: data, expectedAttemptId: "boot_test"), reason)
        }

        let read = BootstrapRemoteCommand.readDirectTrust(attemptId: "boot_test")
        for component in ["direct-trust.json", "stat -c %u", "stat -c %a", "stat -c %s", "4096", "[ ! -L"] {
            XCTAssertTrue(read.contains(component), component)
        }
        let clear = BootstrapRemoteCommand.clearDirectTrust(attemptId: "boot_test")
        for component in ["direct-trust.json", "boot_test", "rm -f"] {
            XCTAssertTrue(clear.contains(component), component)
        }
    }

    private let validJSON = """
    {"schemaVersion":1,"attemptId":"boot_test","hostId":"host_uuid","certificateSha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","notBefore":"2026-11-05T00:00:00Z","notAfter":"2028-02-08T00:00:00Z"}
    """
}
