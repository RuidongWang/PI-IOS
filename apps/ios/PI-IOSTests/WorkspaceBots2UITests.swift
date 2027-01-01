#if DEBUG
import SwiftUI
import UIKit
import XCTest
import PIiOSCore
import PIiOSNet
@testable import PI_IOS

@MainActor
final class WorkspaceBots2UITests: XCTestCase {
    func testFullAccessDefaultsAndLiveEditsPreserveManualPreference() throws {
        let provider = try previewProvider()
        let defaults = WorkspaceBoard.TaskBudget(toolPolicy: .fullAccess, approvalMode: .ask, deliveryMode: .direct)
        let board = try makeTwoBotBoard(defaults: defaults)
        XCTAssertEqual(defaults.effectiveApprovalMode, .auto)
        XCTAssertEqual(WorkspaceTaskBudgetDefaults.normalized(defaults).approvalMode, .ask)
        var draft = WorkspaceTaskDraft(seed: .init(teamID: "pair", goal: "核对目标"), board: board, provider: provider, model: "m1")
        XCTAssertEqual(draft.toolPolicy, .fullAccess)
        XCTAssertEqual(draft.command(provider: provider, board: board).toolPolicy, .fullAccess)
        draft.toolPolicy = .coding
        XCTAssertEqual(draft.approvalMode, .ask)
        var edit = WorkspaceTaskDraft(seed: .init(runID: "run-pair"), board: board, provider: nil, model: "")
        edit.toolPolicy = .fullAccess
        XCTAssertTrue(edit.policyChanged)
        XCTAssertFalse(edit.changesRequirements)
        XCTAssertNil(edit.issue(board: board, provider: nil))
        let request = edit.command(provider: nil)
        XCTAssertEqual(request.toolPolicy?.rawValue, "full_access")
        XCTAssertNil(request.goal)
        let automatic = try makeTwoBotBoard(runAutomatic: true, toolPolicy: "coding")
        var restricted = WorkspaceTaskDraft(seed: .init(runID: "run-pair"), board: automatic, provider: nil, model: "")
        restricted.toolPolicy = .fullAccess
        XCTAssertNotNil(restricted.issue(board: automatic, provider: nil))
        let previous = try makeTwoBotBoard(toolPolicy: "full_access", approvalMode: "ask")
        XCTAssertEqual(previous.runs.first?.effectiveApprovalMode, .auto)
        var downgrade = WorkspaceTaskDraft(seed: .init(runID: "run-pair"), board: previous, provider: nil, model: "")
        XCTAssertFalse(downgrade.policyChanged)
        downgrade.toolPolicy = .coding
        XCTAssertEqual(downgrade.command(provider: nil).approvalMode, .ask)
    }

    func testLegacyComposerAndConfirmationUseSupportedFieldsOnly() throws {
        let provider = try previewProvider()
        let board = try makeTwoBotBoard()
        var draft = WorkspaceTaskDraft(seed: .init(goal: "检查接口", botID: "dev", dispatch: "direct"),
                                       board: board, provider: provider, model: "m1")
        XCTAssertNotNil(draft.issue(board: board, provider: provider, legacy: true))
        draft.criteria = "输出检查清单"
        draft.path = "src/notes.md"
        XCTAssertNotNil(draft.issue(board: board, provider: provider, legacy: true))
        draft.path = "notes.md"
        XCTAssertNil(draft.issue(board: board, provider: provider, legacy: true))
        let command = draft.command(provider: provider, board: board, legacy: true)
        XCTAssertNil(command.toolPolicy)
        XCTAssertNil(command.approvalMode)
        XCTAssertNil(command.deliveryMode)
        let run = try XCTUnwrap(board.runs.first)
        let choices = WorkspaceAcceptCopy.choices(for: run, legacy: true)
        XCTAssertEqual(choices.count, 1)
        XCTAssertNil(choices.first?.applyMode)
        let team = WorkspaceTaskDraft(seed: .init(teamID: "pair", goal: "验证"), board: board, provider: provider, model: "m1")
        XCTAssertNotNil(team.issue(board: board, provider: provider, legacy: true))
        XCTAssertNil(team.issue(board: board, provider: provider))
    }

