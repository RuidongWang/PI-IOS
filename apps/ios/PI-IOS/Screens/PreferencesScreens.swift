import SwiftUI
import UIKit
import PIiOSCore

/// 设置 › 本机偏好。按主机区分的配置放在服务器页。
struct PreferencesScreen: View {
    let push: (SettingsRoute) -> Void

    @Environment(AppModel.self) private var model
    @Environment(AppearanceStore.self) private var appearanceStore

    var body: some View {
        SettingsPage(title: "本机偏好") {
            PIGroup {
                SettingsLinkRow(title: "外观", icon: "circle.lefthalf.filled", value: "\(appearanceStore.mode.title) · \(PIColorThemeStore.shared.current.title)") {
                    push(.appearance)
                }
                .accessibilityIdentifier("preferences.appearance")
                SettingsLinkRow(title: "离线缓存上限", icon: "internaldrive", value: "\(model.offlineCacheLimit) 轮") {
                    push(.cacheLimit)
                }
                .accessibilityIdentifier("preferences.cacheLimit")
                SettingsLinkRow(
                    title: "任务提醒", icon: "bell", value: "锁屏通知与返回提醒",
                    showsDivider: false
                ) {
                    push(.updateReminders)
                }
                .accessibilityIdentifier("preferences.updateReminders")
            }
        }
    }
}

struct AppearancePreferenceScreen: View {
    @Environment(AppearanceStore.self) private var appearanceStore

    var body: some View {
        @Bindable var appearanceStore = appearanceStore
        SettingsPage(title: "外观") {
            VStack(alignment: .leading, spacing: PISpacing.s8) {
                PISectionHeader(text: "明暗模式")
                PISegmentedControl(
                    items: AppearanceMode.allCases.map {
                        PISegmentedItem(value: $0, title: $0.title, identifier: "preferences.appearance.\($0.id)")
                    },
                    selection: $appearanceStore.mode
                )
            }
            ColorThemeChoices()
        }
    }
}

struct CacheLimitPreferenceScreen: View {
    @Environment(AppModel.self) private var model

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
                PIOptionRow(
                    title: title(option),
                    isSelected: selection == option,
                    showsDivider: option != options.last,
                    action: { select(option) }
                )
                .accessibilityIdentifier(identifier(option))
            }
        }
    }
}

private struct ColorThemeChoices: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        PIGroup("配色方案") {
            ForEach(PIColorTheme.allCases) { theme in
                let selected = PIColorThemeStore.shared.current == theme
                Button {
                    PIColorThemeStore.shared.current = theme
                } label: {
                    HStack(spacing: PISpacing.s12) {
                        palette(theme)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(theme.title).piRowTitle()
                            Text(theme.subtitle).piCaption()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: PISpacing.s8)
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(PIColor.accent)
                                .accessibilityHidden(true)
                        }
                    }
                    .piRowInsets()
                    .contentShape(Rectangle())
                }
                .buttonStyle(PIPressableButtonStyle())
                .accessibilityLabel("\(theme.title)，\(theme.subtitle)")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("preferences.colorTheme.\(theme.id)")
                if theme != PIColorTheme.allCases.last { PIRowDivider(leadingInset: 84) }
            }
        }
    }

    /// 直接显示方案的页面、正文和强调色，随当前明暗模式更新。
    private func palette(_ theme: PIColorTheme) -> some View {
        func color(_ key: KeyPath<PIColorTokenSet, UInt32>) -> Color {
            PIColorThemeStore.shared.previewColor(key, theme: theme, scheme: colorScheme)
        }
        let shape = RoundedRectangle(cornerRadius: PIRadius.inset, style: .continuous)
        return HStack(spacing: PISpacing.s4) {
            Circle().fill(color(\.accent)).frame(width: 10, height: 10)
            Capsule().fill(color(\.text)).frame(width: 18, height: 4)
        }
        .frame(width: 56, height: 36)
        .background(color(\.page), in: shape)
        .overlay(shape.strokeBorder(color(\.separator), lineWidth: 1 / max(displayScale, 1)))
        .accessibilityHidden(true)
    }
}

struct UpdateRemindersScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(ConnectionModel.self) private var connection
    @AppStorage(NotificationPromptPolicy.userEnabledDefaultsKey)
    private var notificationsEnabled: Bool?
    @AppStorage(NotificationPromptPolicy.explainedDefaultsKey)
    private var notificationsExplained = false
    @State private var notificationStatus: LocalNotificationAuthorizationStatus = .notDetermined

    var body: some View {
        SettingsPage(title: "任务提醒") {
            let inbox = connection.tasks
            PIGroup(model.currentHost?.name) {
                let lockDisabled = !connection.state.isOnline || !connection.supportsTaskReminders || inbox.reminders?.available != true || inbox.changingReminders
                PIFormRow(showsDivider: true) {
                    Toggle(isOn: Binding(
                        get: { inbox.reminders?.enabled == true },
                        set: { enabled in Task { await connection.updateTaskReminders(enabled: enabled) } }
                    )) {
                        VStack(alignment: .leading, spacing: PISpacing.s4) {
                            Text("锁屏通知")
                                .font(PIFont.listTitle)
                                .foregroundStyle(lockDisabled ? PIColor.text2 : PIColor.text)
                            Text(connection.state.isOnline ? (inbox.reminders?.available == true ? "通过 Bark 提醒审批、任务结束和 Bot 例行结果" : "需先配置通知通道") : "连接服务器后可设置")
                                .piCaption()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .tint(PIColor.accent)
                    .disabled(lockDisabled)
                    .accessibilityIdentifier("preferences.taskReminders.toggle")
                }
                PIFormRow(showsDivider: showsSystemSettings) {
                    Toggle(isOn: Binding(
                        get: {
                            NotificationPromptPolicy.settingsEnabled(
                                preference: notificationsEnabled, status: notificationStatus
                            )
                        },
                        set: { setUpdateReminders($0) }
                    )) {
                        VStack(alignment: .leading, spacing: PISpacing.s4) {
                            Text("返回 App 时提醒")
                                .font(PIFont.listTitle)
                            Text(inbox.reminders?.enabled == true ? "锁屏通知开启时不重复提醒" : "汇总会话更新，连接时也提醒 Bot 例行结果")
                                .piCaption()
                                .fixedSize(horizontal: false, vertical: true)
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
                Text("锁屏通知会向 api.day.app 发送任务状态和随机链接，不含指令、文件名或授权凭证。").piCaption()
            }
            PICard {
                DisclosureGroup("通知通道设置") {
                    VStack(alignment: .leading, spacing: PISpacing.s8) {
                        Text("安装 Bark 并允许通知。请管理员在 PI-adaptor 配置本机设备 ID 和 Bark 密钥文件，再重新连接。")
                        if let binding = connection.onlineTaskBinding {
                            Text("本机设备 ID").font(PIFont.captionStrong)
                            Text(binding.deviceID).font(PIFont.metaMono).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, PISpacing.s8)
                    .font(PIFont.caption).foregroundStyle(PIColor.text2)
                }
                .font(PIFont.listTitle)
                .foregroundStyle(PIColor.text)
                .accessibilityIdentifier("preferences.notificationChannel")
            }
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
