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
        if [.draft, .edit, .routine].contains(command.action), board.supportsUnlimitedTaskBudget != true {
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
        let multiple = board.supportsBotModels == true && command.action != .idleReview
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
}