    func testTaskDraftOptionalCriteriaTwoBotTeamsAndSubdirectoryPaths() throws {
        let provider = try previewProvider()
        let board = try makeTwoBotBoard()

        // Optional criteria (0 rules) + 2-bot fixed team.
        var fixed = WorkspaceTaskDraft(seed: .init(teamID: "pair", goal: "修复登录状态"), board: board, provider: provider, model: "m1")
        XCTAssertTrue(fixed.criteria.isEmpty)
        XCTAssertEqual(fixed.toolPolicy, .readOnly)
        XCTAssertEqual(fixed.approvalMode, .ask)
        XCTAssertEqual(fixed.deliveryMode, .direct)
        XCTAssertNil(fixed.issue(board: board, provider: provider), "0 criteria + 2-bot fixed team must be valid")
        let fixedCmd = fixed.command(provider: provider, board: board)
        XCTAssertEqual(fixedCmd.criteria, [])
        XCTAssertEqual(fixedCmd.toolPolicy, .readOnly)
        XCTAssertEqual(fixedCmd.approvalMode, .ask)
        XCTAssertEqual(fixedCmd.deliveryMode, .direct)

        // 2-bot role labeling: index 0 = coordinator, index 1 = reviewer.
        XCTAssertEqual(WorkspaceRoleKind.forIndex(0, memberCount: 2), .coordinator)
        XCTAssertEqual(WorkspaceRoleKind.forIndex(1, memberCount: 2), .reviewer)
        XCTAssertEqual(WorkspaceRoleKind.forIndex(1, memberCount: 3), .verifier)
        XCTAssertEqual(WorkspaceRoleKind.forIndex(2, memberCount: 3), .reviewer)

        // 2-bot chief team valid when non-parallel, rejected when parallel (requires >= 4).
        var chief = WorkspaceTaskDraft(seed: .init(teamID: "pair", goal: "核对文档", dispatch: "chief"), board: board, provider: provider, model: "m1")
        XCTAssertNil(chief.issue(board: board, provider: provider))
        chief.parallel = true
        XCTAssertNotNil(chief.issue(board: board, provider: provider), "parallel mode must still require >= 4 members")

        // Criteria limits: 1..10 valid, >10 rejected, duplicate rejected, >512 chars rejected.
        fixed.criteria = (1...10).map { "rule \($0)" }.joined(separator: "\n")
        XCTAssertNil(fixed.issue(board: board, provider: provider))
        fixed.criteria = (1...11).map { "rule \($0)" }.joined(separator: "\n")
        XCTAssertNotNil(fixed.issue(board: board, provider: provider))
        fixed.criteria = "dup\ndup"
        XCTAssertNotNil(fixed.issue(board: board, provider: provider))
        fixed.criteria = String(repeating: "a", count: 513)
        XCTAssertNotNil(fixed.issue(board: board, provider: provider))
        fixed.criteria = ""

        // Safe subdirectory paths accepted.
        for validPath in ["", "README.md", "src/feature/app.swift", "apps/ios/PI-IOS/Screens/Workspace/File.swift"] {
            fixed.path = validPath
            XCTAssertTrue(WorkspaceTaskDraft.isValidDeliveryPath(validPath), "expected valid path: \(validPath)")
            XCTAssertNil(fixed.issue(board: board, provider: provider), "expected no issue for path: \(validPath)")
        }

        // 16 segments allowed, 17 segments rejected.
        let sixteen = (1...16).map { "d\($0)" }.joined(separator: "/")
        let seventeen = (1...17).map { "d\($0)" }.joined(separator: "/")
        XCTAssertTrue(WorkspaceTaskDraft.isValidDeliveryPath(sixteen))
        XCTAssertFalse(WorkspaceTaskDraft.isValidDeliveryPath(seventeen))

        // Dangerous or invalid paths rejected.
        let invalidPaths = [
            "../escape",
            "src/../escape.swift",
            "/abs/path.swift",
            ".env",
            "src/.hidden",
            "src/./app.swift",
            "src//double.swift",
            "src/trailing/",
            "src\\windows.swift",
            String(repeating: "a", count: 241),
        ]
        for badPath in invalidPaths {
            fixed.path = badPath
            XCTAssertFalse(WorkspaceTaskDraft.isValidDeliveryPath(badPath), "expected invalid path: \(badPath)")
            XCTAssertNotNil(fixed.issue(board: board, provider: provider), "expected issue for path: \(badPath)")
        }
    }

