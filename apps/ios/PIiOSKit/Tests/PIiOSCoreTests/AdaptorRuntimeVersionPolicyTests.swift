import XCTest
@testable import PIiOSCore

/// 运行版本兼容性口径：期望值取 App 内置版本，服务器「更新」不要求用户重装。
final class AdaptorRuntimeVersionPolicyTests: XCTestCase {
    private let bundled = PIAdaptorRelease.releaseVersion

    func testOnlyMatchingRuntimesAtOrAboveTheNumericMinimumAreCompatible() {
        // 「服务器更新不要求重装」：显式钉住内置版本，本用例只验证相对关系，
        // 不能随包内 PI-adaptor 版本号变化而失效（曾因写死 0.0.4 在升到 0.0.5 后误报）。
        let versions = [
            ("0.0.4", "0.0.3", true), ("0.1.0", "0.0.4", true), ("1.0.0", "0.1.0", true),
            ("0.0.10", "0.0.9", true), ("0.0.9", "0.0.10", false), ("0.0.3", "0.0.3.0", true),
        ]
        for (actual, minimum, expected) in versions {
            XCTAssertEqual(AdaptorRuntimeVersionPolicy.isCompatible(
                serverName: "pi-adaptor", serverVersion: actual, bundledVersion: minimum
            ), expected, "\(actual) >= \(minimum)")
        }
        // 真实内置版本：同版本必须兼容（不提示重装）。
        for version in [bundled, "v\(bundled)", "\(bundled)-beta"] {
            XCTAssertTrue(AdaptorRuntimeVersionPolicy.isCompatible(serverName: "pi-adaptor", serverVersion: version),
                          version)
        }

        let cases = [("pi-adaptor", "0.0.2"), ("pi-adaptor", "fixture-only"), ("pi-adaptor", ""), ("pi-host", bundled)]
        for (name, version) in cases {
            let actual = "\(name) \(version)"
            XCTAssertFalse(AdaptorRuntimeVersionPolicy.isCompatible(serverName: name, serverVersion: version), actual)
            let message = AdaptorRuntimeVersionPolicy.mismatchMessage(serverName: name, serverVersion: version)
            XCTAssertTrue(message.contains("期望 pi-adaptor \(bundled)"), actual)
            XCTAssertTrue(message.contains("实际 \(actual)"), actual)
            XCTAssertTrue(message.contains("请重新安装 PI-adaptor"), actual)
        }
    }
}
