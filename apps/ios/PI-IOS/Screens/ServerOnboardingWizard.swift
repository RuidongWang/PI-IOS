import SwiftUI
import UIKit
import PIiOSCore
import PIiOSNet

/// 解析剪贴板中的 `ssh user@host -p 2222` 快捷命令，减少手机端逐栏手输。
struct ParsedSSHCommand: Equatable, Sendable {
    let username: String?
    let host: String
    let port: Int?

    static func parse(_ raw: String) -> ParsedSSHCommand? {
        let tokens = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard !tokens.isEmpty else { return nil }

        var index = 0
        if tokens[0].lowercased() == "ssh" {
            index = 1
        }
        var port: Int?
        var target: String?
        while index < tokens.count {
            let token = tokens[index]
            if token == "-p", index + 1 < tokens.count {
                if let parsedPort = Int(tokens[index + 1]), (1...65535).contains(parsedPort) {
                    port = parsedPort
                }
                index += 2
                continue
            }
            if token.hasPrefix("-p"), token.count > 2,
               let parsedPort = Int(token.dropFirst(2)), (1...65535).contains(parsedPort) {
                port = parsedPort
                index += 1
                continue
            }
            if token == "-i" || token == "-o" || token == "-L" || token == "-J" {
                index += 2
                continue
            }
            if token.hasPrefix("-") {
                index += 1
                continue
            }
            if target == nil {
                target = token
            }
            index += 1
        }

        guard let target, !target.isEmpty else { return nil }
        if let atIndex = target.lastIndex(of: "@") {
            let user = String(target[..<atIndex])
            let hostPart = String(target[target.index(after: atIndex)...])
            guard !hostPart.isEmpty else { return nil }
            let (host, inlinePort) = splitHostAndPort(hostPart)
            guard !host.isEmpty else { return nil }
            return ParsedSSHCommand(username: user.isEmpty ? nil : user, host: host, port: port ?? inlinePort)
        }
        let (host, inlinePort) = splitHostAndPort(target)
        guard !host.isEmpty else { return nil }
        return ParsedSSHCommand(username: nil, host: host, port: port ?? inlinePort)
    }

    private static func splitHostAndPort(_ value: String) -> (String, Int?) {
        if value.hasPrefix("["), let close = value.firstIndex(of: "]") {
            let host = String(value[value.index(after: value.startIndex)..<close])
            let rest = value[value.index(after: close)...]
            if rest.hasPrefix(":"), let p = Int(rest.dropFirst()), (1...65535).contains(p) {
                return (host, p)
            }
            return (host, nil)
        }
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        if parts.count == 2, let p = Int(parts[1]), (1...65535).contains(p) {
            return (String(parts[0]), p)
        }
        return (value, nil)
    }
}

/// 三期：3 步线性接入向导（1 连接主机 → 2 部署服务 → 3 配置模型）。
/// 复用底层 HostValidator / KeychainStore / InstallAdaptorScreen / ModelsScreen，无重复业务逻辑。
struct ServerOnboardingWizard: View {
    enum Step: Int, CaseIterable {
        case connect = 1
        case deploy = 2
        case model = 3

