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
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(kind.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: PISpacing.s4) {
                // 正文用文本色：状态色只留给图标和圆点。
                // 13pt 的 green/orange 落在浅色底上对比度不足，读不清等于没写。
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
                if let actionTitle, let action {
                    Button(action: action) {
                        Text(actionTitle)
                            .font(PIFont.captionStrong)
                            .foregroundStyle(PIColor.accent)
                            .frame(minHeight: PIMetrics.minHitTarget, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            // 只合并文本列。整条横幅 `.combine` 会把里面的按钮并进同一条无障碍元素，
            // 读屏就无法按「按钮」聚焦到它——自动化点得到，不代表用户找得到。
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
        }
        .padding(PISpacing.s12)
        .frame(maxWidth: .infinity, alignment: .leading)
        // 状态横幅的底跟着**状态**走：这张横幅整体就是一个状态提示，
        // 用弱底色（`warningSoft` / `dangerSoft` / `successSoft`）比中性 surface
        // 更能让「这里有问题」一眼被认出来——弱底不是装饰，是状态的一部分。
        // iOS 26+ 走**染色玻璃**：染的是状态自己的 soft token，
        // 状态仍然只由这一处颜色 + 图标表达，不新增语义。
        .piGlassSurface(
            cornerRadius: PIRadius.group,
            // 状态面用 `.regular`：横幅底要压得住字。
            // `.clear` 不铺乳白，弱底色透过来后正文对比度会掉到门槛以下。
            style: .regular,
            tint: kind.softTint,
            fallback: AnyShapeStyle(kind.softTint),
            hairline: kind.tint.opacity(0.30)
        )
        .accessibilityElement(children: .contain)
    }
}

/// 空态：一句话 + 一个动作。不再有解释段。
struct PIEmptyState: View {
    let title: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var actionIdentifier: String? = nil
    var icon: String = "tray"

    init(
        title: String,
        actionTitle: String? = nil,
        action: (() -> Void)? = nil,
        actionIdentifier: String? = nil,
        icon: String = "tray"
    ) {
        self.title = title
        self.actionTitle = actionTitle
        self.action = action
        self.actionIdentifier = actionIdentifier
        self.icon = icon
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s16) {
            HStack(spacing: PISpacing.s12) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(PIColor.text3)
                    .accessibilityHidden(true)
                Text(title)
                    .font(PIFont.listTitle)
                    .foregroundStyle(PIColor.text)
            }
            if let actionTitle, let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(PIFont.button)
                        .foregroundStyle(PIColor.onAccent)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: PIMetrics.minHitTarget)
                        .background(PIColor.accent, in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous))
                }
                .buttonStyle(PIPressableButtonStyle())
                .modifier(OptionalAccessibilityIdentifier(identifier: actionIdentifier))
            }
        }
        .padding(PIMetrics.cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            PIColor.surface,
            in: RoundedRectangle(cornerRadius: PIRadius.card, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: PIRadius.card, style: .continuous)
                .strokeBorder(PIColor.separator, lineWidth: PIMetrics.hairline)
        )
    }
}
