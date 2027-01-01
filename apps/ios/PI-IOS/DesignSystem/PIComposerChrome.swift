import SwiftUI

/// 统一的对话与 Bots 讨论输入容器：共享胶囊圆角（`PIRadius.composer`）、液态玻璃底与内边距。
struct PIComposerContainer<Content: View>: View {
    var showsShadow: Bool = false
    var horizontalPadding: CGFloat = 5
    var verticalPadding: CGFloat = 5
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .accessibilityElement(children: .contain)
            .piGlassInputSurface(cornerRadius: PIRadius.composer)
            .shadow(color: showsShadow ? PIColor.floatingShadow : .clear, radius: showsShadow ? 14 : 0, y: showsShadow ? 4 : 0)
    }
}

/// 统一的输入区模型选择胶囊：单行省略、44pt 触达高度、统一按下反馈与图标层级。
struct PIComposerModelChip: View {
    let title: String
    var leadingIcon: String? = nil
    var usesGlassCapsule: Bool = false
    var isEnabled: Bool = true
    var accessibilityLabelText: String? = nil
    var accessibilityHintText: String? = nil
    var identifier: String? = nil
    let action: () -> Void

    var body: some View {
        Button {
            PIHaptics.selection()
            action()
        } label: {
            chipLabel
        }
        .buttonStyle(PIPressableButtonStyle())
        .disabled(!isEnabled)
        .piOptionalIdentifier(identifier)
        .accessibilityLabel(accessibilityLabelText ?? title)
        .accessibilityHint(accessibilityHintText ?? "")
    }

    @ViewBuilder
    private var chipLabel: some View {
        let inner = HStack(spacing: 5) {
            if let leadingIcon {
                Image(systemName: leadingIcon)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(PIColor.text3)
                    .accessibilityHidden(true)
            }
            Text(title)
                .font(PIFont.captionStrong)
                .foregroundStyle(isEnabled ? PIColor.text2 : PIColor.text3)
                .lineLimit(1)
                .truncationMode(.middle)
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(PIColor.text3)
                .accessibilityHidden(true)
        }
        if usesGlassCapsule {
            inner
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .piGlassCapsule(isInteractive: isEnabled)
                .frame(minHeight: PIMetrics.minHitTarget)
                .contentShape(Rectangle())
        } else {
            inner
                .padding(.horizontal, PISpacing.s8)
                .frame(minHeight: PIMetrics.minHitTarget)
                .contentShape(Rectangle())
        }
    }
}

/// 工作台与项目根页共用的左上角主机切换菜单，保留统一视觉、触觉反馈与无障碍标识。
struct PIHostSwitcherMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(ConnectionModel.self) private var connection
    let identifier: String

    private var accessibilityValueText: String {
        let parts = [
            model.currentHost?.name,
            model.currentHost?.address,
            connection.state.displayText,
        ].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.joined(separator: "，")
    }

    var body: some View {
        Menu {
            ForEach(model.hosts) { host in
                Button {
                    PIHaptics.selection()
                    Task { await model.setCurrentHost(id: host.id) }
                } label: {
                    if host.isCurrent {
                        Label(host.name, systemImage: "checkmark")
                    } else {
                        Text(host.name)
                    }
                }
            }
            Divider()
            Button {
                model.openOnboarding()
            } label: {
                Label("接入新服务器", systemImage: "plus.circle")
            }
            Button {
                model.showSettings(.servers)
            } label: {
                Label("服务器管理", systemImage: "server.rack")
            }
        } label: {
            PIHostBadge(
                name: model.currentHost?.name ?? "服务器",
                statusDot: connection.state.dotTint,
                showsChevron: true
            )
        }
        .accessibilityLabel("切换服务器")
        .accessibilityValue(accessibilityValueText)
        .accessibilityIdentifier(identifier)
    }
}
