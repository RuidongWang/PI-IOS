import SwiftUI

/// 列表行：可选图标 + 标题 + 状态数据 + 右侧值与 chevron。
///
/// quiet-v2 取舍：图标不再装色块，直接以单色 20pt 排在文字前；行高 48pt、零投影。
/// `subtitle` 只放**不重复的状态数据**（地址、计数、版本、错误原因），不复述标题。
struct PIListRow<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var value: String? = nil
    var icon: String? = nil
    var iconTint: Color = PIColor.text2
    var isEnabled: Bool = true
    /// 只读展示行：本来就没有操作，不该被渲染成「禁用」。
    ///
    /// `isEnabled: false` 表示「本来能操作、现在不行」（保存中、离线），
    /// 文字置灰是对的；只读行只是没有动作，标题仍应是正常文本色。
    var isReadOnly: Bool = false
    var showsChevron: Bool = false
    var showsDivider: Bool = true
    var action: (() -> Void)? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        VStack(spacing: 0) {
            if let action, isEnabled {
                Button(action: action) { content }
                    .buttonStyle(PIPressableButtonStyle())
                    .accessibilityElement(children: .combine)
            } else {
                content
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isStaticText)
            }
            if showsDivider {
                PIRowDivider(leadingInset: icon != nil ? 52 : PISpacing.s16)
            }
        }
    }

    private var content: some View {
        HStack(alignment: .center, spacing: PISpacing.s12) {
            if let icon {
                PIRowIcon(
                    systemName: icon,
                    tint: iconTint,
                    isDimmed: !isEnabled
                )
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(PIFont.listTitle)
                    .foregroundStyle(isEnabled || isReadOnly ? PIColor.text : PIColor.text2)
                    .multilineTextAlignment(.leading)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(PIFont.caption)
                        .foregroundStyle(PIColor.text2)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
            }
            Spacer(minLength: PISpacing.s8)
            if let value {
                Text(value)
                    .font(PIFont.caption)
                    .monospacedDigit()
                    .foregroundStyle(PIColor.text2)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            trailing()
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(isEnabled || isReadOnly ? PIColor.text3.opacity(0.85) : PIColor.text2)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, PISpacing.s16)
        .padding(.vertical, PISpacing.s12)
        .frame(minHeight: PIMetrics.listRowMinHeight)
        .contentShape(Rectangle())
    }
}

/// 行首图标：单色，不装色块。
///
/// quiet-v2 §0.2 的分层手段只有**留白、字重、发丝线**——渐变、投影、刻度、色块都排除。
/// 所以图标底色不是可选项：能给底色的只有 `surface3`，而它只用于**禁用图标底**
/// 与内嵌控件。可交互的入口靠 **accent 单色**表达，不靠色块。
struct PIRowIcon: View {
    let systemName: String
    var tint: Color = PIColor.text2
    var isDimmed: Bool = false

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 18, weight: .regular))
            .foregroundStyle(isDimmed ? PIColor.text2 : tint)
            .frame(width: 24)
            .accessibilityHidden(true)
    }
}

extension PIListRow where Trailing == EmptyView {
    init(
        title: String,
        subtitle: String? = nil,
        value: String? = nil,
        icon: String? = nil,
        iconTint: Color = PIColor.text2,
        isEnabled: Bool = true,
        isReadOnly: Bool = false,
        showsChevron: Bool = false,
        showsDivider: Bool = true,
        action: (() -> Void)? = nil
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            value: value,
            icon: icon,
            iconTint: iconTint,
            isEnabled: isEnabled,
            isReadOnly: isReadOnly,
            showsChevron: showsChevron,
            showsDivider: showsDivider,
            action: action,
            trailing: { EmptyView() }
        )
    }
}

/// 危险操作行：文字用 danger，点击后走二次确认。
/// 禁用时给出原因，不做「可点击但无作用」的按钮。
struct PIDangerRow: View {
    let title: String
    var isEnabled: Bool = true
    var disabledReason: String? = nil
    var showsDivider: Bool = false
    let action: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Button(role: .destructive, action: action) {
                HStack(spacing: PISpacing.s12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(PIFont.listTitle)
                            .foregroundStyle(isEnabled ? PIColor.danger : PIColor.text2)
                        if let disabledReason, !isEnabled {
                            Text(disabledReason)
                                .font(PIFont.caption)
                                .foregroundStyle(PIColor.text2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, PISpacing.s16)
                .padding(.vertical, PISpacing.s12)
                .frame(minHeight: PIMetrics.minHitTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            .accessibilityElement(children: .combine)
            if showsDivider {
                PIRowDivider()
            }
        }
    }
}

struct PIContentList<Item, Rows: View>: View {
    let state: ContentState<[Item]>
    let emptyTitle: String
    let identifier: String
    let isOnline: Bool
    let reload: () async -> Void
    let rows: ([Item]) -> Rows

    var body: some View {
        switch state {
        case .idle, .loading:
            if let cached = state.value, !cached.isEmpty {
                rows(cached)
            } else {
                PIListRow(title: "正在读取…", isEnabled: false, showsDivider: false)
            }
        case .loaded(let items):
            if items.isEmpty {
                PIListRow(title: emptyTitle, isEnabled: false, showsDivider: false)
            } else {
                rows(items)
            }
        case .failed(let reason, let cached):
            if let cached, !cached.isEmpty {
                rows(cached)
                staleNotice(reason)
            } else {
                failureRow(reason)
            }
        }
    }

    private func staleNotice(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: PISpacing.s4) {
            HStack(spacing: PISpacing.s8) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 13))
                    .foregroundStyle(PIColor.warning)
                    .accessibilityHidden(true)
                Text("上次读取的数据")
                    .font(PIFont.captionStrong)
                    .foregroundStyle(PIColor.text)
            }
            if !reason.isEmpty {
                Text(reason)
                    .font(PIFont.caption)
                    .foregroundStyle(PIColor.text2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PISpacing.s16)
        .padding(.vertical, PISpacing.s12)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("\(identifier).listState")
    }

    private func failureRow(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            PIInlineMessage(kind: .danger, text: reason)
                .accessibilityIdentifier("\(identifier).listState")
            Button {
                Task { await reload() }
            } label: {
                Text("重新读取")
                    .font(PIFont.captionStrong)
                    .foregroundStyle(PIColor.accent)
                    .frame(minHeight: PIMetrics.minHitTarget)
            }
            .buttonStyle(.plain)
            .disabled(!isOnline)
            .accessibilityIdentifier("\(identifier).listRetry")
        }
        .padding(.horizontal, PISpacing.s16)
        .padding(.vertical, PISpacing.s12)
    }
}

/// 成功提示（toast）：表面色卡片 + 轻投影，仅成功提示。
struct PIToast: Identifiable, Equatable {
    let id = UUID()
    let text: String
}

struct PIToastView: View {
    let toast: PIToast

    var body: some View {
        HStack(spacing: PISpacing.s8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(PIColor.success)
                .accessibilityHidden(true)
            Text(toast.text)
                .font(PIFont.captionStrong)
                .foregroundStyle(PIColor.text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, PISpacing.s16)
        .padding(.vertical, 10)
        // Toast 是浮层胶囊：iOS 26+ 走液态玻璃胶囊 + 轻浮层投影。
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
        .piGlassCapsule(
            fallback: AnyShapeStyle(PIColor.surface),
            hairline: PIColor.separator
        )
        .shadow(color: PIColor.floatingShadow, radius: 16, y: 6)
        .padding(.horizontal, PIMetrics.pageMargin)
    }
}
