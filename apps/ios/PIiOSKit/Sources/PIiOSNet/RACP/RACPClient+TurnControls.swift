import Foundation
import PIiOSCore

private struct PersistentEditRequest: Encodable {
    let sessionId: String
    let turnId: String
    let changes: [String: JSONValue]
    let context: RACPContext
}

private struct BranchRequest: Encodable {
    let sessionId: String
    let fromItemId: String
    let context: RACPContext
}

private struct CompactRequest: Encodable {
    let sessionId: String
    let providerId: String
    let modelId: String
    let context: RACPContext
    let apiKey: String?
    let providerBinding: RACPProviderKeyBinding?
}

extension RACPClient {
    func requireCapability(_ name: RACPServerCapability, sessionID: String) throws {
        guard sessionId?.utf8.elementsEqual(sessionID.utf8) == true else { throw RACPClientError.notConnected }
        guard serverInfo?.supports(name) == true else {
            throw RACPClientError.server(code: .capabilityUnavailable, message: nil)
        }
    }

    public func updatePersistent(sessionID: String, turnID: String, revision: Int, changes: [String: JSONValue],
                                 idempotencyKey: String) async throws -> RACPTurnRef {
        try requireCapability(.persistentEditing, sessionID: sessionID)
        guard !changes.isEmpty, revision >= 0, revision < Int.max else {
            throw RACPClientError.server(code: .invalidArgument, message: "请先修改任务内容")
        }
        let generation = sessionAttachGeneration
        let result: RACPTurnResult = try await request(.turnUpdatePersistent, params: PersistentEditRequest(
            sessionId: sessionID, turnId: turnID, changes: changes,
            context: makeContext(idempotencyKey: idempotencyKey, expectedRevision: revision)
        ))
        guard result.turn.matches(sessionID: sessionID, turnID: turnID), result.turn.persistent?.revision == revision + 1 else {
            throw RACPClientError.malformedFrame("持续任务变更回执不匹配")
        }
        if generation == sessionAttachGeneration, sessionId?.utf8.elementsEqual(sessionID.utf8) == true {
            viewModel.recordPersistentUpdate(result.turn)
        }
        return result.turn
    }

    public func branchSession(sessionID: String, entryID: String, idempotencyKey: String) async throws -> RACPSessionSummary {
        try requireCapability(.sessionBranches, sessionID: sessionID)
        let result: RACPSessionCreateResult = try await request(.sessionBranch, params: BranchRequest(
            sessionId: sessionID, fromItemId: entryID, context: makeContext(idempotencyKey: idempotencyKey)
        ))
        guard !result.session.id.isEmpty, !result.session.id.utf8.elementsEqual(sessionID.utf8) else {
            throw RACPClientError.malformedFrame("无效的会话分支")
        }
        return result.session
    }

    public func compactSession(sessionID: String, providerID: String, modelID: String,
                               apiKey: String?, providerBinding: RACPProviderKeyBinding?,
                               idempotencyKey: String, isRetry: Bool) async throws -> RACPTurnStartResult {
        try requireCapability(.manualCompaction, sessionID: sessionID)
        let params = CompactRequest(sessionId: sessionID, providerId: providerID, modelId: modelID,
                                    context: makeContext(idempotencyKey: idempotencyKey),
                                    apiKey: apiKey, providerBinding: providerBinding)
        return try await submitTurn(.sessionCompact, params: params, sessionId: sessionID, text: "",
                                    admission: nil, isRetry: isRetry, timeout: 30)
    }

    public func projectFiles(sessionID: String, query: String) async throws -> RACPProjectFiles {
        try requireCapability(.projectFiles, sessionID: sessionID)
        return try await request(.projectFiles, params: .object(["sessionId": .string(sessionID), "query": .string(query)]))
    }

    public func projectPreview(sessionID: String, path: String) async throws -> RACPProjectPreview {
        try requireCapability(.projectFiles, sessionID: sessionID)
        let preview: RACPProjectPreview = try await request(.projectPreview, params: .object([
            "sessionId": .string(sessionID), "path": .string(path)
        ]))
        guard preview.path.utf8.elementsEqual(path.utf8), preview.text.utf8.count <= 65_536 else {
            throw RACPClientError.malformedFrame("文件预览与请求不一致")
        }
        return preview
    }
}
