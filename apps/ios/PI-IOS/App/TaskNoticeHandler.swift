import SwiftUI
import PIiOSCore

struct TaskNoticeHandler: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @State private var pending: TaskNotificationRoute?
    @State private var switching: HostRecord?
    @State private var confirmed: UUID?
    @State private var lastOpened: UUID?
    @State private var openedAt = Date.distantPast

    func body(content: Content) -> some View {
        content
            .onOpenURL { url in
                if url.scheme?.lowercased() == "pi-ios", url.host?.lowercased() == "live-activity" {
                    let sessionID = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    if !sessionID.isEmpty,
                       let summary = model.connection.catalog.session(for: sessionID),
                       model.connection.state.isOnline {
                        model.openCatalogSession(summary, source: "liveActivity")
                    } else if model.connection.session.attachedSessionId != nil {
                        model.openConversation()
                    } else {
                        model.switchRoot(.conversation)
                    }
                    return
                }
                guard let route = TaskNotificationRoute(url: url), pending != route,
                      !model.openingTaskNotice,
                      lastOpened != route.id || Date().timeIntervalSince(openedAt) > 5 else { return }
                confirmed = nil
                switching = nil
                pending = route
            }
            .task(id: "\(pending?.id.uuidString ?? "")-\(scenePhase == .active)-\(confirmed?.uuidString ?? "")") {
                guard scenePhase == .active, let route = pending else { return }
                for _ in 0..<100 {
                    if UIApplication.shared.isProtectedDataAvailable && model.pendingHostID == nil && !model.hasPendingForegroundResume { break }
                    do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                }
                guard !Task.isCancelled, UIApplication.shared.isProtectedDataAvailable, model.pendingHostID == nil,
                      let host = await model.noticeHost(route) else {
                    if !Task.isCancelled { model.showToast("无法确认通知对应的配对，请从任务中心核对。"); pending = nil }
                    return
                }
                if model.currentHost?.id != host.id && confirmed != host.id {
                    switching = host
                    return
                }
                let opened = await model.openTaskNotice(route, hostID: host.id, allowSwitch: confirmed == host.id)
                guard !Task.isCancelled, pending == route else { return }
                if opened { lastOpened = route.id; openedAt = Date() }
                pending = nil
            }
            .alert("切换服务器查看任务？", isPresented: Binding(get: { switching != nil }, set: { if !$0 { switching = nil } }), presenting: switching) { host in
                Button("取消", role: .cancel) { pending = nil }
                Button("切换服务器") { confirmed = host.id }
            } message: { host in
                Text("这条提醒属于已配对的「\(host.name)」。切换后将重新核对任务，不会自动批准请求。")
            }
    }
}

extension AppModel {
    func noticeHost(_ route: TaskNotificationRoute) async -> HostRecord? {
        let candidateIDs = hosts
            .filter { $0.pairedAt != nil && $0.adaptorHostId?.isEmpty == false }
            .map(\.id)
        guard !candidateIDs.isEmpty else { return nil }
        let deviceIDs = await CredentialReader.shared.deviceIds(hostIDs: candidateIDs)
        guard !Task.isCancelled else { return nil }
        let known = hosts.filter { host in
            host.pairedAt != nil && host.adaptorHostId?.isEmpty == false &&
                deviceIDs[host.id].map(route.matches(deviceID:)) == true
        }
        return known.count == 1 ? known.first : nil
    }

