import SwiftUI
import PIiOSCore

struct SettingsPage<Content: View>: View {
    let title: String
    var topPadding = PISpacing.s12
    @ViewBuilder let content: () -> Content

    var body: some View {
        PIPage(spacing: PISpacing.s16, topPadding: topPadding, content: content)
            .piDetailNavBar(title)
    }
}

struct SettingsLinkRow: View {
    let title: String
    let icon: String
    var subtitle: String?
    var value: String?
    var showsDivider = true
    let action: () -> Void

    var body: some View {
        PIListRow(
            title: title, subtitle: subtitle, value: value, icon: icon,
            showsChevron: true, showsDivider: showsDivider, action: action
        )
    }
}

/// 设置根：顶部连接卡（直达服务器管理与诊断）+ 极简分组目录（AI 与 Bots / 默认与用量 / 本机）。
struct SettingsScreen: View {
    private enum WorkspaceSettingsDestination: String, Identifiable {
        case library
        case taskBudgetDefaults

        var id: String { rawValue }

        var route: WorkspaceRoute {
            switch self {
            case .library: return .library
            case .taskBudgetDefaults: return .taskBudgetDefaults
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(ConnectionModel.self) private var connection

    @State private var path: [SettingsRoute] = []
    @State private var workspaceSheet: WorkspaceSettingsDestination?
    @State private var modelProviderDeletionNotice: ProviderDeletionNotice?
    @State private var hostCredentials = HostCredentialCache()
    @State private var adaptorUnitSnapshot: AdaptorUnitSnapshot?
    @State private var adaptorUnitError: String?
    @State private var isLoadingAdaptorUnit = false
    @State private var adaptorUnitRequestID: UUID?
    @State private var adaptorUnitHostID: UUID?
    /// 仅控制视图内诊断折叠；真实查询与错误来源保持不变。
    @State private var showsAdvancedDiagnostics = false
    @State private var lastDiagnosticSignature = ""
    @State private var copiedRestartCommand = false

#if DEBUG
    /// 视觉验收夹具可直接落到某个子页，省掉手工点导航。
    private static let fixtureInitialRoute: SettingsRoute? = {
        guard let raw = ProcessInfo.processInfo.environment["PI_IOS_UI_FIXTURE_SETTINGS_ROUTE"]
        else { return nil }
        switch raw {
        case "servers": return .servers
        case "preferences": return .preferences
        case "logs": return .logs
        case "color-theme": return .appearance
        default: return nil
        }
    }()
#endif

    var body: some View {
        NavigationStack(path: $path) {
            PIPage(topPadding: PISpacing.s8) {
                connectionSummarySection
                directorySection
            }
            .sheet(item: $workspaceSheet) { destination in
                if let hostID = model.currentHost?.id {
                    WorkspaceSheet(hostID: hostID, preferred: nil, destination: destination.route)
                }
            }
            .onChange(of: model.currentHost?.id) { _, _ in
                workspaceSheet = nil
                modelProviderDeletionNotice = nil
                if case .tokenActivity = path.last { path.removeLast() }
                if case .modelProvider = path.last { path.removeLast() }
            }
            .piMessageAlert(title: "模型服务已删除", message: Binding(
                get: {
                    if case .modelProvider = path.last { return nil }
                    guard case .success(let message)? = modelProviderDeletionNotice else { return nil }
                    return message
                },
                set: { if $0 == nil { modelProviderDeletionNotice = nil } }
            ))
            .piMessageAlert(title: "删除后需要处理", message: Binding(
                get: {
                    if case .modelProvider = path.last { return nil }
                    guard case .needsAttention(let message)? = modelProviderDeletionNotice else { return nil }
                    return message
                },
                set: { if $0 == nil { modelProviderDeletionNotice = nil } }
            ))
            // 跨页面深链：别人（会话页的恢复入口）可以直接把用户送到子页，
            // 而不是丢到设置根页让他自己再找一次。
            //
            // 契约 §2：只有一个待交付槽，只有一个消费点。`.task` 与 `.onChange`
            // 都汇入 `applyPendingIntent`，由它核对 ID 后原子消费——不再各 append 一次。
            .task { applyPendingIntent() }
            .onChange(of: model.pendingSettingsIntent?.id) { _, _ in applyPendingIntent() }
#if DEBUG
            .onAppear {
                // 视觉验收夹具可直接落到某个子页，省掉手工点导航。
                if path.isEmpty, let route = Self.fixtureInitialRoute {
                    path = [route]
                }
            }
#endif
            .piRootNavBar("设置")
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .servers:
                    ServersListScreen(hostCredentials: hostCredentials, push: { path.append($0) })
                case .addServer:
                    serverForm(hostID: nil)
                case .editServer(let hostID):
                    serverForm(hostID: hostID)
                case .installAdaptor(let hostID, let directEndpoint):
                    InstallAdaptorScreen(hostID: hostID, initialDirectEndpoint: directEndpoint)
                case .models:
                    ModelsScreen(onSelectProvider: { provider in
                        path.append(.modelProvider(provider.id))
                    })
                case .modelProvider(let providerID):
                    if let host = model.currentHost,
                       let provider = model.currentModelProviders.first(where: { $0.id == providerID }) {
                        ModelProviderDetailSheet(
                            snapshot: provider,
                            host: host,
                            hasLocalProviderKey: nil,
                            presentsInSheet: false,
                            onDeleted: { notice in
                                modelProviderDeletionNotice = notice
                                if case .modelProvider(providerID) = path.last {
                                    path.removeLast()
                                }
                            }
                        )
                    } else {
                        SettingsPage(title: "模型服务详情") {
                            PIEmptyState(title: "模型服务已移除", icon: "cpu")
                        }
                    }
                case .modelsCatalog:
                    ModelsCatalogScreen()
                case .adaptorProviders:
                    AdaptorProvidersScreen()
                case .skills:
                    SkillsScreen()
                case .logs:
                    LogsScreen()
                case .preferences:
                    PreferencesScreen(push: { path.append($0) })
                case .appearance:
                    AppearancePreferenceScreen()
                case .cacheLimit:
                    CacheLimitPreferenceScreen()
                case .updateReminders:
                    UpdateRemindersScreen()
                case .sessionDefaults:
                    SessionDefaultsPreferenceScreen()
                case .tokenActivity(let hostID):
                    TokenActivityScreen(hostID: hostID)
                }
            }
            // DEF-R4-001：host 切换或隧道回到在线时都重查一次 systemd 状态，
            // 避免停服→恢复后仍展示上一次缓存的 inactive。
            .task(id: AdaptorUnitRefreshTrigger(hostID: model.currentHost?.id, isOnline: connection.state.isOnline)) {
                // systemd 查询走独立 SSH exec，离线时也能查（SET-05 要求离线可读）；
                // 触发键仍含在线状态，保证离线→在线后自动重查（DEF-R4-001）。
                await refreshAdaptorUnitStatus()
            }
            .task { syncAdvancedDiagnostics() }
            .onChange(of: diagnosticSignature) { _, _ in
                syncAdvancedDiagnostics()
            }
        }
    }

