import Foundation
import PIiOSCore

private enum SessionCreationIssue: LocalizedError {
    case projectUnavailable

    var errorDescription: String? { "项目已不可用，请重新选择。" }
}

extension AppModel {
    var allowsAutomaticNewSessions: Bool {
        guard let hostID = currentHost?.id, connection.currentCatalogHostID == hostID,
              connection.state.isOnline else { return false }
        return connection.info?.allowedPermissionModes.contains(.auto) == true
            && !(connection.info?.applyCeilingToPairedDevices == true
                 && connection.info?.remoteMaxPermissionMode == RACPPermissionMode.ask.rawValue)
    }

    var newSessionPermissionMode: RACPPermissionMode {
        currentHost?.defaultSessionPermission == .auto && allowsAutomaticNewSessions ? .auto : .ask
    }

    @discardableResult
    func setDefaultSessionPermission(_ mode: RACPPermissionMode, hostID: UUID) -> Bool {
        guard currentHost?.id == hostID, let index = hosts.firstIndex(where: { $0.id == hostID }),
              mode == .ask || (mode == .auto && allowsAutomaticNewSessions) else { return false }
        var updated = snapshot
        updated.hosts[index].defaultSessionPermission = mode
        guard persist(updated) else { return false }
        hosts = updated.hosts
        return true
    }

    @discardableResult
    func setDefaultSessionModel(providerID: String?, modelID: String?, hostID: UUID) -> Bool {
        guard currentHost?.id == hostID else { return false }
        var updated = snapshot
        if let providerID, let modelID {
            guard updated.modelProviders.contains(where: { provider in
                provider.hostID == hostID && provider.providerId.utf8.elementsEqual(providerID.utf8)
                    && provider.models.contains { $0.id.utf8.elementsEqual(modelID.utf8) }
            }) else { return false }
        } else if providerID != nil || modelID != nil {
            return false
        }
        for index in updated.modelProviders.indices where updated.modelProviders[index].hostID == hostID {
            let matches = providerID.map { updated.modelProviders[index].providerId.utf8.elementsEqual($0.utf8) } ?? false
            updated.modelProviders[index].defaultModelId = matches ? modelID : nil
        }
        guard persist(updated) else { return false }
        modelProviders = updated.modelProviders
        return true
    }

    /// Navigation and any cached preview begin before waiting for the Host.
    func openCatalogSession(_ summary: RACPSessionSummary, source: String) {
        guard connection.state.isOnline, !connection.sessionActionInFlight,
              let hostID = currentHost?.id, connection.currentCatalogHostID == hostID else { return }
        if let projectID = summary.projectId { rememberProject(projectID) }
        rememberSession(summary.id)
        let session = connection.session
        session.prepareToOpen(sessionId: summary.id)
        openConversation()
        guard session.openingSessionID == summary.id else { return }
        let selection = session.attachmentSelectionGeneration
        Task {
            guard currentHost?.id == hostID, session.attachmentSelectionGeneration == selection,
                  session.openingSessionID == summary.id, !connection.sessionActionInFlight else { return }
            await session.attach(sessionId: summary.id, source: source)
            if !Task.isCancelled, currentHost?.id == hostID, connection.currentCatalogHostID == hostID,
               session.attachmentSelectionGeneration == selection, session.isAttachedCurrent(to: summary.id),
               session.trimmedDraft.isEmpty,
               let offline = takeOfflineDraftIfNeeded(hostID: hostID, sessionID: summary.id) {
                session.draftText = offline
            }
        }
    }

    func focusedProjectForNewSession(hostID: UUID) -> String? {
        guard currentHost?.id == hostID, connection.currentCatalogHostID == hostID else { return nil }
        guard let sessionID = connection.session.openingSessionID ?? connection.session.attachedSessionId else {
            if let remembered = lastProjectID(for: hostID), isUsableSessionProject(remembered, hostID: hostID) { return remembered }
            let available = connection.projects.filter { !isProjectArchived(hostID: hostID, projectID: $0.id) && !isProjectDeleted(hostID: hostID, projectID: $0.id) }
            return available.count == 1 ? available.first?.id : nil
        }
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
            thinkingLevel: defaultModel?.thinkingLevel,
            permissionMode: newSessionPermissionMode
        )
        let reportedProjectID = created.projectId ?? projectID
        recordCreatedSession(hostID: hostID, sessionID: created.id, projectID: reportedProjectID, title: created.title)
        guard !Task.isCancelled, currentHost?.id == hostID, connection.currentConnectionGeneration == generation else { return }

        rememberProject(reportedProjectID)
        rememberSession(created.id)
        connection.session.prepareToOpen(sessionId: created.id)
        openConversation()
        await connection.session.attach(sessionId: created.id, source: "create")
    }

    private func isUsableSessionProject(_ projectID: String, hostID: UUID) -> Bool {
        connection.projects.contains { $0.id == projectID }
            && !isProjectArchived(hostID: hostID, projectID: projectID)
            && !isProjectDeleted(hostID: hostID, projectID: projectID)
    }
}
