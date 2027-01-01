import Foundation

public enum WorkspaceToolPolicy: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case none
    case readOnly = "read_only"
    case coding
    case fullAccess = "full_access"

    public var allowsCodeChanges: Bool { self == .coding || self == .fullAccess }
}

public enum WorkspaceSchedule: String, Codable, CaseIterable, Sendable {
    case interval, daily, weekdays, weekly
}

public enum WorkspaceApprovalMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case ask
    case auto
}

public enum WorkspaceDeliveryMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case direct
    case proposal
}

public enum WorkspaceApprovalDecision: String, Codable, Equatable, Sendable {
    case deny
    case allowOnce = "allow_once"
    case allowTask = "allow_task"
}

public enum WorkspaceApprovalRisk: String, Codable, Equatable, Sendable {
    case low
    case medium
    case high
}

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
    public let observedAt: Int?

    public func filteringProjects(_ includes: (String) -> Bool) -> Self {
        Self(items: items.filter { includes($0.projectId) }, truncated: truncated, observedAt: observedAt)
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
        public let notifyOnResult: Bool?
        public let resultTopicId: String?
        public let resultAt: Int?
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
        public let toolPolicy: WorkspaceToolPolicy?
        public let approvalMode: WorkspaceApprovalMode?
        public let deliveryMode: WorkspaceDeliveryMode?
        public let chatReadOnlyTools: Bool?

        public var effectiveToolPolicy: WorkspaceToolPolicy { toolPolicy ?? .readOnly }
        public var effectiveApprovalMode: WorkspaceApprovalMode { toolPolicy == .fullAccess ? .auto : approvalMode ?? .ask }
        public var effectiveDeliveryMode: WorkspaceDeliveryMode { deliveryMode ?? .direct }
        public var effectiveChatReadOnlyTools: Bool { chatReadOnlyTools ?? true }

        public init(maxRequests: Int = 15, maxTokens: Int = 64_000, maxSeconds: Int = 900, maxRepairs: Int = 2,
                    unlimitedRepairs: Bool = false, toolPolicy: WorkspaceToolPolicy? = nil,
                    approvalMode: WorkspaceApprovalMode? = nil, deliveryMode: WorkspaceDeliveryMode? = nil,
                    chatReadOnlyTools: Bool? = nil) {
            self.maxRequests = maxRequests
            self.maxTokens = maxTokens
            self.maxSeconds = maxSeconds
            self.maxRepairs = maxRepairs
            self.unlimitedRepairs = unlimitedRepairs
            self.toolPolicy = toolPolicy
            self.approvalMode = approvalMode
            self.deliveryMode = deliveryMode
            self.chatReadOnlyTools = chatReadOnlyTools
        }

        private enum CodingKeys: CodingKey {
            case maxRequests, maxTokens, maxSeconds, maxRepairs, unlimitedRepairs
            case toolPolicy, approvalMode, deliveryMode, chatReadOnlyTools
        }

        public init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            maxRequests = try values.decode(Int.self, forKey: .maxRequests)
            maxTokens = try values.decode(Int.self, forKey: .maxTokens)
            maxSeconds = try values.decode(Int.self, forKey: .maxSeconds)
            maxRepairs = try values.decode(Int.self, forKey: .maxRepairs)
            unlimitedRepairs = try values.decodeIfPresent(Bool.self, forKey: .unlimitedRepairs) ?? false
            toolPolicy = try values.decodeIfPresent(WorkspaceToolPolicy.self, forKey: .toolPolicy)
            approvalMode = try values.decodeIfPresent(WorkspaceApprovalMode.self, forKey: .approvalMode)
            deliveryMode = try values.decodeIfPresent(WorkspaceDeliveryMode.self, forKey: .deliveryMode)
            chatReadOnlyTools = try values.decodeIfPresent(Bool.self, forKey: .chatReadOnlyTools)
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
    public let activeActors: [ActiveActor]?
    public let pendingApprovals: [PendingApproval]?

    public struct Bot: Decodable, Equatable, Sendable, Identifiable {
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
    public struct Team: Decodable, Equatable, Sendable, Identifiable {
        public let id, name, coordinator: String
        public let members: [String]
        public let version: Int
    }
    public struct Message: Decodable, Equatable, Sendable, Identifiable {
        public let id, text, author: String
        /// The user's opening message and every reply in that round share this ID.
        public let discussionId, replyTo, outcome: String?
        public let tools: [Step.ToolTrace]?
        public let routineRunId, routineName: String?
        public let routineFailed: Bool?
        public let manualRoutine: Bool?
        public let providerId, modelId, thinking: String?
        public let at, tokens: Int
    }
    public struct Topic: Decodable, Equatable, Sendable, Identifiable {
        public let id, name, botId, teamId, coordinator: String
        public let members: [Bot]
        public let messages: [Message]
        public let archivedResultCount: Int?
        public let pending, error: String?
        public struct Discussion: Decodable, Equatable, Sendable {
            public let botId, mode: String
            public let toolPolicy: WorkspaceToolPolicy?
            public let focus: String?
        }
        public let discussion: Discussion?
        public let discussionStopped: Bool?
        public let readOnlyTools: Bool?
        public var isPrivate: Bool { !botId.isEmpty }

        public var discussionMembers: [Bot] {
            guard !isPrivate, !teamId.isEmpty, (2...6).contains(members.count),
                  Set(members.map(\.id)).count == members.count,
                  members.contains(where: { $0.id == coordinator }) else { return [] }
            return members
        }

        public var pendingDiscussionID: String? {
            guard !isPrivate, let pending, messages.last?.discussionId == pending else { return nil }
            return pending
        }
    }
    public struct Memory: Decodable, Sendable, Identifiable {
        public let id, text, scope, target, source: String
        public let enabled: Bool
    }
    public struct Plan: Decodable, Equatable, Sendable {
        public let goal, path, teamId, topicId, coordinator, providerId, baseUrl, modelId: String
        public let dispatch, botId: String?
        public var isSolo: Bool { dispatch == "direct" && botId == coordinator && members.count == 1 && members.first?.id == coordinator }
        public let members: [Bot]
        public let criteria: [String]
        public let maxRequests, maxTokens, maxSeconds, maxRepairs: Int
        public let unlimitedRepairs: Bool?
        public let parallel: Bool
        public let toolPolicy: WorkspaceToolPolicy?
        public let approvalMode: WorkspaceApprovalMode?
        public let deliveryMode: WorkspaceDeliveryMode?
        public var modelMembers: [Bot] { parallel ? members : Array(members.prefix(3)) }
    }
    public struct Routine: Decodable, Sendable, Identifiable {
        public let id, name, timeZone: String
        public let enabled: Bool
        public let nextAt, intervalMinutes: Int
        public let editRevision: Int?
        public let plan: Plan
        public let schedule: WorkspaceSchedule?
        public let notifyOnResult, needsAuthorization: Bool?
        public let issue: String?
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
    public struct ActiveActorTool: Decodable, Equatable, Sendable, Identifiable {
        public let toolCallId, toolName, status: String
        public let inputSummary, outputPreview: String?
        public let durationMs: Int?
        public var id: String { toolCallId }

        public init(toolCallId: String, toolName: String, status: String,
                    inputSummary: String? = nil, outputPreview: String? = nil, durationMs: Int? = nil) {
            self.toolCallId = toolCallId
            self.toolName = toolName
            self.status = status
            self.inputSummary = inputSummary
            self.outputPreview = outputPreview
            self.durationMs = durationMs
        }
    }
    public struct ActiveActor: Decodable, Equatable, Sendable, Identifiable {
        public let projectId, runId, topicId, stepId, botId, kind: String
        public let attempt, taskRevision: Int
        public let assignedTask: String?
        public let modelId, providerId: String
        public let startedAt: Int
        public let text: String
        public let tools: [ActiveActorTool]
        public var id: String { stepId }

        public init(projectId: String, runId: String, topicId: String, stepId: String, botId: String,
                    kind: String, attempt: Int, taskRevision: Int, assignedTask: String? = nil,
                    modelId: String, providerId: String, startedAt: Int, text: String, tools: [ActiveActorTool]) {
            self.projectId = projectId
            self.runId = runId
            self.topicId = topicId
            self.stepId = stepId
            self.botId = botId
            self.kind = kind
            self.attempt = attempt
            self.taskRevision = taskRevision
            self.assignedTask = assignedTask
            self.modelId = modelId
            self.providerId = providerId
            self.startedAt = startedAt
            self.text = text
            self.tools = tools
        }
    }
    public struct PendingApproval: Decodable, Equatable, Sendable, Identifiable {
        public let approvalId, projectId, runId, topicId, stepId, botId, botName, toolName: String
        public let risk: WorkspaceApprovalRisk
        public let summary, inputPreview: String
        public let taskRevision, revision, expiresAt: Int
        public var id: String { approvalId }

        public init(approvalId: String, projectId: String, runId: String, topicId: String, stepId: String,
                    botId: String, botName: String, toolName: String, risk: WorkspaceApprovalRisk,
                    summary: String, inputPreview: String, taskRevision: Int, revision: Int, expiresAt: Int) {
            self.approvalId = approvalId
            self.projectId = projectId
            self.runId = runId
            self.topicId = topicId
            self.stepId = stepId
            self.botId = botId
            self.botName = botName
            self.toolName = toolName
            self.risk = risk
            self.summary = summary
            self.inputPreview = inputPreview
            self.taskRevision = taskRevision
            self.revision = revision
            self.expiresAt = expiresAt
        }
    }
    public struct Step: Decodable, Equatable, Sendable, Identifiable {
        public struct ToolTrace: Decodable, Equatable, Sendable, Identifiable {
            public let id, name, status: String
            public let inputSummary, outputPreview: String?
            public let durationMs: Int?

            public init(id: String, name: String, status: String,
                        inputSummary: String? = nil, outputPreview: String? = nil, durationMs: Int? = nil) {
                self.id = id
                self.name = name
                self.status = status
                self.inputSummary = inputSummary
                self.outputPreview = outputPreview
                self.durationMs = durationMs
            }
        }
        public let id, kind, author, digest, text: String
        public let taskRevision, attempt, at, tokens: Int
        public let passed: Bool
        public let evidence: [String]
        public let providerId, modelId, thinking: String?
        public let tools: [ToolTrace]?

        public init(id: String, kind: String, author: String, digest: String, text: String,
                    taskRevision: Int, attempt: Int, at: Int, tokens: Int, passed: Bool,
                    evidence: [String], providerId: String? = nil, modelId: String? = nil,
                    thinking: String? = nil, tools: [ToolTrace]? = nil) {
            self.id = id
            self.kind = kind
            self.author = author
            self.digest = digest
            self.text = text
            self.taskRevision = taskRevision
            self.attempt = attempt
            self.at = at
            self.tokens = tokens
            self.passed = passed
            self.evidence = evidence
            self.providerId = providerId
            self.modelId = modelId
            self.thinking = thinking
            self.tools = tools
        }
    }
    public struct Assignment: Decodable, Equatable, Sendable {
        public struct Writer: Decodable, Equatable, Sendable {
            public let botId, task: String
            public init(botId: String, task: String) {
                self.botId = botId
                self.task = task
            }
        }
        public let writers: [Writer]
        public let testerId, reviewerId: String
        public init(writers: [Writer], testerId: String, reviewerId: String) {
            self.writers = writers
            self.testerId = testerId
            self.reviewerId = reviewerId
        }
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
        public let manualRoutine: Bool?
        public let members: [Bot]
        public let criteria, originalCriteria: [String]
        public let maxRequests, maxTokens, maxSeconds, maxRepairs: Int
        public let unlimitedRepairs: Bool?
        public let toolPolicy: WorkspaceToolPolicy?
        public let approvalMode: WorkspaceApprovalMode?
        public let deliveryMode: WorkspaceDeliveryMode?
        public var effectiveToolPolicy: WorkspaceToolPolicy { toolPolicy ?? .readOnly }
        public var effectiveApprovalMode: WorkspaceApprovalMode { toolPolicy == .fullAccess ? .auto : approvalMode ?? .ask }
        public var effectiveDeliveryMode: WorkspaceDeliveryMode { deliveryMode ?? .direct }
        public var canRepair: Bool { unlimitedRepairs == true || repairs < maxRepairs }
        public var budget: TaskBudget {
            TaskBudget(maxRequests: maxRequests, maxTokens: maxTokens, maxSeconds: maxSeconds,
                       maxRepairs: maxRepairs, unlimitedRepairs: unlimitedRepairs == true)
        }
        public let taskRevision, attempt, requests, tokens, elapsed, repairs, createdAt, startedAt: Int
        public let steps: [Step]
        public let archivedStepCount: Int?
        public let changedFiles: [String]?
        public let deliveryDiff: String?
        public let diskEditsApplied: Bool?
        public let resultTopicId: String?
        public var hasAppliedEdits: Bool {
            if let diskEditsApplied { return diskEditsApplied }
            return (path.isEmpty || changedFiles?.isEmpty == false) && steps.contains { step in
                step.taskRevision == taskRevision && step.attempt == attempt &&
                (step.kind == "write" || step.kind == "merge") && step.tools?.contains {
                    $0.status == "completed" && ["edit", "write", "bash"].contains($0.name)
                } == true
            }
        }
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
            if hasAppliedEdits || deliveryMode == .direct { return path }
            return path.isEmpty || baseline.isEmpty || baseline.hasPrefix("new:")
                ? path
                : "\(path).\(id.prefix(8)).proposal"
        }

        public init(
            id: String, originalGoal: String, goal: String, path: String, teamId: String, topicId: String,
            coordinator: String, providerId: String, baseUrl: String, modelId: String,
            dispatch: String? = nil, botId: String? = nil, assignment: Assignment? = nil,
            reflection: Reflection? = nil, sourceRunId: String? = nil,
            status: String, stage: String, routineId: String, note: String, artifact: String,
            digest: String, baseline: String, plan: String, feedback: String, confirmation: String? = nil,
            parallel: Bool, automatic: Bool, planOnly: Bool, members: [Bot],
            criteria: [String], originalCriteria: [String],
            maxRequests: Int, maxTokens: Int, maxSeconds: Int, maxRepairs: Int, unlimitedRepairs: Bool? = nil,
            toolPolicy: WorkspaceToolPolicy? = nil, approvalMode: WorkspaceApprovalMode? = nil,
            deliveryMode: WorkspaceDeliveryMode? = nil,
            taskRevision: Int, attempt: Int, requests: Int, tokens: Int, elapsed: Int, repairs: Int,
            createdAt: Int, startedAt: Int, steps: [Step], archivedStepCount: Int? = nil,
            changedFiles: [String]? = nil, deliveryDiff: String? = nil, diskEditsApplied: Bool? = nil,
            resultTopicId: String? = nil, manualRoutine: Bool? = nil
        ) {
            self.id = id
            self.originalGoal = originalGoal
            self.goal = goal
            self.path = path
            self.teamId = teamId
            self.topicId = topicId
            self.coordinator = coordinator
            self.providerId = providerId
            self.baseUrl = baseUrl
            self.modelId = modelId
            self.dispatch = dispatch
            self.botId = botId
            self.assignment = assignment
            self.reflection = reflection
            self.sourceRunId = sourceRunId
            self.status = status
            self.stage = stage
            self.routineId = routineId
            self.note = note
            self.artifact = artifact
            self.digest = digest
            self.baseline = baseline
            self.plan = plan
            self.feedback = feedback
            self.confirmation = confirmation
            self.parallel = parallel
            self.automatic = automatic
            self.planOnly = planOnly
            self.members = members
            self.criteria = criteria
            self.originalCriteria = originalCriteria
            self.maxRequests = maxRequests
            self.maxTokens = maxTokens
            self.maxSeconds = maxSeconds
            self.maxRepairs = maxRepairs
            self.unlimitedRepairs = unlimitedRepairs
            self.toolPolicy = toolPolicy
            self.approvalMode = approvalMode
            self.deliveryMode = deliveryMode
            self.taskRevision = taskRevision
            self.attempt = attempt
            self.requests = requests
            self.tokens = tokens
            self.elapsed = elapsed
            self.repairs = repairs
            self.createdAt = createdAt
            self.startedAt = startedAt
            self.steps = steps
            self.archivedStepCount = archivedStepCount
            self.changedFiles = changedFiles
            self.deliveryDiff = deliveryDiff
            self.diskEditsApplied = diskEditsApplied
            self.resultTopicId = resultTopicId
            self.manualRoutine = manualRoutine
        }

        public func withLivePatch(
            status: String? = nil,
            stage: String? = nil,
            note: String? = nil,
            requests: Int? = nil,
            tokens: Int? = nil,
            elapsed: Int? = nil,
            repairs: Int? = nil,
            assignment: Assignment? = nil,
            steps: [Step]? = nil,
            changedFiles: [String]? = nil,
            deliveryDiff: String? = nil
        ) -> Run {
            Run(
                id: id, originalGoal: originalGoal, goal: goal, path: path, teamId: teamId, topicId: topicId,
                coordinator: coordinator, providerId: providerId, baseUrl: baseUrl, modelId: modelId,
                dispatch: dispatch, botId: botId, assignment: assignment ?? self.assignment,
                reflection: reflection, sourceRunId: sourceRunId,
                status: status ?? self.status, stage: stage ?? self.stage, routineId: routineId,
                note: note ?? self.note, artifact: artifact, digest: digest, baseline: baseline,
                plan: plan, feedback: feedback, confirmation: confirmation,
                parallel: parallel, automatic: automatic, planOnly: planOnly, members: members,
                criteria: criteria, originalCriteria: originalCriteria,
                maxRequests: maxRequests, maxTokens: maxTokens, maxSeconds: maxSeconds,
                maxRepairs: maxRepairs, unlimitedRepairs: unlimitedRepairs,
                toolPolicy: toolPolicy, approvalMode: approvalMode, deliveryMode: deliveryMode,
                taskRevision: taskRevision, attempt: attempt,
                requests: requests ?? self.requests, tokens: tokens ?? self.tokens,
                elapsed: elapsed ?? self.elapsed, repairs: repairs ?? self.repairs,
                createdAt: createdAt, startedAt: startedAt,
                steps: steps ?? self.steps, archivedStepCount: archivedStepCount,
                changedFiles: changedFiles ?? self.changedFiles,
                deliveryDiff: deliveryDiff ?? self.deliveryDiff,
                diskEditsApplied: diskEditsApplied, resultTopicId: resultTopicId, manualRoutine: manualRoutine
            )
        }
    }
}

public struct WorkspaceTemplate: Decodable, Sendable {
    public let bots: [WorkspaceBoard.Bot]
    public let teams: [WorkspaceBoard.Team]
    public let warnings: [String]
}

/// A logical operation keeps its identity across retries. Credentials do not belong in a saved draft.
public struct WorkspaceCommand: Codable, Equatable, Sendable {
    public enum Action: String, Codable, Sendable {
        case bot, team, topic, topicSettings, memory, `import`, remove, send, discuss, stopDiscussion
        case draft, plan, start, resume, pause
        case edit, cancel, accept, revise, routine, editRoutine, runRoutineNow, routineSettings, delegate, revoke, toggle, idleReview, reviewSetting, improve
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
    public var schedule: WorkspaceSchedule?
    public var notifyOnResult: Bool?
    public var unlimitedRepairs: Bool?
    public var maxRequests, maxTokens, maxSeconds, maxRepairs, intervalMinutes, nextAt, minutes, count: Int?
    public var toolPolicy: WorkspaceToolPolicy?
    public var approvalMode: WorkspaceApprovalMode?
    public var deliveryMode: WorkspaceDeliveryMode?
    public var applyMode: WorkspaceDeliveryMode?
    public var chatReadOnlyTools: Bool?
    public var readOnlyTools: Bool?
    /// Local-only flag (never encoded on wire) so `.topicSettings` encodes `"readOnlyTools": null`
    /// while preserving `Codable` round-trip equality for persisted pending actions.
    public var clearReadOnlyTools: Bool?

    public init(_ action: Action, id: String? = nil, key: String = UUID().uuidString) {
        self.action = action
        self.id = id
        self.key = key
    }

    private enum CodingKeys: String, CodingKey {
        case action, key
        case id, name, text, botId, teamId, topicId, coordinator, goal, path, target, scope, source
        case dispatch, grantId
        case prompt, skill, thinking, providerId, modelId, baseUrl, digest, timeZone, archive, language
        case members, criteria
        case enabled, parallel, unlimitedRepairs, schedule, notifyOnResult
        case maxRequests, maxTokens, maxSeconds, maxRepairs, intervalMinutes, nextAt, minutes, count
        case toolPolicy, approvalMode, deliveryMode, applyMode, chatReadOnlyTools, readOnlyTools
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        action = try c.decode(Action.self, forKey: .action)
        key = try c.decode(String.self, forKey: .key)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        text = try c.decodeIfPresent(String.self, forKey: .text)
        botId = try c.decodeIfPresent(String.self, forKey: .botId)
        teamId = try c.decodeIfPresent(String.self, forKey: .teamId)
        topicId = try c.decodeIfPresent(String.self, forKey: .topicId)
        coordinator = try c.decodeIfPresent(String.self, forKey: .coordinator)
        goal = try c.decodeIfPresent(String.self, forKey: .goal)
        path = try c.decodeIfPresent(String.self, forKey: .path)
        target = try c.decodeIfPresent(String.self, forKey: .target)
        scope = try c.decodeIfPresent(String.self, forKey: .scope)
        source = try c.decodeIfPresent(String.self, forKey: .source)
        dispatch = try c.decodeIfPresent(String.self, forKey: .dispatch)
        grantId = try c.decodeIfPresent(String.self, forKey: .grantId)
        prompt = try c.decodeIfPresent(String.self, forKey: .prompt)
        skill = try c.decodeIfPresent(String.self, forKey: .skill)
        thinking = try c.decodeIfPresent(String.self, forKey: .thinking)
        providerId = try c.decodeIfPresent(String.self, forKey: .providerId)
        modelId = try c.decodeIfPresent(String.self, forKey: .modelId)
        baseUrl = try c.decodeIfPresent(String.self, forKey: .baseUrl)
        digest = try c.decodeIfPresent(String.self, forKey: .digest)
        timeZone = try c.decodeIfPresent(String.self, forKey: .timeZone)
        archive = try c.decodeIfPresent(String.self, forKey: .archive)
        language = try c.decodeIfPresent(String.self, forKey: .language)
        members = try c.decodeIfPresent([String].self, forKey: .members)
        criteria = try c.decodeIfPresent([String].self, forKey: .criteria)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled)
        schedule = try c.decodeIfPresent(WorkspaceSchedule.self, forKey: .schedule)
        notifyOnResult = try c.decodeIfPresent(Bool.self, forKey: .notifyOnResult)
        parallel = try c.decodeIfPresent(Bool.self, forKey: .parallel)
        unlimitedRepairs = try c.decodeIfPresent(Bool.self, forKey: .unlimitedRepairs)
        maxRequests = try c.decodeIfPresent(Int.self, forKey: .maxRequests)
        maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens)
        maxSeconds = try c.decodeIfPresent(Int.self, forKey: .maxSeconds)
        maxRepairs = try c.decodeIfPresent(Int.self, forKey: .maxRepairs)
        intervalMinutes = try c.decodeIfPresent(Int.self, forKey: .intervalMinutes)
        nextAt = try c.decodeIfPresent(Int.self, forKey: .nextAt)
        minutes = try c.decodeIfPresent(Int.self, forKey: .minutes)
        count = try c.decodeIfPresent(Int.self, forKey: .count)
        toolPolicy = try c.decodeIfPresent(WorkspaceToolPolicy.self, forKey: .toolPolicy)
        approvalMode = try c.decodeIfPresent(WorkspaceApprovalMode.self, forKey: .approvalMode)
        deliveryMode = try c.decodeIfPresent(WorkspaceDeliveryMode.self, forKey: .deliveryMode)
        applyMode = try c.decodeIfPresent(WorkspaceDeliveryMode.self, forKey: .applyMode)
        chatReadOnlyTools = try c.decodeIfPresent(Bool.self, forKey: .chatReadOnlyTools)
        if c.contains(.readOnlyTools), try c.decodeNil(forKey: .readOnlyTools) {
            readOnlyTools = nil
            clearReadOnlyTools = true
        } else {
            readOnlyTools = try c.decodeIfPresent(Bool.self, forKey: .readOnlyTools)
            clearReadOnlyTools = nil
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(action, forKey: .action)
        try c.encode(key, forKey: .key)
        try c.encodeIfPresent(id, forKey: .id)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(text, forKey: .text)
        try c.encodeIfPresent(botId, forKey: .botId)
        try c.encodeIfPresent(teamId, forKey: .teamId)
        try c.encodeIfPresent(topicId, forKey: .topicId)
        try c.encodeIfPresent(coordinator, forKey: .coordinator)
        try c.encodeIfPresent(goal, forKey: .goal)
        try c.encodeIfPresent(path, forKey: .path)
        try c.encodeIfPresent(target, forKey: .target)
        try c.encodeIfPresent(scope, forKey: .scope)
        try c.encodeIfPresent(source, forKey: .source)
        try c.encodeIfPresent(dispatch, forKey: .dispatch)
        try c.encodeIfPresent(grantId, forKey: .grantId)
        try c.encodeIfPresent(prompt, forKey: .prompt)
        try c.encodeIfPresent(skill, forKey: .skill)
        try c.encodeIfPresent(thinking, forKey: .thinking)
        try c.encodeIfPresent(providerId, forKey: .providerId)
        try c.encodeIfPresent(modelId, forKey: .modelId)
        try c.encodeIfPresent(baseUrl, forKey: .baseUrl)
        try c.encodeIfPresent(digest, forKey: .digest)
        try c.encodeIfPresent(timeZone, forKey: .timeZone)
        try c.encodeIfPresent(archive, forKey: .archive)
        try c.encodeIfPresent(language, forKey: .language)
        try c.encodeIfPresent(members, forKey: .members)
        try c.encodeIfPresent(criteria, forKey: .criteria)
        try c.encodeIfPresent(enabled, forKey: .enabled)
        try c.encodeIfPresent(schedule, forKey: .schedule)
        try c.encodeIfPresent(notifyOnResult, forKey: .notifyOnResult)
        try c.encodeIfPresent(parallel, forKey: .parallel)
        try c.encodeIfPresent(unlimitedRepairs, forKey: .unlimitedRepairs)
        try c.encodeIfPresent(maxRequests, forKey: .maxRequests)
        try c.encodeIfPresent(maxTokens, forKey: .maxTokens)
        try c.encodeIfPresent(maxSeconds, forKey: .maxSeconds)
        try c.encodeIfPresent(maxRepairs, forKey: .maxRepairs)
        try c.encodeIfPresent(intervalMinutes, forKey: .intervalMinutes)
        try c.encodeIfPresent(nextAt, forKey: .nextAt)
        try c.encodeIfPresent(minutes, forKey: .minutes)
        try c.encodeIfPresent(count, forKey: .count)
        try c.encodeIfPresent(toolPolicy, forKey: .toolPolicy)
        try c.encodeIfPresent(approvalMode, forKey: .approvalMode)
        try c.encodeIfPresent(deliveryMode, forKey: .deliveryMode)
        try c.encodeIfPresent(applyMode, forKey: .applyMode)
        try c.encodeIfPresent(chatReadOnlyTools, forKey: .chatReadOnlyTools)
        if action == .topicSettings && clearReadOnlyTools == true {
            try c.encodeNil(forKey: .readOnlyTools)
        } else {
            try c.encodeIfPresent(readOnlyTools, forKey: .readOnlyTools)
        }
    }

    public mutating func setBudget(_ budget: WorkspaceBoard.TaskBudget) {
        maxRequests = budget.maxRequests
        maxTokens = budget.maxTokens
        maxSeconds = budget.maxSeconds
        maxRepairs = budget.maxRepairs
        unlimitedRepairs = budget.unlimitedRepairs ? true : nil
    }

    public mutating func setDefaults(_ defaults: WorkspaceBoard.TaskBudget) {
        setBudget(defaults)
        toolPolicy = defaults.toolPolicy
        approvalMode = defaults.approvalMode
        deliveryMode = defaults.deliveryMode
        chatReadOnlyTools = defaults.chatReadOnlyTools
    }
}

public struct WorkspaceApprovalResponse: Decodable, Equatable, Sendable {
    public let resolved: Bool
    public let alreadyResolved: Bool

    public init(resolved: Bool, alreadyResolved: Bool) {
        self.resolved = resolved
        self.alreadyResolved = alreadyResolved
    }
}

public enum WorkspaceStreamEvent: Equatable, Sendable {
    public struct ActorStarted: Decodable, Equatable, Sendable {
        public let projectId, runId, topicId, stepId, botId, kind: String
        public let attempt, taskRevision: Int
        public let startedAt: Int?
        public let assignedTask: String?
        public let modelId, providerId: String

        public init(projectId: String, runId: String, topicId: String, stepId: String, botId: String,
                    kind: String, attempt: Int, taskRevision: Int, assignedTask: String? = nil,
                    modelId: String, providerId: String, startedAt: Int? = nil) {
            self.projectId = projectId
            self.runId = runId
            self.topicId = topicId
            self.stepId = stepId
            self.startedAt = startedAt
            self.botId = botId
            self.kind = kind
            self.attempt = attempt
            self.taskRevision = taskRevision
            self.assignedTask = assignedTask
            self.modelId = modelId
            self.providerId = providerId
        }
    }

    public struct ActorDelta: Decodable, Equatable, Sendable {
        public let projectId, runId, topicId, stepId, botId, delta: String

        public init(projectId: String, runId: String, topicId: String, stepId: String, botId: String, delta: String) {
            self.projectId = projectId
            self.runId = runId
            self.topicId = topicId
            self.stepId = stepId
            self.botId = botId
            self.delta = delta
        }
    }

    public struct ActorTool: Decodable, Equatable, Sendable {
        public let projectId, runId, topicId, stepId, botId: String
        public let toolCallId, toolName, status: String
        public let inputSummary, outputPreview: String?
        public let durationMs: Int?

        public init(projectId: String, runId: String, topicId: String, stepId: String, botId: String,
                    toolCallId: String, toolName: String, status: String,
                    inputSummary: String? = nil, outputPreview: String? = nil, durationMs: Int? = nil) {
            self.projectId = projectId
            self.runId = runId
            self.topicId = topicId
            self.stepId = stepId
            self.botId = botId
            self.toolCallId = toolCallId
            self.toolName = toolName
            self.status = status
            self.inputSummary = inputSummary
            self.outputPreview = outputPreview
            self.durationMs = durationMs
        }
    }

    public struct ActorCompleted: Decodable, Equatable, Sendable {
        public let projectId, runId, topicId, stepId, botId, kind: String
        public let passed: Bool?
        public let summary, text: String
        public let evidence: [String]?
        public let tools: [WorkspaceBoard.Step.ToolTrace]?
        public let tokens, durationMs: Int

        public init(projectId: String, runId: String, topicId: String, stepId: String, botId: String, kind: String,
                    passed: Bool? = nil, summary: String, text: String, evidence: [String]? = nil,
                    tools: [WorkspaceBoard.Step.ToolTrace]? = nil, tokens: Int, durationMs: Int) {
            self.projectId = projectId
            self.runId = runId
            self.topicId = topicId
            self.stepId = stepId
            self.botId = botId
            self.kind = kind
            self.passed = passed
            self.summary = summary
            self.text = text
            self.evidence = evidence
            self.tools = tools
            self.tokens = tokens
            self.durationMs = durationMs
        }
    }

    public struct ApprovalRequested: Decodable, Equatable, Sendable {
        public let projectId, runId, topicId, botId: String
        public let approval: WorkspaceBoard.PendingApproval

        public init(projectId: String, runId: String, topicId: String, botId: String,
                    approval: WorkspaceBoard.PendingApproval) {
            self.projectId = projectId
            self.runId = runId
            self.topicId = topicId
            self.botId = botId
            self.approval = approval
        }
    }

    public struct ApprovalResolved: Decodable, Equatable, Sendable {
        public let projectId, runId, topicId, botId, approvalId, status: String

        public init(projectId: String, runId: String, topicId: String, botId: String, approvalId: String, status: String) {
            self.projectId = projectId
            self.runId = runId
            self.topicId = topicId
            self.botId = botId
            self.approvalId = approvalId
            self.status = status
        }
    }

    public struct RunUpdated: Decodable, Equatable, Sendable {
        public let projectId, runId, topicId, status, stage, note: String
        public let requests, tokens, elapsed, repairs: Int
        public let assignment: WorkspaceBoard.Assignment?
        public let changedFiles: [String]?
        public let deliveryDiff: String?
        public let revision: Int

        public init(projectId: String, runId: String, topicId: String, status: String, stage: String, note: String,
                    requests: Int, tokens: Int, elapsed: Int, repairs: Int,
                    assignment: WorkspaceBoard.Assignment? = nil, changedFiles: [String]? = nil,
                    deliveryDiff: String? = nil, revision: Int) {
            self.projectId = projectId
            self.runId = runId
            self.topicId = topicId
            self.status = status
            self.stage = stage
            self.note = note
            self.requests = requests
            self.tokens = tokens
            self.elapsed = elapsed
            self.repairs = repairs
            self.assignment = assignment
            self.changedFiles = changedFiles
            self.deliveryDiff = deliveryDiff
            self.revision = revision
        }
    }

    case actorStarted(ActorStarted)
    case actorDelta(ActorDelta)
    case actorTool(ActorTool)
    case actorCompleted(ActorCompleted)
    case approvalRequested(ApprovalRequested)
    case approvalResolved(ApprovalResolved)
    case runUpdated(RunUpdated)

    public var projectId: String {
        switch self {
        case .actorStarted(let payload): return payload.projectId
        case .actorDelta(let payload): return payload.projectId
        case .actorTool(let payload): return payload.projectId
        case .actorCompleted(let payload): return payload.projectId
        case .approvalRequested(let payload): return payload.projectId
        case .approvalResolved(let payload): return payload.projectId
        case .runUpdated(let payload): return payload.projectId
        }
    }

    public static func parse(_ event: RACPEvent) -> WorkspaceStreamEvent? {
        if let scope = event.scope, scope != .host { return nil }
        guard let kind = event.kind, let body = event.payload.value(at: ["payload"]) else { return nil }
        switch kind {
        case "workspace.actor.started":
            return (try? ActorStarted.decoded(from: body)).map(Self.actorStarted)
        case "workspace.actor.delta":
            return (try? ActorDelta.decoded(from: body)).map(Self.actorDelta)
        case "workspace.actor.tool":
            return (try? ActorTool.decoded(from: body)).map(Self.actorTool)
        case "workspace.actor.completed":
            return (try? ActorCompleted.decoded(from: body)).map(Self.actorCompleted)
        case "workspace.approval.requested":
            return (try? ApprovalRequested.decoded(from: body)).map(Self.approvalRequested)
        case "workspace.approval.resolved":
            return (try? ApprovalResolved.decoded(from: body)).map(Self.approvalResolved)
        case "workspace.run.updated":
            return (try? RunUpdated.decoded(from: body)).map(Self.runUpdated)
        default:
            return nil
        }
    }
}

extension WorkspaceBoard {
    public func withRevision(_ nextRevision: Int) -> WorkspaceBoard {
        WorkspaceBoard(
            sharedLibrary: sharedLibrary,
            supportsUnlimitedTaskTokens: supportsUnlimitedTaskTokens,
            supportsUnlimitedTaskBudget: supportsUnlimitedTaskBudget,
            supportsUnlimitedRepairs: supportsUnlimitedRepairs,
            taskBudgetDefaults: taskBudgetDefaults,
            projectId: projectId,
            chiefId: chiefId,
            idleReview: idleReview,
            reviewSettings: reviewSettings,
            supportsUnlimitedReview: supportsUnlimitedReview,
            supportsBotDesign: supportsBotDesign,
            supportsBotModels: supportsBotModels,
            botDesign: botDesign,
            reviewStorageLimited: reviewStorageLimited,
            revision: nextRevision,
            bots: bots,
            teams: teams,
            topics: topics,
            runs: runs,
            memories: memories,
            routines: routines,
            delegations: delegations,
            activeActors: activeActors,
            pendingApprovals: pendingApprovals
        )
    }

    public func shouldReplace(_ previous: WorkspaceBoard?) -> Bool {
        guard let previous else { return true }
        guard projectId == previous.projectId else { return false }
        if revision != previous.revision { return revision > previous.revision }
        return idleReview != previous.idleReview || delegations != previous.delegations ||
            activeActors != previous.activeActors || pendingApprovals != previous.pendingApprovals
    }

    /// Only these bindings may receive credentials for this command. Failed or incomplete references fail closed.
    public func requestedModels(for command: WorkspaceCommand) -> [WorkspaceModelBinding] {
        func resolve(_ members: [Bot], _ provider: String, _ base: String, _ model: String) -> [WorkspaceModelBinding] {
            members.map { $0.resolvedModel(providerId: provider, baseUrl: base, modelId: model) }
        }
        switch command.action {
        case .send, .discuss, .designBot, .idleReview:
            guard let id = command.providerId, let base = command.baseUrl, let model = command.modelId else { return [] }
            let fallback = WorkspaceModelBinding(providerId: id, baseUrl: base, modelId: model)
            if command.action == .idleReview { return command.enabled == true ? [fallback] : [] }
            guard let topic = topics.first(where: { $0.id == command.topicId }) else { return [] }
            if command.action == .discuss {
                guard command.botId == nil else { return [] }
                return resolve(topic.discussionMembers, id, base, model)
            }
            let actorID = command.action == .designBot ? chiefId : (command.botId ?? topic.coordinator)
            guard let bot = topic.members.first(where: { $0.id == actorID }) else { return [] }
            return resolve([bot], id, base, model)
        case .plan, .start, .resume:
            guard let run = runs.first(where: { $0.id == command.id }) else { return [] }
            let planning = command.action == .plan || (command.action == .resume && run.planOnly)
            return resolve(run.modelMembers(planningOnly: planning), run.providerId, run.baseUrl, run.modelId)
        case .routine:
            guard command.dispatch == "direct", let member = bots.first(where: { $0.id == command.botId }),
                  let id = command.providerId, let base = command.baseUrl, let model = command.modelId else { return [] }
            return resolve([member], id, base, model)
        case .routineSettings, .editRoutine:
            guard let routine = routines.first(where: { $0.id == command.id }), routine.plan.isSolo,
                  command.action == .editRoutine ? routine.enabled : command.enabled == true else { return [] }
            let plan = routine.plan
            return resolve(plan.members, plan.providerId, plan.baseUrl, plan.modelId)
        case .delegate, .runRoutineNow:
            guard let plan = routines.first(where: { $0.id == command.id })?.plan else { return [] }
            return resolve(plan.modelMembers, plan.providerId, plan.baseUrl, plan.modelId)
        case .topicSettings:
            return []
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
