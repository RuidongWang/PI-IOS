import SwiftUI

/// 全 App 统一滚动页面容器：统一边距、极简垂直节奏、统一滑动与点空白收键盘。
struct PIPage<Content: View>: View {
    var spacing: CGFloat = PISpacing.s16
    var topPadding: CGFloat = PISpacing.s12
    var dismissesKeyboard: ScrollDismissesKeyboardMode = .interactively
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) {
                content()
            }
            .padding(.horizontal, PIMetrics.pageMargin)
            .padding(.top, topPadding)
            .padding(.bottom, PISpacing.s32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollDismissesKeyboard(dismissesKeyboard)
        .piDismissKeyboardOnTap()
        .piPageBackground()
    }
}

extension View {
    /// 列表和详情使用同一背景。使用物理像素级发丝线，保留子控件的触摸区域。
    func piContentSurface(cornerRadius: CGFloat = PIRadius.card) -> some View {
        modifier(PIContentSurfaceModifier(cornerRadius: cornerRadius))
    }
}

private struct PIContentSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let lineWidth = 1 / max(displayScale, 1)
        return content
            .background(PIColor.surface, in: shape)
            .overlay(shape.strokeBorder(PIColor.separator, lineWidth: lineWidth).allowsHitTesting(false))
    }
}

struct PIGroup<Content: View>: View {
    let header: String?
    @ViewBuilder let content: () -> Content

    init(_ header: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.header = header
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            if let header {
                PISectionHeader(text: header)
            }
            VStack(spacing: 0) { content() }
                .accessibilityElement(children: .contain)
                .piContentSurface(cornerRadius: PIRadius.group)
        }
    }
}

/// 分组标题：13pt 半粗、次要文本色，与 18pt 卡片曲线自然齐平。
struct PISectionHeader: View {
    let text: String

    var body: some View {
        Text(text)
            .font(PIFont.section)
            .foregroundStyle(PIColor.text2)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, PISpacing.s8)
    }
}

/// 分隔线与行内文字对齐，避开分组圆角。
struct PIRowDivider: View {
    let leadingInset: CGFloat
    let trailingInset: CGFloat
    @Environment(\.displayScale) private var displayScale

    init(leadingInset: CGFloat = PISpacing.s16, trailingInset: CGFloat? = nil) {
        self.leadingInset = leadingInset
        self.trailingInset = trailingInset ?? (leadingInset == 0 ? 0 : PISpacing.s16)
    }

    var body: some View {
        Rectangle()
            .fill(PIColor.separator.opacity(0.85))
            .frame(height: 1 / max(displayScale, 1))
            .padding(.leading, leadingInset)
            .padding(.trailing, trailingInset)
    }
}

/// 普通内容与列表同层，路径、指纹等机器数据可使用内嵌底色。
enum PICardSurface {
    case raised
    case inset
}

/// 详情卡：与分组同一套外观，只是内容自绘。
struct PICard<Content: View>: View {
    typealias Surface = PICardSurface

    var surface: Surface = .raised
    /// 长列表可用紧凑档（`PISpacing.s12`）缩小惰性容器的滚动估算误差。
    var contentPadding: CGFloat = PIMetrics.cardPadding
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            content()
        }
        .padding(contentPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CardSurfaceModifier(surface: surface))
    }
}

private struct CardSurfaceModifier: ViewModifier {
    let surface: PICardSurface

    func body(content: Content) -> some View {
        switch surface {
        case .raised:
            content.accessibilityElement(children: .contain).piContentSurface()
        case .inset:
            content.background(PIColor.surface2, in: RoundedRectangle(cornerRadius: PIRadius.control, style: .continuous))
        }
    }
}

/// 卡片上的小标题：13pt 次要文本色，等宽/大写/字距全部取消。
struct PICardLabel: View {
    let text: String

    var body: some View {
        Text(text).piCaption()
    }
}
