import Foundation
import PIiOSCore
import PIiOSNet

#if DEBUG
struct ConnectionFixtureState {
    var isActive = false
    var tasks: TaskIndex?
    var workspace: WorkspaceBoard?
    var projectFiles: [String: [String]] = [:]
    var providerBindingStatuses: [String: ProviderBindingStatus] = [:]
    var adaptorUnitSnapshot: AdaptorUnitSnapshot?
    var updatableProviders: [RACPV2Provider] = []
    var catalogs: [UUID: UITestFixture.Catalog] = [:]
    var connectionState: RACPTunnelState?
    var supportsRevoke = false
    var supportsSessionCreation = false
    var catalogRefreshAttempts: Int?
}

/// 测试夹具里不访问网络：直接回退内置版本，并给出可展示的原因。
private struct FixtureAdaptorReleaseCatalog: AdaptorReleaseResolving {
    func resolve(
        target: BootstrapArtifactTarget,
        fallbackBaseURL: String
    ) async -> AdaptorReleaseResolution? {
        guard let release = PIAdaptorRelease.patched(target: target, baseURL: fallbackBaseURL) else {
            return nil
        }
        return AdaptorReleaseResolution(release: release, source: .fallback(reason: "测试环境不访问网络"))
    }
}

private extension RACPV2Provider {
    static func fixtureForUpdate(
        existing: RACPV2Provider,
        input: ProviderUpdateInput
    ) -> RACPV2Provider {
        var provider = existing
        provider.name = input.name
        provider.baseUrl = input.baseURL
        provider.models = input.models.map { spec in
            let data = try! JSONEncoder().encode(ProviderUpdateComposer.modelJSON(spec))
            var model = try! JSONDecoder().decode(RACPV2ProviderModel.self, from: data)
            model.id = spec.id
            model.displayName = spec.alias ?? spec.id
            return model
        }
        provider.updatedAt = "fixture-updated"
        return provider
    }
}
#else
struct ConnectionFixtureState {}
#endif

extension ConnectionModel {
    static func fixtureReleaseCatalog(for fixture: UITestFixture?) -> (any AdaptorReleaseResolving)? {
#if DEBUG
        fixture == nil ? nil : FixtureAdaptorReleaseCatalog()
#else
        nil
#endif
    }

    static func makeFixtureCacheStore(fixture: UITestFixture) -> SessionCacheStore {
#if DEBUG
        SessionCacheStore(
            offlineCacheLimit: PersistedState.defaultOfflineCacheLimit,
            inMemory: fixture.cache
        )
#else
        SessionCacheStore(offlineCacheLimit: PersistedState.defaultOfflineCacheLimit)
#endif
    }

    func applyInitialUITestFixture(_ fixture: UITestFixture) {
#if DEBUG
        fixtureState = ConnectionFixtureState(
            isActive: true,
            tasks: fixture.tasks,
            workspace: fixture.workspace,
            providerBindingStatuses: fixture.providerBindingStatuses,
            adaptorUnitSnapshot: fixture.adaptorUnitSnapshot,
            updatableProviders: fixture.updatableProviders,
            catalogs: fixture.catalogs,
            connectionState: fixture.connectionState,
            supportsRevoke: fixture.supportsFixtureRevoke,
            supportsSessionCreation: fixture.supportsFixtureSessionCreation,
            catalogRefreshAttempts: fixture.exercisesCatalogRetry ? 0 : nil
        )
        session.configureUITestSnapshots(fixture.sessionSnapshots)
        if let catalog = fixture.catalog {
            catalogRefreshedAt = .now
            projects = catalog.projects
            sessions = catalog.sessions
            info = catalog.info
            hasLoadedCatalog = true
            state = .online
        }
        if let fixtureConnectionState = fixtureState.connectionState {
            state = fixtureConnectionState
        }
        connectionStatus = fixture.connectionStatus ?? ConnectionStatus()
#endif
    }

    func configureSessionUITestFixture(_ fixture: UITestFixture?) {
#if DEBUG
        session.configureUITestInterruption(enabled: fixture?.supportsFixtureInterrupt == true)
#endif
    }

