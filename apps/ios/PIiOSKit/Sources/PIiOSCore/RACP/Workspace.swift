import Foundation

/// A model name alone is ambiguous when multiple services offer it.
public struct WorkspaceModelBinding: Hashable, Sendable {
    public let providerId, baseUrl, modelId: String

    public init(providerId: String, baseUrl: String, modelId: String) {
        self.providerId = providerId
        self.baseUrl = baseUrl
        self.modelId = modelId
    }
}

/// Deliberately excludes goals, file contents, memory, project names and credentials.
public struct WorkspaceInboxSnapshot: Codable, Equatable, Sendable {
    public let items: [Item]
    public let truncated: Bool

    public func filteringProjects(_ includes: (String) -> Bool) -> Self {
        Self(items: items.filter { includes($0.projectId) }, truncated: truncated)
    }

    public func counts(in projectID: String? = nil) -> (pending: Int, active: Int) {
        var pending = 0
        var active = 0
        for item in items where projectID == nil || item.projectId == projectID {
            switch item.status {
            case "running", "planning": active += 1
            case "completed", "accepted", "failed", "canceled": break
            default: pending += 1
            }
        }
        return (pending, active)
    }

    public struct Item: Codable, Identifiable, Equatable, Sendable {
        public let id, projectId, status: String
        public let taskRevision, attempt, createdAt, requests, tokens: Int
        public let routine: Bool
    }
}

/// Topic roles are snapshots with live model preferences. Tasks and routines freeze both.
public struct WorkspaceBoard: Decodable, Sendable {
    /// Reserved for library management. The empty scope has no project path or execution permissions.
    public static let libraryProjectID = ""
    public let sharedLibrary, supportsUnlimitedTaskTokens: Bool?
    public let supportsUnlimitedTaskBudget: Bool?
    public let supportsUnlimitedRepairs: Bool?
    public let taskBudgetDefaults: TaskBudget?

    public struct TaskBudget: Decodable, Equatable, Sendable {
        public let maxRequests, maxTokens, maxSeconds, maxRepairs: Int
        public let unlimitedRepairs: Bool

        public init(maxRequests: Int = 15, maxTokens: Int = 64_000, maxSeconds: Int = 900, maxRepairs: Int = 2,
                    unlimitedRepairs: Bool = false) {
            self.maxRequests = maxRequests
            self.maxTokens = maxTokens
            self.maxSeconds = maxSeconds
            self.maxRepairs = maxRepairs
            self.unlimitedRepairs = unlimitedRepairs
        }

        private enum CodingKeys: CodingKey { case maxRequests, maxTokens, maxSeconds, maxRepairs, unlimitedRepairs }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            maxRequests = try values.decode(Int.self, forKey: .maxRequests)
            maxTokens = try values.decode(Int.self, forKey: .maxTokens)
            maxSeconds = try values.decode(Int.self, forKey: .maxSeconds)
            maxRepairs = try values.decode(Int.self, forKey: .maxRepairs)
            unlimitedRepairs = try values.decodeIfPresent(Bool.self, forKey: .unlimitedRepairs) ?? false
        }

