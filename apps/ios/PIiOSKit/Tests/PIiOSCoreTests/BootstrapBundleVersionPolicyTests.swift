import XCTest

@testable import PIiOSCore

final class BootstrapBundleVersionPolicyTests: XCTestCase {
    func testWarnsOnlyForAnOlderParseableBundledRelease() {
        let client = PIAdaptorRelease.clientReleaseVersion
        let pinned = PIAdaptorRelease.releaseVersion
        let cases: [(app: String?, bundled: String, warns: Bool)] = [
            (client, pinned, false), (client, "0.0.2", true), ("99.0.0", pinned, true),
            ("0.0.3", "0.0.3", false), ("v0.0.3", "0.0.3", false), ("0.0.3", "0.0.2", true),
            (nil, "0.0.3", false), ("  ", "0.0.3", false), ("0.0.3 beta", "0.0.2", false),
        ]
        for (app, bundled, warns) in cases {
            let warning = BootstrapBundleVersionPolicy.fallbackWarning(appVersion: app, bundledReleaseVersion: bundled)
            XCTAssertEqual(warning != nil, warns, "App=\(String(reflecting: app)), bundled=\(bundled)")
            if let warning, let app {
                XCTAssertTrue(warning.contains(app), warning)
                XCTAssertTrue(warning.contains(bundled), warning)
                XCTAssertTrue(warning.contains("内置"), warning)
            }
        }
    }
}