    func applyFixtureHostSelection(_ hostID: UUID?) {
#if DEBUG
        if let saved = fixtureState.tasks, saved.binding.hostID == hostID {
            tasks.binding = saved.binding
            tasks.index = saved
        }
        if let hostID, let catalog = fixtureState.catalogs[hostID] {
            applyFixtureCatalog(catalog)
        }
#endif
    }

    func applyFixtureCatalog(_ catalog: UITestFixture.Catalog?) {
#if DEBUG
        guard let catalog else { return }
        catalogRefreshedAt = .now
        projects = catalog.projects
        sessions = catalog.sessions
        info = catalog.info
        hasLoadedCatalog = true
        catalogError = nil
        state = fixtureState.connectionState ?? .online
#endif
    }

    func fixtureAdaptorV2BindingStatusResult(sessionId: String) -> ProviderBindingStatus? {
#if DEBUG
        guard fixtureState.isActive else { return nil }
        guard var status = fixtureState.providerBindingStatuses[sessionId] else { return nil }
        if session.fixtureState.configuredSessions.contains(sessionId),
           let summary = session.fixtureState.snapshots[sessionId]?.summary {
            if let providerId = summary.providerId {
                status.pinnedProviderId = providerId
                if status.available == true { status.effectiveProviderId = providerId }
            }
            if let modelId = summary.modelId {
                status.pinnedModelId = modelId
                if status.available == true { status.effectiveModelId = modelId }
            }
            status.pinnedThinkingLevel = summary.thinkingLevel
        }
        return status
#else
        nil
#endif
    }

    func fixtureUpdateAdaptorProviderIfApplicable(
        id: String,
        input: ProviderUpdateInput
    ) throws -> RACPV2Provider? {
#if DEBUG
        guard fixtureState.isActive else { return nil }
        guard let existing = fixtureState.updatableProviders.first(where: { $0.id == id }) else {
            throw RACPClientError.server(code: .notFound, message: "模型服务不存在")
        }
        let composition = ProviderUpdateComposer.compose(existing: existing, input: input)
        guard composition.isValid else {
            throw ProviderImportValidationFailure(issues: composition.issues)
        }
        logProviderUpdate(id: id, composition: composition)
        let updated = RACPV2Provider.fixtureForUpdate(
            existing: existing, input: composition.input
        )
        fixtureState.updatableProviders = fixtureState.updatableProviders.map {
            $0.id == id ? updated : $0
        }
        return updated
#else
        nil
#endif
    }

    func fixtureAdaptorUnitSnapshotIfApplicable() throws -> AdaptorUnitSnapshot? {
#if DEBUG
        guard fixtureState.isActive else { return nil }
        guard let snapshot = fixtureState.adaptorUnitSnapshot else {
            throw AdaptorUnitParseError.missingField("fixture AdaptorUnitSnapshot")
        }
        return snapshot
#else
        nil
#endif
    }

    func fixtureConnectIfApplicable(hostID: UUID, hostLabel: Substring) -> Bool {
#if DEBUG
        guard fixtureState.isActive else { return false }
        PILog.debug("Connection", "connect fixture host=\(hostLabel)")
        applyFixtureCatalog(fixtureState.catalogs[hostID])
        return true
#else
        false
#endif
    }

    func fixtureOnlineResult() -> Bool? {
#if DEBUG
        guard fixtureState.isActive else { return nil }
        return state.isOnline
#else
        nil
#endif
    }

    func fixtureRefreshCatalogIfApplicable(generation: Int) async -> Bool? {
#if DEBUG
        guard fixtureState.isActive else { return nil }
        guard let attempts = fixtureState.catalogRefreshAttempts else {
            if hasLoadedCatalog { catalogRefreshedAt = .now }
            return hasLoadedCatalog
        }
        do {
            try await Task.sleep(for: .seconds(3))
            guard catalogGeneration == generation else { return false }
            catalogLoadStage = .sessions
            try await Task.sleep(for: .seconds(3))
            guard catalogGeneration == generation else { return false }
        } catch {
            return false
        }
        fixtureState.catalogRefreshAttempts = attempts + 1
        catalogError = attempts == 0 ? ConnectionErrorText.describe(RACPClientError.timedOut("session/list")) : nil
        if attempts > 0 { catalogRefreshedAt = .now }
        return attempts > 0
#else
        nil
#endif
    }

