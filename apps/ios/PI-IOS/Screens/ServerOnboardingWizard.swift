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

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var connection: ConnectionModel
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
            .navigationTitle("接入服务器")
            .navigationBarTitleDisplayMode(.inline)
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
            ForEach(Step.allCases, id: \.rawValue) { item in
                let isDone = item.rawValue < step.rawValue
                let isActive = item == step
                HStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .fill(isDone ? PIColor.success : (isActive ? PIColor.accent : PIColor.surface2))
                            .frame(width: 22, height: 22)
                        if isDone {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(PIColor.onAccent)
                        } else {
                            Text("\(item.rawValue)")
                                .font(PIFont.metaSmall.weight(.bold))
                                .monospacedDigit()
                                .foregroundStyle(isActive ? PIColor.onAccent : PIColor.text3)
                        }
                    }
                    Text(item.title)
                        .font(PIFont.captionStrong)
                        .foregroundStyle(isActive || isDone ? PIColor.text : PIColor.text3)
                        .lineLimit(1)
                }
                if item != .model {
                    Rectangle()
                        .fill(isDone ? PIColor.success.opacity(0.5) : PIColor.separator)
                        .frame(height: 1)
                }
            }
        }
        .padding(.horizontal, PIMetrics.pageMargin)
        .padding(.vertical, PISpacing.s12)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("onboarding.stepIndicator")
    }

    // MARK: - Step 1: 连接主机

    private var connectStep: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: PISpacing.s16) {
                Button {
                    pasteSSHFromClipboard()
                } label: {
                    HStack(spacing: PISpacing.s8) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(PIColor.accent)
                        Text("从剪贴板解析 SSH 命令")
                            .font(PIFont.captionStrong)
                            .foregroundStyle(PIColor.accent)
                        Spacer()
                        Text("ssh user@host")
                            .font(PIFont.metaMono)
                            .foregroundStyle(PIColor.text3)
                    }
                    .padding(.horizontal, PISpacing.s16)
                    .padding(.vertical, PISpacing.s12)
                    .piGlassSurface(
                        cornerRadius: PIRadius.innerHighlight,
                        isInteractive: true,
                        tint: PIColor.accentSoft.opacity(0.55),
                        fallback: AnyShapeStyle(PIColor.accentSoft),
                        hairline: PIColor.accent.opacity(0.24)
                    )
                }
                .buttonStyle(PIPressableButtonStyle())
                .accessibilityIdentifier("onboarding.pasteSSH")

                PIGroup("SSH 连接") {
                    VStack(spacing: PISpacing.s12) {
                        PIFormField(label: "名称（可选）", error: errors.name) {
                            TextField("如：开发机", text: $draft.name)
                                .textFieldStyle(.plain)
                        }
                        PIFormField(label: "主机地址", error: errors.host) {
                            TextField("192.168.1.10 或域名", text: $draft.host)
                                .textFieldStyle(.plain)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        HStack(alignment: .top, spacing: PISpacing.s12) {
                            PIFormField(label: "用户名", error: errors.username) {
                                TextField("ubuntu", text: $draft.username)
                                    .textFieldStyle(.plain)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            }
                            PIFormField(label: "端口", error: errors.port) {
                                TextField("22", text: $draft.port)
                                    .textFieldStyle(.plain)
                                    .keyboardType(.numberPad)
                            }
                            .frame(width: 96)
                        }
                        Picker("认证方式", selection: $draft.authKind) {
                            Text("密码").tag(AuthKind.password)
                            Text("私钥").tag(AuthKind.privateKey)
                        }
                        .pickerStyle(.segmented)

                        if draft.authKind == .password {
                            PIFormField(label: "SSH 密码", error: errors.secret) {
                                SecureField("输入密码", text: $draft.secret)
                                    .textFieldStyle(.plain)
                            }
                        } else {
                            PIFormField(label: "SSH 私钥", error: errors.secret) {
                                TextField("粘贴 PEM / OpenSSH 私钥", text: $draft.secret, axis: .vertical)
                                    .lineLimit(2...5)
                                    .textFieldStyle(.plain)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            }
                        }
                    }
                    .padding(PISpacing.s16)
                }

                if let statusText {
                    PIInlineMessage(kind: statusText.contains("成功") ? .success : .danger, text: statusText)
                }

                PIPrimaryButton(
                    title: isTesting ? "正在验证 SSH…" : "测试连接并继续",
                    isEnabled: !isTesting,
                    identifier: "onboarding.testAndSave"
                ) {
                    Task { await saveAndTestHost() }
                }
            }
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.top, PISpacing.s8)
            .padding(.bottom, PISpacing.s32)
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
            : .privateKey(openSSHText: draft.secret)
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

        let account = KeychainStore.account(username: hostRecord.username, host: hostRecord.host, port: hostRecord.port)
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
        ScrollView {
            VStack(alignment: .leading, spacing: PISpacing.s16) {
                PICard(contentPadding: PISpacing.s16) {
                    VStack(alignment: .leading, spacing: PISpacing.s12) {
                        HStack(spacing: PISpacing.s8) {
                            Image(systemName: connection.state.isOnline ? "checkmark.circle.fill" : "shippingbox")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(connection.state.isOnline ? PIColor.success : PIColor.accent)
                            Text(connection.state.isOnline ? "PI-adaptor 已在线" : "部署 PI-adaptor 服务")
                                .font(PIFont.compactTitle.weight(.semibold))
                                .foregroundStyle(PIColor.text)
                        }
                        Text(connection.state.isOnline ? "连接已就绪，可以继续配置模型。" : "自动在主机安装并配对 PI-adaptor。")
                            .font(PIFont.caption)
                            .foregroundStyle(PIColor.text2)

                        if connection.state.isOnline {
                            PIPrimaryButton(title: "下一步：配置模型", identifier: "onboarding.toModelStep") {
                                PIHaptics.light()
                                withAnimation(PIMotion.standard) { step = .model }
                            }
                        } else {
                            PIPrimaryButton(title: "一键安装并配对", identifier: "onboarding.openInstaller") {
                                PIHaptics.medium()
                                showingInstall = true
                            }
                        }
                    }
                }

                if !connection.state.isOnline {
                    PIGroup {
                        Button {
                            withAnimation(PIMotion.quick) { showingManualPair.toggle() }
                        } label: {
                            HStack {
                                Text("主机已安装服务？输入配对令牌")
                                    .font(PIFont.captionStrong)
                                    .foregroundStyle(PIColor.text2)
                                Spacer()
                                Image(systemName: showingManualPair ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(PIColor.text3)
                            }
                            .padding(PISpacing.s16)
                        }
                        .buttonStyle(.plain)

                        if showingManualPair {
                            PIRowDivider()
                            VStack(alignment: .leading, spacing: PISpacing.s12) {
                                PIFormField(label: "一次性配对令牌", error: pairingError) {
                                    TextField("粘贴配对令牌", text: $pairingToken)
                                        .textFieldStyle(.plain)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                }
                                PIPrimaryButton(title: isPairing ? "配对中…" : "配对并连接", isEnabled: !isPairing && !pairingToken.piTrimmed.isEmpty) {
                                    Task { await pairExistingHost() }
                                }
                            }
                            .padding(PISpacing.s16)
                        }
                    }
                }
            }
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.top, PISpacing.s8)
            .padding(.bottom, PISpacing.s32)
        }
    }

    private func pairExistingHost() async {
        guard let hostID = createdHostID,
              let host = model.hosts.first(where: { $0.id == hostID }) else { return }
        let account = KeychainStore.account(username: host.username, host: host.host, port: host.port)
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
            ModelsScreen()
            HStack(spacing: PISpacing.s12) {
                PISecondaryButton(title: "稍后配置") {
                    finishOnboarding()
                }
                PIPrimaryButton(title: "进入工作台", identifier: "onboarding.finish") {
                    finishOnboarding()
                }
            }
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.vertical, PISpacing.s12)
        }
    }

    private func finishOnboarding() {
        PIHaptics.success()
        model.switchRoot(.conversation)
        dismiss()
    }
}
