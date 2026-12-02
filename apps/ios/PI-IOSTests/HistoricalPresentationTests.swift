import CoreGraphics
import PIHistoryTestSupport
import XCTest
@testable import PI_IOS

final class HistoricalPresentationTests: XCTestCase {
    @MainActor
    func testAppearanceChangesPersistInTheirOwnDomainAndSurviveRestart() throws {
        let domain = "pi-history-appearance-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        for trial in try HistoryStressRun().trials {
            var random = trial.random
            defaults.set("unknown-\(trial.index)", forKey: AppearanceMode.storageKey)
            let store = AppearanceStore(defaults: defaults)
            XCTAssertEqual(store.mode, .system, trial.label)
            let choices: [AppearanceMode] = [.dark, .light, .system]
            for mode in choices + (0..<4).map({ _ in random.pick(choices) }) {
                store.mode = mode
                XCTAssertEqual(defaults.string(forKey: AppearanceMode.storageKey), mode.rawValue, trial.label)
                XCTAssertEqual(AppearanceStore(defaults: defaults).mode, mode, trial.label)
            }
        }
    }

    func testCachedPreviewAlwaysContainsTheSavedRowWithinBudget() throws {
        for trial in try HistoryStressRun().trials {
            var random = trial.random
            for count in [0, 1, 79, 80, 81, 3_500, random.int(in: 1...50_000)] {
                let budget = random.pick([0, 1, 80, 160, count, random.int(in: 1...200)])
                let anchors: [Int?] = [nil, -1, 0, count - 1, count, random.int(in: 0...count)]
                for anchor in anchors {
                    let window = ConversationPreviewWindow.range(count: count, anchorIndex: anchor, limit: budget)
                    let evidence = "\(trial.label) count=\(count) budget=\(budget) anchor=\(String(describing: anchor))"
                    XCTAssertEqual(window.count, min(budget, count), evidence)
                    XCTAssertGreaterThanOrEqual(window.lowerBound, 0, evidence)
                    XCTAssertLessThanOrEqual(window.upperBound, count, evidence)
                    if let anchor, (0..<count).contains(anchor), budget > 0 {
                        XCTAssertTrue(window.contains(anchor), evidence)
                    } else {
                        XCTAssertEqual(window.lowerBound, 0, evidence)
                    }
                }
            }
        }
    }

    func testRestoredAndPrependedRowsKeepTheirVisualAnchor() throws {
        for trial in try HistoryStressRun().trials {
            var random = trial.random
            let anchor = CGFloat(random.int(in: 1...20_000))
            let inset = CGFloat(random.int(in: 0...120))
            let height = CGFloat(random.int(in: 5...900))
            let residual = CGFloat(random.int(in: -4...4)) / 2
            let insertedHeight = CGFloat(random.int(in: 0...12_000))
            let spacing = CGFloat(random.int(in: 0...32))
            let offset = ConversationViewportGeometry.restoreContentOffsetY(anchorContentMinY: anchor, adjustedTopInset: inset)
            XCTAssertEqual(ConversationViewportGeometry.viewportMinY(contentMinY: anchor, contentOffsetY: offset), inset, trial.label)
            let nextTop = ConversationViewportGeometry.pagingContentMinY(anchorMinY: anchor + insertedHeight, topSpacing: spacing)
            XCTAssertEqual(ConversationViewportGeometry.viewportMinY(contentMinY: nextTop, contentOffsetY: offset + insertedHeight + spacing), inset, trial.label)
            let frames = [
                "prior": CGRect(x: 0, y: residual - height, width: 320, height: height),
                "anchor": CGRect(x: 0, y: residual, width: 320, height: height),
                "next": CGRect(x: 0, y: residual + height, width: 320, height: height),
            ]
            XCTAssertTrue(ConversationViewportGeometry.isAnchorAlignedAtViewportTop(measuredMinY: residual), trial.label)
            XCTAssertEqual(ConversationViewportGeometry.firstVisibleItemID(frames: frames, viewportBottom: 700), "anchor", trial.label)
        }
    }

    func testSharedImageTypeAndFileExtensionAgree() throws {
        for trial in try HistoryStressRun().trials {
            var random = trial.random
            let stem = random.pick(["照片", "sample.2", "图像🟦", "a b"])
            let suffix = random.pick(["jpg", "PNG", "WebP", "bin"])
            for (mime, ext) in [("png", "png"), ("jpeg", "jpg"), ("webp", "webp")] {
                let value = random.bool() ? " IMAGE/\(mime.uppercased())\n" : "image/\(mime)"
                let original = "\(stem).\(suffix)"
                let format = AttachmentShareFormat(mimeType: value, fileName: original)
                XCTAssertEqual(format.normalizedFileName(original), "\(stem).\(ext)", trial.label)
                XCTAssertEqual(format.contentType.preferredMIMEType, "image/\(mime)", trial.label)
            }
        }
    }

    func testOldSceneCallbacksCannotAcknowledgeTheNextProbe() throws {
        for trial in try HistoryStressRun().trials {
            var random = trial.random
            let probe = UIResponsivenessProbe(threshold: 0.25)
            var now = Double(random.int(in: 0...100))
            probe.start(now: now)
            guard case .dispatch(let old) = probe.tick(now: now) else { XCTFail(trial.label); continue }
            now += Double(random.int(in: 1...32)) / 8
            probe.stop()
            XCTAssertNil(probe.acknowledge(old, now: now), trial.label)
            probe.start(now: now)
            guard case .dispatch(let current) = probe.tick(now: now) else { XCTFail(trial.label); continue }
            XCTAssertNil(probe.acknowledge(old, now: now), trial.label)
            let delay = Double(random.int(in: 2...32)) / 8
            XCTAssertEqual(probe.tick(now: now + delay), .delayed(milliseconds: delay * 1_000), trial.label)
            XCTAssertEqual(probe.tick(now: now + delay), .idle, trial.label)
            XCTAssertEqual(probe.acknowledge(current, now: now + delay), delay * 1_000, trial.label)
            XCTAssertNil(probe.acknowledge(current, now: now + delay), trial.label)
        }
    }
}
