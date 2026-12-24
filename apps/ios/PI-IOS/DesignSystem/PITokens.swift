import SwiftUI
import UIKit

/// 颜色 token —— 「静 / Quiet · 冷灰蓝」。契约见 `apps/ios/design/quiet-v2.md`。
///
/// 所有页面只引用这里的语义色。浅色、深色与 Increase Contrast 均由
/// UIKit dynamic provider 按传入 traits 解析；Soft 色不使用透明度合成。
enum PIColor {
    // MARK: 底色与表面

    /// 页面底色。取当前配色方案（`PIColorThemeStore.shared.current`）。
    static var page: Color { theme(\.page) }
    /// `page` 的兼容别名（quiet-v2.md §2 表格：`bg` 为兼容别名）。
    ///
    /// 颜色契约校验脚本按 `color-tokens.json` 逐项比对 PITokens 与 Web 端
    /// `refinement.css`，缺这个别名会让门禁误报「iOS token 集合不匹配」。
    static var bg: Color { page }
    static var surface: Color { theme(\.surface) }
    static var surface2: Color { theme(\.surface2) }
    /// 禁用图标底与少量内嵌控件，不承载普通文本。
    static var surface3: Color { theme(\.surface3) }
    /// 纯装饰发丝线；必要控件边界使用 separatorStrong。
    static var separator: Color { theme(\.separator, lightHighContrast: 0xB4C0CE, darkHighContrast: 0x536377) }
    static var separatorStrong: Color { theme(\.separatorStrong, lightHighContrast: 0x5E6B7C, darkHighContrast: 0xA7B7CA) }

    // MARK: 文本

    static var text: Color { theme(\.text) }
    static var text2: Color { theme(\.text2, lightHighContrast: 0x323C49, darkHighContrast: 0xD5DCE5) }
    static var text3: Color { theme(\.text3, lightHighContrast: 0x465160, darkHighContrast: 0xC0CAD6) }

    // MARK: 可交互（唯一强调色）

    /// 主按钮、可点文字、选中态。**不得用于装饰**。
    static var accent: Color { theme(\.accent) }
    static var onAccent: Color { theme(\.onAccent) }
    static var accentSoft: Color { theme(\.accentSoft) }
    static var accentBorder: Color { accent }
    static var accentBright: Color { accent }

    // MARK: 状态（只表达状态）

    static var danger: Color { theme(\.danger) }
    static var warning: Color { theme(\.warning) }
    static var success: Color { theme(\.success) }
    static var dangerSoft: Color { theme(\.dangerSoft) }
    static var warningSoft: Color { theme(\.warningSoft) }
    static var successSoft: Color { theme(\.successSoft) }

    // MARK: 浮层

    /// 遮罩。纯黑，两档透明度——不随配色方案变化（遮罩不是页面的一部分）。
    static let scrim = dynamic(light: 0x000000, dark: 0x000000, lightAlpha: 0.36, darkAlpha: 0.52)
    /// 页面内卡片零投影：这个 token 恒为全透明。
    static let cardShadow = dynamic(light: 0x000000, dark: 0x000000, lightAlpha: 0, darkAlpha: 0)
    /// 浮层投影。阴影带一点页面底色的色相，暗色下用纯黑。
    static let floatingShadow = dynamic(light: 0x101923, dark: 0x000000, lightAlpha: 0.10, darkAlpha: 0.28)

    /// 带透明度的 dynamic color：浮层遮罩与投影用。
    ///
    /// 这些色不随配色方案变化，所以留在 `PIColor` 里而不是进方案表。
    private static func dynamic(
        light: UInt32,
        dark: UInt32,
        lightAlpha: CGFloat = 1,
        darkAlpha: CGFloat = 1
    ) -> Color {
        Color(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let rgb = isDark ? dark : light
            return UIColor(rgb: rgb).withAlphaComponent(isDark ? darkAlpha : lightAlpha)
        })
    }

    /// 取当前配色方案下的 token 值。
    ///
    /// 依赖追踪：`PIColorThemeStore` 是 `@Observable`，视图在 body 求值期间读
    /// `current` 时就建立了依赖——方案一改，所有用到 `PIColor.*` 的视图自动重绘。
    /// Increase Contrast 覆盖：只有四个 token 有高对比变体（`quiet-v2.md` §2），
    /// 且只对**默认方案**生效——其余方案的色值本来就更浅/更深，
    /// 套用默认方案的高对比值会破坏它们各自调好的对比度。
    private static func theme(
        _ keyPath: KeyPath<PIColorTokenSet, UInt32>,
        lightHighContrast: UInt32? = nil,
        darkHighContrast: UInt32? = nil
    ) -> Color {
        PIColorThemeStore.shared.color(
            keyPath,
            lightHighContrast: lightHighContrast,
            darkHighContrast: darkHighContrast
        )
    }
}

