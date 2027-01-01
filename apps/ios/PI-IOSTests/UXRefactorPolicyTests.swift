import XCTest
import PIiOSCore
import PIiOSNet
@testable import PI_IOS

final class UXRefactorPolicyTests: XCTestCase {
    func testToolReviewAndResultSummariesExposeRiskDiffAndExecutionEvidence() {
        checkApprovalRiskClassifierCategorizesReadOnlyStandardAndHighRisk()
        checkTurnArtifactSummaryExtractsFilesCommandsErrorsAndDuration()
        checkToolOutputDiffDetectionAndClassification()
    }

    private func checkApprovalRiskClassifierCategorizesReadOnlyStandardAndHighRisk() {
        let readOnly = ApprovalRiskClassifier.assess(toolName: "read", commandOrPreview: "/tmp/a.swift")
        XCTAssertEqual(readOnly.level, .readOnly)

        let readOnlyBash = ApprovalRiskClassifier.assess(toolName: "bash", commandOrPreview: "$ git status")
        XCTAssertEqual(readOnlyBash.level, .readOnly)
        XCTAssertFalse(readOnlyBash.summaryLine.contains("只读"), "副标题不得与只读标签重复")

        let standardBash = ApprovalRiskClassifier.assess(toolName: "bash", commandOrPreview: "$ swift test")
        XCTAssertEqual(standardBash.level, .standard)

        let mutatedBash = ApprovalRiskClassifier.assess(toolName: "bash", commandOrPreview: "$ echo test > out.txt")
        XCTAssertEqual(mutatedBash.level, .standard)

        let highRiskRm = ApprovalRiskClassifier.assess(toolName: "bash", commandOrPreview: "$ rm -rf /tmp/build")
        XCTAssertEqual(highRiskRm.level, .highRisk)

        let highRiskPush = ApprovalRiskClassifier.assess(toolName: "bash", commandOrPreview: "$ git push --force origin main")
        XCTAssertEqual(highRiskPush.level, .highRisk)
    }

