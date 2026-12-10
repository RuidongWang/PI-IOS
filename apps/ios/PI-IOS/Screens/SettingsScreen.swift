import SwiftUI
import UIKit
import PIiOSCore
import PIiOSNet

/// S-03 设置（根）。分组：当前连接 / 服务器 / 模型与能力 / 通用。
///
/// 本增量可真实使用的部分：主机列表与增删改、外观、离线缓存上限、删除 host 的二次确认。
/// 没有连接层，所以主机状态一律「未配对 · 未连接」，不出现在线标记。
struct SettingsScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var connection: ConnectionModel
    @EnvironmentObject private var appearanceStore: AppearanceStore
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(NotificationPromptPolicy.userEnabledDefaultsKey)
    private var notificationsEnabled: Bool?
    @AppStorage(NotificationPromptPolicy.explainedDefaultsKey)
    private var notificationsExplained = false

    @State private var path: [SettingsRoute] = []
    /// 契约 §4：破坏性确认统一请求；被撤销的主机身份带在 objectID 里。
    @State private var pendingRevokeRequest: PIDestructiveRequest?
    @State private var adaptorUnitSnapshot: AdaptorUnitSnapshot?
    @State private var adaptorUnitError: String?
    @State private var isLoadingAdaptorUnit = false
    @State private var adaptorUnitRequestID: UUID?
    @State private var adaptorUnitHostID: UUID?
    @State private var notificationStatus: LocalNotificationAuthorizationStatus = .notDetermined
    /// 仅控制视图内诊断折叠；真实查询与错误来源保持不变。
    @State private var showsAdvancedDiagnostics = false
    @State private var lastDiagnosticSignature = ""

#if DEBUG
    /// 视觉验收夹具可直接落到某个子页，省掉手工点导航。
    private static let fixtureInitialRoute: SettingsRoute? = {
        guard let raw = ProcessInfo.processInfo.environment["PI_IOS_UI_FIXTURE_SETTINGS_ROUTE"]
        else { return nil }
        switch raw {
        case "servers": return .servers
        case "preferences": return .preferences
        case "logs": return .logs
        case "color-theme": return .colorTheme
        default: return nil
        }
    }()
