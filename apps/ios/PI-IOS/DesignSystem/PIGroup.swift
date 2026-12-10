import SwiftUI

/// 分组容器：iOS Inset Grouped。纯 `surface` 底 + 发丝描边 + 12pt 圆角，零投影。
/// 行之间用 `PIRowDivider` 分隔，最后一行不画分隔线。
struct PIGroup<Content: View>: View {
    let header: String?
    @ViewBuilder let content: () -> Content

    // quiet-v2：没有 footer 参数，是故意的。解释性文字一旦能加，就一定会有。
    init(_ header: String? = nil, @ViewBuilder content: @escaping () -> Content) {
        self.header = header
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            if let header {
                PISectionHeader(text: header)
            }
            // 分组是「一叠行」，不是一张卡：行与行靠 `PIRowDivider` 分隔，
            // 不靠玻璃的厚度。但**表面材质**跟卡片一致——整块走标准液态玻璃，
            // 页面底色的层次会从行后面透上来，卡片不再是压着底色的白板。
            //
            // quiet-v2：卡片边界是**发丝线**，不是硬框。
            // `separatorStrong` 会渲染成 3px 蓝灰硬边（像输入框），破坏「静」的基调；
            // 分组靠**留白**（分组之间的间距）区分，不靠加粗描边。
            VStack(spacing: 0) {
                content()
            }
            // 无障碍容器**必须排在玻璃里面**。
            //
            // 实测（iOS 27 模拟器，项目页归档→恢复后）：玻璃容器会把**第一个
            // 子行**的无障碍帧改成整组的高度（129pt），行与行重叠成一片。
            // XCUITest 按帧中心点击，于是「P1」的行被点成了「P2」——测试失败
            // 的真正原因不是元素消失，是**帧错位**。
            //
            // 把 `.contain` 放在玻璃**内侧**（先于 `piGlassSurface`），
            // 帧污染落到内层容器上，行自己的帧保持正确。
            // 放在玻璃外侧（`piGlassSurface(...).accessibilityElement(children: .contain)`）
            // 一样会泄漏。
            //
            // `.contain` 同时修好「玻璃容器把子行合并成一个无障碍元素」的问题：
            // 组里只剩第一行可被读屏/XCUITest 找到（实测会话列表只暴露「Beta One」，
            // 「Alpha Two」整条从无障碍树里消失）。
            .accessibilityElement(children: .contain)
            .piGlassSurface(
                cornerRadius: PIRadius.group,
                hairline: PIColor.separator
            )
        }
    }
}

/// 分组标题：13pt 半粗、次要文本色，不加刻度、不加字距。
struct PISectionHeader: View {
    let text: String

    var body: some View {
        Text(text)
            .font(PIFont.section)
            .foregroundStyle(PIColor.text2)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, PISpacing.s4)
    }
}

/// 组内分隔线，颜色取 `separator`，左侧留出内容缩进。
struct PIRowDivider: View {
    var leadingInset: CGFloat = PISpacing.s16

    var body: some View {
        Rectangle()
            .fill(PIColor.separator)
            .frame(height: PIMetrics.hairline)
            .padding(.leading, leadingInset)
    }
}

/// 卡片表面档位。默认 `.raised`（和分组同层，走玻璃）；
/// 「身份摘要」这类需要和下方清单区分的顶部卡片用 `.inset`（数据槽，实底）。
enum PICardSurface {
    case raised
    case inset
}

/// 详情卡：与分组同一套外观，只是内容自绘。
struct PICard<Content: View>: View {
    typealias Surface = PICardSurface

    var surface: Surface = .raised
    @ViewBuilder let content: () -> Content

    init(
        surface: Surface = .raised,
        contentPadding: CGFloat = PIMetrics.cardPadding,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.surface = surface
        self.contentPadding = contentPadding
        self.content = content
    }

    /// 卡片内边距。
    ///
    /// 默认 16（`PIMetrics.cardPadding`）。长列表里同一张卡重复上百次时用
    /// 紧凑档（`PISpacing.s12`）：每张卡省下 8pt 上下留白，整屏高度差出几千点，
    /// SwiftUI 惰性容器的滚动估算误差也随之收窄。
    var contentPadding: CGFloat = PIMetrics.cardPadding

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s8) {
            content()
        }
        .padding(contentPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CardSurfaceModifier(surface: surface))
    }
}

/// 卡片表面修饰。
///
/// `.inset` 是**数据槽**（等宽数字、路径、指纹），保持 `surface2` 实底——
/// 实底让机器数据更清楚，玻璃会把它糊掉。
/// `.raised` 走液态玻璃。
private struct CardSurfaceModifier: ViewModifier {
    let surface: PICardSurface

    func body(content: Content) -> some View {
        switch surface {
        case .raised:
            // 同 PIGroup：无障碍容器排在玻璃**内侧**，
            // 否则玻璃容器会把第一个子元素的无障碍帧改成整张卡的尺寸。
            content
                .accessibilityElement(children: .contain)
                .piGlassSurface(
                    cornerRadius: PIRadius.card,
                    // 同 PIGroup：发丝线，不加粗。
                    hairline: PIColor.separator
                )
        case .inset:
            content
                .background(
                    PIColor.surface2,
                    in: RoundedRectangle(cornerRadius: PIRadius.card, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: PIRadius.card, style: .continuous)
                        .strokeBorder(PIColor.separator, lineWidth: PIMetrics.hairline)
                )
        }
    }
}

/// 卡片上的小标题：13pt 次要文本色，等宽/大写/字距全部取消。
struct PICardLabel: View {
    let text: String

    var body: some View {
        Text(text)
            .font(PIFont.caption)
            .foregroundStyle(PIColor.text2)
    }
}
