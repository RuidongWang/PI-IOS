import SwiftUI
import QuartzCore
import Observation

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

    var body: some View {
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
            HStack(alignment: .top, spacing: PISpacing.s12) {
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
                Picker("认证方式", selection: $selection) {
                    ForEach(AuthKind.allCases) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("servers.authKind")
                fields()
            }
            .piRowInsets()
        }
    }
}
