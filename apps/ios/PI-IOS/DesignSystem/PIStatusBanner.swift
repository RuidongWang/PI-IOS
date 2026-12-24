import SwiftUI

/// 常驻状态条：用 `.safeAreaInset(edge: .top)` 或页面内容顶部放置，不随滚动隐藏。
///
/// quiet-v2：底色回到中性表面，只有图标和标题行带状态色——状态要的是「一眼看到」，
/// 不是给整块区域刷色。
enum PIStatusKind {
    case info
    case warning
    case danger
    case success

    var tint: Color {
        switch self {
        case .info: return PIColor.text2
        case .warning: return PIColor.warning
        case .danger: return PIColor.danger
        case .success: return PIColor.success
        }
    }

    var icon: String {
        switch self {
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .danger: return "exclamationmark.octagon.fill"
        case .success: return "checkmark.circle.fill"
        }
    }

    /// 弱底色：只用于页内提示（`PIInlineMessage`），让提示有层次而不抢注意力。
    ///
    /// 这三个 token 在 quiet-v2 §2 已定义，之前没有任何调用点——
    /// 状态提示要么整段染色，要么完全无底色，两头都差点。
    var softTint: Color {
        switch self {
        case .info: return PIColor.surface2
        case .warning: return PIColor.warningSoft
        case .danger: return PIColor.dangerSoft
        case .success: return PIColor.successSoft
        }
    }
}

struct PIStatusBanner: View {
    let kind: PIStatusKind
    let text: String
    var detail: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: PISpacing.s12) {
            Image(systemName: kind.icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(kind.tint)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PISpacing.s4) {
                VStack(alignment: .leading, spacing: PISpacing.s4) {
                    Text(text)
                        .font(PIFont.captionStrong)
                        .foregroundStyle(PIColor.text)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail {
                        Text(detail)
                            .font(PIFont.caption)
                            .foregroundStyle(PIColor.text2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                // 只合并文本列，保持操作按钮独立可聚焦。
                .accessibilityElement(children: .combine)
                if let actionTitle, let action {
                    Button(action: action) {
                        HStack(spacing: PISpacing.s4) {
                            Text(actionTitle)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                                .accessibilityHidden(true)
                        }
                        .font(PIFont.captionStrong)
                        .foregroundStyle(PIColor.accent)
                        .padding(.horizontal, PISpacing.s12)
                        .padding(.vertical, 7)
                        .background(PIColor.surface.opacity(0.75), in: Capsule())
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PIPressableButtonStyle())
                    .padding(.top, PISpacing.s4)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, PISpacing.s16)
        .padding(.vertical, PISpacing.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        // 无障碍容器放在玻璃内侧，避免 iOS 26/27 玻璃容器帧污染。
        .accessibilityElement(children: .contain)
        .piGlassSurface(
            cornerRadius: PIRadius.card,
            style: .regular,
            tint: kind.softTint,
            fallback: AnyShapeStyle(kind.softTint),
            hairline: kind.tint.opacity(0.24)
        )
    }
}

/// 空态：居中的克制玻璃卡片——图标徽章 + 一句话 + 一个主动作。
struct PIEmptyState: View {
    let title: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var actionIdentifier: String? = nil
    var icon: String = "tray"

    var body: some View {
        VStack(spacing: PISpacing.s16) {
            Image(systemName: icon)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(PIColor.text2)
                .frame(width: 48, height: 48)
                .background(PIColor.surface2, in: Circle())
                .accessibilityHidden(true)
            Text(title)
                .font(PIFont.listTitle)
                .foregroundStyle(PIColor.text)
                .multilineTextAlignment(.center)
            if let actionTitle, let action {
                PIPrimaryButton(
                    title: actionTitle,
                    identifier: actionIdentifier,
                    action: action
                )
                .padding(.top, PISpacing.s4)
            }
        }
        .padding(.horizontal, PISpacing.s24)
        .padding(.vertical, PISpacing.s24)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .piGlassSurface(
            cornerRadius: PIRadius.card,
            fallback: AnyShapeStyle(PIColor.surface),
            hairline: PIColor.separator
        )
    }
}