        public func increases(_ previous: Self) -> Bool {
            func raises(_ old: Int, _ next: Int) -> Bool { old > 0 && (next == 0 || next > old) }
            return raises(previous.maxRequests, maxRequests) || raises(previous.maxTokens, maxTokens) ||
                raises(previous.maxSeconds, maxSeconds) ||
                (!previous.unlimitedRepairs && (unlimitedRepairs || maxRepairs > previous.maxRepairs))
        }
    }
    public let projectId: String
    /// Older hosts expose only fixed team tasks.
    public let chiefId: String?
    public let idleReview: IdleReview?
    /// Absent on hosts with only project-wide idle review.
    public let reviewSettings: ReviewSettings?
    public let supportsUnlimitedReview, supportsBotDesign: Bool?
    public let supportsBotModels: Bool?
    public let botDesign: BotDesign?
    public let reviewStorageLimited: Bool?
    public let revision: Int
    public let bots: [Bot]
    public let teams: [Team]
    public let topics: [Topic]
    public let runs: [Run]
    public let memories: [Memory]
    public let routines: [Routine]
    public let delegations: [Delegation]

    public struct Bot: Decodable, Sendable, Identifiable {
        public let id, name, prompt, skill, modelId, thinking: String
        public let providerId, baseUrl: String?
        public let version: Int

        public func resolvedModel(providerId: String, baseUrl: String, modelId: String) -> WorkspaceModelBinding {
            if let pinned = self.providerId, !pinned.isEmpty {
                return .init(providerId: pinned, baseUrl: self.baseUrl ?? "", modelId: self.modelId)
            }
            return .init(providerId: providerId, baseUrl: baseUrl, modelId: self.modelId.isEmpty ? modelId : self.modelId)
        }
    }
    public struct Team: Decodable, Sendable, Identifiable {
        public let id, name, coordinator: String
        public let members: [String]
        public let version: Int
    }
    public struct Message: Decodable, Sendable, Identifiable {
        public let id, text, author: String
        public let providerId, modelId, thinking: String?
        public let at, tokens: Int
    }
    public struct Topic: Decodable, Sendable, Identifiable {
        public let id, name, botId, teamId, coordinator: String
        public let members: [Bot]
        public let messages: [Message]
        public let pending, error: String?
        public var isPrivate: Bool { !botId.isEmpty }
    }
    public struct Memory: Decodable, Sendable, Identifiable {
        public let id, text, scope, target, source: String
        public let enabled: Bool
    }
    public struct Plan: Decodable, Sendable {
        public let goal, path, teamId, topicId, coordinator, providerId, baseUrl, modelId: String
        public let members: [Bot]
        public let criteria: [String]
        public let maxRequests, maxTokens, maxSeconds, maxRepairs: Int
        public let unlimitedRepairs: Bool?
        public let parallel: Bool
        public var modelMembers: [Bot] { parallel ? members : Array(members.prefix(3)) }
    }
    public struct Routine: Decodable, Sendable, Identifiable {
        public let id, name, timeZone: String
        public let enabled: Bool
        public let nextAt, intervalMinutes: Int
        public let plan: Plan
    }
    public struct Delegation: Decodable, Equatable, Sendable, Identifiable {
        public let id: String
        public let until, remaining: Int
    }
    public struct IdleReview: Decodable, Equatable, Sendable {
        public let id: String
        public let providerId, modelId, baseUrl: String
        public let until, remaining, maxTokens, intervalMinutes: Int
        public let unlimitedCount: Bool?
    }
    public struct BotDesign: Decodable, Sendable, Identifiable {
        public let id, topicId, messageId, status, name, prompt, skill, note: String
        public let createdBotId: String?
        public let providerId, modelId, thinking: String?
        public let tokens: Int
    }
    public struct ReviewPreference: Decodable, Equatable, Sendable {
        public let review, evolution: Bool
        public var canEvolve: Bool { review && evolution }
    }
    public struct ReviewSettings: Decodable, Equatable, Sendable {
        public let bots, teams: [String: ReviewPreference]

        public func preference(for run: Run) -> ReviewPreference? {
            if !run.teamId.isEmpty { return teams[run.teamId] }
            return bots[run.botId ?? run.coordinator]
        }
        public var enabledBotCount: Int { bots.values.filter(\.review).count }
        public var enabledTeamCount: Int { teams.values.filter(\.review).count }
        public var hasEnabledTargets: Bool { enabledBotCount + enabledTeamCount > 0 }
    }
    public struct Reflection: Decodable, Sendable {
        public let status, analysis, lesson, revision, note: String
        public let tokens, at: Int
        public let analysisOnly: Bool?
    }
    public struct Step: Decodable, Sendable, Identifiable {
        public let id, kind, author, digest, text: String
        public let taskRevision, attempt, at, tokens: Int
        public let passed: Bool
        public let evidence: [String]
        public let providerId, modelId, thinking: String?
    }
    public struct Assignment: Decodable, Sendable {
        public struct Writer: Decodable, Sendable {
            public let botId, task: String
        }
        public let writers: [Writer]
        public let testerId, reviewerId: String
    }
    public struct Run: Decodable, Sendable, Identifiable {
        public let id, originalGoal, goal, path, teamId, topicId, coordinator, providerId, baseUrl, modelId: String
        public let dispatch, botId: String?
        public let assignment: Assignment?
        public let reflection: Reflection?
        public let sourceRunId: String?
        public let status, stage, routineId, note, artifact, digest, baseline, plan, feedback: String
        public let confirmation: String?
        public let parallel, automatic, planOnly: Bool
        public let members: [Bot]
        public let criteria, originalCriteria: [String]
        public let maxRequests, maxTokens, maxSeconds, maxRepairs: Int
        public let unlimitedRepairs: Bool?
        public var canRepair: Bool { unlimitedRepairs == true || repairs < maxRepairs }
        public var budget: TaskBudget {
            TaskBudget(maxRequests: maxRequests, maxTokens: maxTokens, maxSeconds: maxSeconds,
                       maxRepairs: maxRepairs, unlimitedRepairs: unlimitedRepairs == true)
        }
        public let taskRevision, attempt, requests, tokens, elapsed, repairs, createdAt, startedAt: Int
        public let steps: [Step]
        public let archivedStepCount: Int?
        public var active: Bool { status == "running" || status == "planning" }
        public func modelMembers(planningOnly: Bool) -> [Bot] {
            if planningOnly || dispatch == "direct" { return members.filter { $0.id == coordinator } }
            if dispatch == "chief" {
                guard let assignment, status != "conflict" else { return members }
                let ids = Set(assignment.writers.map(\.botId) + [coordinator, assignment.testerId, assignment.reviewerId])
                return members.filter { ids.contains($0.id) }
            }
            return parallel ? members : Array(members.prefix(3))
        }
        public var terminal: Bool { ["completed", "accepted", "canceled", "failed"].contains(status) }
        public var destination: String {
            path.isEmpty || baseline.isEmpty || baseline.hasPrefix("new:") ? path : "\(path).\(id.prefix(8)).proposal"
        }
    }
}

