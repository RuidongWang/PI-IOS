import SwiftUI
import QuartzCore
import Observation
import PIiOSNet

struct ServerFormStaging: ViewModifier {
    let enabled: Bool
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @State private var stages = ServerFormStages()

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), enabled {
            let needsFullForm = voiceOver || switchControl
            content
                .environment(needsFullForm ? nil : stages)
                .onScrollGeometryChange(for: ServerFormViewport.self, of: ServerFormViewport.init) { _, viewport in
                    stages.update(viewport)
                }
                .task(id: needsFullForm) {
                    if needsFullForm {
                        stages.finish()
                    } else {
                        await stages.prepare()
                    }
                }
        } else {
            content
        }
    }
}

@available(iOS 18.0, *)
enum ServerFormViewport {
    case initial, nearEnd, scrolling

    init(_ geometry: ScrollGeometry) {
        if geometry.contentOffset.y + geometry.contentInsets.top > 0 {
            self = .scrolling
        } else if geometry.contentInsets.top > 0, geometry.contentSize.height > 0,
                  geometry.visibleRect.maxY + PISpacing.s32 >= geometry.contentSize.height {
            self = .nearEnd
        } else {
            self = .initial
        }
    }
}

@MainActor
@Observable
final class ServerFormStages {
    private(set) var route = false
    private(set) var authentication = false
    private(set) var actions = false

    @available(iOS 18.0, *)
    func update(_ viewport: ServerFormViewport) {
        switch viewport {
        case .initial: break
        case .nearEnd: showRoute()
        case .scrolling: finish()
        }
    }

    fileprivate func prepare() async {
        guard !Task.isCancelled, !actions else { return }
        let clock = FormFrameClock()
        let link = CADisplayLink(target: clock, selector: #selector(FormFrameClock.tick))
        link.add(to: .main, forMode: .common)
        defer {
            link.invalidate()
            clock.frames.continuation.finish()
        }
        for await _ in clock.frames.stream {
            guard !Task.isCancelled, !actions else { return }
            advance()
            if actions { return }
        }
    }

    func advance() {
        if authentication {
            actions = true
        } else {
            showRoute()
            authentication = true
        }
    }

    private func showRoute() {
        if !route { route = true }
    }

    fileprivate func finish() {
        guard !actions else { return }
        showRoute()
        if !authentication { authentication = true }
        actions = true
    }
}

@MainActor
private final class FormFrameClock: NSObject {
    let frames = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    private let startedAt = CACurrentMediaTime()

    @objc func tick(_ link: CADisplayLink) {
        if link.timestamp >= startedAt { frames.continuation.yield() }
    }
}

struct ServerFormSection<Content: View>: View {
    let when: KeyPath<ServerFormStages, Bool>
    @ViewBuilder let content: () -> Content
    @Environment(ServerFormStages.self) private var stages: ServerFormStages?

    var body: some View {
        if stages?[keyPath: when] ?? true {
            VStack(alignment: .leading, spacing: PISpacing.s16) {
                content()
            }
        }
    }
}

/// 手动添加和快速接入共用同一组 SSH 字段。向导的服务端口由安装步骤确认。
struct ServerAddressFields: View {
    @Binding var draft: HostDraft
    let errors: HostDraftErrors
    var includesAdaptorPort = true
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let portRowLayout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PISpacing.s12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: PISpacing.s12))
        VStack(alignment: .leading, spacing: PISpacing.s12) {
            PIFormField(label: "名称", error: errors.name) {
                TextField("可选，默认用地址", text: $draft.name)
                    .piLiteralInput()
                    .accessibilityIdentifier("servers.name")
            }
            PIFormField(label: "地址", error: errors.host) {
                TextField("192.168.1.10", text: $draft.host)
                    .keyboardType(.URL)
                    .piLiteralInput()
                    .accessibilityIdentifier("servers.host")
            }
            if includesAdaptorPort { username }
            portRowLayout {
                if !includesAdaptorPort { username }
                PIFormField(label: "SSH 端口", error: errors.port) {
                    TextField("22", text: $draft.port)
                        .keyboardType(.numberPad)
                        .accessibilityIdentifier("servers.port")
                }
                if includesAdaptorPort {
                    PIFormField(label: "PI-adaptor 端口", error: errors.hostPort) {
                        TextField("自动探测", text: $draft.hostPort)
                            .keyboardType(.numberPad)
                            .accessibilityIdentifier("servers.adaptorPort")
                    }
                }
            }
        }
        .piRowInsets()
    }

    private var username: some View {
        PIFormField(label: "用户名", error: errors.username) {
            TextField("pi", text: $draft.username)
                .piLiteralInput()
                .accessibilityIdentifier("servers.username")
        }
    }
}

struct ServerAuthenticationFields<Fields: View>: View {
    @Binding var selection: AuthKind
    @ViewBuilder let fields: () -> Fields

    var body: some View {
        PIGroup("认证方式") {
            VStack(alignment: .leading, spacing: PISpacing.s12) {
                PISegmentedControl(
                    items: AuthKind.allCases.map { PISegmentedItem(value: $0, title: $0.title) },
                    selection: $selection
                )
                .accessibilityIdentifier("servers.authKind")
                fields()
            }
            .piRowInsets()
        }
    }
}

/// 服务器编辑页与首次接入向导共用的 SSH 私钥输入区：支持系统文件导入、粘贴兜底、密钥解析状态与可选口令。
struct ServerPrivateKeyFields: View {
    @Binding var draft: HostDraft
    @Binding var errors: HostDraftErrors

