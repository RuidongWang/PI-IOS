import Foundation
import PIiOSCore

private struct WorkspaceWrite: Encodable, Sendable {
    let command: WorkspaceCommand
    let projectId: String
    let expectedRevision: Int
    let apiKey: String?
    let providerBinding: RACPProviderKeyBinding?

    let providerKeys: [WorkspaceProviderKey]?
    enum Keys: CodingKey { case projectId, expectedRevision, apiKey, providerBinding, providerKeys }
    func encode(to encoder: Encoder) throws {
        try command.encode(to: encoder)
        var values = encoder.container(keyedBy: Keys.self)
        try values.encode(projectId, forKey: .projectId)
        try values.encode(expectedRevision, forKey: .expectedRevision)
        try values.encodeIfPresent(apiKey, forKey: .apiKey)
        try values.encodeIfPresent(providerBinding, forKey: .providerBinding)
        try values.encodeIfPresent(providerKeys, forKey: .providerKeys)
    }
}

private struct WorkspaceApproveParams: Encodable, Sendable {
    let projectId: String
    let approvalId: String
    let decision: WorkspaceApprovalDecision
    let expectedRevision: Int?
}

private struct WorkspaceResultsPage: Decodable, Sendable {
    let projectId, topicId: String
    let before: Int?
    let messages: [WorkspaceBoard.Message]
    let run: WorkspaceBoard.Run?
}

extension RACPClient {
    private func requireWorkspace(projectID: String? = nil) throws {
        guard serverInfo?.supports(.workspace) == true else {
            throw RACPClientError.server(code: .capabilityUnavailable, message: "当前主机不支持 Bot 工作空间")
        }
        if projectID == WorkspaceBoard.libraryProjectID && serverInfo?.supports(.workspaceLibrary) != true {
            throw RACPClientError.server(code: .capabilityUnavailable, message: "当前主机不支持共享角色库")
        }
    }

    public func workspaceInbox() async throws -> WorkspaceInboxSnapshot {
        try requireWorkspace()
        let inbox: WorkspaceInboxSnapshot = try await request(.workspaceInbox, params: RACPEmptyParams())
        guard inbox.items.count <= 80, Set(inbox.items.map(\.id)).count == inbox.items.count,
              inbox.items.allSatisfy({ !$0.id.isEmpty && !$0.projectId.isEmpty && $0.tokens >= 0 && $0.requests >= 0 }) else {
            throw RACPClientError.malformedFrame("无效的团队任务摘要")
        }
        return inbox
    }

    public func workspace(projectID: String) async throws -> WorkspaceBoard {
        try requireWorkspace(projectID: projectID)
        let board: WorkspaceBoard = try await request(.workspaceRead, params: ["projectId": projectID])
        guard board.projectId == projectID, board.revision >= 0 else { throw RACPClientError.malformedFrame("工作空间不匹配") }
        return board
    }

    public func earlierRoutineResults(projectID: String, topicID: String, before: Int) async throws -> [WorkspaceBoard.Message] {
        try requireWorkspace(projectID: projectID)
        guard serverInfo?.supports(.workspaceSoloRoutines) == true, before > 0 else {
            throw RACPClientError.server(code: .capabilityUnavailable, message: nil)
        }
        let page: WorkspaceResultsPage = try await request(.workspaceResults, params: .object([
            "projectId": .string(projectID), "topicId": .string(topicID), "before": .integer(Int64(before))
        ]))
        guard page.projectId == projectID, page.topicId == topicID, page.before == before,
              (1...min(before, 10)).contains(page.messages.count), page.run == nil,
              Set(page.messages.compactMap(\.routineRunId)).count == page.messages.count else {
            throw RACPClientError.malformedFrame("私聊历史结果不匹配")
        }
        return page.messages
    }

    public func archivedRoutineResult(projectID: String, runID: String) async throws -> (WorkspaceBoard.Run, WorkspaceBoard.Message) {
        try requireWorkspace(projectID: projectID)
        guard serverInfo?.supports(.workspaceSoloRoutines) == true else {
            throw RACPClientError.server(code: .capabilityUnavailable, message: nil)
        }
        let page: WorkspaceResultsPage = try await request(.workspaceResults, params: ["projectId": projectID, "runId": runID])
        guard page.projectId == projectID, let run = page.run, run.id == runID, run.dispatch == "direct", run.terminal,
              run.topicId == page.topicId, run.resultTopicId == page.topicId, !run.routineId.isEmpty,
              page.messages.count == 1, let message = page.messages.first, message.routineRunId == runID,
              message.author == run.botId else { throw RACPClientError.malformedFrame("例行任务结果不匹配") }
        return (run, message)
    }