    func openTaskNotice(_ route: TaskNotificationRoute, hostID: UUID, allowSwitch: Bool) async -> Bool {
        guard !openingTaskNotice, await noticeHost(route)?.id == hostID, !connection.sessionActionInFlight else {
            showToast("当前有操作尚未完成，请稍后打开任务中心。")
            return false
        }
        openingTaskNotice = true
        defer { openingTaskNotice = false }
        if currentHost?.id != hostID {
            guard allowSwitch else { return false }
            let previousGeneration = hostSwitchGeneration
            await connection.flushPendingCacheWrites()
            guard !Task.isCancelled, hostSwitchGeneration == previousGeneration, await noticeHost(route)?.id == hostID else { return false }
            await setCurrentHost(id: hostID, waitForOnline: false)
        } else if case .offline = connection.state {
            await setCurrentHost(id: hostID, waitForOnline: false)
        }
        guard !Task.isCancelled, currentHost?.id == hostID, await connection.waitUntilOnline(),
              let binding = connection.onlineTaskBinding, binding.hostID == hostID, route.matches(deviceID: binding.deviceID),
              await noticeHost(route)?.adaptorHostId == binding.serverID, let client = connection.activeClient else {
            if !Task.isCancelled { showToast("无法连接原服务器或身份已变化，请检查配对。") }
            return false
        }
        let generation = connection.tasks.generation
        let startingSelection = connection.session.attachmentSelectionGeneration
        func check() throws {
            guard !Task.isCancelled, currentHost?.id == hostID, connection.tasks.generation == generation,
                  connection.onlineTaskBinding == binding, connection.activeClient === client else { throw CancellationError() }
        }
        do {
            try check()
            let notice = try await client.resolveNotificationTarget(route)
            try check()
            if case .workspace(let result) = notice {
                guard !isProjectHidden(hostID: hostID, projectID: result.projectId) else {
                    throw RACPClientError.server(code: .notFound, message: nil)
                }
                let board = try await client.workspace(projectID: result.projectId)
                try check()
                if board.privateResult(for: result.runId)?.topicID != result.topicId {
                    let (saved, _) = try await client.archivedRoutineResult(projectID: result.projectId, runID: result.runId)
                    try check()
                    guard saved.topicId == result.topicId else { throw RACPClientError.server(code: .notFound, message: nil) }
                }
                navigation.taskSheet = nil
                closeConversation()
                openWorkspace(projectID: result.projectId, runID: result.runId)
                return true
            }
            guard case .session(let resolved) = notice else { return false }
            let target = resolved.notice
            let turn = resolved.turn
            if target.kind == .approval && !resolved.actionable {
                showToast("这项审批已处理或已过期，请从任务中心查看最新状态。")
                connection.scheduleTaskSync()
                return true
            }
            guard await connection.refreshRemote(timeout: 15) else { throw RACPClientError.notConnected }
            try check()
            guard let summary = connection.catalog.session(for: target.sessionId) else { throw RACPClientError.server(code: .notFound, message: nil) }
            let index = try await connection.cacheStore.worker.taskIndex(binding) { $0.merge(turn) }
            try check()
            connection.tasks.publish(index)
            connection.scheduleTaskSync()
            guard connection.session.attachmentSelectionGeneration == startingSelection else { throw CancellationError() }
            if target.kind != .approval {
                navigation.taskSheet = TaskSheet(hostID: hostID, binding: binding, turnID: turn.id)
                return true
            }
            let session = connection.session
            for _ in 0..<80 where session.isAttaching {
                try await Task.sleep(for: .milliseconds(100))
                try check()
            }
            guard session.attachmentSelectionGeneration == startingSelection else { throw CancellationError() }
            guard !session.isAttaching, !connection.sessionActionInFlight else { throw RACPClientError.notConnected }
            if session.isAttachedCurrent(to: summary.id) {
                if !session.pendingApprovals.contains(where: { $0.id == target.approvalId && $0.revision == target.revision }) {
                    _ = try await client.attach(sessionId: summary.id)
                    try check()
                    guard session.attachmentSelectionGeneration == startingSelection else { throw CancellationError() }
                }
                await session.refreshView(source: "taskNotification")
            } else {
                await session.attach(sessionId: summary.id, source: "taskNotification")
            }
            try check()
            let fresh = try await client.resolveTaskNotice(route)
            try check()
            guard fresh.actionable, fresh.turn.matches(sessionID: summary.id, turnID: turn.id),
                  fresh.notice.approvalId == target.approvalId, fresh.notice.revision == target.revision,
                  session.isAttachedCurrent(to: summary.id), session.view.runningTurnId == turn.id,
                  let approval = session.pendingApprovals.first(where: { $0.id == target.approvalId && $0.revision == target.revision }),
                  session.availability(for: approval.id).isActionable else {
                showToast("审批已处理、已过期或内容已变化，请核对最新请求。")
                return false
            }
            navigation.taskSheet = nil
            connection.tasks.focusApprovalID = approval.id
            openCatalogSession(summary, source: "taskNotification")
            return true
        } catch {
            guard !Task.isCancelled else { return false }
            switch SessionController.serverCode(from: error) {
            case .notFound: showToast("通知已过期或任务已删除。")
            case .unauthorized, .forbidden: showToast("当前设备无权查看此任务，请检查配对。")
            default: showToast("未能核实通知，请连接原服务器并打开任务中心。")
            }
            return false
        }
    }
}