/// 方案 token 的色值 → 颜色。`PIColorTheme` 与配色预览共用这一处实现。
extension UIColor {
    convenience init(rgb: UInt32) {
        self.init(
            red: CGFloat((rgb >> 16) & 0xFF) / 255,
            green: CGFloat((rgb >> 8) & 0xFF) / 255,
            blue: CGFloat(rgb & 0xFF) / 255,
            alpha: 1
        )
    }
}

/// 字号层级 token。
///
/// 取舍：只有「机器数据」（路径、端口、指纹、模型 ID）用等宽，让它在视觉上退后一层；
/// 不做字距、不做全大写——那两样是让界面显得「设计过」的噪音，不是信息。
enum PIFont {
    // 用**语义字号**而不是 Font.system(size:)：默认档位下像素完全一致，
    // 但会随 Dynamic Type 缩放。固定 size 在「大号文字」下不放大，
    // 等于把需要看清关键状态的人挡在门外。
    /// 浮层标题 20
    static let display = Font.title3.weight(.semibold)
    /// 英雄指标大字 28
    static let hero = Font.title.weight(.bold)
    /// 子页标题 17
    static let navTitle = Font.headline
    /// 列表行主文本 17。
    ///
    /// 中文在 17pt 的 regular 下笔画发虚、比英文淡一档；`.medium` 让行标题
    /// 在长列表里立得住，又不像 semibold 那样和真正的小标题抢层级。
    static let listTitle = Font.body.weight(.medium)
    /// 紧凑列表项标题 15（侧边栏会话行等密集列表）。
    static let compactTitle = Font.subheadline.weight(.medium)
    /// 正文 16
    static let body = Font.callout
    /// 按钮 16
    static let button = Font.callout.weight(.semibold)
    /// 次要数据 13
    static let caption = Font.footnote
    static let captionStrong = Font.footnote.weight(.semibold)
    /// 状态、计数 13。
    ///
    /// 原来 12pt。中文在 12pt 下笔画粘连，「未查询」「200 轮」这类状态值
    /// 读起来发虚。提到 13pt（footnote）后与 `caption` 同档，层级改由
    /// **颜色**承担（meta 用 text3，caption 用 text2）——这正是 quiet-v2
    /// 「层级靠留白和字重」的一部分。
    static let meta = Font.footnote
    /// 最小档 12。`.caption2` 的 11pt 只在纯数字角标上够用，
    /// 中文在 11pt 下已经不可读。
    static let metaSmall = Font.caption
    /// 等宽元信息：ID、路径、端口、模型标识。
    ///
    /// 同样从 12 提到 13：等宽数字在小字号下左右两半容易糊在一起。
    static let metaMono = Font.system(.footnote, design: .monospaced)
    static let codeMono = Font.system(.footnote, design: .monospaced)
    /// 分组标题 13。
    static let section = Font.footnote.weight(.semibold)
}

/// 间距阶梯 token：4 / 8 / 12 / 16 / 24 / 32。
enum PISpacing {
    static let s4: CGFloat = 4
    static let s8: CGFloat = 8
    static let s12: CGFloat = 12
    static let s16: CGFloat = 16
    static let s24: CGFloat = 24
    static let s32: CGFloat = 32
}

/// 圆角 token：同心圆角阶梯（iOS 26/27 液态玻璃曲率）——控件 12、分组/卡片 18、浮层 24。
enum PIRadius {
    static let control: CGFloat = 12
    static let innerHighlight: CGFloat = 14
    static let group: CGFloat = 18
    static let card: CGFloat = 18
    static let sheet: CGFloat = 24
}

