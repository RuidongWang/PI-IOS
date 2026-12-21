import SwiftUI
import UIKit
import PIiOSCore

/// 设置 › 本机偏好。按主机区分的配置放在服务器页。
struct PreferencesScreen: View {
    let push: (SettingsRoute) -> Void

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var appearanceStore: AppearanceStore

    var body: some View {
        SettingsPage(title: "本机偏好") {
            PIGroup {
                SettingsLinkRow(title: "外观", icon: "circle.lefthalf.filled", subtitle: "\(appearanceStore.mode.title) · \(PIColorThemeStore.shared.current.title)") {
                    push(.appearance)
                }
                .accessibilityIdentifier("preferences.appearance")
                SettingsLinkRow(title: "离线缓存上限", icon: "internaldrive", value: "\(model.offlineCacheLimit) 轮") {
                    push(.cacheLimit)
                }
                .accessibilityIdentifier("preferences.cacheLimit")
                SettingsLinkRow(title: "任务提醒", icon: "bell", subtitle: "锁屏通知与返回提醒") {
                    push(.updateReminders)
                }
                .accessibilityIdentifier("preferences.updateReminders")
                SettingsLinkRow(
                    title: "会话默认设置", icon: "bubble.left.and.bubble.right",
                    subtitle: "新会话的模型与权限", showsDivider: false
                ) { push(.sessionDefaults) }
                .accessibilityIdentifier("preferences.sessionDefaults")
            }
        }
    }
}

struct AppearancePreferenceScreen: View {
    @EnvironmentObject private var appearanceStore: AppearanceStore

    var body: some View {
        SettingsPage(title: "外观") {
            PreferenceChoices(
                options: AppearanceMode.allCases, selection: appearanceStore.mode,
                title: \.title, identifier: { "preferences.appearance.\($0.id)" },
                select: { appearanceStore.mode = $0 }
            )
            ColorThemeChoices()
        }
    }
}

struct CacheLimitPreferenceScreen: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        SettingsPage(title: "离线缓存上限") {
            PreferenceChoices(
                options: PersistedState.offlineCacheLimitOptions, selection: model.offlineCacheLimit,
                title: { "\($0) 轮" }, identifier: { "preferences.cacheLimit.\($0)" },
                select: model.setOfflineCacheLimit
            )
        }
    }
}

private struct PreferenceChoices<Option: Hashable>: View {
    let options: [Option]
    let selection: Option
    let title: (Option) -> String
    let identifier: (Option) -> String
    let select: (Option) -> Void

    var body: some View {
        PIGroup {
            ForEach(options, id: \.self) { option in
                PIListRow(
                    title: title(option), showsDivider: option != options.last,
                    action: { select(option) }
                ) {
                    if selection == option {
                        Image(systemName: "checkmark")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(PIColor.accent)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityIdentifier(identifier(option))
            }
        }
    }
}

private struct ColorThemeChoices: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        PIGroup("配色方案") {
            ForEach(PIColorTheme.allCases) { theme in
                let selected = PIColorThemeStore.shared.current == theme
                PIListRow(
                    title: theme.title, subtitle: theme.subtitle,
                    showsDivider: theme != PIColorTheme.allCases.last,
                    action: { PIColorThemeStore.shared.current = theme }
                ) {
                    if selected { Image(systemName: "checkmark").foregroundStyle(PIColor.accent) }
                    ColorThemeSwatch(theme: theme, scheme: colorScheme)
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("preferences.colorTheme.\(theme.id)")
            }
        }
    }
}

/// 配色预览直接使用主题的实际颜色。
private struct ColorThemeSwatch: View {
    let theme: PIColorTheme
    let scheme: ColorScheme

    var body: some View {
        HStack(spacing: PISpacing.s4) {
            swatch(color(\.page))
            swatch(color(\.surface))
            swatch(color(\.accent))
        }
        .frame(width: 52, height: 20)
        .background(color(\.page), in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous))
        .accessibilityHidden(true)
    }

    private func swatch(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(color)
            .frame(width: 14, height: 14)
            .overlay(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(PIColor.separator, lineWidth: 1)
            )
    }

    private func color(_ keyPath: KeyPath<PIColorTokenSet, UInt32>) -> Color {
        PIColorThemeStore.shared.previewColor(keyPath, theme: theme, scheme: scheme)
    }
}

