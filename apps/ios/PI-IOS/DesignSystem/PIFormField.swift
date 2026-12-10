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

    init(
        label: String,
        error: String? = nil,
        isPill: Bool = true,
        @ViewBuilder field: @escaping () -> Field
    ) {
        self.label = label
        self.error = error
        self.isPill = isPill
        self.field = field
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            Text(label)
                .font(PIFont.caption)
                .foregroundStyle(PIColor.text2)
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
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(PIColor.danger)
                        .accessibilityHidden(true)
                    Text(error)
                        .font(PIFont.caption)
                        .foregroundStyle(PIColor.text2)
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
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            content()
                .padding(.horizontal, PISpacing.s16)
                .padding(.vertical, PISpacing.s12)
            if showsDivider {
                PIRowDivider()
            }
        }
    }
}

/// 裸输入框的统一外观：次级表面 + 44pt 热区；禁用时保留细描边。
struct PIFieldChrome: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content
            .font(PIFont.body)
            .foregroundStyle(isEnabled ? PIColor.text : PIColor.text2)
            .padding(.horizontal, PISpacing.s12)
            .padding(.vertical, PISpacing.s8)
            .frame(minHeight: PIMetrics.minHitTarget)
            .background(
                PIColor.surface2,
                in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous)
            )
            // 启用时只靠输入表面分层，避免分组卡片里再出现一张描边卡片；
            // 禁用时保留可辨边界，且不对整个控件统一降透明度。
            .overlay {
                if !isEnabled {
                    RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous)
                        .strokeBorder(PIColor.separator, lineWidth: PIMetrics.hairline)
                }
            }
    }
}

extension View {
    /// 给没有包在 `PIFormField` 里的输入框套同一套外观。
    func piFieldChrome() -> some View { modifier(PIFieldChrome()) }
}
