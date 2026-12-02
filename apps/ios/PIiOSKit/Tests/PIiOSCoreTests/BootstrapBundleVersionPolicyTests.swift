import XCTest

@testable import PIiOSCore

final class BootstrapBundleVersionPolicyTests: XCTestCase {
    func testNoWarningWhenVersionMatchesOrCannotBeParsed() {
        let cases: [(String?, String)] = [
            ("0.0.3", "0.0.3"), ("v0.0.3", "0.0.3"),
            (nil, "0.0.3"), ("  ", "0.0.3"), ("0.0.3 beta", "0.0.2"),
        ]
        for (app, bundled) in cases {
            XCTAssertNil(BootstrapBundleVersionPolicy.fallbackWarning(appVersion: app, bundledReleaseVersion: bundled),
                         "App=\(String(reflecting: app)), bundled=\(bundled)")
        }
    }

    func testWarningWhenBundledReleaseLagsAppVersion() throws {
        let warning = try XCTUnwrap(
            BootstrapBundleVersionPolicy.fallbackWarning(
                appVersion: "0.0.3",
                bundledReleaseVersion: "0.0.2"
            )
        )
        XCTAssertTrue(warning.contains("0.0.3"), warning)
        XCTAssertTrue(warning.contains("0.0.2"), warning)
        XCTAssertTrue(warning.contains("内置"), warning)
    }

}
