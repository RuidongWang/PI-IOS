import SwiftUI

/// 页内提示：贴在它所描述的内容旁边（表单下方、列表区内、提交动作旁）。
///
/// quiet-v2 的硬规则是「状态色只给图标/圆点，正文用文本色」：
/// 13pt 的整段 warning 绿/橙/红落在浅色底上虽然对比度够，但会让**整片区域**
/// 都在喊「有问题」，稀释了真正需要用户动手的那一处。
/// 这里让图标承担状态语义，正文回到 `text`，颜色只留一个提示。
///
/// 弱底色（`warningSoft` / `dangerSoft` / `successSoft`）让提示与正文有层次，
/// 又不像整块染色那样抢注意力。
struct PIInlineMessage: View {
    let kind: PIStatusKind
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: PISpacing.s8) {
            Image(systemName: kind.icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(kind.tint)
                .accessibilityHidden(true)
            Text(text)
                .font(PIFont.caption)
                .foregroundStyle(PIColor.text2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, PISpacing.s12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(kind.softTint, in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous)
                .strokeBorder(kind.tint.opacity(0.18), lineWidth: PIMetrics.hairline)
        )
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// An actionable operation outcome. Unlike persistent connection or field
    /// guidance, failures and completed operations must not be stranded above
    /// a long form where the user cannot see them.
    func piMessageAlert(title: String, message: Binding<String?>) -> some View {
        alert(
            title,
            isPresented: Binding(
                get: { message.wrappedValue != nil },
                set: { presented in
                    guard !presented, message.wrappedValue != nil else { return }
                    // SwiftUI performs the dismissal inside a view update. Clearing
                    // @Published/@State through this binding must happen afterwards.
                    DispatchQueue.main.async {
                        if message.wrappedValue != nil { message.wrappedValue = nil }
                    }
                }
            )
        ) {
            Button("知道了") {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