    func testPolicyOnlyEditDoesNotResetRequirementsAndBlocksDelegatedEscalation() throws {
        let board = try makeTwoBotBoard(runAutomatic: false, runStatus: "running", toolPolicy: "read_only", approvalMode: "ask")
        var edit = WorkspaceTaskDraft(seed: .init(runID: "run-pair"), board: board, provider: nil, model: "")
        XCTAssertFalse(edit.policyChanged)
        XCTAssertFalse(edit.changesRequirements)
        XCTAssertFalse(edit.budgetChanged)

        // Changing only toolPolicy / approvalMode / deliveryMode sets policyChanged without changesRequirements.
        edit.toolPolicy = .coding
        edit.approvalMode = .auto
        edit.deliveryMode = .proposal
        XCTAssertTrue(edit.policyChanged)
        XCTAssertFalse(edit.changesRequirements)
        XCTAssertFalse(edit.changesConfiguration)
        XCTAssertNil(edit.issue(board: board, provider: nil))

        let cmd = edit.command(provider: nil)
        XCTAssertEqual(cmd.action, .edit)
        XCTAssertEqual(cmd.toolPolicy, .coding)
        XCTAssertEqual(cmd.approvalMode, .auto)
        XCTAssertEqual(cmd.deliveryMode, .proposal)
        XCTAssertNil(cmd.goal)
        XCTAssertNil(cmd.criteria)
        XCTAssertNil(cmd.providerId)

        // Delegated active run blocks escalating toolPolicy -> .coding or approvalMode -> .auto.
        let delegatedReadOnly = try makeTwoBotBoard(runAutomatic: true, runStatus: "running", toolPolicy: "read_only", approvalMode: "ask")
        var escalateTool = WorkspaceTaskDraft(seed: .init(runID: "run-pair"), board: delegatedReadOnly, provider: nil, model: "")
        escalateTool.toolPolicy = .coding
        XCTAssertNotNil(escalateTool.issue(board: delegatedReadOnly, provider: nil))

        var escalateApproval = WorkspaceTaskDraft(seed: .init(runID: "run-pair"), board: delegatedReadOnly, provider: nil, model: "")
        escalateApproval.approvalMode = .auto
        XCTAssertNotNil(escalateApproval.issue(board: delegatedReadOnly, provider: nil))

        // Downgrading an active delegated coding/auto run is permitted.
        let delegatedCoding = try makeTwoBotBoard(runAutomatic: true, runStatus: "running", toolPolicy: "coding", approvalMode: "auto")
        var downgrade = WorkspaceTaskDraft(seed: .init(runID: "run-pair"), board: delegatedCoding, provider: nil, model: "")
        downgrade.toolPolicy = .readOnly
        downgrade.approvalMode = .ask
        XCTAssertNil(downgrade.issue(board: delegatedCoding, provider: nil))

        // Paused delegated run allows escalation.
        let delegatedPaused = try makeTwoBotBoard(runAutomatic: true, runStatus: "paused", toolPolicy: "read_only", approvalMode: "ask")
        var pausedEscalate = WorkspaceTaskDraft(seed: .init(runID: "run-pair"), board: delegatedPaused, provider: nil, model: "")
        pausedEscalate.toolPolicy = .coding
        pausedEscalate.approvalMode = .auto
        XCTAssertNil(pausedEscalate.issue(board: delegatedPaused, provider: nil))
    }

