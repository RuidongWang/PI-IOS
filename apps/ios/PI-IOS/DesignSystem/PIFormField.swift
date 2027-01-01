import SwiftUI

/// 表单字段：label 在上，错误在下方用 danger 文本。
///
/// quiet-v2：不再有 `hint`。格式要求写进 placeholder 示例，约束写进控件（单位后缀、选项），
/// 只在用户真的做错时才用一行错误说话。
struct PIFormField<Field: View>: View {
    let label: String
    var error: String? = nil
    var isPill: Bool = true
    @ViewBuilder let field: () -> Field

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            Text(label).piCaptionStrong()
            if isPill {
                field()
                    .piFieldChrome()
            } else {
                field()
            }
            if let error {
                // 状态色只给图标，文字走中性色（quiet-v2）——
                // 错误本身已是文字说明，颜色不必再染一遍正文。
                HStack(alignment: .firstTextBaseline, spacing: PISpacing.s8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(PIColor.danger)
                        .accessibilityHidden(true)
                    Text(error).piCaption()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// 分组内的表单行：统一左右 16pt、上下 12pt，并可选分隔线。
struct PIFormRow<Content: View>: View {
    var showsDivider: Bool = true
    var verticalPadding = PISpacing.s12
    var minHeight: CGFloat?
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            content()
                .padding(.horizontal, PISpacing.s16)
                .padding(.vertical, verticalPadding)
                .frame(minHeight: minHeight)
            if showsDivider {
                PIRowDivider()
            }
        }
    }
}

struct PIControlRow<Control: View>: View {
    let title: String
    var showsDivider = true
    var verticalPadding = PISpacing.s8
    @ViewBuilder let control: () -> Control
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        PIFormRow(showsDivider: showsDivider, verticalPadding: verticalPadding, minHeight: PIMetrics.listRowMinHeight) {
            if dynamicTypeSize.isAccessibilitySize {
                stackedLayout
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: PISpacing.s12) {
                        Text(title)
                            .piRowTitle()
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)
                        Spacer(minLength: PISpacing.s8)
                        control()
                    }
                    stackedLayout
                }
            }
        }
    }

    private var stackedLayout: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            Text(title)
                .piRowTitle()
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                control()
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 分组内单选菜单行：传入 `displayValue` 时整行可点且单行排版，彻底避免系统 `Picker(.menu)` 换行挤成两行。
struct PIPickerRow<SelectionValue: Hashable, Content: View>: View {
    let title: String
    @Binding var selection: SelectionValue
    var displayValue: String? = nil
    var truncationMode: Text.TruncationMode = .tail
    var showsDivider = true
    var identifier: String?
    @ViewBuilder let options: () -> Content
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if let displayValue {
            PIFormRow(showsDivider: showsDivider, verticalPadding: 0, minHeight: PIMetrics.listRowMinHeight) {
                Menu {
                    Picker(title, selection: $selection, content: options)
                        .pickerStyle(.inline)
                } label: {
                    menuLabel(displayValue)
                        .frame(maxWidth: .infinity, minHeight: PIMetrics.listRowMinHeight, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityValue(displayValue)
                .modifier(OptionalAccessibilityIdentifier(identifier: identifier))
            }
        } else {
            PIControlRow(title: title, showsDivider: showsDivider, verticalPadding: 6) {
                Picker(title, selection: $selection, content: options)
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .tint(PIColor.accent)
                    .modifier(OptionalAccessibilityIdentifier(identifier: identifier))
            }
        }
    }

    @ViewBuilder
    private func menuLabel(_ value: String) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: PISpacing.s4) {
                Text(title)
                    .piRowTitle()
                    .foregroundStyle(isEnabled ? PIColor.text : PIColor.text2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 4) {
                    Text(value)
                        .font(PIFont.body)
                        .foregroundStyle(isEnabled ? PIColor.accent : PIColor.text2)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(isEnabled ? PIColor.accent : PIColor.text3)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, PISpacing.s8)
        } else {
            HStack(spacing: PISpacing.s12) {
                Text(title)
                    .font(PIFont.listTitle)
                    .foregroundStyle(isEnabled ? PIColor.text : PIColor.text2)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
                Spacer(minLength: PISpacing.s8)
                HStack(spacing: 5) {
                    Text(value)
                        .font(PIFont.body)
                        .foregroundStyle(isEnabled ? PIColor.accent : PIColor.text2)
                        .lineLimit(1)
                        .truncationMode(truncationMode)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(isEnabled ? PIColor.accent : PIColor.text3)
                        .accessibilityHidden(true)
                }
            }
        }
    }
}

struct PIKeyValueRow: View {
    let title: String
    let value: String
    var isMonospaced: Bool = false
    var valueTint: Color = PIColor.text
    var showsDivider: Bool = true
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var valueFont: Font {
        isMonospaced ? PIFont.metaMono : PIFont.body.monospacedDigit()
    }

    var body: some View {
        PIFormRow(showsDivider: showsDivider, minHeight: PIMetrics.minHitTarget) {
            if dynamicTypeSize.isAccessibilitySize || value.contains("\n") {
                stackedLayout
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: PISpacing.s12) {
                        Text(title)
                            .piBody(PIColor.text2)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: PISpacing.s12)
                        Text(value)
                            .font(valueFont)
                            .foregroundStyle(valueTint)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .textSelection(.enabled)
                    }
                    stackedLayout
                }
            }
        }
    }

    private var stackedLayout: some View {
        VStack(alignment: .leading, spacing: PISpacing.s4) {
            Text(title)
                .piCaption(PIColor.text2)
                .fixedSize(horizontal: false, vertical: true)
            Text(value)
                .font(valueFont)
                .foregroundStyle(valueTint)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 裸输入框的统一外观：全 App 统一液态玻璃输入表面 + 44pt 触达高度；旧系统回退次级表面与发丝描边。
struct PIFieldChrome: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .font(PIFont.body)
            .foregroundStyle(isEnabled ? PIColor.text : PIColor.text2)
            .padding(.horizontal, PISpacing.s12)
            .padding(.vertical, PISpacing.s8)
            .frame(minHeight: PIMetrics.minHitTarget)
            .piGlassInputSurface(isInteractive: isEnabled, inset: true)
    }
}

extension View {
    /// 给没有包在 `PIFormField` 里的输入框套同一套外观。
    func piFieldChrome() -> some View { modifier(PIFieldChrome()) }

    func piLiteralInput() -> some View {
        textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }
}
