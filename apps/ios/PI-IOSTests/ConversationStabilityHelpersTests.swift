import CoreGraphics
import UIKit
import UniformTypeIdentifiers
import XCTest

@testable import PI_IOS

final class ConversationStabilityHelpersTests: XCTestCase {
#if DEBUG
    func testOrderedIDProbeDetectsMissingDuplicateAndReorderedItems() {
        let ids = (1...1_500).map { "identity-\($0)" }
        let baseline = ConversationStabilityIdentity.digest(orderedItemIDs: ids)
        XCTAssertEqual(baseline.count, 16)
        XCTAssertEqual(baseline, ConversationStabilityIdentity.digest(orderedItemIDs: ids))
        XCTAssertNotEqual(baseline, ConversationStabilityIdentity.digest(orderedItemIDs: Array(ids.dropLast())))
        var duplicated = ids
        duplicated[750] = duplicated[749]
        XCTAssertEqual(duplicated.count, ids.count, "same count must not hide duplicate IDs")
        XCTAssertNotEqual(baseline, ConversationStabilityIdentity.digest(orderedItemIDs: duplicated))
        var reordered = ids
        reordered.swapAt(749, 750)
        XCTAssertNotEqual(baseline, ConversationStabilityIdentity.digest(orderedItemIDs: reordered))
        XCTAssertEqual(ConversationStabilityIdentity.digest(orderedItemIDs: []), "e3b0c44298fc1c14")
    }
#endif

    @MainActor
    func testPagingAndRestorePreserveReadingPositionsAndVisibleAnchors() {
        checkCachedPreviewIsBoundedAndIncludesOldReadingAnchor()
        checkVisibleAnchorRegistrationAndRestorationUseMatchingViewportGeometry()
        checkPagingAndRestoreFailurePreserveReadingPositionUntilApplied()
    }

    private func checkCachedPreviewIsBoundedAndIncludesOldReadingAnchor() {
        let range = ConversationPreviewWindow.range(count: 3_500, anchorIndex: 2_500)
        XCTAssertEqual(range.count, 80)
        XCTAssertTrue(range.contains(2_500))
        XCTAssertEqual(ConversationPreviewWindow.range(count: 3_500, anchorIndex: nil), 0..<80)
        XCTAssertEqual(ConversationPreviewWindow.range(count: 3_500, anchorIndex: 3_499), 3_420..<3_500)
        XCTAssertEqual(ConversationPreviewWindow.range(count: 3, anchorIndex: 99), 0..<3)
        XCTAssertEqual(ConversationPreviewWindow.range(count: 0, anchorIndex: 0), 0..<0)
        XCTAssertEqual(ConversationPreviewWindow.range(count: 3_500, anchorIndex: 2_500, limit: 160).count, 160)
    }

    @MainActor
    private func checkVisibleAnchorRegistrationAndRestorationUseMatchingViewportGeometry() {
        checkViewportMeasurementUnregistersOnlyItsOwnAnchor()
        XCTAssertTrue(ConversationViewportGeometry.isAnchorAlignedAtViewportTop(measuredMinY: 0))
        XCTAssertTrue(ConversationViewportGeometry.isAnchorAlignedAtViewportTop(measuredMinY: 1.5))
        XCTAssertFalse(ConversationViewportGeometry.isAnchorAlignedAtViewportTop(measuredMinY: 20))

        let row = CGRect(x: 0, y: 10, width: 150, height: 40)
        let lowerRow = row.offsetBy(dx: 0, dy: 1)
        let entries = [("B", row), ("C", row), ("A", row), ("0", lowerRow)]
        for order in [entries, Array(entries.reversed())] {
            let frames = Dictionary(uniqueKeysWithValues: order)
            XCTAssertEqual(ConversationViewportGeometry.firstVisibleItemID(frames: frames, viewportBottom: 200), "A")
        }

        let cases: [(CGFloat, CGFloat, CGFloat)] = [
            (-107.666667, 107.666668, 0),
            (-106.166667, 107.666667, 1.5),
        ]
        for (previousY, previousHeight, anchorY) in cases {
            let frames = [
                "15": CGRect(x: 0, y: previousY, width: 300, height: previousHeight),
                "16": CGRect(x: 0, y: anchorY, width: 300, height: 107.666667),
            ]
            XCTAssertTrue(ConversationViewportGeometry.isAnchorAlignedAtViewportTop(measuredMinY: anchorY))
            XCTAssertEqual(ConversationViewportGeometry.firstVisibleItemID(frames: frames, viewportBottom: 600),
                           "16", "The previous row must be excluded with anchor y=\(anchorY)")
        }

        let adjustedTopInset: CGFloat = 20
        let anchorContentMinY: CGFloat = 180
        let contentOffsetY = ConversationViewportGeometry.restoreContentOffsetY(
            anchorContentMinY: anchorContentMinY,
            adjustedTopInset: adjustedTopInset
        )

        XCTAssertEqual(contentOffsetY, 160)
        XCTAssertEqual(
            ConversationViewportGeometry.viewportMinY(contentMinY: anchorContentMinY, contentOffsetY: contentOffsetY),
            adjustedTopInset,
            "UIKit conversion is distinct from SwiftUI named-space visual frames"
        )
    }

