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
            AppearanceModeChoices(selection: appearanceStore.mode) {
                appearanceStore.mode = $0
            }
            ColorThemeChoices()
        }
    }
}

/// 明暗模式三列视觉卡片：图标 + 标题，直观且与下方配色图鉴呼应。
private struct AppearanceModeChoices: View {
    let selection: AppearanceMode
    let select: (AppearanceMode) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PISectionHeader(text: "明暗模式")
            HStack(spacing: PISpacing.s12) {
                ForEach(AppearanceMode.allCases) { mode in
                    let isSelected = selection == mode
                    Button { select(mode) } label: {
                        VStack(spacing: PISpacing.s8) {
                            Image(systemName: icon(for: mode))
                                .font(.system(size: 20, weight: .medium))
                                .foregroundStyle(isSelected ? PIColor.accent : PIColor.text2)
                                .accessibilityHidden(true)
                            Text(mode.title)
                                .font(PIFont.captionStrong)
                                .foregroundStyle(isSelected ? PIColor.accent : PIColor.text)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, PISpacing.s16)
                        .accessibilityElement(children: .combine)
                        .piGlassSurface(
                            cornerRadius: PIRadius.card,
                            isInteractive: true,
                            tint: isSelected ? PIColor.accentSoft : nil,
                            fallback: AnyShapeStyle(isSelected ? PIColor.accentSoft : PIColor.surface),
                            hairline: isSelected ? PIColor.accent : PIColor.separator
                        )
                        .overlay {
                            if isSelected {
                                RoundedRectangle(cornerRadius: PIRadius.card, style: .continuous)
                                    .strokeBorder(PIColor.accent.opacity(0.65), lineWidth: 1.5)
                            }
                        }
                    }
                    .buttonStyle(PIPressableButtonStyle())
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("preferences.appearance.\(mode.id)")
                }
            }
        }
    }

    private func icon(for mode: AppearanceMode) -> String {
        switch mode {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max.fill"
        case .dark: return "moon.stars.fill"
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

    private let columns = [
        GridItem(.flexible(), spacing: PISpacing.s12),
        GridItem(.flexible(), spacing: PISpacing.s12),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PISectionHeader(text: "配色方案")
            LazyVGrid(columns: columns, spacing: PISpacing.s12) {
                ForEach(PIColorTheme.allCases) { theme in
                    let selected = PIColorThemeStore.shared.current == theme
                    Button {
                        PIColorThemeStore.shared.current = theme
                    } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            ColorThemePreviewCard(theme: theme, scheme: colorScheme)
                            HStack(alignment: .center, spacing: PISpacing.s4) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(theme.title)
                                        .font(PIFont.compactTitle.weight(.semibold))
                                        .foregroundStyle(PIColor.text)
                                    Text(theme.subtitle)
                                        .font(PIFont.metaSmall)
                                        .foregroundStyle(PIColor.text2)
                                }
                                Spacer(minLength: 0)
                                if selected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 18, weight: .semibold))
                                        .foregroundStyle(PIColor.accent)
                                        .accessibilityHidden(true)
                                }
                            }
                            .padding(.horizontal, PISpacing.s4)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                        .piGlassSurface(
                            cornerRadius: PIRadius.card,
                            isInteractive: true,
                            fallback: AnyShapeStyle(PIColor.surface),
                            hairline: selected ? PIColor.accent : PIColor.separator
                        )
                        .overlay {
                            if selected {
                                RoundedRectangle(cornerRadius: PIRadius.card, style: .continuous)
                                    .strokeBorder(PIColor.accent.opacity(0.65), lineWidth: 1.5)
                            }
                        }
                    }
                    .buttonStyle(PIPressableButtonStyle())
                    .accessibilityLabel("\(theme.title)，\(theme.subtitle)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("preferences.colorTheme.\(theme.id)")
                }
            }
        }
    }
}

/// 迷你页面预览色板：真实呈现该配色的底色渐变、玻璃卡片层次与主强调色。
private struct ColorThemePreviewCard: View {
    let theme: PIColorTheme
    let scheme: ColorScheme

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(
                colors: scheme == .dark
                    ? [color(\.surface2), color(\.page)]
                    : [color(\.surface), color(\.surface2)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [color(\.accentSoft).opacity(0.55), color(\.accentSoft).opacity(0)],
                center: UnitPoint(x: 0.9, y: 0.1),
                startRadius: 4,
                endRadius: 90
            )

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(color(\.accent))
                        .frame(width: 24, height: 8)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(color(\.accentSoft))
                        .frame(width: 36, height: 8)
                }
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(color(\.surface).opacity(scheme == .dark ? 0.9 : 0.92))
                    .overlay(alignment: .leading) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(color(\.accent))
                                .frame(width: 8, height: 8)
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(color(\.text).opacity(0.65))
                                .frame(width: 44, height: 4)
                            Spacer()
                        }
                        .padding(.horizontal, 8)
                    }
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(color(\.separator).opacity(0.8), lineWidth: 0.75)
                    )
                    .frame(height: 24)
            }
            .padding(10)
        }
        .frame(height: 68)
        .clipShape(RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous)
                .strokeBorder(color(\.separator).opacity(0.8), lineWidth: PIMetrics.hairline)
        )
        .accessibilityHidden(true)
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
