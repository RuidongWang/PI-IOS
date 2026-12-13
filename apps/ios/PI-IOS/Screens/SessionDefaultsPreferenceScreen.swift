import SwiftUI
import PIiOSCore

struct SessionDefaultsPreferenceScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var connection: ConnectionModel
    @State private var changeFailed = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PISpacing.s24) {
                if let host = model.currentHost {
                    settings(for: host)
                    if changeFailed {
                        PIInlineMessage(kind: .warning, text: model.saveError ?? "未能保存设置，请确认当前服务器后重试。")
                    }
                } else {
                    PIInlineMessage(kind: .info, text: "添加服务器后可以配置新会话的默认设置。")
                }
            }
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.vertical, PISpacing.s16)
        }
        .onChange(of: model.currentHost?.id) { _, _ in changeFailed = false }
        .piPageBackground()
        .piDetailNavBar("会话默认设置")
    }

    @ViewBuilder
    private func settings(for host: HostRecord) -> some View {
        let groups = model.currentModelGroups
        let selected = model.defaultModelSelectionForNewSession
        let mayUseAuto = connection.state.isOnline && model.allowsAutomaticNewSessions
        Text("仅对「\(host.name)」的新会话生效，不会更改已有会话。")
            .font(PIFont.meta)
            .foregroundStyle(PIColor.text2)
            .fixedSize(horizontal: false, vertical: true)
        PIGroup("默认模型") {
            choice("不指定", selected: selected == nil, id: "sessionDefaults.model.none", divider: !groups.isEmpty) {
                changeFailed = !model.setDefaultSessionModel(providerID: nil, modelID: nil, hostID: host.id)
            }
            ForEach(groups.indices, id: \.self) { groupIndex in
                let group = groups[groupIndex]
                ForEach(group.models.indices, id: \.self) { index in
                    let record = group.models[index]
                    if let providerID = record.providerId {
                        choice(record.displayName, subtitle: group.name,
                               selected: selected?.providerId.utf8.elementsEqual(providerID.utf8) == true
                                   && selected?.modelId.utf8.elementsEqual(record.modelId.utf8) == true,
                               id: "sessionDefaults.model.\(providerID).\(record.modelId)",
                               divider: groupIndex != groups.count - 1 || index != group.models.count - 1) {
                            changeFailed = !model.setDefaultSessionModel(providerID: providerID, modelID: record.modelId, hostID: host.id)
                        }
                    }
                }
            }
        }
        if groups.isEmpty {
            Button("前往模型服务") { model.showSettings(.models) }
                .font(PIFont.captionStrong)
                .accessibilityIdentifier("sessionDefaults.modelServices")
        }
        PIGroup("默认权限") {
            choice("每次询问", subtitle: "需要审批的工具先征求你的同意。", selected: host.defaultSessionPermission != .auto,
                   id: "sessionDefaults.permission.ask", divider: true) {
                changeFailed = !model.setDefaultSessionPermission(.ask, hostID: host.id)
            }
            choice("全自动", subtitle: mayUseAuto ? "允许工具在本轮运行时不逐次询问。" : "连接允许全自动的服务器后才能选择。",
                   selected: host.defaultSessionPermission == .auto,
                   id: "sessionDefaults.permission.auto", enabled: mayUseAuto) {
                changeFailed = !model.setDefaultSessionPermission(.auto, hostID: host.id)
            }
        }
        if host.defaultSessionPermission == .auto, !mayUseAuto {
            PIInlineMessage(kind: .info, text: "当前无法使用全自动，新会话会回退到每次询问。")
        }
    }

    private func choice(_ title: String, subtitle: String? = nil, selected: Bool, id: String,
                        divider: Bool = false, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        PIListRow(title: title, subtitle: subtitle, value: selected ? "已选择" : nil,
                  isEnabled: enabled, showsDivider: divider, action: action)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityIdentifier(id)
    }
}