    private func checkPagingAndRestoreFailurePreserveReadingPositionUntilApplied() {
        let viewportY = ConversationViewportGeometry.viewportMinY(
            contentMinY: ConversationViewportGeometry.pagingContentMinY(
                anchorMinY: 359,
                topSpacing: 0
            ),
            contentOffsetY: 100
        )
        let correctedContentTop = ConversationViewportGeometry.pagingContentMinY(
            anchorMinY: 359,
            topSpacing: 12
        )

        XCTAssertEqual(
            correctedContentTop,
            371,
            "content top sits 12pt below the padded row top"
        )
        XCTAssertEqual(
            correctedContentTop - viewportY,
            112,
            "the offset must move with the 12pt spacer so the preserved item keeps its visual top"
        )

        XCTAssertTrue(ConversationPagingPositionOutcome.applied.recordsVisiblePosition)
        XCTAssertTrue(ConversationPagingPositionOutcome.notInserted.recordsVisiblePosition)
        XCTAssertFalse(ConversationPagingPositionOutcome.unapplied.recordsVisiblePosition)
        XCTAssertFalse(ConversationPagingPositionOutcome.cancelled.recordsVisiblePosition)

        XCTAssertTrue(ConversationRestoreOutcome.timedOut.preservesSavedPosition)
        XCTAssertTrue(ConversationRestoreOutcome.timedOut.offersLocalRetry)
        XCTAssertFalse(ConversationRestoreOutcome.confirmed.preservesSavedPosition)
        XCTAssertFalse(ConversationRestoreOutcome.confirmed.offersLocalRetry)
        XCTAssertTrue(ConversationRestoreOutcome.cancelled.preservesSavedPosition)
        XCTAssertFalse(ConversationRestoreOutcome.cancelled.offersLocalRetry)
    }

    @MainActor
    private func checkViewportMeasurementUnregistersOnlyItsOwnAnchor() {
        let measurement = ConversationViewportMeasurement()
        let anchor = UIView()
        let otherAnchor = UIView()

        measurement.register(anchor, itemID: "row")
        XCTAssertEqual(measurement.registeredAnchorCount, 1)

        measurement.unregister(otherAnchor, itemID: "row")
        XCTAssertEqual(measurement.registeredAnchorCount, 1)

        measurement.unregister(anchor, itemID: "row")
        XCTAssertEqual(measurement.registeredAnchorCount, 0)
    }
}

extension AttachmentImageLoaderTests {
    func checkShareFormatKeepsConcreteTypeAndNormalizesFilename() {
        let cases: [(String, AttachmentShareFormat, String, String)] = [
            ("image/png", .png, "capture.png", "capture.png"),
            ("image/jpeg", .jpeg, "capture.png", "capture.jpg"),
            ("image/webp", .webp, "capture", "capture.webp"),
        ]
        for (mime, expected, filename, normalized) in cases {
            XCTAssertEqual(AttachmentShareFormat(mimeType: mime, fileName: "photo.bin"), expected, mime)
            XCTAssertEqual(expected.normalizedFileName(filename), normalized, mime)
        }
        XCTAssertEqual(
            AttachmentShareFormat(mimeType: "", fileName: "photo.PNG"),
            .png
        )

        XCTAssertEqual(UTType.png, AttachmentShareFormat.png.contentType)
        XCTAssertEqual(UTType.jpeg, AttachmentShareFormat.jpeg.contentType)
        XCTAssertEqual(
            AttachmentShareFormat.webp.contentType.preferredMIMEType,
            "image/webp"
        )
        XCTAssertNotEqual(UTType.image, AttachmentShareFormat.png.contentType)
    }
}
