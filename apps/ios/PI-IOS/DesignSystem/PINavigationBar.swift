import SwiftUI

/// 导航栏：根页采用原生标题 + 右侧精选动作（底部 Tab 负责单手切根，不再占用左上角热区）；
/// 子页采用原生大/行内标题 + 系统返回与右滑返回手势。
extension View {
    /// 根页导航栏：原生标题 + 右侧操作。
    func piRootNavBar<Trailing: View>(
        _ title: String,
        displayMode: NavigationBarItem.TitleDisplayMode = .large,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) -> some View {
        navigationTitle(title)
            .navigationBarTitleDisplayMode(displayMode)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing, content: trailing)
            }
    }

    /// 根页导航栏（无右侧操作）。
    func piRootNavBar(
        _ title: String,
        displayMode: NavigationBarItem.TitleDisplayMode = .large
    ) -> some View {
        piRootNavBar(title, displayMode: displayMode) { EmptyView() }
    }

    /// 子页 / 流程页导航栏：系统返回按钮回到来源。
    func piDetailNavBar(_ title: String) -> some View {
        navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// 全局按压反馈：轻缩放 + 压暗，统一所有自绘按钮的手感。
struct PIPressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .opacity(configuration.isPressed ? 0.82 : 1)
            .animation(PIMotion.quick, value: configuration.isPressed)
    }
}

/// 实心主按钮外观：禁用态由**环境** `isEnabled` 决定。
///
/// 为什么放在 ButtonStyle 里：`Button` 的禁用态只存在于环境，调用方用 `.disabled(...)`
/// 时视图本体读不到。放在 style 里读，`isEnabled:` 参数与 `.disabled()` 两条路径
/// 就只有一个真相，不会出现「看着能按其实按不了」。
struct PIFilledButtonStyle: ButtonStyle {
    var minHeight: CGFloat = 48
    var fill: Color = PIColor.accent

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .multilineTextAlignment(.center)
            .foregroundStyle(isEnabled ? PIColor.onAccent : PIColor.text2)
            .padding(.horizontal, PISpacing.s12)
            .padding(.vertical, PISpacing.s8)
            .frame(maxWidth: .infinity)
            .frame(minHeight: minHeight)
            .background(
                isEnabled ? fill : PIColor.surface2,
                in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous)
            )
            .opacity(isEnabled && configuration.isPressed ? 0.82 : 1)
            .scaleEffect(isEnabled && configuration.isPressed ? 0.985 : 1)
            .animation(PIMotion.quick, value: configuration.isPressed)
    }
}

/// 次级按钮外观：表面色底 + 发丝描边；禁用态同样读环境。
struct PISecondaryButtonStyle: ButtonStyle {
    var minHeight: CGFloat = 48

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var usesNativeInteractiveGlass: Bool {
        if #available(iOS 26.0, *) {
            return !reduceTransparency
        }
        return false
    }

    func makeBody(configuration: Configuration) -> some View {
        let shouldAnimateFallback = isEnabled && configuration.isPressed && !usesNativeInteractiveGlass
        configuration.label
            .multilineTextAlignment(.center)
            .foregroundStyle(isEnabled ? PIColor.text : PIColor.text2)
            .padding(.horizontal, PISpacing.s12)
            .padding(.vertical, PISpacing.s8)
            .frame(maxWidth: .infinity)
            .frame(minHeight: minHeight)
            // 次级按钮是**可交互玻璃**：iOS 26+ 按下时玻璃自己液态形变，
            // 不再叠加自绘缩放与压暗。旧系统或减少透明度时退回实底反馈。
            .piGlassInputSurface(isInteractive: isEnabled, inset: true)
            .opacity(shouldAnimateFallback ? 0.82 : 1)
            .scaleEffect(shouldAnimateFallback ? 0.985 : 1)
            .animation(PIMotion.quick, value: shouldAnimateFallback)
    }
}

/// 主操作按钮：强调色实心 + 反色文字。禁用态由环境 `isEnabled` 决定。
struct PIPrimaryButton: View {
    let title: String
    var isEnabled: Bool = true
    var identifier: String? = nil
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(PIFont.button)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(0.84)
        }
        .buttonStyle(PIFilledButtonStyle())
        .modifier(OptionalAccessibilityIdentifier(identifier: identifier))
        .disabled(!isEnabled)
    }
}

extension View {
    func piOptionalIdentifier(_ identifier: String?) -> some View {
        modifier(OptionalAccessibilityIdentifier(identifier: identifier == "" ? nil : identifier))
    }
}

struct OptionalAccessibilityIdentifier: ViewModifier {
    let identifier: String?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let identifier {
            content.accessibilityIdentifier(identifier)
        } else {
            content
        }
    }
}

/// 次级操作：--surface-2 底、细描边、主文本色。
struct PISecondaryButton: View {
    let title: String
    var isEnabled: Bool = true
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(PIFont.button)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(0.84)
        }
        .buttonStyle(PISecondaryButtonStyle())
        .disabled(!isEnabled)
    }
}

struct PIDecisionButton: View {
    enum Kind { case primary, secondary, danger }

    let kind: Kind
    let title: String
    var isEnabled = true
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.displayScale) private var displayScale

    private var foreground: Color {
        guard isEnabled else { return PIColor.text2 }
        switch kind {
        case .primary: return PIColor.onAccent
        case .secondary: return PIColor.text
        case .danger: return PIColor.danger
        }
    }

    var body: some View {
        Button(action: action) {
            let label = Text(title)
                .font(PIFont.captionStrong)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(0.82)
                .multilineTextAlignment(.center)
                .foregroundStyle(foreground)
                .padding(.horizontal, PISpacing.s8)
                .padding(.vertical, PISpacing.s8)
                .frame(maxWidth: .infinity)
                .frame(minHeight: PIMetrics.minHitTarget)
            let shape = RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous)
            switch kind {
            case .primary:
                label.background(isEnabled ? PIColor.accent : PIColor.surface2, in: shape)
            case .secondary:
                label.piGlassInputSurface(isInteractive: isEnabled, inset: true)
            case .danger:
                label.background(isEnabled ? PIColor.dangerSoft : PIColor.surface2, in: shape)
                    .overlay(shape.strokeBorder(isEnabled ? PIColor.danger.opacity(0.28) : PIColor.separator,
                                                lineWidth: 1 / max(displayScale, 1)))
            }
        }
        .buttonStyle(PIPressableButtonStyle())
        .disabled(!isEnabled)
    }
}

/// 单选行（会话配置、默认设置、外观、离线缓存、日志等全 App 统一单选）：整行可点，极简单色勾选。
struct PIOptionRow: View {
    let title: String
    var subtitle: String? = nil
    let isSelected: Bool
    var isEnabled: Bool = true
    var showsDivider: Bool = true
    let action: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Button(action: action) {
                HStack(alignment: .center, spacing: PISpacing.s12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(PIFont.listTitle)
                            .foregroundStyle(isEnabled ? PIColor.text : PIColor.text2)
                            .multilineTextAlignment(.leading)
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle).piCaption()
                                .fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    Spacer(minLength: PISpacing.s8)
                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(isEnabled ? PIColor.accent : PIColor.text2)
                            .accessibilityHidden(true)
                    }
                }
                .piRowInsets()
                .frame(minHeight: PIMetrics.listRowMinHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(PIPressableButtonStyle())
            .disabled(!isEnabled)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            if showsDivider {
                PIRowDivider()
            }
        }
    }
}
