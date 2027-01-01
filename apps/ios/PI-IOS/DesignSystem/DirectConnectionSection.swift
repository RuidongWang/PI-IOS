import SwiftUI
import PIiOSNet

/// Direct RACP 的纯展示与输入区域。
///
/// 视图不读取 Keychain、不创建连接，也不把 preference 或 pin 解释成在线。
/// `ConnectionStatus` 是 route/phase 的唯一事实来源；授权、模式切换与重试均由
/// 调用方通过回调执行。endpoint 使用 Binding，便于父表单保留自己的校验与保存节奏。
struct DirectConnectionSection: View {
    @Binding var endpoint: String
    let preference: ConnectionPreference
    let status: ConnectionStatus
    var adaptorHostId: String?
    var trustPin: DirectTLSTrustPin?
    var isTrustAuthorized = false
    var endpointError: String?
    var suggestedEndpoint: String?
    var statusMessage: String?
    var isBusy = false
    var canAuthorize = true
    var authorizationDisabledReason: String?
    var canRetryDirect = false
    var retryDisabledReason: String?
    let onPreferenceChange: (ConnectionPreference) -> Void
    let onAuthorize: () -> Void
    let onRetryDirect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s16) {
            PIGroup("连接模式") {
                configuration
                ServerFormSection(when: \.route) {
                    routeStatus
                }
            }
            ServerFormSection(when: \.authentication) {
                trustGroup
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var configuration: some View {
        VStack(alignment: .leading, spacing: PISpacing.s12) {
            PISegmentedControl(
                items: [
                    PISegmentedItem(value: ConnectionPreference.sshOnly, title: "仅 SSH"),
                    PISegmentedItem(value: ConnectionPreference.directPreferred, title: "直连优先"),
                ],
                selection: Binding(get: { preference }, set: { onPreferenceChange($0) })
            )
            .accessibilityIdentifier("directConnection.preference")
            PIFormField(
                label: "直连地址",
                error: endpointError
            ) {
                TextField("wss://host:9443/v1/racp/ws", text: $endpoint)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .piLiteralInput()
                    .submitLabel(.done)
                    .accessibilityIdentifier("directConnection.endpoint")
            }
            if let suggestedEndpoint, suggestedEndpoint != endpoint {
                Button {
                    endpoint = suggestedEndpoint
                } label: {
                    Text("使用服务器地址")
                        .font(PIFont.captionStrong)
                        .foregroundStyle(PIColor.accent)
                        .frame(minHeight: PIMetrics.minHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PIPressableButtonStyle())
                .accessibilityIdentifier("directConnection.autofill")
            }
            if let statusMessage {
                PIInlineMessage(kind: .warning, text: statusMessage)
                    .accessibilityIdentifier("directConnection.message")
            }
        }
        .piRowInsets()
        .disabled(isBusy)
    }

    // 活跃通路和正在尝试的连接可能不同，两者独立标注。
    private var routeStatus: some View {
        VStack(spacing: 0) {
            PIRowDivider()
            HStack(spacing: PISpacing.s12) {
                VStack(alignment: .leading, spacing: PISpacing.s4) {
                    Text("当前通路").piRowTitle()
                    Text(phaseTitle(status.phase)).piCaption()
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("directConnection.phase")
                }
                Spacer(minLength: 0)
                PIStatusPill(text: status.activeRoute.map(routeTitle) ?? "无", tone: phaseTone, showsDot: true)
                    .accessibilityIdentifier("directConnection.activeRoute")
            }
            .piRowInsets()
            if status.promotionFenced || hasRouteFailures { PIRowDivider() }
            if status.promotionFenced {
                PIListRow(
                    title: "切换保护",
                    value: "进行中",
                    icon: "lock.shield",
                    iconTint: PIColor.warning,
                    isReadOnly: true,
                    showsDivider: hasRouteFailures
                )
                .accessibilityIdentifier("directConnection.promotionFence")
            }

            if let failure = status.directFailure {
                PIListRow(
                    title: "直连失败",
                    subtitle: failureText(failure),
                    icon: "bolt",
                    iconTint: PIColor.danger,
                    isReadOnly: true,
                    showsDivider: status.sshFailure != nil
                )
                .accessibilityIdentifier("directConnection.directFailure")
            }

            if let failure = status.sshFailure {
                PIListRow(
                    title: "SSH 失败",
                    subtitle: failureText(failure),
                    icon: "lock.shield",
                    iconTint: PIColor.danger,
                    isReadOnly: true,
                    showsDivider: false
                )
                .accessibilityIdentifier("directConnection.sshFailure")
            }
        }
    }

    private var phaseTone: PIPillTone {
        switch status.phase {
        case .online:
            return .success
        case .failed:
            return .danger
        case .offline:
            return hasRouteFailures ? .warning : .neutral
        default:
            return .neutral
        }
    }

    private var hasRouteFailures: Bool {
        status.directFailure != nil || status.sshFailure != nil
    }

    /// R6：失败只写「发生了什么 + 下一步」，不写阶段枚举与稳定错误码。
    private func failureText(_ failure: RouteFailure) -> String {
        var text = failureCategoryTitle(failure.category)
        if let retryAfterMs = failure.retryAfterMs {
            let seconds = Double(retryAfterMs) / 1000
            text += " · \(seconds.formatted(.number.precision(.fractionLength(0...1)))) 秒后重试"
        }
        return text
    }

    private func routeTitle(_ route: ConnectionRoute) -> String {
        switch route {
        case .direct: return "直连"
        case .ssh: return "SSH"
        }
    }

    private func phaseTitle(_ phase: ConnectionPhase) -> String {
        switch phase {
        case .offline:
            return "离线"
        case .connecting(let route):
            return "正在建立 \(routeTitle(route)) 连接"
        case .handshaking(let route):
            return "\(routeTitle(route)) 握手"
        case .authenticating(let route):
            return "\(routeTitle(route)) 认证"
        case .verifyingIdentity(let route):
            return "\(routeTitle(route)) 核对身份"
        case .restoring(let route):
            return "\(routeTitle(route)) 恢复会话"
        case .fallingBack:
            return "直连失败，正在回退到 SSH"
        case .online:
            return "已连接"
        case .reconnecting(let route, let attempt, let delay):
            let delayText = delay.formatted(.number.precision(.fractionLength(0...1)))
            return "\(routeTitle(route)) 第 \(attempt) 次重连 · 等待 \(delayText) 秒"
        case .failed:
            return "连接失败"
        }
    }

    private func failureCategoryTitle(_ category: ConnectionFailureCategory) -> String {
        switch category {
        case .configuration: return "本机配置不完整"
        case .offline: return "本机无网络"
        case .dns: return "服务器地址解析失败"
        case .tcp: return "TCP 连接失败"
        case .connectTimeout: return "连接超时"
        case .socketInterrupted: return "连接被中断"
        case .heartbeatFailed: return "心跳连续失败"
        case .tlsTrust: return "证书校验失败"
        case .authentication: return "设备认证失败"
        case .deviceRevoked: return "设备已撤销"
        case .hostKey: return "SSH 主机密钥校验失败"
        case .hostIdentity: return "服务器身份不一致"
        case .protocol: return "版本不匹配"
        case .endpoint: return "地址格式不对"
        case .permission: return "权限不足"
        case .validation: return "请求被拒绝"
        case .notFound: return "资源不存在"
        case .conflict: return "请求冲突"
        case .rateLimited: return "请求太频繁"
        case .providerUpstream: return "Provider 上游失败"
        case .business: return "业务请求失败"
        case .internal: return "服务器内部错误"
        case .canceled: return "操作已取消"
        }
    }

    // MARK: - 证书与身份

    private var trustGroup: some View {
        PIGroup("证书") {
            let state = trustState
            PIListRow(
                title: state.title,
                icon: state.icon,
                iconTint: state.tint,
                isReadOnly: true,
                showsDivider: true
            )
            .accessibilityIdentifier("directConnection.trustState")

            VStack(alignment: .leading, spacing: PISpacing.s16) {
                trustValue(
                    title: "证书 SHA-256",
                    value: trustPin?.certificateSHA256,
                    emptyText: "尚未取得证书 pin",
                    identifier: "directConnection.certificateSHA256"
                )
                trustValue(
                    title: hasHostIdentityMismatch ? "候选 hostId" : "adaptor hostId",
                    value: trustPin?.hostId ?? adaptorHostId,
                    emptyText: "尚未取得 hostId",
                    identifier: "directConnection.hostId"
                )
                if hasHostIdentityMismatch, let adaptorHostId {
                    trustValue(
                        title: "已记录的 hostId",
                        value: adaptorHostId,
                        emptyText: "无",
                        identifier: "directConnection.recordedHostId"
                    )
                }
                if isTrustAuthorized, !hasHostIdentityMismatch, let authorizedAt = trustPin?.authorizedAt {
                    Text("授权时间 \(authorizedAt.formatted(date: .abbreviated, time: .standard))").piCaption(PIColor.text3)
                }
            }
            .piRowInsets()

            PIRowDivider()
            PIListRow(
                title: authorizationButtonTitle,
                subtitle: canPerformAuthorization ? nil : authorizationBlockedReason,
                icon: "key",
                iconTint: PIColor.accent,
                isEnabled: canPerformAuthorization,
                showsChevron: true,
                showsDivider: preference == .directPreferred,
                action: onAuthorize
            )
            .accessibilityIdentifier("directConnection.authorize")
            if preference == .directPreferred {
                PIListRow(
                    title: "重试直连",
                    subtitle: canPerformDirectRetry ? nil : retryBlockedReason,
                    icon: "arrow.clockwise",
                    iconTint: PIColor.accent,
                    isEnabled: canPerformDirectRetry,
                    showsDivider: false,
                    action: onRetryDirect
                )
                .accessibilityIdentifier("directConnection.retry")
            }
        }
    }

    private var hasHostIdentityMismatch: Bool {
        guard let candidate = trustPin?.hostId, let recorded = adaptorHostId else { return false }
        return candidate != recorded
    }

    private var canPerformAuthorization: Bool {
        // Identity mismatch blocks direct retry, not the trusted-SSH repair path.
        canAuthorize && !isBusy
    }

    private var authorizationButtonTitle: String {
        if hasHostIdentityMismatch {
            return "重新核对并授权"
        }
        return isTrustAuthorized && trustPin != nil ? "重新授权" : "经 SSH 授权"
    }

    /// 不能授权时只给下一步，不解释实现（R6）。
    private var authorizationBlockedReason: String {
        if hasHostIdentityMismatch {
            return "先经可信 SSH 重新核对身份"
        }
        if isBusy {
            return "另一项操作进行中"
        }
        return authorizationDisabledReason ?? "先完成 SSH 配对"
    }

    private var trustState: (title: String, icon: String, tint: Color) {
        if hasHostIdentityMismatch {
            return ("hostId 不一致", "exclamationmark.octagon", PIColor.danger)
        }
        if isTrustAuthorized, trustPin != nil {
            return ("已授权", "checkmark.shield", PIColor.success)
        }
        if trustPin != nil {
            return ("待你授权", "person.badge.key", PIColor.warning)
        }
        if isTrustAuthorized {
            return ("缺少证书 pin", "exclamationmark.triangle", PIColor.danger)
        }
        return ("未取得证书", "shield", PIColor.text3)
    }

    private func trustValue(
        title: String,
        value: String?,
        emptyText: String,
        identifier: String
    ) -> some View {
        let visibleValue = value.flatMap { $0.isEmpty ? nil : $0 }
        return VStack(alignment: .leading, spacing: PISpacing.s4) {
            Text(title).piCaption()
            Text(visibleValue ?? emptyText)
                .font(PIFont.codeMono)
                .foregroundStyle(visibleValue == nil ? PIColor.text3 : PIColor.text)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .accessibilityIdentifier(identifier)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 手动重试

    private var canPerformDirectRetry: Bool {
        canRetryDirect && !isBusy && !hasHostIdentityMismatch
    }

    private var retryBlockedReason: String {
        if hasHostIdentityMismatch {
            return "先重新核对身份再重试"
        }
        if isBusy {
            return "另一项操作进行中"
        }
        return retryDisabledReason ?? "SSH 在线且证书已验证时可重试"
    }
}

#if DEBUG
// MARK: - Demo data and previews

/// Preview-only interaction recorder. It never performs I/O and never advances
/// route/phase, so tapping a preview action cannot manufacture an online state.
private struct DirectConnectionSectionDemo: View {
    let status: ConnectionStatus
    let trustPin: DirectTLSTrustPin?
    let adaptorHostId: String?
    let isTrustAuthorized: Bool
    let canRetryDirect: Bool
    let endpointError: String?

    @State private var endpoint: String
    @State private var preference: ConnectionPreference
    @State private var lastAction = "尚未触发回调"

    init(
        endpoint: String,
        preference: ConnectionPreference,
        status: ConnectionStatus,
        trustPin: DirectTLSTrustPin?,
        adaptorHostId: String? = nil,
        isTrustAuthorized: Bool,
        canRetryDirect: Bool = false,
        endpointError: String? = nil
    ) {
        _endpoint = State(initialValue: endpoint)
        _preference = State(initialValue: preference)
        self.status = status
        self.trustPin = trustPin
        self.adaptorHostId = adaptorHostId
        self.isTrustAuthorized = isTrustAuthorized
        self.canRetryDirect = canRetryDirect
        self.endpointError = endpointError
    }

    var body: some View {
        PIPage {
            PIStatusBanner(
                kind: .info,
                text: "Demo data · 非实时状态",
                detail: "预览未发起网络连接；按钮只记录回调，不修改 ConnectionStatus。"
            )
            DirectConnectionSection(
                endpoint: $endpoint,
                preference: preference,
                status: status,
                adaptorHostId: adaptorHostId ?? trustPin?.hostId,
                trustPin: trustPin,
                isTrustAuthorized: isTrustAuthorized,
                endpointError: endpointError,
                canRetryDirect: canRetryDirect,
                onPreferenceChange: { next in
                    preference = next
                    lastAction = "模式回调：\(next.rawValue)（仅 demo UI state）"
                },
                onAuthorize: {
                    lastAction = "授权回调已记录；未修改 pin、hostId 或在线状态"
                },
                onRetryDirect: {
                    lastAction = "重试回调已记录；未修改 route、phase 或在线状态"
                }
            )
            Text("最近动作：\(lastAction)").piCaption()
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("directConnection.demo.lastAction")
        }
    }
}

private enum DirectConnectionDemoData {
    static let endpoint = "wss://100.64.0.10:9443/v1/racp/ws"
    static let hostId = "7F2D87F8-0F78-4E6C-A06F-60A2C529C8B4"
    static let pin = DirectTLSTrustPin(
        hostId: hostId,
        certificateSHA256: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
        authorizedAt: Date(timeIntervalSince1970: 1_762_300_000)
    )
}

#Preview("待授权 · Light") {
    DirectConnectionSectionDemo(
        endpoint: DirectConnectionDemoData.endpoint,
        preference: .sshOnly,
        status: ConnectionStatus(),
        trustPin: DirectConnectionDemoData.pin,
        isTrustAuthorized: false
    )
    .preferredColorScheme(.light)
}

#Preview("SSH 回退 · Dark") {
    DirectConnectionSectionDemo(
        endpoint: DirectConnectionDemoData.endpoint,
        preference: .directPreferred,
        status: ConnectionStatus(
            phase: .online(.ssh),
            activeRoute: .ssh,
            activeGeneration: UUID(),
            directFailure: RouteFailure(
                route: .direct,
                phase: .connecting(.direct),
                category: .connectTimeout
            )
        ),
        trustPin: DirectConnectionDemoData.pin,
        isTrustAuthorized: true,
        canRetryDirect: true
    )
    .preferredColorScheme(.dark)
}

#Preview("双通路失败") {
    DirectConnectionSectionDemo(
        endpoint: "https://wrong.example/v1/racp/ws",
        preference: .directPreferred,
        status: ConnectionStatus(
            phase: .failed,
            directFailure: RouteFailure(
                route: .direct,
                phase: .connecting(.direct),
                category: .connectTimeout
            ),
            sshFailure: RouteFailure(
                route: .ssh,
                phase: .authenticating(.ssh),
                category: .authentication
            )
        ),
        trustPin: DirectConnectionDemoData.pin,
        isTrustAuthorized: true,
        canRetryDirect: false,
        endpointError: "直连地址必须使用 wss，且路径固定为 /v1/racp/ws"
    )
    .preferredColorScheme(.light)
}
#endif