    func testTaskBudgetDefaultsRoundTripsPoliciesAndChatReadOnlyTools() throws {
        let defaults = WorkspaceBoard.TaskBudget(
            maxRequests: 20,
            maxTokens: 128_000,
            maxSeconds: 1200,
            maxRepairs: 3,
            unlimitedRepairs: false,
            toolPolicy: .coding,
            approvalMode: .auto,
            deliveryMode: .proposal,
            chatReadOnlyTools: false
        )
        let board = try makeTwoBotBoard(defaults: defaults, library: true)
        var draft = WorkspaceTaskDraft(seed: .init(), board: board, provider: nil, model: "")
        XCTAssertEqual(draft.defaultsBudget, defaults)
        XCTAssertEqual(WorkspaceTaskBudgetDefaults.normalized(try XCTUnwrap(board.taskBudgetDefaults)), defaults)

        var save = WorkspaceCommand(.taskBudgetDefaults)
        save.setDefaults(draft.defaultsBudget)
        let encoded = try JSONEncoder().encode(save)
        let decoded = try JSONDecoder().decode(WorkspaceCommand.self, from: encoded)
        XCTAssertEqual(decoded.toolPolicy, .coding)
        XCTAssertEqual(decoded.approvalMode, .auto)
        XCTAssertEqual(decoded.deliveryMode, .proposal)
        XCTAssertEqual(decoded.chatReadOnlyTools, false)
        XCTAssertEqual(decoded.maxRequests, 20)
        XCTAssertEqual(decoded.maxTokens, 128_000)

        // Resetting back to initial defaults clears policy back to readOnly / ask / direct / chatReadOnlyTools = true.
        draft.applyDefaults(.init())
        XCTAssertEqual(draft.toolPolicy, .readOnly)
        XCTAssertEqual(draft.approvalMode, .ask)
        XCTAssertEqual(draft.deliveryMode, .direct)
        XCTAssertTrue(draft.chatReadOnlyTools)
    }

    func testGroupMessageBetweenTwoStepsKeepsOneHeaderAndOneDecision() throws {
        let board = try makeTwoBotBoard()
        let run = try XCTUnwrap(board.runs.first)
        let plan = try XCTUnwrap(run.steps.first)
        let message = try JSONDecoder().decode(WorkspaceBoard.Message.self, from: JSONSerialization.data(withJSONObject: [
            "id": "reply", "at": plan.at + 1, "author": "user", "text": "补充说明", "tokens": 0,
        ]))
        let live = WorkspaceLiveActor(stepId: "write", projectId: board.projectId, runId: run.id, topicId: run.topicId,
                                      botId: "dev", kind: "write", attempt: 0, taskRevision: 0, assignedTask: nil,
                                      modelId: "m1", providerId: "local", startedAt: plan.at + 2, text: "修改中", tools: [], isStreaming: true)
        let items = DiscussionEntry.timeline(messages: [message], runs: [run], actors: [live])
        XCTAssertEqual(items.map(\.id), ["run-run-pair", "message-reply", "run-run-pair-write"])
        guard case .task(let first) = items.first, case .task(let last) = items.last else { return XCTFail() }
        XCTAssertTrue(first.includesHeader && !first.includesFooter)
        XCTAssertTrue(!last.includesHeader && last.includesFooter)
        XCTAssertEqual(first.steps, [plan])
        XCTAssertEqual(last.previousStep, plan)
        XCTAssertEqual(last.actors, [live])
        let saved = WorkspaceBoard.Step(id: live.stepId, kind: "write", author: "dev", digest: "ready", text: "修改完成",
                                        taskRevision: 0, attempt: 0, at: live.startedAt, tokens: 15, passed: true, evidence: [])
        let restored = DiscussionEntry.timeline(messages: [message], runs: [run.withLivePatch(steps: [plan, saved])], actors: [])
        XCTAssertEqual(items.map(\.id), restored.map(\.id))
    }