    public func earlierWorkspaceSteps(projectID: String, runID: String, before: Int) async throws -> [WorkspaceBoard.Step] {
        try requireWorkspace(projectID: projectID)
        guard !projectID.isEmpty, !runID.isEmpty, before > 0 else {
            throw RACPClientError.server(code: .invalidArgument, message: "无效的历史步骤位置")
        }
        struct Page: Decodable, Sendable {
            let projectId, runId: String
            let before: Int
            let steps: [WorkspaceBoard.Step]
        }
        let page: Page = try await request(.workspaceSteps, params: .object([
            "projectId": .string(projectID), "runId": .string(runID), "before": .integer(Int64(before))
        ]))
        guard page.projectId == projectID, page.runId == runID, page.before == before,
              page.steps.count == min(before, 10), Set(page.steps.map(\.id)).count == page.steps.count else {
            throw RACPClientError.malformedFrame("任务历史步骤不匹配")
        }
        return page.steps
    }

    public func applyWorkspace(_ command: WorkspaceCommand, to board: WorkspaceBoard,
                               apiKey: String? = nil, binding: RACPProviderKeyBinding? = nil,
                               providerKeys: [WorkspaceProviderKey] = []) async throws -> WorkspaceBoard {
        try requireWorkspace(projectID: board.projectId)
        if command.action == .discuss || command.action == .stopDiscussion {
            guard serverInfo?.supports(.workspaceFreeDiscussion) == true else {
                throw RACPClientError.server(code: .capabilityUnavailable, message: "请更新 PI-adaptor 后再使用自由讨论。")
            }
            guard !board.projectId.isEmpty, let topic = board.topics.first(where: { $0.id == command.topicId }),
                  !topic.discussionMembers.isEmpty, command.botId == nil else {
                throw RACPClientError.server(code: .invalidArgument, message: "自由讨论仅适用于群聊。")
            }
            if let tools = command.toolPolicy, tools != .none {
                guard command.action == .discuss, tools != .fullAccess, serverInfo?.supports(.workspaceTools) == true,
                      topic.readOnlyTools ?? board.taskBudgetDefaults?.effectiveChatReadOnlyTools ?? true else {
                    throw RACPClientError.server(code: .capabilityUnavailable, message: "此讨论不支持所选工具权限。")
                }
            }
        }
        if command.action == .runRoutineNow {
            guard serverInfo?.supports(.workspaceRoutineRunNow) == true else {
                throw RACPClientError.server(code: .capabilityUnavailable, message: "请更新 PI-adaptor 后再立即执行例行任务。")
            }
            guard !board.projectId.isEmpty, let routine = board.routines.first(where: { $0.id == command.id }) else {
                throw RACPClientError.server(code: .notFound, message: "例行任务已移除。")
            }
            if routine.plan.toolPolicy == .fullAccess && serverInfo?.supports(.workspaceFullAccess) != true {
                throw RACPClientError.server(code: .capabilityUnavailable, message: "当前主机不支持计划的完全权限设置。")
            }
        }
        if command.action == .editRoutine || (command.action == .routine && command.dispatch != "direct" && command.schedule != nil) {
            guard serverInfo?.supports(.workspaceRoutineEdit) == true else {
                throw RACPClientError.server(code: .capabilityUnavailable, message: "请更新 PI-adaptor 后再编辑例行任务或使用团队日历计划。")
            }
        }
        if (command.action == .routineSettings || (command.action == .routine && command.dispatch == "direct")),
           serverInfo?.supports(.workspaceSoloRoutines) != true {
            throw RACPClientError.server(code: .capabilityUnavailable, message: "请更新 PI-adaptor 后再使用单人例行任务。")
        }
        if command.toolPolicy == .fullAccess && serverInfo?.supports(.workspaceFullAccess) != true {
            throw RACPClientError.server(code: .capabilityUnavailable, message: "请更新 PI-adaptor 后再使用完全权限。")
        }
        if command.unlimitedRepairs != nil, board.supportsUnlimitedRepairs != true {
            throw RACPClientError.server(code: .capabilityUnavailable, message: "当前主机不支持返工不限，请更新 PI-adaptor。")
        }
        if command.action == .taskBudgetDefaults {
            guard board.projectId == WorkspaceBoard.libraryProjectID else {
                throw RACPClientError.server(code: .invalidArgument, message: "请在主机设置中保存任务默认预算")
            }
            guard serverInfo?.supports(.workspaceTaskBudget) == true, board.supportsUnlimitedTaskBudget == true else {
                throw RACPClientError.server(code: .capabilityUnavailable, message: "当前主机不支持任务默认预算")
            }
        }
        if [.draft, .edit, .routine, .editRoutine].contains(command.action), board.supportsUnlimitedTaskBudget != true {
            if command.maxRequests == 0 || command.maxSeconds == 0 {
                throw RACPClientError.server(code: .capabilityUnavailable, message: "当前主机不支持取消请求次数或执行时长上限")
            }
            if command.maxTokens == 0 && board.supportsUnlimitedTaskTokens != true {
                throw RACPClientError.server(code: .capabilityUnavailable, message: "当前主机不支持任务 Token 不限")
            }
        }
        guard (apiKey == nil) == (binding == nil), apiKey == nil || providerKeys.isEmpty else {
            throw RACPClientError.server(code: .invalidArgument, message: "请检查模型授权方式")
        }
        var keys = providerKeys
        if let apiKey, let binding {
            keys.append(.init(providerId: binding.providerId, baseUrl: binding.baseUrl, apiKey: apiKey))
        }
        let models = board.requestedModels(for: command)
        guard keys.count <= 64, Set(keys.map(\.providerId)).count == keys.count,
              keys.allSatisfy({ key in
                  !key.apiKey.isEmpty && models.contains { $0.providerId == key.providerId && $0.baseUrl == key.baseUrl }
              }) else {
            throw RACPClientError.server(code: .conflict, message: "模型服务或地址不匹配，未发送本机密钥")
        }
        let multiple = command.action == .discuss || (board.supportsBotModels == true && command.action != .idleReview)
        guard multiple || keys.count <= 1 else { throw RACPClientError.server(code: .capabilityUnavailable, message: nil) }
        let legacy = multiple ? nil : keys.first
        let result: WorkspaceBoard = try await request(.workspaceApply, params: WorkspaceWrite(
            command: command, projectId: board.projectId, expectedRevision: board.revision, apiKey: legacy?.apiKey,
            providerBinding: legacy.map { RACPProviderKeyBinding(providerId: $0.providerId, baseUrl: $0.baseUrl) },
            providerKeys: multiple && !keys.isEmpty ? keys : nil))
        guard result.projectId == board.projectId, result.revision > board.revision else {
            throw RACPClientError.malformedFrame("工作空间回执不匹配")
        }
        return result
    }

