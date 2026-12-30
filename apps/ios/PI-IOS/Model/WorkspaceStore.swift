import Foundation
import Combine
import PIiOSCore
import PIiOSNet

/// Routes contain references, not copies of a mutable run or of any key material.
enum WorkspaceRoute: Hashable {
    case library, bot(String?), team(String?), templates, topic(String), newTopic(String?, String?)
    case share(String, String), task(String), compose(WorkspaceSeed), memories, memory(String?, String, String)
    case routines, delegation(String), reflection, taskBudgetDefaults, tokenActivity
}

struct WorkspaceSeed: Hashable {
    var runID: String?
    var teamID: String?
    var topicID: String?
    var goal = ""
    var routine = false
    var botID: String?
    var dispatch: String?
}

@MainActor
final class WorkspaceRefreshQueue {
    enum Scope { case board, boardAndModels }

    private let load: @MainActor (Scope) async -> Void
    private var pending: Scope?
    private var tail: Task<Void, Never>?

    init(load: @escaping @MainActor (Scope) async -> Void) {
        self.load = load
    }

    func enqueue(_ scope: Scope) -> Task<Void, Never> {
        if let tail, pending != nil {
            if scope == .boardAndModels { pending = scope }
            return tail
        }
        pending = scope
        let previous = tail
        let job = Task {
            await previous?.value
            guard let next = pending else { return }
            pending = nil
            await load(next)
            if pending == nil { tail = nil }
        }
        tail = job
        return job
    }
}

@MainActor
final class WorkspaceStore: ObservableObject {
    @Published private(set) var board: WorkspaceBoard?
    @Published private(set) var providers: [RACPV2Provider] = []
    @Published private(set) var saving = false
    @Published var routes: [WorkspaceRoute] = []
    @Published var error: String?
    @Published private(set) var readError: String?
    @Published private(set) var providerID = ""
    @Published var modelID = ""
    let hostID: UUID
    let projectID: String
    var isLibrary: Bool { projectID == WorkspaceBoard.libraryProjectID }
    let generation: Int
    private let connection: ConnectionModel
    private let client: RACPClient?
    private let loadsModels: Bool
    private var didSelectProvider = false
    private lazy var refreshQueue = WorkspaceRefreshQueue { [weak self] scope in
        await self?.loadSnapshot(models: scope == .boardAndModels)
    }
    private var pending: (command: WorkspaceCommand, snapshot: WorkspaceBoard)?

    init(connection: ConnectionModel, hostID: UUID, projectID: String, loadsModels: Bool = true) {
        self.connection = connection
        self.hostID = hostID
        self.projectID = projectID
        self.loadsModels = loadsModels
        generation = connection.currentConnectionGeneration
        client = connection.activeClient
#if DEBUG
        if let initial = connection.fixtureState.workspace, initial.projectId == projectID { board = initial }
#endif
    }

#if DEBUG
    convenience init(preview board: WorkspaceBoard, providers: [RACPV2Provider]) {
        let cache = SessionCacheStore(offlineCacheLimit: 200, inMemory: .init())
        self.init(connection: ConnectionModel(cacheStoreOverride: cache), hostID: UUID(), projectID: board.projectId)
        self.board = board
        installProviders(providers)
    }
    var previewConnection: ConnectionModel { connection }
#endif

    var current: Bool {
        connection.currentHostID == hostID && connection.state.isOnline && connection.info?.supports(.workspace) == true &&
            connection.currentConnectionGeneration == generation && client != nil && connection.activeClient === client
    }
    var provider: RACPV2Provider? { providers.first { $0.id == providerID } }
    var canSend: Bool { provider?.models.contains { $0.id == modelID } == true && !saving && pending == nil }
    var blocked: Bool { saving || pending != nil }
    var awaitingReceipt: Bool { pending != nil }
    var busy: Bool {
        board?.runs.contains { $0.active || $0.reflection?.status == "running" } == true ||
            board?.topics.contains { $0.pending != nil } == true || board?.botDesign?.status == "pending"
    }

