import Foundation
import PIiOSCore
import PIiOSNet

extension ConnectionModel {
    // MARK: - 远端目录与会话

    /// 重新拉取项目与会话列表（只在在线时可用）。
    @discardableResult
    func refreshRemote(timeout: TimeInterval? = nil, freshSince: ContinuousClock.Instant? = nil) async -> Bool {
        guard state.isOnline, !Task.isCancelled else { return false }
        if let freshSince, hasCurrentCatalog(since: freshSince) { return true }
        let task = startCatalogRefresh()
        let result: Bool
        if let timeout {
            result = await boundedAsyncValue(seconds: timeout) { await task.value } ?? false
        } else {
            result = await task.value
        }
        guard result else { return false }
        return freshSince.map { hasCurrentCatalog(since: $0) } ?? true
    }

    func hasCurrentCatalog(since startedAt: ContinuousClock.Instant) -> Bool {
        guard state.isOnline, hasLoadedCatalog, catalogError == nil,
              !hostCatalogRefreshPending, let catalogRefreshedAt else { return false }
        return catalogRefreshedAt >= startedAt
    }

    @discardableResult
    func startCatalogRefresh() -> Task<Bool, Never> {
        if let pending = catalogRefreshTask { return pending }
        let connection = connectionGeneration
        let generation = catalogGeneration
        catalogActivityDuringLoad.removeAll(keepingCapacity: true)
        catalogLoadStage = .projects
        let task = Task { @MainActor [weak self] in
            guard let self else { return false }
            defer {
                if self.catalogGeneration == generation {
                    self.catalogRefreshTask = nil
                    self.catalogLoadStage = nil
                    self.catalogActivityDuringLoad.removeAll(keepingCapacity: true)
                }
            }
            return await self.performCatalogRefresh(connection: connection, generation: generation)
        }
        catalogRefreshTask = task
        return task
    }

    private func performCatalogRefresh(connection: Int, generation: Int) async -> Bool {
        guard !Task.isCancelled else { return false }
        if let result = await fixtureRefreshCatalogIfApplicable(generation: generation) { return result }
        guard let client else { return false }
        do {
            let (remoteProjects, remoteSessions) = try await client.loadHostCatalog { [weak self] stage in
                await self?.updateCatalogStage(stage, connection: connection, generation: generation)
            }
            guard self.client === client,
                  connectionGeneration == connection,
                  catalogGeneration == generation,
                  state.isOnline
            else { return false }
            catalogRefreshedAt = .now
            projects = remoteProjects
            sessions = sessionsMergingActivity(remoteSessions)
            hasLoadedCatalog = true
            catalogError = nil
            lastError = nil
            // 权威目录已完整到达：把缓存里权威列表已不存在的会话清掉，否则另一台
            // 设备删除会话后，本机刷新时虽不再显示，随后离线又会从缓存里把它翻出来。
            reconcileOfflineCache(with: remoteSessions)
            return true
        } catch {
            guard self.client === client,
                  connectionGeneration == connection,
                  catalogGeneration == generation
            else { return false }
            let message = ConnectionErrorText.describe(error)
            let phase = catalogLoadStage == .sessions ? "会话目录" : "服务器项目"
            catalogError = "读取\(phase)失败。\(message)"
            // 目录刷新失败常见于「旧 socket 正被替换」的竞态（请求在 teardown 后发出，
            // 得到 notConnected/channelClosed）。此时隧道可能已经重新在线；把这种
            // 瞬时失败写进「最近一次错误」会表现为「在线 + 当前离线错误」，和真正的
            // 断线提示混在一起。只有隧道此刻确实不在线时才记录连接级错误。
            if !state.isOnline {
                lastError = message
            }
            return false
        }
    }

    private func updateCatalogStage(_ stage: RACPCatalogLoadStage, connection: Int, generation: Int) {
        guard connectionGeneration == connection, catalogGeneration == generation else { return }
        catalogLoadStage = stage
    }

    /// `project/browse`：逐级浏览服务器目录（AC-08.4）。
    func browseProject(path: String?) async throws -> RACPProjectBrowseResult {
        guard let client, state.isOnline else { throw RACPClientError.notConnected }
        let connection = connectionGeneration
        let result = try await client.browseProject(path: path)
        guard self.client === client, connectionGeneration == connection else {
            throw ConnectionLifecycleError.connectionChanged
        }
        return result
    }

