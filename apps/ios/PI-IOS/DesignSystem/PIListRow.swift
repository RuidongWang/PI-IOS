import SwiftUI

/// 一个入口对应一行。副标题放地址、计数等补充数据，右侧显示当前值或操作。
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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(spacing: 0) {
            if let action {
                Button(action: action) { content }
                    .buttonStyle(PIPressableButtonStyle())
                    .disabled(!isEnabled)
                    .accessibilityElement(children: .combine)
            } else if Trailing.self == EmptyView.self {
                content.accessibilityElement(children: .combine).accessibilityAddTraits(.isStaticText)
            } else {
                // 行尾的编辑、删除等独立按钮需保留各自的操作和标识。
                content.accessibilityElement(children: .contain)
            }
            if showsDivider {
                PIRowDivider(leadingInset: icon != nil ? 52 : PISpacing.s16)
            }
        }
    }

    private var titleText: some View {
        Text(title)
            .font(PIFont.listTitle)
            .foregroundStyle(isEnabled || isReadOnly ? PIColor.text : PIColor.text2)
            .multilineTextAlignment(.leading)
    }

    private func valueText(_ text: String) -> some View {
        Text(text)
            .font(PIFont.caption)
            .monospacedDigit()
            .foregroundStyle(PIColor.text2)
            .multilineTextAlignment(.leading)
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
                if let value {
                    if dynamicTypeSize.isAccessibilitySize {
                        titleText.fixedSize(horizontal: false, vertical: true)
                        valueText(value).fixedSize(horizontal: false, vertical: true)
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: PISpacing.s12) {
                                titleText
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                Spacer(minLength: PISpacing.s8)
                                valueText(value)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                titleText.fixedSize(horizontal: false, vertical: true)
                                valueText(value).fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } else {
                    titleText.fixedSize(horizontal: false, vertical: true)
                }
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).piCaption()
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            trailing()
            if showsChevron {
                PIRowChevron()
            }
        }
        .piRowInsets()
        .frame(minHeight: PIMetrics.listRowMinHeight)
        .contentShape(Rectangle())
    }
}

struct PIRowChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.caption.weight(.semibold))
            .foregroundStyle(PIColor.text3)
            .accessibilityHidden(true)
    }
}

struct PIRowIcon: View {
    let systemName: String
    var tint: Color = PIColor.text2
    var isDimmed: Bool = false

    var body: some View {
        Image(systemName: systemName)
            .font(.body)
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
                            Text(disabledReason).piCaption()
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .piRowInsets()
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
                HStack(spacing: PISpacing.s8) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text("正在读取…").piCaption()
                }
                .frame(maxWidth: .infinity, minHeight: PIMetrics.listRowMinHeight)
            }
        case .loaded(let items):
            if items.isEmpty {
                Text(emptyTitle).piCaption()
                    .multilineTextAlignment(.center)
                    .piRowInsets()
                    .frame(maxWidth: .infinity, minHeight: PIMetrics.listRowMinHeight)
            } else {
                rows(items)
            }
        case .failed(let reason, let cached):
            if let cached, !cached.isEmpty {
                rows(cached)
                PIRowDivider()
            }
            let stale = cached?.isEmpty == false
            PIStatusBanner(
                kind: isOnline ? (stale ? .warning : .danger) : .info,
                text: stale ? "上次读取的数据" : reason,
                detail: stale ? reason : nil,
                actionTitle: isOnline ? "重新读取" : nil,
                action: { Task { await reload() } },
                actionIdentifier: "\(identifier).listRetry",
                textIdentifier: "\(identifier).listState"
            )
            .padding(PISpacing.s8)
        }
    }
}

/// 短提示既可能是成功回执，也可能是失败原因，统一用中性样式。
struct PIToast: Identifiable, Equatable {
    let id = UUID()
    let text: String
}

struct PIToastView: View {
    let toast: PIToast

    var body: some View {
        Text(toast.text).piCaptionStrong(PIColor.text)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .piRowInsets(vertical: 10)
            .piGlassCapsule()
            .padding(.horizontal, PIMetrics.pageMargin)
    }
}