    private func serverForm(hostID: UUID?) -> some View {
        let host = hostID.flatMap { id in model.hosts.first { $0.id == id } }
        return ServersScreen(
            hostID: hostID,
            draft: host.map(HostDraft.init(record:)) ?? HostDraft(),
            hostCredentials: hostCredentials
        ) { path.append($0) }
    }

    /// 版本不匹配只说「期望什么、实际什么」；怎么做由同一屏的按钮承担。
    private func runtimeMismatchDetail(serverName: String, serverVersion: String) -> String {
        "期望 \(PIAdaptorRelease.runtimeServerName) \(AdaptorRuntimeVersionPolicy.bundledVersion)，"
            + "实际 \(serverName) \(serverVersion)"
    }

    /// 当前服务器的最近一次认证失败分类（U17）。只读现有连接状态，不新增 ConnectionModel 写接口。
    private var currentAuthFailure: PairingAuthFailure {
        guard let host = model.currentHost, connection.currentCatalogHostID == host.id else {
            return .none
        }
        return PairingEntryPolicy.authFailure(from: connection.connectionStatus)
    }

    private var showsPairingRepair: Bool {
        guard let host = model.currentHost else { return false }
        return PairingEntryPolicy.shouldShowSettingsRepairRow(isPaired: host.pairedAt != nil, authFailure: currentAuthFailure)
    }

    /// 唯一意图槽的消费点（契约 §2「路由与意图交付」）。
    ///
    /// 契约要求：来源浮层关闭完成、目标根已激活且路由栈可接收后，
    /// 由目标根在主执行器上核对槽中 ID、对象身份及合法父链，无挂起地应用路径，
    /// 并**清除同一个 ID**。旧根、过期 ID、不符 Host 的监听不能清槽。
    private func applyPendingIntent() {
        guard let intent = model.pendingSettingsIntent, intent.sourceDismissed else { return }
        // 只清除自己核对过的那一个 ID：别的根监听时不会误清。
        guard model.consumePendingSettingsIntent(id: intent.id) else { return }
        path = intent.path(applyingTo: path)
    }