    /// `project/register`：把服务器目录注册为项目（AC-08.4）。
    func registerProject(path: String) async throws -> RACPProjectSummary {
        guard let client, state.isOnline else { throw RACPClientError.notConnected }
        invalidateCatalogLoads()
        let connection = connectionGeneration
        let project = try await client.registerProject(path: path)
        guard self.client === client, connectionGeneration == connection else {
            throw ConnectionLifecycleError.connectionChanged
        }
        // 注册回执本身已足以更新项目页；随后 refreshRemote 只负责补齐其他项。
        projects = ProjectCatalogRules.upsert(project, in: projects)
        return project
    }

    func invalidateCatalogLoads() {
        catalogGeneration &+= 1
        catalogRefreshTask?.cancel()
        catalogRefreshTask = nil
        catalogLoadStage = nil
        catalogActivityDuringLoad.removeAll(keepingCapacity: true)
        catalogSnapshotDuringRestore = false
        catalogRefreshedAt = nil
    }

    /// `session/create`：在项目中新建会话（AC-08.2）。
    ///
    /// 带上本机默认 provider/model 后，会话创建即处于可发送的模型绑定状态；
    /// 没有默认模型时保持原行为（绑定留空，由用户在会话配置里选择）。
    func createSession(
        title: String?,
        projectId: String?,
        providerId: String? = nil,
        modelId: String? = nil,
        thinkingLevel: String? = nil,
        permissionMode: RACPPermissionMode? = nil
    ) async throws -> RACPSessionSummary {
        let params = RACPSessionCreateParams(
            title: title,
            projectId: projectId,
            providerId: providerId,
            modelId: modelId,
            thinkingLevel: thinkingLevel.flatMap(RACPThinkingLevel.init(rawValue:)),
            permissionMode: permissionMode
        )
        if let created = try fixtureCreateSessionIfApplicable(params) { return created }
        guard let client, let hostID = cacheHostID, state.isOnline else { throw RACPClientError.notConnected }
        let connection = connectionGeneration
        let (attempt, _) = try await requestKeys.prepareAsync(SessionRequestIdentity(
            hostID: hostID.uuidString,
            sessionID: projectId ?? "no-project",
            action: .sessionCreate(params)
        ))
        guard !Task.isCancelled, self.client === client, connectionGeneration == connection,
              cacheHostID == hostID, state.isOnline else { throw ConnectionLifecycleError.connectionChanged }
        var created: RACPSessionSummary
        do {
            created = try await client.createSession(params, idempotencyKey: attempt.idempotencyKey)
        } catch let conflict as RACPSubmissionConflict {
            try await requestKeys.acknowledgeAsync(attempt)
            if self.client === client, connectionGeneration == connection { await refreshRemote() }
            throw conflict
        }
        try await requestKeys.acknowledgeAsync(attempt)
        guard self.client === client, connectionGeneration == connection, cacheHostID == hostID else {
            throw ConnectionLifecycleError.connectionChanged
        }
        if created.projectId == nil { created.projectId = projectId }
        if catalogRefreshTask != nil {
            invalidateCatalogLoads()
            scheduleHostCatalogRefresh(client: client, generation: connection)
        }
        if let index = sessions.firstIndex(where: { $0.id.utf8.elementsEqual(created.id.utf8) }) {
            sessions[index] = created
        } else {
            sessions.append(created)
        }
        return created
    }

    /// 在线归档或恢复会话；只有 Host 回执与当前连接代际均匹配才提交目录。
    func archiveSession(
        sessionId: String,
        archived: Bool
    ) async throws -> RACPSessionSummary {
        if let updated = try fixtureArchiveSessionIfApplicable(sessionId: sessionId, archived: archived) {
            return updated
        }
        guard let client, state.isOnline else { throw RACPClientError.notConnected }
        let connection = connectionGeneration
        let hostID = cacheHostID
        invalidateCatalogLoads()
        let result = try await client.archiveSession(sessionId: sessionId, archived: archived)
        guard self.client === client,
              connectionGeneration == connection,
              cacheHostID == hostID,
              result.session.id == sessionId
        else {
            if result.session.id != sessionId {
                throw RACPClientError.protocolMismatch("归档回执目标不一致")
            }
            throw ConnectionLifecycleError.connectionChanged
        }
        if let index = sessions.firstIndex(where: { $0.id == sessionId }) {
            sessions[index] = result.session
        } else {
            sessions.append(result.session)
        }
        return result.session
    }

