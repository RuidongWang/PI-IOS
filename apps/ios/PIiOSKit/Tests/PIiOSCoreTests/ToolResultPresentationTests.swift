import XCTest

@testable import PIiOSCore

final class ToolResultPresentationTests: XCTestCase {
    func testToolInputAndOutputPreviewsRespectContentAndPreparationBudgets() {
        checkPreviewAndSummaryRespectByteLimitsAndMeaningfulText()
        checkFourMiBPreparationStaysUnderTwoHundredMilliseconds()
        checkPreviewFormatsCommandsAndJSONAndBoundsMissingOrLongInput()
        XCTAssertNoThrow(try ToolItemFrameChecks().checkCompletedToolFramesExposeResultNameAndCommittedPreviewID())
        XCTAssertNoThrow(try ToolItemFrameChecks().checkStreamingBodyAccumulatesDeltasAndSurvivesEmptyCompletion())
    }

    private func checkPreviewAndSummaryRespectByteLimitsAndMeaningfulText() {
        let limit = 32 * 1024
        let prefix = String(repeating: "a", count: limit - 1)
        let cases: [(String, String, String, Bool)] = [
            ("short result", "ok", "ok", false),
            ("large ASCII result", String(repeating: "a", count: 4 * 1024 * 1024), prefix + "a", true),
            ("scalar straddles byte limit", prefix + "界tail", prefix, true),
        ]
        for (scenario, text, expected, truncated) in cases {
            let view = ToolResultPresentation(text: text)
            XCTAssertEqual(view.preview, expected, scenario)
            XCTAssertEqual(view.originalUTF8Bytes, text.utf8.count, scenario)
            XCTAssertEqual(view.previewUTF8Bytes, expected.utf8.count, scenario)
            XCTAssertEqual(view.isTruncated, truncated, scenario)
            XCTAssertEqual(view.truncationNotice != nil, truncated, scenario)
        }

        do {
            let fenced = "\n\n```bash\n$ ls -la\n```\nfirst real line\nsecond line"
            let cases: [(String, String, Int?, String?)] = [
                ("fenced", fenced, nil, "$ ls -la"),
                ("fenced with truncation", fenced, 3, "$ l…"),
                ("leading whitespace", "\n  \n  hello world  \nsecond", nil, "hello world"),
                ("empty", "", nil, nil),
                ("whitespace only", "   \n\n", nil, nil),
                ("zero characters", "ok", 0, nil),
                ("long line", String(repeating: "a", count: 200), 20, String(repeating: "a", count: 20) + "…"),
            ]
            for (scenario, text, limit, expected) in cases {
                let view = ToolResultPresentation(text: text)
                if let limit {
                    XCTAssertEqual(view.summary(maxCharacters: limit), expected, scenario)
                } else {
                    XCTAssertEqual(view.summary(), expected, scenario)
                }
            }
        }

        let accents = String(repeating: "\u{0301}", count: 2048)
        let oversizedGrapheme = ToolResultPresentation(text: "a" + accents + "\nnext line")
        XCTAssertNil(oversizedGrapheme.summary())
        let boundary = ToolResultPresentation(text: String(repeating: "a", count: 4096) + "\u{0301}")
        XCTAssertEqual(boundary.summary(maxCharacters: 4096), String(repeating: "a", count: 4095))

        let text = String(repeating: "界", count: 1366)
        let presentation = ToolResultPresentation(text: text)
        XCTAssertEqual(presentation.summary(maxCharacters: 1366), String(repeating: "界", count: 1365))
        XCTAssertLessThanOrEqual(presentation.summary(maxCharacters: 1364)?.utf8.count ?? .max, 4096)
        XCTAssertEqual(presentation.summary(maxCharacters: 1364)?.last, "…")

        let beyondWindow = ToolResultPresentation(text: String(repeating: " ", count: 4096) + "meaningful")
        XCTAssertNil(beyondWindow.summary())
    }

    private func checkFourMiBPreparationStaysUnderTwoHundredMilliseconds() {
        let text = String(repeating: "0123456789abcdef", count: 256 * 1024)
        let clock = ContinuousClock()
        var maximum = Duration.zero

        for _ in 0..<10 {
            let elapsed = clock.measure {
                _ = ToolResultPresentation(text: text)
            }
            maximum = max(maximum, elapsed)
        }

        XCTAssertLessThan(maximum, .milliseconds(200), "最慢一次：\(maximum)")
    }
}
