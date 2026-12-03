import Foundation
import PIiOSCore

private enum SessionCreationIssue: LocalizedError {
    case projectUnavailable

    var errorDescription: String? { "项目已不可用，请重新选择。" }
}

extension AppModel {
    func focusedProjectForNewSession(hostID: UUID) -> String? {
        guard connection.currentCatalogHostID == hostID,
              let sessionID = connection.session.openingSessionID ?? connection.session.attachedSessionId else { return nil }
        let summary = connection.sessions.first { $0.id == sessionID }
            ?? (connection.session.attachedSummary?.id == sessionID ? connection.session.attachedSummary : nil)
        let projectID = if let summary {
            summary.projectId
        } else {
            sessionBinding(hostID: hostID, sessionID: sessionID)?.projectID
        }
        guard let projectID, isUsableSessionProject(projectID, hostID: hostID) else { return nil }
        return projectID
    }

    func createAndOpenSession(projectID: String, hostID: UUID) async throws {
        guard currentHost?.id == hostID, connection.currentCatalogHostID == hostID else {
            throw ConnectionLifecycleError.connectionChanged
        }
        guard isUsableSessionProject(projectID, hostID: hostID) else {
            throw SessionCreationIssue.projectUnavailable
        }
        guard connection.beginSessionAction() else { return }
        defer { connection.endSessionAction() }

        let generation = connection.currentConnectionGeneration
        let defaultModel = defaultModelSelectionForNewSession
        let created = try await connection.createSession(
            title: nil,
            projectId: projectID,
            providerId: defaultModel?.providerId,
            modelId: defaultModel?.modelId,
            thinkingLevel: defaultModel?.thinkingLevel
        )
        let reportedProjectID = created.projectId ?? projectID
        recordCreatedSession(hostID: hostID, sessionID: created.id, projectID: reportedProjectID, title: created.title)
        guard !Task.isCancelled, currentHost?.id == hostID, connection.currentConnectionGeneration == generation else { return }

        rememberProject(reportedProjectID)
        rememberSession(created.id)
        connection.session.prepareToOpen(sessionId: created.id)
        switchRoot(.conversation)
        await connection.session.attach(sessionId: created.id, source: "create")
    }

    private func isUsableSessionProject(_ projectID: String, hostID: UUID) -> Bool {
        connection.projects.contains { $0.id == projectID }
            && !isProjectArchived(hostID: hostID, projectID: projectID)
            && !isProjectDeleted(hostID: hostID, projectID: projectID)
    }
}
