import XCTest

@testable import PIiOSCore

final class BootstrapBundleVersionPolicyTests: XCTestCase {
    func testClientOnlyReleaseAcceptsItsPinnedHostButWarnsOnUnplannedDrift() {
        XCTAssertNil(BootstrapBundleVersionPolicy.fallbackWarning(
            appVersion: PIAdaptorRelease.clientReleaseVersion, bundledReleaseVersion: PIAdaptorRelease.releaseVersion
        ))
        XCTAssertNotNil(BootstrapBundleVersionPolicy.fallbackWarning(
            appVersion: PIAdaptorRelease.clientReleaseVersion, bundledReleaseVersion: "0.0.2"
        ))
        XCTAssertNotNil(BootstrapBundleVersionPolicy.fallbackWarning(
            appVersion: "99.0.0", bundledReleaseVersion: PIAdaptorRelease.releaseVersion
        ))
    }

    func testWarnsOnlyForAnOlderParseableBundledRelease() throws {
        let cases: [(String?, String)] = [
            ("0.0.3", "0.0.3"), ("v0.0.3", "0.0.3"),
            (nil, "0.0.3"), ("  ", "0.0.3"), ("0.0.3 beta", "0.0.2"),
        ]
        for (app, bundled) in cases {
            XCTAssertNil(BootstrapBundleVersionPolicy.fallbackWarning(appVersion: app, bundledReleaseVersion: bundled),
                         "App=\(String(reflecting: app)), bundled=\(bundled)")
        }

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
