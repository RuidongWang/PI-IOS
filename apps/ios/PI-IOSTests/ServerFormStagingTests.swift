import SwiftUI
import XCTest
@testable import PI_IOS

@MainActor
final class ServerFormStagingTests: XCTestCase {
    func testViewportPromotesOnlyVisibleRowsUntilScrollOrNextFrame() throws {
        guard #available(iOS 18.0, *) else { throw XCTSkip("ScrollGeometry requires iOS 18") }
        func viewport(top: CGFloat, offset: CGFloat, height: CGFloat) -> ServerFormViewport {
            ServerFormViewport(ScrollGeometry(
                contentOffset: CGPoint(x: 0, y: offset),
                contentSize: CGSize(width: 402, height: 847),
                contentInsets: EdgeInsets(top: top, leading: 0, bottom: 0, trailing: 0),
                containerSize: CGSize(width: 402, height: height)
            ))
        }

        let stages = ServerFormStages()
        stages.update(viewport(top: 0, offset: 0, height: 874))
        XCTAssertFalse(stages.route)
        stages.update(viewport(top: 116, offset: -116, height: 874))
        XCTAssertFalse(stages.route)
        stages.advance()
        XCTAssertTrue(stages.route && stages.authentication)
        XCTAssertFalse(stages.actions)
        stages.advance()
        XCTAssertTrue(stages.actions)

        let tall = ServerFormStages()
        tall.update(viewport(top: 116, offset: -116, height: 956))
        XCTAssertTrue(tall.route)
        XCTAssertFalse(tall.authentication || tall.actions)
        tall.update(viewport(top: 116, offset: -115, height: 956))
        tall.update(.initial)
        XCTAssertTrue(tall.route && tall.authentication && tall.actions)
    }
}