    func select(_ providerID: String) {
        self.providerID = providerID
        modelID = provider?.models.first?.id ?? ""
        if !providerID.isEmpty { didSelectProvider = true }
    }

    func installProviders(_ choices: [RACPV2Provider]) {
        guard providers != choices else { return }
        let previous = provider
        providers = choices
        if !didSelectProvider {
            select(choices.first(where: \.isDefault)?.id ?? choices.first?.id ?? "")
        } else if previous?.baseUrl != provider?.baseUrl || previous?.authKind != provider?.authKind ||
                    previous?.protocolName != provider?.protocolName {
            select("")
        } else if provider?.models.contains(where: { $0.id == modelID }) != true {
            modelID = ""
        }
    }

    func configure(_ command: inout WorkspaceCommand, for bot: WorkspaceBoard.Bot? = nil) {
        let route = bot.map { chatModel($0).binding }
        command.providerId = route?.providerId ?? providerID
        command.modelId = route?.modelId ?? modelID
        command.baseUrl = route?.baseUrl ?? provider?.baseUrl
    }
    func chatModel(_ bot: WorkspaceBoard.Bot) -> WorkspaceTaskModel {
        WorkspaceTaskModel(bot, providerId: providerID, baseUrl: provider?.baseUrl ?? "", modelId: modelID)
    }
    func chatModelLabels(_ bot: WorkspaceBoard.Bot) -> (short: String, full: String) {
        let route = chatModel(bot).binding
        guard let service = providers.first(where: { $0.id == route.providerId && $0.baseUrl == route.baseUrl }),
              let model = service.models.first(where: { $0.id == route.modelId }) else { return ("模型不可用", "模型不可用") }
        let title = WorkspaceBotModelDraft.modelTitle(model, in: service.models)
        return (title, service.name + " · " + title)
    }
    func chatModelLabel(_ bot: WorkspaceBoard.Bot) -> String { chatModelLabels(bot).full }
    func chatModelShortLabel(_ bot: WorkspaceBoard.Bot) -> String { chatModelLabels(bot).short }
    func canSend(to bot: WorkspaceBoard.Bot?) -> Bool {
        guard let bot else { return false }
        return !blocked && chatModel(bot).issue(in: providers) == nil
    }
    func botName(_ id: String) -> String { board?.bots.first { $0.id == id }?.name ?? "已移除成员" }
    func open(_ route: WorkspaceRoute) { routes.append(route) }
    func back(replacing route: WorkspaceRoute? = nil) {
        if !routes.isEmpty { routes.removeLast() }
        if let route { routes.append(route) }
    }
    func refresh(models: Bool = false) async {
        guard current, !Task.isCancelled else { return }
        await refreshQueue.enqueue(models ? .boardAndModels : .board).value
    }

    private func loadSnapshot(models: Bool) async {
        guard let client, current, !Task.isCancelled else { return }
        do {
            let result = try await client.workspace(projectID: projectID)
            guard current, !Task.isCancelled else { return }
            install(result)
            if loadsModels && (models || providers.isEmpty) {
                let choices = try await connection.listAdaptorProviders().filter { !$0.models.isEmpty }
                guard current, !Task.isCancelled else { return }
                installProviders(choices)
            }
            if readError != nil { readError = nil }
        } catch {
            if current && !Task.isCancelled { readError = "未能刷新，当前显示上次读取的内容。请下拉重试。" }
        }
    }
    private func install(_ result: WorkspaceBoard) {
        guard current, result.projectId == projectID, result.shouldReplace(board) else { return }
        board = result
    }

    private func authorization(_ command: WorkspaceCommand, board: WorkspaceBoard) throws -> [WorkspaceProviderKey] {
        var result: [WorkspaceProviderKey] = []
        for binding in board.requestedModels(for: command) {
            guard let provider = providers.first(where: { $0.id == binding.providerId && $0.baseUrl == binding.baseUrl }),
                  provider.models.contains(where: { $0.id == binding.modelId }) else {
                throw RACPClientError.server(code: .providerNotConfigured, message: nil)
            }
            if provider.authKind == "none" || result.contains(where: { $0.providerId == provider.id }) { continue }
            guard provider.authKind == "api_key",
                  let record = KeychainStore.loadProviderKeyRecord(hostID: hostID, providerId: provider.id),
                  record.baseURL == provider.baseUrl, !record.value.isEmpty else {
                throw RACPClientError.server(code: .providerSecretMissing, message: nil)
            }
            result.append(.init(providerId: provider.id, baseUrl: provider.baseUrl, apiKey: record.value))
        }
        return result
    }