    public func previewWorkspaceTemplate(projectID: String, archive: Data, language: String = "zh") async throws -> WorkspaceTemplate {
        try requireWorkspace(projectID: projectID)
        return try await request(.workspacePreview, params: ["projectId": projectID, "archive": archive.base64EncodedString(), "language": language])
    }

    public func exportWorkspaceTemplate(projectID: String, teamID: String) async throws -> Data {
        try requireWorkspace(projectID: projectID)
        struct Reply: Decodable, Sendable { let manifest: String }
        let reply: Reply = try await request(.workspaceExport, params: ["projectId": projectID, "teamId": teamID])
        return Data(reply.manifest.utf8)
    }

    public func approveWorkspaceTool(
        projectID: String,
        approvalID: String,
        decision: WorkspaceApprovalDecision,
        expectedRevision: Int? = nil
    ) async throws -> WorkspaceApprovalResponse {
        try requireWorkspace(projectID: projectID)
        guard serverInfo?.supports(.workspaceTools) == true else {
            throw RACPClientError.server(code: .capabilityUnavailable, message: "当前主机不支持工具审批")
        }
        guard !projectID.isEmpty, !approvalID.isEmpty else {
            throw RACPClientError.server(code: .invalidArgument, message: "无效的工具审批参数")
        }
        return try await request(
            .workspaceApprove,
            params: WorkspaceApproveParams(
                projectId: projectID,
                approvalId: approvalID,
                decision: decision,
                expectedRevision: expectedRevision
            )
        )
    }

    public func projectFiles(projectID: String, query: String = "") async throws -> RACPProjectFiles {
        guard serverInfo?.supports(.projectFiles) == true else {
            throw RACPClientError.server(code: .capabilityUnavailable, message: nil)
        }
        guard !projectID.isEmpty else {
            throw RACPClientError.server(code: .invalidArgument, message: "无效的项目标识")
        }
        return try await request(.projectFiles, params: .object([
            "projectId": .string(projectID),
            "query": .string(query)
        ]))
    }
}
