import SwiftUI
import UIKit
import PIiOSCore
import PIiOSNet

/// 设置 › 服务器：主机列表与当前连接控制（刷新 / 断开 / 撤销配对）。
///
/// 只承载主机与连接管理；「模型服务」「全局 Skill」统一留在设置根页，不重复入口。
struct ServersListScreen: View {
    let hostCredentials: HostCredentialCache
    /// 由设置根注入的压栈出口。子页不自己持有路径栈，
    /// 这样「模型服务在服务器之下」这类父子关系由设置根一处决定。
    let push: (SettingsRoute) -> Void

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var connection: ConnectionModel

    @State private var pendingRevokeRequest: PIDestructiveRequest?
    @State private var connectStatus: (query: HostCredentialQuery, hasSSHCredential: Bool)?

    var body: some View {
        let query = model.currentHost.map(HostCredentialQuery.init)
        let offlineQuery = connection.state.isOnline ? nil : query
        SettingsPage(title: "服务器") {
            hostsSection
            if let host = model.currentHost {
                currentConnectionSection(host)
            }
        }
        .task(id: query) { await hostCredentials.load(query) }
        .task(id: offlineQuery) {
            guard let query = offlineQuery else { return }
            let hasCredential = await CredentialReader.shared.hasSSHCredential(for: query)
            guard !Task.isCancelled, model.currentHost.map(HostCredentialQuery.init) == query else { return }
            connectStatus = (query, hasCredential)
        }
        // 契约 §4：撤销配对走统一的破坏性确认（八类之一）。
        // 之前这里只设置了请求却没有消费它的弹层——点「撤销本机配对」不会有任何反应。
        .piDestructiveConfirmation(request: $pendingRevokeRequest) { request in
            guard let hostID = request.objectID else { return }
            Task { await model.revokePairing(hostID: hostID) }
        }
    }

    // MARK: - 主机列表

    private var hostsSection: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            if model.hosts.isEmpty {
                PIEmptyState(
                    title: "还没有服务器",
                    actionTitle: "添加服务器",
                    action: { push(.addServer) },
                    actionIdentifier: "servers.addServer",
                    icon: "server.rack"
                )
                .padding(.top, 32)
            } else {
                PIGroup {
                    ForEach(Array(model.hosts.enumerated()), id: \.element.id) { index, host in
                        serverRow(host, showsDivider: true)
                            .accessibilityIdentifier("servers.host.\(index)")
                    }
                    PIListRow(
                        title: "快速接入向导",
                        subtitle: "3 步完成 SSH、服务与模型",
                        icon: "sparkles",
                        iconTint: PIColor.accent,
                        showsChevron: true,
                        showsDivider: true,
                        action: {
                            PIHaptics.light()
                            model.openOnboarding()
                        }
                    )
                    .accessibilityIdentifier("servers.onboarding")
                    PIListRow(
                        title: "添加服务器",
                        icon: "plus",
                        iconTint: PIColor.accent,
                        showsDivider: false,
                        action: { push(.addServer) }
                    )
                    .accessibilityIdentifier("servers.addServer")
                }
            }
        }
    }

    private func serverRow(_ host: HostRecord, showsDivider: Bool) -> some View {
        PIListRow(
            title: host.name,
            subtitle: "\(host.address) · \(host.statusText)",
            icon: "server.rack",
            iconTint: host.isCurrent ? PIColor.accent : PIColor.text2,
            showsChevron: true,
            showsDivider: showsDivider,
            action: { push(.editServer(host.id)) }
        ) {
            if host.isCurrent {
                Text("当前")
                    .font(PIFont.metaSmall.weight(.semibold))
                    .foregroundStyle(PIColor.accent)
                    .padding(.horizontal, PISpacing.s8)
                    .padding(.vertical, 2)
                    .background(PIColor.accentSoft, in: Capsule())
            }
        }
    }

    // MARK: - 当前连接

    private func currentConnectionSection(_ host: HostRecord) -> some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PISectionHeader(text: "当前连接")
            PIGroup {
                if connection.state.isOnline {
                    PIListRow(
                        title: "刷新",
                        subtitle: "重新拉取会话与项目目录",
                        icon: "arrow.clockwise",
                        iconTint: PIColor.accent,
                        showsChevron: true,
                        showsDivider: true,
                        action: { Task { await connection.refreshRemote() } }
                    )
                    .accessibilityIdentifier("servers.refresh")
                    PIListRow(
                        title: "断开",
                        subtitle: "关闭当前隧道，不影响服务器",
                        icon: "bolt.slash",
                        iconTint: PIColor.text2,
                        showsChevron: true,
                        showsDivider: true,
                        action: { Task { await connection.disconnect() } }
                    )
                    .accessibilityIdentifier("servers.disconnect")
                } else {
                    let query = HostCredentialQuery(host)
                    let ready = connectStatus?.query == query && hostCredentials[query] != nil
                    let reason = ready ? connectDisabledReason(for: query) : nil
                    PIListRow(
                        title: "连接",
                        subtitle: reason,
                        icon: "bolt",
                        iconTint: PIColor.accent,
                        isEnabled: ready && reason == nil,
                        showsChevron: true,
                        showsDivider: true,
                        action: { Task { await model.setCurrentHost(id: host.id) } }
                    )
                    .accessibilityIdentifier("servers.connect")
                }
                PIDangerRow(
                    title: "撤销本机配对",
                    isEnabled: model.isCurrentHostPaired,
                    disabledReason: revokeDisabledReason,
                    showsDivider: false,
                    action: {
                        pendingRevokeRequest = PIDestructiveRequest(
                            id: "servers.revokePairing",
                            objectID: model.currentHost?.id,
                            title: "撤销本机配对？",
                            consequence: "将清除本机的配对记录与设备凭证。",
                            confirmTitle: "撤销配对",
                            confirmIdentifier: "servers.revokePairing.confirm",
                            cancelIdentifier: "servers.revokePairing.cancel"
                        )
                    }
                )
                .accessibilityIdentifier("servers.revokePairing")
            }
        }
    }

    private var revokeDisabledReason: String {
        if model.currentHost == nil { return "还没有服务器" }
        return "当前服务器未配对"
    }

    private func connectDisabledReason(for query: HostCredentialQuery) -> String? {
        if connectStatus?.hasSSHCredential == false { return "本机没有凭证：先在服务器页保存凭证" }
        if hostCredentials[query]?.hasDeviceToken == false { return "本机没有设备令牌：先在服务器页完成配对" }
        return nil
    }
}