    func testStreamTimelineBuildsHandoffAndReworkDividers() throws {
        let board = try makeTwoBotBoard()
        let run = try XCTUnwrap(board.runs.first)
        let steps: [WorkspaceBoard.Step] = [
            .init(id: "s1", kind: "plan", author: "dev", digest: "d1", text: "计划", taskRevision: 0, attempt: 0, at: 100, tokens: 50, passed: true, evidence: []),
            .init(id: "s2", kind: "write", author: "dev", digest: "d2", text: "初稿", taskRevision: 0, attempt: 0, at: 200, tokens: 120, passed: true, evidence: []),
            .init(id: "s3", kind: "review", author: "review", digest: "d2", text: "需补充边界", taskRevision: 0, attempt: 0, at: 300, tokens: 90, passed: false, evidence: ["✗ 缺少错误处理"]),
            .init(id: "s4", kind: "write", author: "dev", digest: "d3", text: "修订稿", taskRevision: 0, attempt: 1, at: 400, tokens: 110, passed: true, evidence: []),
        ]
        let liveReview = WorkspaceLiveActor(
            stepId: "s5", projectId: board.projectId, runId: run.id, topicId: run.topicId,
            botId: "review", kind: "review", attempt: 1, taskRevision: 0, assignedTask: nil,
            modelId: "m1", providerId: "local", startedAt: 500, text: "正在复查…", tools: [], isStreaming: true
        )
        let timeline = WorkspaceStreamTimeline.build(run: run, committedSteps: steps, liveActors: [liveReview])
        let dividers = timeline.items.compactMap { item -> (String, Bool)? in
            if case .divider(_, let text, let rework) = item { return (text, rework) }
            return nil
        }
        XCTAssertEqual(dividers.count, 3)
        XCTAssertTrue(dividers[0].0.contains("撰稿"))
        XCTAssertFalse(dividers[0].1)
        XCTAssertEqual(dividers[1].0, "进入只读审查")
        XCTAssertFalse(dividers[1].1)
        XCTAssertTrue(dividers[2].0.contains("第 1 轮返工"))
        XCTAssertTrue(dividers[2].1)
        XCTAssertEqual(timeline.leadingLiveDivider?.text, "进入只读审查")
    }

    func testDiscussionAndTaskDetailRenderLiveStreamsApprovalsAndDiffs() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let provider = try previewProvider()
        let board = try makeTwoBotBoard(
            runStatus: "running",
            toolPolicy: "coding",
            deliveryDiff: "diff --git a/src/app.swift b/src/app.swift\n--- a/src/app.swift\n+++ b/src/app.swift\n@@ -1,2 +1,3 @@\n let x = 1\n+let y = 2\n",
            changedFiles: ["src/app.swift", "tests/appTests.swift"]
        )
        let store = WorkspaceStore(preview: board, providers: [provider])

        // Exercise simultaneous live actors, tool traces and a pending approval.
        store.applyStreamEvent(.actorStarted(.init(
            projectId: board.projectId, runId: "run-pair", topicId: "pair-chat", stepId: "live-w1",
            botId: "dev", kind: "write", attempt: 1, taskRevision: 0, assignedTask: "实现登录模块",
            modelId: "m1", providerId: "local"
        )))
        store.applyStreamEvent(.actorTool(.init(
            projectId: board.projectId, runId: "run-pair", topicId: "pair-chat", stepId: "live-w1",
            botId: "dev", toolCallId: "tc-1", toolName: "read", status: "completed",
            inputSummary: "src/app.swift", outputPreview: "let x = 1", durationMs: 24
        )))
        store.applyStreamEvent(.actorTool(.init(
            projectId: board.projectId, runId: "run-pair", topicId: "pair-chat", stepId: "live-w1",
            botId: "dev", toolCallId: "tc-2", toolName: "bash", status: "running",
            inputSummary: "swift test"
        )))
        store.applyStreamEvent(.actorDelta(.init(
            projectId: board.projectId, runId: "run-pair", topicId: "pair-chat", stepId: "live-w1",
            botId: "dev", delta: "正在补齐错误处理并验证单元测试。"
        )))

        store.applyStreamEvent(.actorStarted(.init(
            projectId: board.projectId, runId: "run-pair", topicId: "pair-chat", stepId: "live-w2",
            botId: "review", kind: "write", attempt: 1, taskRevision: 0, assignedTask: "核对边界条件",
            modelId: "m1", providerId: "local"
        )))
        store.applyStreamEvent(.actorDelta(.init(
            projectId: board.projectId, runId: "run-pair", topicId: "pair-chat", stepId: "live-w2",
            botId: "review", delta: "已核对空输入与超时重试逻辑。"
        )))
        store.open(.topic("pair-chat"))
        try await smokeRender("bots2-live", scene: scene, view: WorkspaceHome(preview: store))