    @State private var isPickingKey = false
    @State private var keyFileError: String?
    @State private var isPastingKey = false
    @State private var pastedKeyText = ""
    @State private var pasteKeyError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PIFormField(
                label: "私钥文件",
                error: errors.secret
            ) {
                HStack(spacing: PISpacing.s8) {
                    Text(draft.keyFileName ?? (draft.secret.isEmpty ? "未选择文件" : "已载入私钥内容"))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .accessibilityIdentifier("servers.keyFileName")
                    Spacer(minLength: PISpacing.s4)
                    Button {
                        isPickingKey = true
                    } label: {
                        Text(draft.secret.isEmpty ? "选择文件" : "重新选择")
                            .font(PIFont.captionStrong)
                            .foregroundStyle(PIColor.accent)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, PISpacing.s4)
                            .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("servers.pickKey")
                    // 兜底通道：真机上系统选择器读不到文件时，直接把私钥文本粘进来。
                    Button {
                        pasteKeyError = nil
                        isPastingKey = true
                    } label: {
                        Text("粘贴")
                            .font(PIFont.captionStrong)
                            .foregroundStyle(PIColor.accent)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, PISpacing.s4)
                            .frame(minWidth: PIMetrics.minHitTarget, minHeight: PIMetrics.minHitTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("servers.pasteKey")
                }
                .accessibilityElement(children: .contain)
            }
            if let message = keyFileError {
                PIInlineMessage(kind: .danger, text: message)
            }
            if !draft.secret.isEmpty, let info = try? SSHPrivateKeyParser.info(openSSHPrivateKey: draft.secret) {
                Text(
                    "识别到 \(info.displayName)"
                        + (info.bits > 0 ? " \(info.bits) 位" : "")
                        + (info.isEncrypted
                            ? "，已加密（\(info.cipherName)）：请填写下面的私钥口令"
                            : "，未加密")
                )
                .font(PIFont.caption)
                .foregroundStyle(PIColor.text2)
                .fixedSize(horizontal: false, vertical: true)
            }
            if !draft.secret.isEmpty {
                Button {
                    draft.secret = ""
                    draft.keyFileName = nil
                    keyFileError = nil
                } label: {
                    Text("移除已选择的私钥")
                        .font(PIFont.captionStrong)
                        .foregroundStyle(PIColor.accent)
                        .frame(minHeight: PIMetrics.minHitTarget, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("servers.removeKey")
            }
            PIFormField(
                label: "私钥口令（可选）",
                error: errors.passphrase
            ) {
                SecureField("私钥口令", text: $draft.passphrase)
                    .textContentType(.oneTimeCode)
                    .piLiteralInput()
                    .accessibilityIdentifier("servers.passphrase")
            }
        }
        // 用就地打开的选择器而不是 `.fileImporter`：复制型选择器会把系统判定为 package 的
        // `.key`（Keynote 类型）置灰，导致私钥文件选不中；选择器本身由透明宿主控制器模态弹出。
        .sheet(isPresented: $isPickingKey) {
            PrivateKeyDocumentPicker(
                onPick: { result in
                    if case let .success(url) = result { importKeyFile(url) }
                    isPickingKey = false
                },
                onCancel: { isPickingKey = false }
            )
            .presentationBackground(.clear)
        }
        .sheet(isPresented: $isPastingKey) {
            pasteKeySheet
        }
    }

    private func importKeyFile(_ url: URL) {
        defer {
            let directory = url.deletingLastPathComponent()
            if directory.path.hasPrefix(FileManager.default.temporaryDirectory.path) {
                try? FileManager.default.removeItem(at: directory)
            }
        }
        do {
            let file = try SSHPrivateKeyFileLoader.load(contentsOf: url)
            draft.secret = file.text
            draft.keyFileName = file.fileName
            errors.secret = nil
            keyFileError = file.info.isEncrypted && draft.passphrase.isEmpty
                ? "这把私钥带口令保护（\(file.info.cipherName)）：请填写下面的私钥口令"
                : nil
        } catch let error as SSHPrivateKeyFileError {
            keyFileError = error.description
        } catch {
            keyFileError = "读取私钥文件失败：\(error.localizedDescription)"
        }
    }

    private var pasteKeySheet: some View {
        NavigationStack {
            PIPage {
                PIGroup("私钥全文（以 -----BEGIN 开头）") {
                    TextEditor(text: $pastedKeyText)
                        .font(PIFont.codeMono)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 160)
                        .padding(PISpacing.s12)
                        .piLiteralInput()
                        .accessibilityIdentifier("servers.pasteKey.text")
                }
                if let message = pasteKeyError {
                    PIInlineMessage(kind: .danger, text: message)
                        .accessibilityIdentifier("servers.pasteKey.error")
                }
            }
            .piDetailNavBar("粘贴私钥")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { isPastingKey = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") { applyPastedKey() }
                        .accessibilityIdentifier("servers.pasteKey.import")
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func applyPastedKey() {
        defer { pastedKeyText = "" }
        let trimmed = pastedKeyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            pasteKeyError = "先粘贴私钥全文。"
            return
        }
        do {
            let file = try SSHPrivateKeyFileLoader.load(
                fileName: "pasted-key",
                data: Data(trimmed.utf8)
            )
            draft.secret = file.text
            draft.keyFileName = file.fileName
            errors.secret = nil
            pasteKeyError = nil
            keyFileError = file.info.isEncrypted && draft.passphrase.isEmpty
                ? "这把私钥带口令保护（\(file.info.cipherName)）：请填写下面的私钥口令"
                : nil
            isPastingKey = false
        } catch let error as SSHPrivateKeyFileError {
            pasteKeyError = error.description
        } catch {
            pasteKeyError = "导入失败：\(error.localizedDescription)"
        }
    }
}
