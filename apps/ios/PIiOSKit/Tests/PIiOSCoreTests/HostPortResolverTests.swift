import XCTest

@testable import PIiOSCore

final class HostPortResolverTests: XCTestCase {
    func testResolvePicksFirstValidPort() {
        let cases: [(String, Int?)] = [
            ("19445\n44271\n", 19445),
            ("not-a-port\n0\n70000\n 8080 \n", 8080),
            ("\n  \nnope\n", nil),
        ]
        for (stdout, expected) in cases {
            XCTAssertEqual(HostPortResolver.resolve(stdout: stdout), expected, String(reflecting: stdout))
        }
    }

    func testDefaultProbeUsesOnlyPIAdaptor() {
        XCTAssertTrue(HostPortResolver.probeCommand.contains("--port"))
        XCTAssertTrue(HostPortResolver.probeCommand.contains("systemctl --user show pi-adaptor.service"))
        XCTAssertFalse(HostPortResolver.probeCommand.contains("pi-host\\.js"))
        XCTAssertFalse(HostPortResolver.probeCommand.contains(".pi-desktop/pi-host"))
        XCTAssertFalse(HostPortResolver.probeCommand.contains("systemctl --user show pi-host.service"))
    }

    func testLegacyProbeIsExplicitlySeparate() {
        XCTAssertTrue(HostPortResolver.legacyProbeCommand.contains("pi-host\\.js"))
        XCTAssertTrue(HostPortResolver.legacyProbeCommand.contains("systemctl --user show pi-host.service"))
    }
}
