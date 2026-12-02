import XCTest

@testable import PIiOSCore

/// 本机默认模型写入规则：显式选择 > 原默认 > 同一 provider 内转移 > 首条导入。
/// 规则与 UI 交互分开测试，避免只能在模拟器 UI 测试里验证。
final class ProviderDefaultModelRecorderTests: XCTestCase {
    func testDefaultSelectionPrecedenceAndOwnership() {
        func check(
            explicit: String? = nil, previous: String? = nil,
            models: [String] = ["first", "second"], serverDefault: Bool = false, onlyProvider: Bool = false,
            expected: String?, line: UInt = #line
        ) {
            let selected = ProviderDefaultModelRecorder.resolvedDefaultModelID(
                explicit: explicit, previous: previous, models: models.map(spec),
                serverDefaultSet: serverDefault, isOnlyProviderOnHost: onlyProvider
            )
            XCTAssertEqual(selected, expected, line: line)
        }

        check(explicit: "second", previous: "first", expected: "second")
        check(previous: "first", expected: "first")
        check(serverDefault: true, expected: nil)
        check(previous: "removed", models: ["remaining-a", "remaining-b"], expected: "remaining-a")
        check(serverDefault: true, onlyProvider: true, expected: "first")
        check(models: [], serverDefault: true, onlyProvider: true, expected: nil)
        check(explicit: "ghost", models: ["first"], expected: nil)
    }

    private func spec(_ id: String) -> ProviderModelSpec {
        ProviderModelSpec(
            id: id,
            contextWindow: 128_000,
            maxTokens: 8_192,
            thinkingLevels: []
        )
    }
}
