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
                SettingsLinkRow(title: "外观", icon: "circle.lefthalf.filled", subtitle: appearanceStore.mode.title) {
                    push(.appearance)
                }
                .accessibilityIdentifier("preferences.appearance")
                SettingsLinkRow(title: "配色方案", icon: "paintpalette", subtitle: PIColorThemeStore.shared.current.title) {
                    push(.colorTheme)
                }
                .accessibilityIdentifier("preferences.colorTheme")
                SettingsLinkRow(title: "离线缓存上限", icon: "internaldrive", value: "\(model.offlineCacheLimit) 轮") {
                    push(.cacheLimit)
                }
                .accessibilityIdentifier("preferences.cacheLimit")
                SettingsLinkRow(title: "更新提醒", icon: "bell", subtitle: "离开期间有更新时提醒") {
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

struct ColorThemePreferenceScreen: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        SettingsPage(title: "配色方案") {
            PIGroup {
                ForEach(PIColorTheme.allCases) { theme in
                    PIListRow(
                        title: theme.title,
                        subtitle: theme.subtitle,
                        showsDivider: theme != PIColorTheme.allCases.last,
                        action: { PIColorThemeStore.shared.current = theme }
                    ) {
                        ColorThemeSwatch(theme: theme, scheme: colorScheme)
                    }
                    .accessibilityIdentifier("preferences.colorTheme.\(theme.id)")
                }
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
    @AppStorage(NotificationPromptPolicy.userEnabledDefaultsKey)
    private var notificationsEnabled: Bool?
    @AppStorage(NotificationPromptPolicy.explainedDefaultsKey)
    private var notificationsExplained = false
    @State private var notificationStatus: LocalNotificationAuthorizationStatus = .notDetermined

    var body: some View {
        SettingsPage(title: "更新提醒") {
            PIGroup {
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
                            Text("更新提醒")
                                .font(PIFont.listTitle)
                            Text("回到 App 时提醒离开期间的会话更新")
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
        }
        .task { await refreshNotificationStatus() }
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
