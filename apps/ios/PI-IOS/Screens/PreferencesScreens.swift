import SwiftUI
import UIKit
import PIiOSCore

/// 设置 › 本机偏好（契约 §5.1）：外观 / 离线缓存上限 / 更新提醒 三个子页的目录。
///
/// 这三项都是**全局本机**、低频、一次性设置，所以聚在一行入口下（Q12 已定：
/// 拆三个独立子页，但本机偏好本身仍是一行入口）。
struct PreferencesScreen: View {
    let push: (SettingsRoute) -> Void

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var appearanceStore: AppearanceStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PISpacing.s24) {
                PIGroup {
                    PIListRow(
                        title: "外观",
                        subtitle: appearanceStore.mode.title,
                        icon: "circle.lefthalf.filled",
                        iconTint: PIColor.accent,
                        showsChevron: true,
                        showsDivider: true,
                        action: { push(.appearance) }
                    )
                    .accessibilityIdentifier("preferences.appearance")
                    PIListRow(
                        title: "配色方案",
                        subtitle: PIColorThemeStore.shared.current.title,
                        icon: "paintpalette",
                        iconTint: PIColor.accent,
                        showsChevron: true,
                        showsDivider: true,
                        action: { push(.colorTheme) }
                    )
                    .accessibilityIdentifier("preferences.colorTheme")
                    PIListRow(
                        title: "离线缓存上限",
                        value: "\(model.offlineCacheLimit) 轮",
                        icon: "internaldrive",
                        iconTint: PIColor.accent,
                        showsChevron: true,
                        showsDivider: true,
                        action: { push(.cacheLimit) }
                    )
                    .accessibilityIdentifier("preferences.cacheLimit")
                    PIListRow(
                        title: "更新提醒",
                        subtitle: "离开期间有更新时提醒",
                        icon: "bell",
                        iconTint: PIColor.accent,
                        showsChevron: true,
                        showsDivider: false,
                        action: { push(.updateReminders) }
                    )
                    .accessibilityIdentifier("preferences.updateReminders")
                }
            }
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.top, PISpacing.s16)
            .padding(.bottom, PISpacing.s32)
        }
        .piPageBackground()
        .piDetailNavBar("本机偏好")
    }
}

/// 设置 › 本机偏好 › 外观。共用可滚动单选面板（契约 §4 `PIChoiceSheet` 形状）。
struct AppearancePreferenceScreen: View {
    @EnvironmentObject private var appearanceStore: AppearanceStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PISpacing.s24) {
                PIGroup {
                    ForEach(Array(AppearanceMode.allCases.enumerated()), id: \.element.id) { index, mode in
                        PIListRow(
                            title: mode.title,
                            showsDivider: index < AppearanceMode.allCases.count - 1,
                            // 可点击的选项就是按钮：传 action 让 PIListRow 渲染成 Button，
                            // 否则它会被当成静态文本（置灰）且读屏无法按「按钮」聚焦。
                            action: { appearanceStore.mode = mode }
                        ) {
                            if appearanceStore.mode == mode {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(PIColor.accent)
                                    .accessibilityHidden(true)
                            }
                        }
                        .accessibilityIdentifier("preferences.appearance.\(mode.id)")
                    }
                }
            }
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.top, PISpacing.s16)
            .padding(.bottom, PISpacing.s32)
        }
        .piPageBackground()
        .piDetailNavBar("外观")
    }
}

/// 设置 › 本机偏好 › 配色方案。
///
/// 每套方案是一整套页面色调（底色 / 卡片 / 描边 / 文本层次 / 强调色），
/// 不是单个颜色。选中后整个 App 立即换装 —— quiet-v2 的对比度契约对每套方案都成立，
/// 由 `check_colors.py` 逐套校验。
struct ColorThemePreferenceScreen: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PISpacing.s24) {
                PIGroup {
                    ForEach(Array(PIColorTheme.allCases.enumerated()), id: \.element.id) { index, theme in
                        PIListRow(
                            title: theme.title,
                            subtitle: theme.subtitle,
                            showsDivider: index < PIColorTheme.allCases.count - 1,
                            action: { PIColorThemeStore.shared.current = theme }
                        ) {
                            ColorThemeSwatch(theme: theme, scheme: colorScheme)
                        }
                        .accessibilityIdentifier("preferences.colorTheme.\(theme.id)")
                    }
                }
            }
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.top, PISpacing.s16)
            .padding(.bottom, PISpacing.s32)
        }
        .piPageBackground()
        .piDetailNavBar("配色方案")
    }
}

/// 配色预览：一条底色上的两张卡片 + 一个强调色点。
///
/// 用真实的 token 值渲染，不画示意图——预览必须等于切换后的样子。
private struct ColorThemeSwatch: View {
    let theme: PIColorTheme
    let scheme: ColorScheme

    var body: some View {
        HStack(spacing: PISpacing.s4) {
            swatch(color(theme, \.page))
            swatch(color(theme, \.surface))
            swatch(color(theme, \.accent))
        }
        .frame(width: 52, height: 20)
        .background(color(theme, \.page), in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous))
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

    private func color(_ theme: PIColorTheme, _ keyPath: KeyPath<PIColorTokenSet, UInt32>) -> Color {
        PIColorThemeStore.shared.previewColor(keyPath, theme: theme, scheme: scheme)
    }
}

/// 设置 › 本机偏好 › 离线缓存上限。
struct CacheLimitPreferenceScreen: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PISpacing.s24) {
                PIGroup {
                    ForEach(Array(PersistedState.offlineCacheLimitOptions.enumerated()), id: \.element) { index, option in
                        PIListRow(
                            title: "\(option) 轮",
                            showsDivider: index < PersistedState.offlineCacheLimitOptions.count - 1,
                            // 同外观子页：可点击的选项传 action，渲染成按钮而不是置灰静态文本。
                            action: { model.setOfflineCacheLimit(option) }
                        ) {
                            if model.offlineCacheLimit == option {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(PIColor.accent)
                                    .accessibilityHidden(true)
                            }
                        }
                        .accessibilityIdentifier("preferences.cacheLimit.\(option)")
                    }
                }
            }
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.top, PISpacing.s16)
            .padding(.bottom, PISpacing.s32)
        }
        .piPageBackground()
        .piDetailNavBar("离线缓存上限")
    }
}

/// 设置 › 本机偏好 › 更新提醒。
struct UpdateRemindersScreen: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(NotificationPromptPolicy.userEnabledDefaultsKey)
    private var notificationsEnabled: Bool?
    @AppStorage(NotificationPromptPolicy.explainedDefaultsKey)
    private var notificationsExplained = false
    @State private var notificationStatus: LocalNotificationAuthorizationStatus = .notDetermined

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PISpacing.s24) {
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
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.top, PISpacing.s16)
            .padding(.bottom, PISpacing.s32)
        }
        .piPageBackground()
        .piDetailNavBar("更新提醒")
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
