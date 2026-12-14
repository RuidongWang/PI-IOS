import Foundation
import PIiOSCore

struct ProjectSessions {
    private(set) var all: [RACPSessionSummary] = []
    private(set) var visible: [RACPSessionSummary] = []
    private(set) var runningCount = 0
    private(set) var pendingCount = 0
    private(set) var unboundRunningCount = 0

    mutating func add(_ session: RACPSessionSummary, binding: StoredSessionBinding?, status: SessionStatusDisplay) {
        guard binding?.isDeleted != true else { return }
        all.append(session)
        guard let binding else {
            if status == .running { unboundRunningCount += 1 }
            return
        }
        guard !binding.isArchived else { return }
        visible.append(session)
        switch status {
        case .running: runningCount += 1
        case .pending, .queued: pendingCount += 1
        case .idle, .offline: break
        }
    }
}

extension AppModel {
    func projectSessions(only projectID: String? = nil) -> [String: ProjectSessions] {
        let hostID = currentHost?.id
        var groups: [String: ProjectSessions] = [:]
        for session in connection.sessions {
            guard let project = session.projectId, projectID == nil || project == projectID else { continue }
            let binding = hostID.flatMap { sessionBinding(hostID: $0, sessionID: session.id) }
            groups[project, default: ProjectSessions()].add(
                session, binding: binding, status: connection.sessionListStatus(session)
            )
        }
        return groups
    }
}
