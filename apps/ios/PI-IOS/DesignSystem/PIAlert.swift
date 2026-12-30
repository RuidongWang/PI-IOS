import SwiftUI

/// 就地说明，状态由图标和浅底色共同表达。
struct PIInlineMessage: View {
    let kind: PIStatusKind
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: PISpacing.s8) {
            Image(systemName: kind.icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(kind.tint)
                .accessibilityHidden(true)
            Text(text).piCaption()
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, PISpacing.s12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(kind.softTint, in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous))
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