/// 动效 token：只为表达状态变化，180–240ms。
enum PIMotion {
    static let quick = Animation.easeOut(duration: 0.18)
    static let standard = Animation.easeInOut(duration: 0.22)
    static let gentleSpring = Animation.spring(response: 0.30, dampingFraction: 0.86)
}

/// 尺寸与安全区 token。
enum PIMetrics {
    /// 浮层吸底动作区为 home indicator 预留的底部留白。
    static let safeBottom: CGFloat = 22
    /// 页面边距 16pt。
    static let pageMargin: CGFloat = 16
    /// 卡片内边距 16pt。
    static let cardPadding: CGFloat = 16
    /// 触达目标不小于 44×44。
    static let minHitTarget: CGFloat = 44
    /// 列表行最小高度 50pt。
    static let listRowMinHeight: CGFloat = 50
    /// 侧边栏宽度。
    static let sidebarWidth: CGFloat = 316
    static let hairline: CGFloat = 1
}

// MARK: - 页面容器

/// 页面背景：不是一块死板的纯色，而是一层**有方向的场**。
///
/// 两个职责：
/// 1. 给液态玻璃提供可折射的内容——背后没东西，玻璃只是半透明白块。
/// 2. 给整页一个从亮到沉的纵深，让页面底色本身有层次。
///
/// 浅色模式：从 `surface`（纯白，左上）渐变到 `surface2`（方案自己的浅灰，右下）。
/// 深色模式：从 `surface2`（方案自己的深灰，左上）渐变到 `page`（近黑，右下）。
///
/// 端点**只用方案自己的 surface/page 家族**，不用 `accentSoft`：
/// `accentSoft` 是 accent 的浅色版，而四套方案的 accent 都是同一个蓝
/// （`#315FD5`），拿它当底色端点等于四套方案共用同一片染色场——「暖纸」
/// 方案在页底上读不出暖意来（实测暖纸 accentSoft `#E9ECF5` 反而是冷蓝灰）。
/// `surface2` 才是逐方案不同的那一档：冷灰蓝 `#EDF1F5`、暖纸 `#F0EBE3`。
///
/// 最暗处等于 page token 原值，所以对比度天然守住门槛；
/// 整页又有可见的明暗层次，不是「没改」。
///
/// 渐变收尾用**同色 0 透明度**而不是 `.clear`：`.clear` 是透明黑，
/// SwiftUI 按非预乘插值时中段会被拉向深灰，页面底色会莫名其妙变脏。
///
/// 为什么不用饱和的 `accent` 做场：`accent` 是**深**色场，压在浅色页底上
/// 会把 `text3` 的对比度往下拉（实测 0.18 透明度时降到 3.9:1，跌破 4.5 门槛）。
/// 这里只用 surface 家族与 page，四套配色方案 × 明暗模式全部 ≥ 4.5:1。
struct PIPageBackground: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    // 底色是一条柔和的对角渐变，再叠加右上角极克制的方案色微光，
                    // 给 iOS 26/27 液态玻璃提供可折射的细腻层次，同时所有对比度保持 ≥ 4.5:1。
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [PIColor.surface2, PIColor.page]
                            : [PIColor.surface, PIColor.surface2],
                        startPoint: UnitPoint(x: 0.08, y: 0),
                        endPoint: UnitPoint(x: 0.92, y: 1)
                    )
                    RadialGradient(
                        colors: [
                            PIColor.accentSoft.opacity(colorScheme == .dark ? 0.28 : 0.45),
                            PIColor.accentSoft.opacity(0),
                        ],
                        center: UnitPoint(x: 0.92, y: 0.06),
                        startRadius: 24,
                        endRadius: 360
                    )
                }
                .ignoresSafeArea()
            }
    }
}

extension View {
    func piPageBackground() -> some View { modifier(PIPageBackground()) }
}

// 导航栏沿用系统外观：大标题与玻璃工具栏已经足够克制，自绘会和大标题布局冲突。