        store.applyStreamEvent(.approvalRequested(.init(
            projectId: board.projectId, runId: "run-pair", topicId: "pair-chat", botId: "dev",
            approval: WorkspaceBoard.PendingApproval(
                approvalId: "ap-bash-1", projectId: board.projectId, runId: "run-pair", topicId: "pair-chat",
                stepId: "live-w1", botId: "dev", botName: "全栈开发", toolName: "bash", risk: .high,
                summary: "运行项目测试套件", inputPreview: "swift test --filter AuthTests",
                taskRevision: 0, revision: 5, expiresAt: 9_999_999_999
            )
        )))

        // 1. Discussion screen with sticky relay bar + live stream + approval card + diff bar.
        try await smokeRender("bots2-discussion", scene: scene, view: WorkspaceHome(preview: store))

        // 2. Task detail screen with approvals + chronological stream + policy config.
        let detailStore = WorkspaceStore(preview: board, providers: [provider])
        detailStore.applyStreamEvent(.actorStarted(.init(
            projectId: board.projectId, runId: "run-pair", topicId: "pair-chat", stepId: "live-w1",
            botId: "dev", kind: "write", attempt: 1, taskRevision: 0, assignedTask: "实现登录模块",
            modelId: "m1", providerId: "local"
        )))
        detailStore.applyStreamEvent(.approvalRequested(.init(
            projectId: board.projectId, runId: "run-pair", topicId: "pair-chat", botId: "dev",
            approval: WorkspaceBoard.PendingApproval(
                approvalId: "ap-bash-1", projectId: board.projectId, runId: "run-pair", topicId: "pair-chat",
                stepId: "live-w1", botId: "dev", botName: "全栈开发", toolName: "bash", risk: .high,
                summary: "运行项目测试套件", inputPreview: "swift test",
                taskRevision: 0, revision: 5, expiresAt: 9_999_999_999
            )
        )))
        detailStore.open(.task("run-pair"))
        try await smokeRender("bots2-detail", scene: scene, view: WorkspaceHome(preview: detailStore))

        // 3. Diff modal sheet with multi-file structured diff.
        let sampleDiff = """
        diff --git a/src/app.swift b/src/app.swift
        --- a/src/app.swift
        +++ b/src/app.swift
        @@ -1,2 +1,3 @@
         let x = 1
        +let y = 2
        diff --git a/tests/appTests.swift b/tests/appTests.swift
        --- a/tests/appTests.swift
        +++ b/tests/appTests.swift
        @@ -14,4 +14,5 @@ func testBoundary() {
         func testBoundary() {
        -    XCTAssertEqual(x, 0)
        +    XCTAssertEqual(x, 1)
        +    XCTAssertEqual(y, 2)
         }
        """
        let diffView = WorkspaceDiffSheet(
            changedFiles: ["src/app.swift", "tests/appTests.swift"],
            diff: sampleDiff
        )
        try await smokeRender("bots2-diff", scene: scene, view: diffView)

        // 4. Composer with 2-bot team, empty criteria, coding policy, and one-tap launch.
        let composeStore = WorkspaceStore(preview: board, providers: [provider])
        composeStore.open(.compose(.init(teamID: "pair", topicID: "pair-chat", goal: "修复边界条件")))
        try await smokeRender("bots2-composer", scene: scene, view: WorkspaceHome(preview: composeStore))

        // 5. Approval-ready group discussion & task detail with humanized evidence and clean telemetry strip.
        let approvalBoard = try makeTwoBotBoard(
            runStatus: "approval",
            toolPolicy: "coding",
            deliveryDiff: sampleDiff,
            changedFiles: ["src/app.swift", "tests/appTests.swift"],
            extraEvidence: ["contains:count = 1 · 文本检查通过 · 已核对 count = 1"]
        )
        let approvalDiscussion = WorkspaceStore(preview: approvalBoard, providers: [provider])
        approvalDiscussion.open(.topic("pair-chat"))
        try await smokeRender("bots2-review", scene: scene, view: WorkspaceHome(preview: approvalDiscussion))