    /// 契约 §5.1 / §5.3：设置根顶部是**当前连接摘要**——只做「读」。
    ///
    /// 刷新 / 断开 / 撤销配对等写动作在服务器页（§5.3 读写分离）；
    /// 这里只保留状态、身份与**只读诊断**（systemd 状态、重启命令、最近错误、版本不匹配），
    /// 因为 systemd 探测走独立 SSH 通道，隧道挂了也能问出真相。
    private var connectionSummarySection: some View {
        PIGroup(model.currentHost == nil ? "未连接服务器" : "当前连接") {
            if let host = model.currentHost {
                connectionStatus(host)
                PIRowDivider()
                advancedDiagnostics(host)
            } else {
                SettingsLinkRow(title: "快速接入向导", icon: "sparkles", subtitle: "3 步完成主机接入与模型配置") {
                    PIHaptics.light()
                    model.openOnboarding()
                }
                .accessibilityIdentifier("settings.onboarding")
                SettingsLinkRow(title: "手动添加服务器", icon: "plus", showsDivider: false) {
                    path.append(.servers)
                }
                .accessibilityIdentifier("settings.addServer")
            }
        }
    }

    private var isCurrentHostOnline: Bool {
        connection.state.isOnline && connection.currentHostID == model.currentHost?.id && connection.info != nil
    }

    private var supportsSharedLibrary: Bool {
        isCurrentHostOnline
            && connection.info?.supports(.workspace) == true
            && connection.info?.supports(.workspaceLibrary) == true
    }

    private var supportsTaskBudgetDefaults: Bool {
        supportsSharedLibrary && connection.info?.supports(.workspaceTaskBudget) == true
    }

    private var sharedLibraryUnavailableReason: String? {
        guard !supportsSharedLibrary else { return nil }
        return isCurrentHostOnline ? "需升级 PI-adaptor" : "连接服务器后可配置"
    }

    private var taskBudgetUnavailableReason: String? {
        guard !supportsTaskBudgetDefaults else { return nil }
        return isCurrentHostOnline ? "需升级 PI-adaptor" : "连接服务器后可配置"
    }

    private var modelServiceSummary: String {
        if let selected = model.defaultModelSelectionForNewSession {
            return selected.displayName
        }
        return model.currentModelProviders.isEmpty
            ? "未配置"
            : "\(model.currentModelProviders.count) 个服务"
    }

    /// 极简三段式目录：AI 与 Bots（主机共享能力）、默认与用量（运行边界与观测）、本机（与主机无关）。
    @ViewBuilder
    private var directorySection: some View {
        if let host = model.currentHost {
            PIGroup("AI 与 Bots") {
                SettingsLinkRow(
                    title: "模型服务",
                    icon: "cpu",
                    value: modelServiceSummary
                ) { path.append(.models) }
                .accessibilityIdentifier("settings.models")

                PIListRow(
                    title: "角色与团队",
                    subtitle: sharedLibraryUnavailableReason,
                    icon: "person.3",
                    isEnabled: supportsSharedLibrary,
                    showsChevron: supportsSharedLibrary,
                    showsDivider: true
                ) {
                    PIHaptics.light()
                    workspaceSheet = .library
                }
                .accessibilityIdentifier("workspace.open")

                SettingsLinkRow(
                    title: "全局 Skill",
                    icon: "sparkles",
                    showsDivider: false
                ) { path.append(.skills) }
                .accessibilityIdentifier("settings.skills")
            }

            PIGroup("默认与用量") {
                PIListRow(
                    title: "Bots 任务默认预算",
                    subtitle: taskBudgetUnavailableReason ?? "默认预算、工具权限与交付策略",
                    icon: "gauge.with.dots.needle.50percent",
                    isEnabled: supportsTaskBudgetDefaults,
                    showsChevron: supportsTaskBudgetDefaults,
                    showsDivider: true
                ) {
                    PIHaptics.light()
                    workspaceSheet = .taskBudgetDefaults
                }
                .accessibilityIdentifier("workspace.taskBudgetDefaults.open")

                SettingsLinkRow(
                    title: "会话默认设置",
                    icon: "slider.horizontal.3",
                    subtitle: "单会话默认模型、权限与持续模式",
                    value: host.defaultSessionPermission == .auto ? "全自动" : "每次询问"
                ) { path.append(.sessionDefaults) }
                .accessibilityIdentifier("settings.sessionDefaults")

                SettingsLinkRow(
                    title: "Token 活动",
                    icon: "chart.bar.xaxis",
                    showsDivider: false
                ) { path.append(.tokenActivity(host.id)) }
                .accessibilityIdentifier("settings.tokenActivity")
            }
        }

        PIGroup("本机") {
            SettingsLinkRow(
                title: "本机偏好",
                icon: "gearshape",
                value: "外观 · 提醒 · 缓存"
            ) {
                path.append(.preferences)
            }
            .accessibilityIdentifier("settings.preferences")

            SettingsLinkRow(
                title: "运行日志",
                icon: "doc.text.magnifyingglass",
                value: model.logConfiguration.isEnabled ? "记录中 · \(model.logConfiguration.level.title)" : "已关闭",
                showsDivider: false
            ) { path.append(.logs) }
            .accessibilityIdentifier("settings.logs")
        }
    }