    /// Retry transport ambiguity only with the original key AND the original expected revision.
    @discardableResult
    func apply(_ command: WorkspaceCommand, snapshot: WorkspaceBoard? = nil) async -> WorkspaceBoard? {
        guard let client, current, let original = snapshot ?? board, original.projectId == projectID, !saving,
              pending == nil || pending?.command.key == command.key else { return nil }
        saving = true
        defer { saving = false }
        do {
            let keys = try authorization(command, board: original)
            let result = try await client.applyWorkspace(command, to: original, providerKeys: keys)
            guard current else { return nil }
            pending = nil
            install(result)
            return result
        } catch RACPClientError.server(let code, _) {
            guard current else { return nil }
            pending = nil
            error = switch code {
            case .conflict where command.action == .taskBudgetDefaults:
                "主机上的设置已变化。已保留你的修改，请核对最新预算后再保存。"
            case .invalidArgument where command.action == .taskBudgetDefaults:
                "请检查请求次数、累计 Token、执行时长和返工上限。"
            case .conflict where command.action == .reviewSetting: "授权或开关状态已变化，已重新读取设置。请核对后重试。"
            case .conflict where command.action == .designBot || command.action == .createDesignedBot:
                "对话或助手信息已更新，请核对名称和最新消息后再生成。"
            case .conflict: "数据或文件已变化，或该成员仍属于团队。请核对最新状态再操作。"
            case .providerSecretMissing: "本机缺少与服务地址匹配的密钥。请在模型设置中重新保存。"
            case .providerNotConfigured: "当前模型或服务地址已变化，请刷新并重新选择。"
            case .invalidArgument: "请检查名称、文本长度、成员顺序和文件名。"
            default: code.userMessage
            }
            await refresh(models: true)
        } catch {
            guard current else { return nil }
            pending = (command, original)
            self.error = "未收到确认。请先核对当前状态；重试会使用同一回执，不会重复执行。"
            await refresh()
        }
        return nil
    }
    func retry() async {
        if let pending { await apply(pending.command, snapshot: pending.snapshot) }
    }
    func acknowledgeUnknown() { pending = nil; objectWillChange.send() }
    func remove(_ id: String, from kind: String) async -> Bool {
        var command = WorkspaceCommand(.remove, id: id)
        command.target = kind
        return await apply(command) != nil
    }
    func earlierSteps(for run: WorkspaceBoard.Run, before: Int) async -> [WorkspaceBoard.Step]? {
        guard let client, current, before > 0, before <= (run.archivedStepCount ?? 0) else { return nil }
        do {
            let steps = try await client.earlierWorkspaceSteps(projectID: projectID, runID: run.id, before: before)
            guard current, !Task.isCancelled, let latest = board?.runs.first(where: { $0.id == run.id }),
                  latest.archivedStepCount == run.archivedStepCount else { return nil }
            return steps
        } catch {
            if current && !Task.isCancelled { self.error = "未能加载较早的返工步骤，请刷新后重试。" }
            return nil
        }
    }
    func preview(_ data: Data, language: String) async throws -> WorkspaceTemplate {
        guard let client, current else { throw CancellationError() }
        let result = try await client.previewWorkspaceTemplate(projectID: projectID, archive: data, language: language)
        guard current else { throw CancellationError() }
        return result
    }
    func export(_ id: String) async throws -> Data {
        guard let client, current else { throw CancellationError() }
        let result = try await client.exportWorkspaceTemplate(projectID: projectID, teamID: id)
        guard current else { throw CancellationError() }
        return result
    }
}
