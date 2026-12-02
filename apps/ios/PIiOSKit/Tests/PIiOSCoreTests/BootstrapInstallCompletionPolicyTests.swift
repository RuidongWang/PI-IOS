import XCTest

@testable import PIiOSCore

final class BootstrapInstallCompletionPolicyTests: XCTestCase {
    func testPersistenceDeterminesInstallCompletion() {
        XCTAssertEqual(
            BootstrapInstallCompletionPolicy.disposition(
                persisted: false,
                saveError: "disk full"
            ),
            .failed(reason: "disk full")
        )
        XCTAssertEqual(
            BootstrapInstallCompletionPolicy.disposition(
                persisted: false,
                saveError: nil
            ),
            .failed(reason: "无法保存服务器记录。")
        )
        XCTAssertEqual(
            BootstrapInstallCompletionPolicy.disposition(
                persisted: true,
                saveError: "ignored"
            ),
            .succeeded
        )
    }
}