    /// 删除会话并提交目录与缓存；本机 binding 由 AppModel 在此返回后收尾。
    func deleteSession(
        sessionId: String,
        confirmSessionId: String
    ) async throws -> RACPV2SessionDeleteResult {
        if let result = try fixtureDeleteSessionIfApplicable(sessionId: sessionId, confirmSessionId: confirmSessionId) {
            return result
        }
        guard let client, state.isOnline else { throw RACPClientError.notConnected }
        let connection = connectionGeneration
        let hostID = cacheHostID
        PILog.debug(
            "Session",
            "delete request session=\(sessionId.prefix(8)) host=\(hostID.map { String($0.uuidString.prefix(8)) } ?? "-")"
        )
        invalidateCatalogLoads()
        let result = try await client.deleteSession(
            sessionId: sessionId,
            confirmSessionId: confirmSessionId
        )
        guard self.client === client,
              connectionGeneration == connection,
              cacheHostID == hostID
        else { throw ConnectionLifecycleError.connectionChanged }
        guard result.deleted,
              result.sessionId.utf8.elementsEqual(sessionId.utf8),
              result.sessionId.utf8.elementsEqual(confirmSessionId.utf8)
        else { throw RACPClientError.protocolMismatch("删除回执未确认目标") }
        PILog.debug("Session", "delete receipt ok session=\(sessionId.prefix(8))")
        // Host 明确成功是唯一成功前提。缓存清理只是本机收尾：即使 flush 失败，
        // 也不能把已经成功的服务器删除改报为失败，否则会话会留在界面且重试只会得到 NOT_FOUND。
        // 使用请求开始时捕获的 hostID，避免等待期间切换 Host 后按新 cacheHostID
        // 误清另一台 Host 的同 ID 会话缓存。
        removeCachedSessions([sessionId], hostID: hostID)
        let flushed = await cacheStore.flushResult()
        if case .failed(let error) = flushed.outcome {
            PILog.warn(
                "Session",
                "delete cache cleanup failed session=\(sessionId.prefix(8)) error=\(error.localizedDescription); host delete already succeeded"
            )
        }
        // Host 已明确成功。连接在这之后变化时，不再把已验证的服务器删除改报为失败；
        // 只跳过当前目录清理（避免误删切换后 Host 的同 ID 会话），本机 binding 收尾
        // 仍由 SidebarView 用捕获的旧 hostID 完成。
        if self.client === client,
           connectionGeneration == connection,
           cacheHostID == hostID {
            sessions.removeAll { $0.id.utf8.elementsEqual(sessionId.utf8) }
        } else {
            PILog.warn(
                "Session",
                "delete local catalog commit skipped session=\(sessionId.prefix(8)) reason=connectionChanged"
            )
        }
        return result
    }

    /// PI-adaptor 事件可能一帧一个，但目录只需要每个短窗口刷新一次；刷新期间继续到达的
    /// 变更会合并成下一批，避免 N 个会话 revision 触发 N 次 `project/list` + `session/list`。
    func scheduleHostCatalogRefresh(client: RACPClient, generation: Int) {
        guard self.client === client, connectionGeneration == generation else { return }
        hostCatalogRefreshPending = true
        guard hostCatalogRefreshTask == nil else { return }

        let token = UUID()
        hostCatalogRefreshToken = token
        hostCatalogRefreshTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  self.hostCatalogRefreshToken == token,
                  self.client === client,
                  self.connectionGeneration == generation
            else { return }

            while self.hostCatalogRefreshPending {
                if let runningRefresh = self.catalogRefreshTask {
                    _ = await runningRefresh.value
                    guard !Task.isCancelled, self.hostCatalogRefreshToken == token,
                          self.client === client, self.connectionGeneration == generation else { break }
                }
                self.hostCatalogRefreshPending = false
                await self.refreshRemote()

                guard self.hostCatalogRefreshToken == token,
                      self.client === client,
                      self.connectionGeneration == generation,
                      self.hostCatalogRefreshPending
                else { break }
                do {
                    try await Task.sleep(for: .milliseconds(200))
                } catch {
                    break
                }
            }

            guard self.hostCatalogRefreshToken == token else { return }
            self.hostCatalogRefreshTask = nil
            self.hostCatalogRefreshToken = nil
            self.hostCatalogRefreshPending = false
        }
    }

    func cancelHostCatalogRefresh() {
        hostCatalogRefreshTask?.cancel()
        hostCatalogRefreshTask = nil
        hostCatalogRefreshToken = nil
        hostCatalogRefreshPending = false
    }
}