    func startFixtureCatalogRefreshIfApplicable() async {
#if DEBUG
        guard fixtureState.catalogRefreshAttempts == 0 else { return }
        // 等侧栏收起、项目页首次布局完成，再触发这次模拟刷新，避免首帧吞掉 projects 阶段。
        do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
        await refreshRemote()
#endif
    }

    func fixtureCreateSessionIfApplicable(_ params: RACPSessionCreateParams) throws -> RACPSessionSummary? {
#if DEBUG
        guard fixtureState.supportsSessionCreation else { return nil }
        guard state.isOnline, let projectID = params.projectId else { throw RACPClientError.notConnected }
        let id = UUID().uuidString
        let summary = try RACPSessionSummary.decoded(from: .object([
            "id": .string(id), "title": .string(params.title ?? "新会话"), "projectId": .string(projectID),
            "status": .string("idle"), "revision": .number(1),
            "providerId": params.providerId.map(JSONValue.string) ?? .null,
            "modelId": params.modelId.map(JSONValue.string) ?? .null,
            "permissionMode": .string((params.permissionMode ?? .ask).rawValue),
            "thinkingLevel": params.thinkingLevel.map { .string($0.rawValue) } ?? .null
        ]))
        var snapshot = RACPSessionView.empty
        snapshot.sessionId = id
        snapshot.summary = summary
        session.configureUITestSnapshots([id: snapshot])
        sessions.append(summary)
        return summary
#else
        nil
#endif
    }

    func fixtureArchiveSessionIfApplicable(
        sessionId: String,
        archived: Bool
    ) throws -> RACPSessionSummary? {
#if DEBUG
        guard fixtureState.isActive else { return nil }
        guard state.isOnline else { throw RACPClientError.notConnected }
        guard let index = sessions.firstIndex(where: { $0.id == sessionId }) else {
            throw RACPClientError.protocolMismatch("归档目标不存在")
        }
        invalidateCatalogLoads()
        var updated = sessions[index]
        updated.status = archived ? "archived" : "idle"
        sessions[index] = updated
        return updated
#else
        nil
#endif
    }

    func fixtureDeleteSessionIfApplicable(
        sessionId: String,
        confirmSessionId: String
    ) throws -> RACPV2SessionDeleteResult? {
#if DEBUG
        guard fixtureState.isActive else { return nil }
        guard state.isOnline else { throw RACPClientError.notConnected }
        guard sessionId == confirmSessionId else {
            throw RACPClientError.protocolMismatch("删除确认目标不一致")
        }
        guard sessions.contains(where: { $0.id == sessionId }) else {
            throw RACPClientError.protocolMismatch("删除目标不存在")
        }
        invalidateCatalogLoads()
        removeCachedSessions([sessionId])
        sessions.removeAll { $0.id == sessionId }
        // 夹具只证明 UI 删除成功链路；真实 Host 行为由 Host/集成测试覆盖。
        let payload = "{\"deleted\":true,\"sessionId\":\"\(sessionId)\"}"
        return try JSONDecoder().decode(RACPV2SessionDeleteResult.self, from: Data(payload.utf8))
#else
        nil
#endif
    }

    func fixtureRevokeDeviceMessageIfApplicable() -> String? {
#if DEBUG
        guard fixtureState.isActive, fixtureState.supportsRevoke else { return nil }
        return Self.deviceRevokedMessage
#else
        nil
#endif
    }

    func fixtureProjectFilesIfApplicable(projectID: String, query: String) throws -> RACPProjectFiles? {
#if DEBUG
        guard fixtureState.isActive, state.isOnline else { return nil }
        let candidates = fixtureState.projectFiles[projectID] ?? []
        let filtered = candidates.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
        return try RACPProjectFiles.decoded(from: .object([
            "paths": .array(filtered.map(JSONValue.string)),
            "truncated": .bool(false)
        ]))
#else
        nil
#endif
    }
}
