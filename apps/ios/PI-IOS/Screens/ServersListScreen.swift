import SwiftUI
import UIKit
import PIiOSCore
import PIiOSNet

/// 设置 › 服务器（契约 §5.1）：主机列表 + 当前连接 + 模型服务 + 全局 Skill。
///
/// 这一页承载全部 **per-host** 事项——它们的共同点是「都属于当前这台服务器」。
/// 作用域分层见契约 §5.2：模型服务是 per-host 本机配置（离线可读），
/// 服务器记录与全局 Skill 是 per-host 远端资源（离线不可用）。
///
/// 设置根只留「当前连接摘要」（读）与这一行的入口（写），读/写分离见 §5.3。
struct ServersListScreen: View {
    /// 由设置根注入的压栈出口。子页不自己持有路径栈，
    /// 这样「模型服务在服务器之下」这类父子关系由设置根一处决定。
    let push: (SettingsRoute) -> Void

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var connection: ConnectionModel

    @State private var pendingRevokeRequest: PIDestructiveRequest?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PISpacing.s24) {
                hostsSection
                if let host = model.currentHost {
                    currentConnectionSection(host)
                }
                capabilitySection
            }
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.top, PISpacing.s16)
            .padding(.bottom, PISpacing.s32)
        }
        .piPageBackground()
        .piDetailNavBar("服务器")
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
                    actionIdentifier: "servers.addServer"
                )
            } else {
                PIGroup {
                    ForEach(Array(model.hosts.enumerated()), id: \.element.id) { index, host in
                        serverRow(host, showsDivider: true)
                            .accessibilityIdentifier("servers.host.\(index)")
                    }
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
                    PIListRow(
                        title: "连接",
                        subtitle: connectDisabledReason(host),
                        icon: "bolt",
                        iconTint: PIColor.accent,
                        isEnabled: connectDisabledReason(host) == nil,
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
                    showsDivider: true,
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

    // MARK: - 模型与能力

    private var capabilitySection: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PISectionHeader(text: "模型与能力")
            PIGroup {
                PIListRow(
                    title: "模型服务",
                    subtitle: "本机 · \(model.currentModelProviders.count) 个服务",
                    icon: "cpu",
                    iconTint: PIColor.accent,
                    showsChevron: true,
                    showsDivider: true,
                    action: { push(.models) }
                )
                .accessibilityIdentifier("servers.models")
                PIListRow(
                    title: "全局 Skill",
                    subtitle: "服务器 · \(model.currentHost?.pairedAt == nil ? "连接后可读取" : "已安装")",
                    icon: "sparkles",
                    iconTint: PIColor.accent,
                    showsChevron: true,
                    showsDivider: false,
                    action: { push(.skills) }
                )
                .accessibilityIdentifier("servers.skills")
            }
        }
    }

    // MARK: - 状态

    private func connectDisabledReason(_ host: HostRecord) -> String? {
        let account = KeychainStore.account(username: host.username, host: host.host, port: host.port)
        if KeychainStore.loadCredential(account: account) == nil {
            return "本机没有凭证：先在服务器页保存凭证"
        }
        if KeychainStore.loadDeviceToken(hostID: host.id) == nil {
            return "本机没有设备令牌：先在服务器页完成配对"
        }
        return nil
    }

}