#endif

    private var appearance: AppearanceMode {
        appearanceStore.mode
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: PISpacing.s24) {
                    // 契约 §5.1：设置根 = 当前连接摘要（读）+ 三行目录。
                    // 无主机 / 未配对 / 离线都走同一个目录形态，只是摘要区内容不同。
                    connectionSummarySection
                    directorySection
                }
                .padding(.horizontal, PIMetrics.pageMargin)
                .padding(.top, PISpacing.s8)
                .padding(.bottom, PISpacing.s32)
            }
            .piPageBackground()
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
            .piRootNavBar("设置", onMenu: model.openSidebar)
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .servers:
                    ServersListScreen(push: { path.append($0) })
                case .addServer:
                    ServersScreen(hostID: nil) { path.append($0) }
                case .editServer(let hostID):
                    ServersScreen(hostID: hostID) { path.append($0) }
                case .installAdaptor(let hostID, let directEndpoint):
                    InstallAdaptorScreen(hostID: hostID, initialDirectEndpoint: directEndpoint)
                case .models:
                    ModelsScreen()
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
                case .colorTheme:
                    ColorThemePreferenceScreen()
                case .cacheLimit:
                    CacheLimitPreferenceScreen()
                case .updateReminders:
                    UpdateRemindersScreen()
                }
            }
            // 契约 §4：八类破坏性确认统一为同一种系统 alert。
            .piDestructiveConfirmation(request: $pendingRevokeRequest) { request in
                if let hostID = request.objectID {
                    Task { await model.revokePairing(hostID: hostID) }
                }
            }
            // DEF-R4-001：host 切换或隧道回到在线时都重查一次 systemd 状态，
            // 避免停服→恢复后仍展示上一次缓存的 inactive。
            .task(id: AdaptorUnitRefreshTrigger(hostID: model.currentHost?.id, isOnline: connection.state.isOnline)) {
                // systemd 查询走独立 SSH exec，离线时也能查（SET-05 要求离线可读）；
                // 触发键仍含在线状态，保证离线→在线后自动重查（DEF-R4-001）。
                await refreshAdaptorUnitStatus()
            }
            .task(id: scenePhase) {
                if scenePhase == .active { await refreshNotificationStatus() }
            }
            .task { syncAdvancedDiagnostics() }
            .onChange(of: diagnosticSignature) { _, _ in
                syncAdvancedDiagnostics()
            }
        }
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

    /// 当前服务器的设备令牌与重新配对入口策略。
    private var currentPairingPolicy: PairingEntryPolicy? {
        guard let host = model.currentHost else { return nil }
        return PairingEntryPolicy(
            hasDeviceToken: KeychainStore.loadDeviceToken(hostID: host.id) != nil,
            isPaired: host.pairedAt != nil,
            authFailure: currentAuthFailure
        )
    }

    // MARK: - 服务器

    // MARK: - 当前连接

    /// quiet-v2 §6.1：状态 → 常用操作 → 高级诊断，三段顺序不变。
    ///
    /// 但它们原来各自是独立卡片（状态卡 / 动作组 / 诊断组），首屏被切成四段。
    /// 现在合成一张卡片：只留一层圆角边界，内部用分隔线分段。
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
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PISectionHeader(text: "当前连接")
            if let host = model.currentHost {
                PIGroup {
                    connectionStatus(host)
                    PIRowDivider()
                    advancedDiagnostics(host)
                }
            } else {
                // 无主机：形态不变，只是摘要区换成一句空态 + 一个动作。
                // 「服务器」目录行此时不出现，避免同一件事两个入口（契约 §5.5）。
                PIGroup {
                    PIListRow(
                        title: "还没有服务器",
                        subtitle: "添加一台服务器并安装 pi-adaptor 后，才能创建项目和会话。",
                        icon: "server.rack",
                        isReadOnly: true,
                        showsDivider: true
                    )
                    PIListRow(
                        title: "添加服务器",
                        icon: "plus",
                        iconTint: PIColor.accent,
                        showsChevron: true,
                        showsDivider: false,
                        action: { path.append(.servers) }
                    )
                    .accessibilityIdentifier("settings.addServer")
                }
            }
        }
    }

    /// 契约 §5.1：设置根的目录——服务器 / 本机偏好 / 运行日志。
    private var directorySection: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PISectionHeader(text: "管理")
            PIGroup {
                if model.currentHost != nil {
                    PIListRow(
                        title: "服务器",
                        subtitle: "\(model.hosts.count) 台 · 当前 \(model.currentHost?.name ?? "")",
                        icon: "server.rack",
                        iconTint: PIColor.accent,
                        showsChevron: true,
                        showsDivider: true,
                        action: { path.append(.servers) }
                    )
                    .accessibilityIdentifier("settings.servers")
                }
                PIListRow(
                    title: "本机偏好",
                    subtitle: "外观 · 缓存 · 通知",
                    icon: "gearshape",
                    iconTint: PIColor.accent,
                    showsChevron: true,
                    showsDivider: true,
                    action: { path.append(.preferences) }
                )
                .accessibilityIdentifier("settings.preferences")
                PIListRow(
                    title: "运行日志",
                    subtitle: model.logConfiguration.isEnabled
                        ? "记录中 · \(model.logConfiguration.level.title)"
                        : "已关闭",
                    icon: "doc.text.magnifyingglass",
                    iconTint: PIColor.accent,
                    showsChevron: true,
                    showsDivider: false,
                    action: { path.append(.logs) }
                )
                .accessibilityIdentifier("settings.logs")
            }
        }
    }


    private func connectionStatus(_ host: HostRecord) -> some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            HStack(alignment: .firstTextBaseline, spacing: PISpacing.s8) {
                Text(host.name)
                    .font(PIFont.listTitle.weight(.semibold))
                    .foregroundStyle(PIColor.text)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: PISpacing.s8)
                if let info = connection.info {
                    Text("v\(info.serverVersion)")
                        .font(PIFont.metaMono)
                        .foregroundStyle(PIColor.text2)
                        .lineLimit(1)
                        .accessibilityIdentifier("settings.hostVersion")
                }
            }
            HStack(spacing: PISpacing.s8) {
                Circle()
                    .fill(connection.state.bannerKind.tint)
                    .frame(width: 8, height: 8)
                    .accessibilityHidden(true)
                Text(connection.state.displayText)
                    .font(PIFont.caption)
                    .foregroundStyle(PIColor.text2)
            }
            if let detail = connection.state.detail {
                Text(detail)
                    .font(PIFont.caption)
                    .foregroundStyle(PIColor.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(PIMetrics.cardPadding)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settings.connectionState")
    }

    /// 诊断仍在设置根页内，只折叠展示，不改变查询、修复或重装动作。
    private func advancedDiagnostics(_ host: HostRecord) -> some View {
        let showsRestart = adaptorUnitSnapshot?.isActive != true || !connection.state.isOnline
        let hasLastError = connection.lastError != nil
        let hasMismatch = hasRuntimeVersionMismatch
        let showsRepair = currentPairingPolicy?.shouldShowSettingsRepairRow == true

        return VStack(spacing: 0) {
            Button {
                withAnimation(PIMotion.standard) { showsAdvancedDiagnostics.toggle() }
            } label: {
                HStack(spacing: PISpacing.s12) {
                    // 可点击的入口（展开诊断）→ accent + 浅底，与只读信息区分开。
                    PIRowIcon(
                        systemName: "stethoscope",
                        tint: PIColor.accent
                    )
                    Text("高级诊断")
                        .font(PIFont.listTitle)
                        .foregroundStyle(PIColor.text)
                    Spacer(minLength: PISpacing.s8)
                    if hasActiveDiagnosticIssue {
                        // quiet-v2：状态色只给图标，正文走文本色。
                        // 三角图标同时是非颜色线索，色弱用户也能看出这是待处理项。
                        HStack(spacing: PISpacing.s4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(PIColor.warning)
                                .accessibilityHidden(true)
                            Text("需要处理")
                                .font(PIFont.caption)
                                .foregroundStyle(PIColor.text2)
                        }
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PIColor.text2)
                        .rotationEffect(.degrees(showsAdvancedDiagnostics ? 0 : -90))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, PISpacing.s16)
                .padding(.vertical, PISpacing.s12)
                .frame(minHeight: PIMetrics.minHitTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.advancedDiagnostics.toggle")
            .accessibilityValue(showsAdvancedDiagnostics ? "expanded" : "collapsed")

            if showsAdvancedDiagnostics {
                PIRowDivider()
                if showsRepair, let repairPolicy = currentPairingPolicy {
                    PIListRow(
                        title: repairPolicy.settingsRepairTitle,
                        icon: "link",
                        // 可点击的入口 → accent + 浅底。状态语义由上一行的「需要处理」徽标承担。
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
                    icon: "gearshape.2",
                    iconTint: PIColor.accent,
                    showsChevron: true,
                    showsDivider: showsRestart || hasLastError || hasMismatch,
                    action: { Task { await refreshAdaptorUnitStatus() } }
                )
                .accessibilityIdentifier("settings.hostUnit")
                if showsRestart {
                    restartCommandRow
                    if hasLastError || hasMismatch { PIRowDivider(leadingInset: 0) }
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
                            .font(PIFont.captionStrong)
                            .foregroundStyle(PIColor.accent)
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
        if currentPairingPolicy?.shouldShowSettingsRepairRow == true { flags.append("pairing") }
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

    /// 重启命令：服务没在跑、或当前不在线时才出现（R8：这是用户要照着输入的数据）。
    private var restartCommandRow: some View {
        VStack(alignment: .leading, spacing: PISpacing.s4) {
            Text("重启命令")
                .font(PIFont.caption)
                .foregroundStyle(PIColor.text2)
            // 命令是**机器数据**：`surface2` 底（分段槽）让它读起来是代码块，
            // 而不是一行散落的等宽文字。
            Text("systemctl --user restart pi-adaptor.service")
                .font(PIFont.metaMono)
                .foregroundStyle(PIColor.text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, PISpacing.s12)
                .padding(.vertical, PISpacing.s8)
                // 代码块用毛玻璃：实底 `surface2` 压在玻璃卡上会变成一块死板的灰。
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous))
                .accessibilityIdentifier("settings.restartCommand")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PISpacing.s16)
        .padding(.vertical, PISpacing.s12)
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

    /// 连接入口的禁用原因：缺凭证/端口/令牌时直接说明，不做「能点但没反应」。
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

    private var revokeDisabledReason: String {
        if model.currentHost == nil {
            return "还没有服务器"
        }
        return "当前服务器未配对"
    }
}