        let approvalDetail = WorkspaceStore(preview: approvalBoard, providers: [provider])
        approvalDetail.open(.task("run-pair"))
        try await smokeRender("bots2-detail-approval", scene: scene, view: WorkspaceHome(preview: approvalDetail))
    }

    func testUnifiedDiffParserAndEvidenceFormatterProduceCleanUserFacingOutput() {
        let diff = """
        diff --git a/src/app.swift b/src/app.swift
        index 1111111..2222222 100644
        --- a/src/app.swift
        +++ b/src/app.swift
        @@ -1,2 +1,3 @@
         let x = 1
        +let y = 2
        diff --git a/tests/appTests.swift b/tests/appTests.swift
        --- a/tests/appTests.swift
        +++ b/tests/appTests.swift
        @@ -14,3 +14,4 @@ func testBoundary() {
        -    XCTAssertEqual(x, 0)
        +    XCTAssertEqual(x, 1)
        +    XCTAssertEqual(y, 2)
        """
        let files = WorkspaceUnifiedDiffParser.parse(diff: diff, changedFiles: ["src/app.swift", "tests/appTests.swift"])
        XCTAssertEqual(files.map(\.path), ["src/app.swift", "tests/appTests.swift"])
        XCTAssertEqual(files[0].additions, 1)
        XCTAssertEqual(files[0].deletions, 0)
        XCTAssertEqual(files[0].hunks.first?.header, "第 1–3 行")
        XCTAssertEqual(files[1].additions, 2)
        XCTAssertEqual(files[1].deletions, 1)
        XCTAssertTrue(files[1].hunks.first?.header.contains("第 14–17 行") == true)

        let entry = WorkspaceEvidenceFormatter.parse("contains:count = 1 · 文本检查通过 · 已核对 count = 1", defaultPassed: true)
        XCTAssertTrue(entry.passed)
        XCTAssertEqual(entry.title, "包含「count = 1」")
        XCTAssertEqual(entry.detail, "文本检查通过 · 已核对 count = 1")
    }

    // MARK: - Helpers

    private func previewProvider() throws -> RACPV2Provider {
        try JSONDecoder().decode(RACPV2Provider.self, from: Data(#"""
        {"id":"local","name":"本地模型","vendorKey":"local","type":"local","protocol":"local","baseUrl":"https://local.invalid",
         "authKind":"none","hasApiKey":false,"isDefault":true,"createdAt":"","updatedAt":"",
         "models":[{"id":"m1","displayName":"Model 1","contextWindow":128000,"maxTokens":8192,"thinkingLevels":[],"supportsImages":false}]}
        """#.utf8))
    }

    private func makeTwoBotBoard(
        runAutomatic: Bool = false,
        runStatus: String = "running",
        toolPolicy: String = "read_only",
        approvalMode: String = "ask",
        deliveryMode: String = "direct",
        deliveryDiff: String? = nil,
        changedFiles: [String]? = nil,
        extraEvidence: [String] = [],
        defaults: WorkspaceBoard.TaskBudget? = nil,
        library: Bool = false
    ) throws -> WorkspaceBoard {
        typealias Obj = [String: Any]
        let now = Int(Date.now.timeIntervalSince1970 * 1000)
        let dev: Obj = ["id": "dev", "name": "全栈开发", "prompt": "负责实现", "skill": "", "modelId": "", "thinking": "", "version": 1]
        let review: Obj = ["id": "review", "name": "审查员", "prompt": "只读审查", "skill": "", "modelId": "", "thinking": "", "version": 1]
        let chief: Obj = ["id": "pi-chief", "name": "Pi", "prompt": "首席协调", "skill": "", "modelId": "", "thinking": "", "version": 1]
        let pairTeam: Obj = ["id": "pair", "name": "二人精简组", "coordinator": "dev", "members": ["dev", "review"], "version": 1]
        let pairTopic: Obj = [
            "id": "pair-chat", "name": "二人精简组", "botId": "", "teamId": "pair", "coordinator": "dev",
            "members": [dev, review],
            "messages": [[
                "id": "m-1", "author": "user", "text": "请检查 src/app.swift 的边界处理", "tokens": 0, "at": now - 60_000,
            ]],
        ]
        let committedStep: Obj = [
            "id": "step-plan", "kind": "plan", "author": "dev", "digest": "d-plan",
            "text": "已检查 src/app.swift，计划补充空值校验并运行单测。", "taskRevision": 0, "attempt": 0,
            "at": now - 30_000, "tokens": 180, "passed": true,
            "evidence": ["✓ 已定位入口文件 src/app.swift"] + extraEvidence,
            "tools": [[
                "id": "t-read", "name": "read", "status": "completed",
                "inputSummary": "src/app.swift", "outputPreview": "let x = 1", "durationMs": 42,
            ]],
        ]
        var run: Obj = [
            "id": "run-pair", "originalGoal": "修复边界条件", "goal": "修复边界条件", "path": "src/app.swift",
            "teamId": "pair", "topicId": "pair-chat", "coordinator": "dev",
            "providerId": "local", "baseUrl": "https://local.invalid", "modelId": "m1",
            "status": runStatus, "stage": "write", "routineId": "", "note": "", "artifact": "let x = 1\nlet y = 2\n",
            "digest": "digest-1", "baseline": "new:dir", "plan": "先读取代码再修订", "feedback": "",
            "parallel": false, "automatic": runAutomatic, "planOnly": false,
            "members": [dev, review], "criteria": [], "originalCriteria": [],
            "maxRequests": 15, "maxTokens": 64_000, "maxSeconds": 900, "maxRepairs": 2,
            "toolPolicy": toolPolicy, "approvalMode": approvalMode, "deliveryMode": deliveryMode,
            "taskRevision": 0, "attempt": 1, "requests": 2, "tokens": 420, "elapsed": 3200, "repairs": 0,
            "createdAt": now - 40_000, "startedAt": now - 35_000, "steps": [committedStep],
        ]
        if let deliveryDiff { run["deliveryDiff"] = deliveryDiff }
        if let changedFiles { run["changedFiles"] = changedFiles }

        var json: Obj = [
            "projectId": library ? WorkspaceBoard.libraryProjectID : "proj-bots2",
            "revision": 4,
            "chiefId": "pi-chief",
            "sharedLibrary": true,
            "supportsUnlimitedTaskBudget": true,
            "supportsUnlimitedRepairs": true,
            "bots": [chief, dev, review],
            "teams": [pairTeam],
            "topics": library ? [] : [pairTopic],
            "runs": library ? [] : [run],
            "memories": [],
            "routines": [],
            "delegations": [],
        ]
        if let defaults {
            var d: Obj = [
                "maxRequests": defaults.maxRequests,
                "maxTokens": defaults.maxTokens,
                "maxSeconds": defaults.maxSeconds,
                "maxRepairs": defaults.maxRepairs,
                "unlimitedRepairs": defaults.unlimitedRepairs,
            ]
            if let tp = defaults.toolPolicy { d["toolPolicy"] = tp.rawValue }
            if let am = defaults.approvalMode { d["approvalMode"] = am.rawValue }
            if let dm = defaults.deliveryMode { d["deliveryMode"] = dm.rawValue }
            if let cr = defaults.chatReadOnlyTools { d["chatReadOnlyTools"] = cr }
            json["taskBudgetDefaults"] = d
        }
        return try JSONDecoder().decode(WorkspaceBoard.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private func smokeRender<V: View>(_ name: String, scene: UIWindowScene, view: V) async throws {
        let host = UIHostingController(rootView: view.environment(\.locale, Locale(identifier: "zh_CN")))
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = host
        window.isHidden = false
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        var renderedImage: UIImage?
        func sampleContrast() -> Int? {
            window.layoutIfNeeded()
            host.view.layoutIfNeeded()
            guard host.view.bounds.width > 0, host.view.bounds.height > 0 else { return nil }
            let renderer = UIGraphicsImageRenderer(size: host.view.bounds.size)
            var drew = false
            let image = renderer.image { _ in
                drew = host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
            guard drew, let cg = image.cgImage,
                  let ctx = CGContext(data: nil, width: 128, height: 256, bitsPerComponent: 8,
                                      bytesPerRow: 128, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue),
                  let data = ctx.data else { return nil }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 128, height: 256))
            renderedImage = image
            let bytes = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: 128 * 256)
            return Int(bytes.max() ?? 0) - Int(bytes.min() ?? 0)
        }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        var best = 0
        while clock.now < deadline {
            if let contrast = sampleContrast() {
                best = max(best, contrast)
                if best > 60 { break }
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertGreaterThan(best, 60, name)
        let attachment = XCTAttachment(image: try XCTUnwrap(renderedImage))
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