    private func checkTurnArtifactSummaryExtractsFilesCommandsErrorsAndDuration() {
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

    private func checkToolOutputDiffDetectionAndClassification() {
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
}

extension HostSaveIntentTests {
    func checkParsedSSHCommandHandlesCommonFormats() {
        let standard = ParsedSSHCommand.parse("ssh ubuntu@192.168.1.20 -p 2222")
        XCTAssertEqual(standard, ParsedSSHCommand(username: "ubuntu", host: "192.168.1.20", port: 2222))

        let compactPort = ParsedSSHCommand.parse("ssh -p2200 root@dev.example.com")
        XCTAssertEqual(compactPort, ParsedSSHCommand(username: "root", host: "dev.example.com", port: 2200))

        let bareHostPort = ParsedSSHCommand.parse("admin@10.0.0.5:2022")
        XCTAssertEqual(bareHostPort, ParsedSSHCommand(username: "admin", host: "10.0.0.5", port: 2022))

        XCTAssertNil(ParsedSSHCommand.parse("   "))
    }
}

extension UXRefactorPolicyTests {
    @MainActor
    func testCanSteerIsFalseForFinishedTurnAndQuickThinkingConfigureAppliesLevel() async throws {
        let session = SessionController(requestKeys: SessionRequestKeyStore(fileURL: nil))
        let idleSummary = try RACPSessionSummary.decoded(from: .object([
            "id": .string("S1"),
            "title": .string("Test"),
            "projectId": .string("P1"),
            "status": .string("idle"),
        ]))
        let completedTurn = try RACPTurnRef.decoded(from: .object([
            "id": .string("turn_done"),
            "sessionId": .string("S1"),
            "status": .string("completed"),
        ]))
        let finishedView = RACPSessionView(
            sessionId: "S1",
            summary: idleSummary,
            items: [],
            activeItems: [],
            queuedTurns: [],
            pendingApprovals: [],
            expiredApprovalIds: [],
            cursor: nil,
            revision: 1,
            replayComplete: true,
            hasMoreHistory: false,
            runningTurnId: "turn_done",
            activeTurn: completedTurn
        )
        session.isOnline = true
        session.installViewForTesting(finishedView, sessionId: "S1")
        session.runningTurnId = "turn_done"
        session.draftText = "补充一句"
        XCTAssertFalse(session.canSteerDraft, "已结束的 turn 不可再提示引导")

        // 快捷思考档位切换：即使尚未通过完整配置页水合 thinkingSupport，也应正确应用请求档位。
        let boundSummary = try RACPSessionSummary.decoded(from: .object([
            "id": .string("S1"),
            "title": .string("Test"),
            "projectId": .string("P1"),
            "status": .string("idle"),
            "providerId": .string("prv_alpha"),
            "modelId": .string("alpha-pro"),
            "thinkingLevel": .string("low"),
        ]))
        let idleView = RACPSessionView(
            sessionId: "S1",
            summary: boundSummary,
            items: [],
            activeItems: [],
            queuedTurns: [],
            pendingApprovals: [],
            expiredApprovalIds: [],
            cursor: nil,
            revision: 1,
            replayComplete: true,
            hasMoreHistory: false,
            runningTurnId: nil
        )
        session.configureUITestSnapshots(["S1": idleView])
        session.installViewForTesting(idleView, sessionId: "S1")
        session.runningTurnId = nil
        session.selectedProviderId = "prv_alpha"
        session.selectedModelId = "alpha-pro"
        session.thinkingLevel = .low
        XCTAssertTrue(session.thinkingSupport.declared.isEmpty)

        await session.configure(thinkingLevel: .high)
        XCTAssertEqual(session.thinkingLevel, .high)

        let support = ThinkingLevelSupport(declared: [.low, .medium, .high], defaultLevel: .low)
        await session.configure(
            providerId: "prv_alpha",
            modelId: "alpha-pro",
            thinkingLevel: .medium,
            thinkingSupport: support
        )
        XCTAssertEqual(session.thinkingLevel, .medium)
        XCTAssertEqual(session.thinkingSupport, support)
    }

    func testSettingsRoutesDirectHierarchyAndDeduplicatedParents() {
        let hostID = UUID()

        // 设置根一级目录直达直返，不再绕过服务器列表页。
        XCTAssertNil(SettingsRoute.servers.parent)
        XCTAssertNil(SettingsRoute.models.parent)
        XCTAssertNil(SettingsRoute.skills.parent)
        XCTAssertNil(SettingsRoute.sessionDefaults.parent)
        XCTAssertNil(SettingsRoute.tokenActivity(hostID).parent)
        XCTAssertNil(SettingsRoute.preferences.parent)
        XCTAssertNil(SettingsRoute.logs.parent)

        let providerID = "prv_alpha"
        XCTAssertEqual(SettingsRoute.models.chain, [.models])
        XCTAssertEqual(SettingsRoute.skills.chain, [.skills])
        XCTAssertEqual(SettingsRoute.modelProvider(providerID).chain, [.models, .modelProvider(providerID)])
        XCTAssertEqual(SettingsRoute.modelsCatalog.chain, [.models, .modelsCatalog])
        XCTAssertEqual(SettingsRoute.adaptorProviders.chain, [.models, .adaptorProviders])
        XCTAssertEqual(SettingsRoute.editServer(hostID).chain, [.servers, .editServer(hostID)])
        XCTAssertEqual(SettingsRoute.appearance.chain, [.preferences, .appearance])

        // 会话缺模型深链直达 `.models`，返回直接回到设置根。
        let intent = SettingsNavigationIntent(destination: .models)
        XCTAssertEqual(intent.path(applyingTo: []), [.models])
        XCTAssertEqual(intent.path(applyingTo: [.models, .modelsCatalog]), [.models])
    }
}