    private func connectionStatus(_ host: HostRecord) -> some View {
        VStack(spacing: 0) {
            Button {
                PIHaptics.light()
                path.append(.servers)
            } label: {
                VStack(alignment: .leading, spacing: PISpacing.s8) {
                    HStack(spacing: PISpacing.s12) {
                        PIRowIcon(systemName: "server.rack")
                        Text(host.name).piRowTitle()
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: PISpacing.s4)
                        Text("\(model.hosts.count) 台").piCaption().monospacedDigit()
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        PIRowChevron()
                    }
                    HStack(spacing: PISpacing.s8) {
                        PIStatusPill(text: connection.state.displayText, tone: connection.state.bannerKind.pillTone, showsDot: true)
                        if let info = connection.info {
                            Text("v\(info.serverVersion)")
                                .font(PIFont.metaMono)
                                .foregroundStyle(PIColor.text2)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .accessibilityIdentifier("settings.hostVersion")
                        }
                    }
                    .padding(.leading, 36)
                    if let detail = connection.state.detail {
                        Text(detail).piCaption()
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 36)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .piRowInsets()
                .contentShape(Rectangle())
            }
            .buttonStyle(PIPressableButtonStyle())
            .accessibilityLabel("\(host.name)，服务器管理，共 \(model.hosts.count) 台，\(connection.state.displayText)")
            .accessibilityIdentifier("settings.servers")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.connectionState")
    }

    /// 诊断仍在设置根页内，只折叠展示，不改变查询、修复或重装动作。
    private func advancedDiagnostics(_ host: HostRecord) -> some View {
        let showsRestart = adaptorUnitSnapshot?.isActive != true || !connection.state.isOnline
        let hasLastError = connection.lastError != nil
        let hasMismatch = hasRuntimeVersionMismatch
        let showsRepair = showsPairingRepair

        return VStack(spacing: 0) {
            PIListRow(title: "连接诊断", icon: "stethoscope", showsDivider: false, action: {
                withAnimation(PIMotion.standard) { showsAdvancedDiagnostics.toggle() }
            }) {
                if hasActiveDiagnosticIssue {
                    PIStatusPill(text: "需要处理", icon: "exclamationmark.triangle.fill", tone: .warning)
                }
                PIRowChevron().rotationEffect(.degrees(showsAdvancedDiagnostics ? 90 : 0))
            }
            .accessibilityIdentifier("settings.advancedDiagnostics.toggle")
            .accessibilityValue(showsAdvancedDiagnostics ? "expanded" : "collapsed")

            if showsAdvancedDiagnostics {
                PIRowDivider()
                if showsRepair {
                    PIListRow(
                        title: PairingEntryPolicy.settingsRepairTitle,
                        icon: "link",
                        iconTint: PIColor.accent,
                        showsChevron: true,
                        showsDivider: true,
                        action: { path.append(.editServer(host.id)) }
                    )
                    .accessibilityIdentifier("settings.pairingRepair")
                }
                PIListRow(
                    title: "systemd 服务",
                    subtitle: adaptorUnitError,
                    value: isLoadingAdaptorUnit
                        ? "查询中"
                        : adaptorUnitSnapshot?.activeState ?? "未查询",
                    icon: "arrow.clockwise",
                    showsDivider: showsRestart || hasLastError || hasMismatch,
                    action: { Task { await refreshAdaptorUnitStatus() } }
                )
                .accessibilityIdentifier("settings.hostUnit")
                .accessibilityHint("刷新服务状态")
                if showsRestart {
                    restartCommandRow
                    if hasLastError || hasMismatch { PIRowDivider() }
                }
                if let error = connection.lastError {
                    PIListRow(
                        title: "最近错误",
                        subtitle: error,
                        icon: "exclamationmark.triangle",
                        iconTint: PIColor.danger,
                        isEnabled: currentAuthFailure.isFailure,
                        showsChevron: currentAuthFailure.isFailure,
                        showsDivider: hasMismatch,
                        action: currentAuthFailure.isFailure
                            ? { path.append(.editServer(host.id)) }
                            : nil
                    )
                    .accessibilityIdentifier("settings.lastError")
                }
                if hasMismatch, let info = connection.info {
                    PIListRow(
                        title: "运行版本不匹配",
                        subtitle: runtimeMismatchDetail(
                            serverName: info.serverName,
                            serverVersion: info.serverVersion
                        ),
                        icon: "exclamationmark.octagon",
                        iconTint: PIColor.danger,
                        showsChevron: true,
                        showsDivider: false,
                        action: { path.append(.installAdaptor(host.id)) }
                    ) {
                        Text("重新安装")
                            .piCaptionStrong(PIColor.accent)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .accessibilityIdentifier("settings.runtimeVersionMismatch")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.advancedDiagnostics")
    }

    private var hasRuntimeVersionMismatch: Bool {
        guard connection.state.isOnline, let info = connection.info else { return false }
        return !AdaptorRuntimeVersionPolicy.isCompatible(
            serverName: info.serverName,
            serverVersion: info.serverVersion
        )
    }

    /// 用 Host + 异常类别作为签名：新异常自动展开，清空后收起；持续异常时允许用户手动折叠。
    private var diagnosticFlags: [String] {
        var flags: [String] = []
        if showsPairingRepair { flags.append("pairing") }
        if connection.lastError != nil { flags.append("connection") }
        if adaptorUnitError != nil { flags.append("unit-error") }
        if let adaptorUnitSnapshot, !adaptorUnitSnapshot.isActive { flags.append("unit-inactive") }
        if hasRuntimeVersionMismatch { flags.append("version") }
        return flags
    }

    private var hasActiveDiagnosticIssue: Bool { !diagnosticFlags.isEmpty }

    private var diagnosticSignature: String {
        let host = model.currentHost?.id.uuidString ?? "none"
        return "\(host)|\(diagnosticFlags.joined(separator: ","))"
    }

    private func syncAdvancedDiagnostics() {
        guard diagnosticSignature != lastDiagnosticSignature else { return }
        lastDiagnosticSignature = diagnosticSignature
        showsAdvancedDiagnostics = hasActiveDiagnosticIssue
    }

    private var restartCommandRow: some View {
        let command = "systemctl --user restart pi-adaptor.service"
        return HStack(spacing: PISpacing.s12) {
            VStack(alignment: .leading, spacing: PISpacing.s4) {
                Text("重启命令").piCaptionStrong()
                Text(command)
                    .font(PIFont.metaMono)
                    .foregroundStyle(PIColor.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.restartCommand")
            }
            Spacer(minLength: 0)
            Button {
                UIPasteboard.general.string = command
                copiedRestartCommand = true
                Task {
                    try? await Task.sleep(for: .seconds(1.6))
                    copiedRestartCommand = false
                }
            } label: {
                Image(systemName: copiedRestartCommand ? "checkmark" : "doc.on.doc")
                    .foregroundStyle(copiedRestartCommand ? PIColor.success : PIColor.accent)
                    .frame(width: PIMetrics.minHitTarget, height: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PIPressableButtonStyle())
            .accessibilityLabel(copiedRestartCommand ? "已复制" : "复制重启命令")
        }
        .piRowInsets()
    }

    private func refreshAdaptorUnitStatus() async {
        let requestID = UUID()
        adaptorUnitRequestID = requestID
        guard let host = model.currentHost, host.pairedAt != nil else {
            if adaptorUnitRequestID == requestID {
                adaptorUnitSnapshot = nil
                adaptorUnitError = nil
                adaptorUnitHostID = nil
                isLoadingAdaptorUnit = false
            }
            return
        }
        if adaptorUnitHostID != host.id {
            // 新 Host 查询返回前不得短暂展示旧 Host 的错误或 inactive 状态。
            adaptorUnitSnapshot = nil
            adaptorUnitError = nil
            adaptorUnitHostID = host.id
        }
        isLoadingAdaptorUnit = true
        do {
            let snapshot = try await connection.adaptorUnitSnapshot(record: host)
            guard adaptorUnitRequestID == requestID,
                  model.currentHost?.id == host.id
            else { return }
            adaptorUnitSnapshot = snapshot
            adaptorUnitError = nil
            isLoadingAdaptorUnit = false
        } catch {
            guard adaptorUnitRequestID == requestID,
                  model.currentHost?.id == host.id
            else { return }
            adaptorUnitSnapshot = nil
            adaptorUnitError = ConnectionErrorText.describe(error)
            isLoadingAdaptorUnit = false
        }
    }
}
