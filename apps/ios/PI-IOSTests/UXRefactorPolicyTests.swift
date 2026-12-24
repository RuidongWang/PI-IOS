import XCTest
import PIiOSCore
@testable import PI_IOS

final class UXRefactorPolicyTests: XCTestCase {
    func testApprovalRiskClassifierCategorizesReadOnlyStandardAndHighRisk() {
        let readOnly = ApprovalRiskClassifier.assess(toolName: "read", commandOrPreview: "/tmp/a.swift")
        XCTAssertEqual(readOnly.level, .readOnly)

        let readOnlyBash = ApprovalRiskClassifier.assess(toolName: "bash", commandOrPreview: "$ git status")
        XCTAssertEqual(readOnlyBash.level, .readOnly)

        let standardBash = ApprovalRiskClassifier.assess(toolName: "bash", commandOrPreview: "$ swift test")
        XCTAssertEqual(standardBash.level, .standard)

        let mutatedBash = ApprovalRiskClassifier.assess(toolName: "bash", commandOrPreview: "$ echo test > out.txt")
        XCTAssertEqual(mutatedBash.level, .standard)

        let highRiskRm = ApprovalRiskClassifier.assess(toolName: "bash", commandOrPreview: "$ rm -rf /tmp/build")
        XCTAssertEqual(highRiskRm.level, .highRisk)

        let highRiskPush = ApprovalRiskClassifier.assess(toolName: "bash", commandOrPreview: "$ git push --force origin main")
        XCTAssertEqual(highRiskPush.level, .highRisk)
    }

    func testTurnArtifactSummaryExtractsFilesCommandsErrorsAndDuration() {
        let editPayload: JSONValue = .object([
            "id": .string("1"),
            "kind": .string("toolCall"),
            "role": .string("tool"),
            "toolName": .string("edit"),
            "status": .string("completed"),
            "durationMs": .integer(1200),
            "input": .object(["path": .string("/repo/apps/ios/AppRootView.swift")]),
        ])
        let editItem = RACPItem(id: "1", payload: editPayload)
        let bashPayload: JSONValue = .object([
            "id": .string("2"),
            "kind": .string("toolCall"),
            "role": .string("tool"),
            "toolName": .string("bash"),
            "status": .string("failed"),
            "isError": .bool(true),
            "durationMs": .integer(2800),
            "text": .string("ok"),
        ])
        let bashItem = RACPItem(id: "2", payload: bashPayload)
        let summary = TurnArtifactSummary.summarize([editItem, bashItem])
        XCTAssertEqual(summary.editedFiles, ["AppRootView.swift"])
        XCTAssertEqual(summary.commandCount, 1)
        XCTAssertEqual(summary.errorCount, 1)
        XCTAssertEqual(summary.totalDurationMs, 4000)
        XCTAssertTrue(summary.compactLine.contains("改 1 文件"))
        XCTAssertTrue(summary.compactLine.contains("1 条命令"))
        XCTAssertTrue(summary.compactLine.contains("1 失败"))
        XCTAssertTrue(summary.compactLine.contains("4s"))
    }

    func testToolOutputDiffDetectionAndClassification() {
        let diff = """
        diff --git a/File.swift b/File.swift
        --- a/File.swift
        +++ b/File.swift
        @@ -1,2 +1,2 @@
        -let old = 1
        +let next = 2
         let keep = 3
        """
        XCTAssertTrue(ToolOutputDiffLineKind.looksLikeDiff(diff))
        XCTAssertEqual(ToolOutputDiffLineKind.classify("@@ -1,2 +1,2 @@"), .hunk)
        XCTAssertEqual(ToolOutputDiffLineKind.classify("+let next = 2"), .addition)
        XCTAssertEqual(ToolOutputDiffLineKind.classify("-let old = 1"), .deletion)
        XCTAssertEqual(ToolOutputDiffLineKind.classify(" let keep = 3"), .context)
        XCTAssertFalse(ToolOutputDiffLineKind.looksLikeDiff("hello world\nall tests passed"))
    }

    func testParsedSSHCommandHandlesCommonFormats() {
        let standard = ParsedSSHCommand.parse("ssh ubuntu@192.168.1.20 -p 2222")
        XCTAssertEqual(standard, ParsedSSHCommand(username: "ubuntu", host: "192.168.1.20", port: 2222))

        let compactPort = ParsedSSHCommand.parse("ssh -p2200 root@dev.example.com")
        XCTAssertEqual(compactPort, ParsedSSHCommand(username: "root", host: "dev.example.com", port: 2200))

        let bareHostPort = ParsedSSHCommand.parse("admin@10.0.0.5:2022")
        XCTAssertEqual(bareHostPort, ParsedSSHCommand(username: "admin", host: "10.0.0.5", port: 2022))

        XCTAssertNil(ParsedSSHCommand.parse("   "))
    }
}