public struct WorkspaceTemplate: Decodable, Sendable {
    public let bots: [WorkspaceBoard.Bot]
    public let teams: [WorkspaceBoard.Team]
    public let warnings: [String]
}

/// A logical operation keeps its identity across retries. Credentials do not belong in a saved draft.
public struct WorkspaceCommand: Encodable, Sendable {
    public enum Action: String, Encodable, Sendable {
        case bot, team, topic, memory, `import`, remove, send, draft, plan, start, resume, pause
        case edit, cancel, accept, revise, routine, delegate, revoke, toggle, idleReview, reviewSetting, improve
        case designBot, createDesignedBot, discardBotDesign, taskBudgetDefaults
    }
    public let action: Action
    public let key: String
    public var id, name, text, botId, teamId, topicId, coordinator, goal, path, target, scope, source: String?
    public var dispatch: String?
    public var grantId: String?
    public var prompt, skill, thinking, providerId, modelId, baseUrl, digest, timeZone, archive, language: String?
    public var members, criteria: [String]?
    public var enabled, parallel: Bool?
    public var unlimitedRepairs: Bool?
    public var maxRequests, maxTokens, maxSeconds, maxRepairs, intervalMinutes, nextAt, minutes, count: Int?

    public init(_ action: Action, id: String? = nil, key: String = UUID().uuidString) {
        self.action = action
        self.id = id
        self.key = key
    }

    public mutating func setBudget(_ budget: WorkspaceBoard.TaskBudget) {
        maxRequests = budget.maxRequests
        maxTokens = budget.maxTokens
        maxSeconds = budget.maxSeconds
        maxRepairs = budget.maxRepairs
        unlimitedRepairs = budget.unlimitedRepairs ? true : nil
    }
}

extension WorkspaceBoard {
    public func shouldReplace(_ previous: WorkspaceBoard?) -> Bool {
        guard let previous else { return true }
        guard projectId == previous.projectId else { return false }
        if revision != previous.revision { return revision > previous.revision }
        return idleReview != previous.idleReview || delegations != previous.delegations
    }

    /// Only these bindings may receive credentials for this command. Failed or incomplete references fail closed.
    public func requestedModels(for command: WorkspaceCommand) -> [WorkspaceModelBinding] {
        func resolve(_ members: [Bot], _ provider: String, _ base: String, _ model: String) -> [WorkspaceModelBinding] {
            members.map { $0.resolvedModel(providerId: provider, baseUrl: base, modelId: model) }
        }
        switch command.action {
        case .send, .designBot, .idleReview:
            guard let id = command.providerId, let base = command.baseUrl, let model = command.modelId else { return [] }
            let fallback = WorkspaceModelBinding(providerId: id, baseUrl: base, modelId: model)
            if command.action == .idleReview { return command.enabled == true ? [fallback] : [] }
            guard let topic = topics.first(where: { $0.id == command.topicId }) else { return [] }
            let actorID = command.action == .designBot ? chiefId : (command.botId ?? topic.coordinator)
            guard let bot = topic.members.first(where: { $0.id == actorID }) else { return [] }
            return resolve([bot], id, base, model)
        case .plan, .start, .resume:
            guard let run = runs.first(where: { $0.id == command.id }) else { return [] }
            let planning = command.action == .plan || (command.action == .resume && run.planOnly)
            return resolve(run.modelMembers(planningOnly: planning), run.providerId, run.baseUrl, run.modelId)
        case .delegate:
            guard let plan = routines.first(where: { $0.id == command.id })?.plan else { return [] }
            return resolve(plan.modelMembers, plan.providerId, plan.baseUrl, plan.modelId)
        default: return []
        }
    }
}

/// Transient transport value. Never place these keys in WorkspaceCommand, retries, or a workspace snapshot.
public struct WorkspaceProviderKey: Encodable, Sendable {
    public let providerId, baseUrl, apiKey: String
    public init(providerId: String, baseUrl: String, apiKey: String) {
        self.providerId = providerId
        self.baseUrl = baseUrl
        self.apiKey = apiKey
    }
}
