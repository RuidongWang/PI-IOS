import CryptoKit
import Foundation
import XCTest
@testable import PIiOSCore

final class TaskNotificationRouteTests: XCTestCase {
    func testLocatorMatchesOnlyPairedDeviceAndNeverAcceptsActions() throws {
        let deviceID = "paired-phone"
        let prefix = SHA256.hash(data: Data(deviceID.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let locator = UUID()
        let base = "pi-ios://task/\(prefix)/\(locator.uuidString.lowercased())"
        let route = try XCTUnwrap(TaskNotificationRoute(url: XCTUnwrap(URL(string: base))))
        XCTAssertEqual(route.id, locator)
        XCTAssertTrue(route.matches(deviceID: deviceID))
        XCTAssertFalse(route.matches(deviceID: "other"))
        for invalid in [base + "?allow=true", base + "#approve", base + "/", base + "/deny", base + "?host=example.org",
                        base.replacingOccurrences(of: "//task", with: "//user@task"),
                        base.replacingOccurrences(of: "//task", with: "//task:80"),
                        base.replacingOccurrences(of: prefix, with: "../other"),
                        base.replacingOccurrences(of: "pi-ios:", with: "https:")] {
            XCTAssertNil(TaskNotificationRoute(url: try XCTUnwrap(URL(string: invalid))))
        }
    }
}