        var title: String {
            switch self {
            case .connect: "连接主机"
            case .deploy: "部署服务"
            case .model: "配置模型"
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(ConnectionModel.self) private var connection
    @Environment(\.dismiss) private var dismiss

    @State private var step: Step = .connect
    @State private var draft = HostDraft()
    @State private var errors = HostDraftErrors()
    @State private var isTesting = false
    @State private var statusText: String?
    @State private var createdHostID: UUID?
    @State private var showingInstall = false
    @State private var pairingToken = ""
    @State private var isPairing = false
    @State private var pairingError: String?
    @State private var showingManualPair = false

    var body: some View {
        @Bindable var connection = connection
        NavigationStack {
            VStack(spacing: 0) {
                stepIndicator
                Group {
                    switch step {
                    case .connect:
                        connectStep
                    case .deploy:
                        deployStep
                    case .model:
                        modelStep
                    }
                }
            }
            .piPageBackground()
            .piDetailNavBar("接入服务器")
            .piKeyboardDoneToolbar()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .accessibilityIdentifier("onboarding.close")
                }
            }
            .navigationDestination(isPresented: $showingInstall) {
                if let hostID = createdHostID {
                    InstallAdaptorScreen(hostID: hostID, initialDirectEndpoint: nil)
                }
            }
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .modelsCatalog:
                    ModelsCatalogScreen()
                case .adaptorProviders:
                    AdaptorProvidersScreen()
                default:
                    EmptyView()
                }
            }
            .sheet(item: $connection.hostKeyPrompt) { prompt in
                HostKeyConfirmSheet(prompt: prompt) { confirmation in
                    connection.respondHostKey(confirmation, operationID: prompt.operationID)
                }
            }
            .onChange(of: connection.state.isOnline) { _, online in
                if online, step == .deploy,
                   let createdHostID,
                   connection.currentCatalogHostID == createdHostID {
                    showingInstall = false
                    PIHaptics.success()
                    withAnimation(PIMotion.standard) { step = .model }
                }
            }
        }
    }

    private var stepIndicator: some View {
        HStack(spacing: PISpacing.s8) {
            if step == .deploy {
                Button {
                    PIHaptics.selection()
                    withAnimation(PIMotion.standard) { step = .connect }
                } label: {
                    HStack(spacing: PISpacing.s4) {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.semibold))
                            .accessibilityHidden(true)
                        Text(Step.connect.title)
                            .font(PIFont.captionStrong)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(PIColor.accent)
                    .frame(minHeight: PIMetrics.minHitTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PIPressableButtonStyle())
                .disabled(isPairing)
                .accessibilityLabel("返回第一步，修改主机")
                .accessibilityIdentifier("onboarding.step.connect")

                Text("·").piCaption(PIColor.text3).accessibilityHidden(true)
            }
            Text(step.title).piRowTitle()
                .lineLimit(1)
            Spacer(minLength: PISpacing.s4)
            Text("\(step.rawValue) / \(Step.allCases.count)").piCaption()
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, PIMetrics.pageMargin)
        .padding(.vertical, step == .deploy ? 0 : PISpacing.s8)
        .accessibilityElement(children: step == .deploy ? .contain : .combine)
        .accessibilityLabel("第 \(step.rawValue) 步，共 \(Step.allCases.count) 步，\(step.title)")
        .accessibilityIdentifier("onboarding.stepIndicator")
    }

    // MARK: - Step 1: 连接主机

    private var connectStep: some View {
        PIPage {
            PIGroup {
                PIListRow(
                    title: "粘贴 SSH 命令",
                    value: "ssh user@host",
                    icon: "doc.on.clipboard",
                    iconTint: PIColor.accent,
                    action: pasteSSHFromClipboard
                )
                .accessibilityIdentifier("onboarding.pasteSSH")
                ServerAddressFields(draft: $draft, errors: errors, includesAdaptorPort: false)
            }
            .disabled(isTesting)
            ServerAuthenticationFields(selection: $draft.authKind) {
                if draft.authKind == .password {
                    PIFormField(label: "密码", error: errors.secret) {
                        SecureField("服务器登录密码", text: $draft.secret)
                            .textContentType(.oneTimeCode)
                            .accessibilityIdentifier("servers.password")
                    }
                } else {
                    ServerPrivateKeyFields(draft: $draft, errors: $errors)
                }
            }
            .disabled(isTesting)
            if let statusText {
                PIInlineMessage(kind: .danger, text: statusText)
            }
            PIPrimaryButton(
                title: isTesting ? "正在验证 SSH…" : "测试连接并继续",
                isEnabled: !isTesting,
                identifier: "onboarding.testAndSave"
            ) {
                Task { await saveAndTestHost() }
            }
        }
    }

    private func pasteSSHFromClipboard() {
        guard let text = UIPasteboard.general.string,
              let parsed = ParsedSSHCommand.parse(text) else {
            PIHaptics.warning()
            statusText = "剪贴板中未识别到有效的 ssh 地址"
            return
        }
        draft.host = parsed.host
        if let username = parsed.username { draft.username = username }
        if let port = parsed.port { draft.port = String(port) }
        if draft.name.piTrimmed.isEmpty { draft.name = parsed.host }
        statusText = nil
        PIHaptics.success()
    }

    private func saveAndTestHost() async {
        errors = HostValidator.validate(draft)
        guard errors.isValid else {
            PIHaptics.warning()
            return
        }
        isTesting = true
        statusText = nil
        defer { isTesting = false }

        let credential: SSHCredential = draft.authKind == .password
            ? .password(draft.secret)
            : .privateKey(
                openSSHText: draft.secret,
                passphrase: draft.passphrase.isEmpty ? nil : draft.passphrase
            )
        let hostRecord: HostRecord
        if let existingID = createdHostID,
           model.updateHost(id: existingID, with: draft),
           let updated = model.hosts.first(where: { $0.id == existingID }) {
            hostRecord = updated
        } else if let added = model.addHost(draft) {
            createdHostID = added.id
            hostRecord = added
        } else {
            PIHaptics.error()
            statusText = "保存主机信息失败"
            return
        }

        let account = hostRecord.sshAccount
        let saveStatus = KeychainStore.saveCredentialStatus(credential, kind: hostRecord.authKind, account: account)
        guard saveStatus == errSecSuccess else {
            PIHaptics.error()
            statusText = "凭证保存失败：\(KeychainStore.describe(saveStatus))"
            return
        }

        let message = await connection.testConnection(record: hostRecord, credential: credential)
        let succeeded = message.hasPrefix("SSH 连接成功")
        if succeeded {
            PIHaptics.success()
            await model.setCurrentHost(id: hostRecord.id)
            withAnimation(PIMotion.standard) { step = .deploy }
        } else {
            PIHaptics.error()
            statusText = message
        }
    }

    // MARK: - Step 2: 部署并配对 PI-adaptor

    private var deployStep: some View {
        PIPage {
            if connection.state.isOnline {
                PIStatusBanner(kind: .success, text: "PI-adaptor 已在线")
                PIPrimaryButton(title: "配置模型", identifier: "onboarding.toModelStep") {
                    PIHaptics.light()
                    withAnimation(PIMotion.standard) { step = .model }
                }
            } else {
                PIPrimaryButton(title: "安装并配对 PI-adaptor", isEnabled: !isPairing, identifier: "onboarding.openInstaller") {
                    PIHaptics.medium()
                    showingInstall = true
                }
                PICard {
                    DisclosureGroup("已安装，使用令牌配对", isExpanded: $showingManualPair) {
                        VStack(spacing: PISpacing.s12) {
                            PIFormField(label: "一次性配对令牌", error: pairingError) {
                                SecureField("粘贴配对令牌", text: $pairingToken)
                                    .piLiteralInput()
                                    .disabled(isPairing)
                            }
                            PIPrimaryButton(title: isPairing ? "正在配对…" : "配对并连接", isEnabled: !isPairing && !pairingToken.piTrimmed.isEmpty) {
                                Task { await pairExistingHost() }
                            }
                        }
                        .padding(.top, PISpacing.s12)
                    }
                    .font(PIFont.listTitle)
                    .foregroundStyle(PIColor.text)
                }
            }
            PISecondaryButton(title: "返回修改主机", isEnabled: !isPairing) {
                PIHaptics.selection()
                withAnimation(PIMotion.standard) { step = .connect }
            }
            .accessibilityIdentifier("onboarding.backToConnect")
        }
    }

    private func pairExistingHost() async {
        guard let hostID = createdHostID,
              let host = model.hosts.first(where: { $0.id == hostID }) else { return }
        let account = host.sshAccount
        guard let credential = KeychainStore.loadCredential(account: account) else {
            pairingError = "缺少已保存的 SSH 凭证"
            return
        }
        isPairing = true
        pairingError = nil
        defer { isPairing = false }
        do {
            let pairedHost = try await connection.pair(record: host, credential: credential, pairingToken: pairingToken.piTrimmed)
            model.markHostPaired(id: host.id, adaptorHostId: pairedHost)
            await model.setCurrentHost(id: host.id)
            PIHaptics.success()
            withAnimation(PIMotion.standard) { step = .model }
        } catch {
            PIHaptics.error()
            pairingError = ConnectionErrorText.describe(error)
        }
    }

    // MARK: - Step 3: 配置首个模型（可跳过）

    private var modelStep: some View {
        VStack(spacing: 0) {
            ModelsSetupContent(embeddedInOnboarding: true)
            PIBottomActionBar {
                PIPrimaryButton(
                    title: model.currentModelProviders.isEmpty ? "稍后配置，进入工作台" : "进入工作台",
                    identifier: "onboarding.finish"
                ) {
                    finishOnboarding()
                }
            }
        }
    }

    private func finishOnboarding() {
        PIHaptics.success()
        model.switchRoot(.conversation)
        dismiss()
    }
}