struct UpdateRemindersScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var connection: ConnectionModel
    @AppStorage(NotificationPromptPolicy.userEnabledDefaultsKey)
    private var notificationsEnabled: Bool?
    @AppStorage(NotificationPromptPolicy.explainedDefaultsKey)
    private var notificationsExplained = false
    @State private var notificationStatus: LocalNotificationAuthorizationStatus = .notDetermined

    var body: some View {
        SettingsPage(title: "任务提醒") {
            let inbox = connection.tasks
            PIGroup(model.currentHost?.name) {
                PIFormRow(showsDivider: true) {
                    Toggle(isOn: Binding(
                        get: { inbox.reminders?.enabled == true },
                        set: { enabled in Task { await connection.updateTaskReminders(enabled: enabled) } }
                    )) {
                        VStack(alignment: .leading, spacing: PISpacing.s4) {
                            Text("锁屏通知").font(PIFont.listTitle)
                            Text(connection.state.isOnline ? (inbox.reminders?.available == true ? "审批、完成和失败 · 通过 Bark 发送" : "需先配置通知通道") : "连接服务器后可设置")
                                .font(PIFont.caption).foregroundStyle(PIColor.text2)
                        }
                    }
                    .tint(PIColor.accent)
                    .disabled(!connection.state.isOnline || !connection.supportsTaskReminders || inbox.reminders?.available != true || inbox.changingReminders)
                    .accessibilityIdentifier("preferences.taskReminders.toggle")
                }
                PIFormRow(showsDivider: showsSystemSettings) {
                    Toggle(isOn: Binding(
                        get: {
                            NotificationPromptPolicy.settingsEnabled(
                                preference: notificationsEnabled, status: notificationStatus
                            )
                        },
                        set: setUpdateReminders
                    )) {
                        VStack(alignment: .leading, spacing: PISpacing.s4) {
                            Text("返回 App 时提醒")
                                .font(PIFont.listTitle)
                            Text(inbox.reminders?.enabled == true ? "锁屏通知开启时不重复提醒" : "汇总离开期间的会话更新")
                                .font(PIFont.caption)
                                .foregroundStyle(PIColor.text2)
                        }
                    }
                    .tint(PIColor.accent)
                    .accessibilityIdentifier("preferences.updateReminders.toggle")
                }
                if showsSystemSettings {
                    PIListRow(
                        title: "在系统设置中允许通知",
                        icon: "gear",
                        showsChevron: true,
                        showsDivider: false,
                        action: {
                            guard let url = URL(string: UIApplication.openNotificationSettingsURLString) else { return }
                            UIApplication.shared.open(url)
                        }
                    )
                }
            }
            if let error = inbox.reminderError {
                PIStatusBanner(kind: .warning, text: error, actionTitle: "重试", action: { Task { await connection.updateTaskReminders() } })
            }
            if inbox.reminders?.available == true {
                Text("锁屏通知会向 api.day.app 发送任务状态和随机链接，不含指令、文件名或授权凭证。")
                    .font(PIFont.caption).foregroundStyle(PIColor.text2)
            }
            DisclosureGroup("通知通道设置") {
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    Text("安装 Bark 并允许通知。请管理员在 PI-adaptor 配置本机设备 ID 和 Bark 密钥文件，再重新连接。")
                    if let binding = connection.onlineTaskBinding {
                        Text("本机设备 ID").font(PIFont.captionStrong)
                        Text(binding.deviceID).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, PISpacing.s8)
                .font(PIFont.caption).foregroundStyle(PIColor.text2)
            }
            .accessibilityIdentifier("preferences.notificationChannel")
        }
        .task { await refreshNotificationStatus(); await connection.updateTaskReminders() }
    }

    private var showsSystemSettings: Bool {
        notificationsEnabled == true && notificationStatus == .denied
    }

    private func setUpdateReminders(_ enabled: Bool) {
        notificationsEnabled = enabled
        notificationsExplained = true
        guard !model.usesUITestFixture else { return }
        guard enabled else {
            LocalNotificationCoordinator.shared.cancelPendingUpdates()
            return
        }
        Task {
            await LocalNotificationCoordinator.shared.requestAuthorization()
            await refreshNotificationStatus()
        }
    }

    private func refreshNotificationStatus() async {
        let status: LocalNotificationAuthorizationStatus = model.usesUITestFixture
            ? .authorized : await LocalNotificationCoordinator.shared.authorizationStatus()
        guard !Task.isCancelled else { return }
        notificationStatus = status
    }
}
