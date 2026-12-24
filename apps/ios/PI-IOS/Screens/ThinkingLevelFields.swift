import SwiftUI
import PIiOSCore

/// 导入和编辑使用相同的档位顺序。默认档位只能从已勾选的值中选择。
struct ThinkingLevelFields: View {
    @Binding var levels: [String]
    @Binding var defaultLevel: String
    let identifierPrefix: String

    var body: some View {
        let options = ProviderVendorSchema.thinkingLevels
        let selected = options.filter(levels.contains)
        let defaults = levels.filter { !$0.isEmpty }

        menu("思考档位", value: selected.joined(separator: ", "), placeholder: "未选择", lineLimit: 2) {
            ForEach(options, id: \.self) { level in
                option(level, checked: levels.contains(level)) {
                    if let index = levels.firstIndex(of: level) {
                        levels.remove(at: index)
                    } else {
                        levels = options.filter { $0 == level || levels.contains($0) }
                    }
                }
            }
            if !levels.isEmpty {
                Divider()
                Button("清空", role: .destructive) { levels = [] }
            }
        }
        .accessibilityIdentifier("\(identifierPrefix).thinkingLevels")

        menu("默认思考档位", value: defaultLevel, placeholder: "不指定") {
            option("不指定", checked: defaultLevel.isEmpty) { defaultLevel = "" }
            ForEach(defaults, id: \.self) { level in
                option(level, checked: defaultLevel == level) { defaultLevel = level }
            }
        }
        .disabled(defaults.isEmpty)
        .accessibilityIdentifier("\(identifierPrefix).defaultThinkingLevel")
    }

    private func option(_ title: String, checked: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if checked {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private func menu<Content: View>(
        _ title: String, value: String, placeholder: String, lineLimit: Int? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let text = value.isEmpty ? placeholder : value
        let border = RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous)
        return Menu(content: content) {
            Text(title)
                .font(PIFont.caption)
                .foregroundStyle(PIColor.text2)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: PISpacing.s8) {
                Text(text)
                    .font(PIFont.body)
                    .foregroundStyle(value.isEmpty ? PIColor.text3 : PIColor.text)
                    .lineLimit(lineLimit)
                Spacer(minLength: PISpacing.s4)
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(PIColor.text3)
            }
            .padding(.horizontal, PISpacing.s12)
            .frame(minHeight: PIMetrics.minHitTarget)
            .background(PIColor.surface2, in: border)
            .overlay(border.strokeBorder(PIColor.separator.opacity(0.65), lineWidth: PIMetrics.hairline))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title)：\(text)")
    }
}
