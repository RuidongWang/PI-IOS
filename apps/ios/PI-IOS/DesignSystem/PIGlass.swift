import SwiftUI
import UIKit

/// 液态玻璃材质封装。
///
/// iOS 26 起系统提供原生 Liquid Glass：`glassEffect` 会折射背后的内容、
/// 边缘有镜面高光，可交互表面按下时还会液态形变。
///
/// 部署目标仍是 iOS 17（见 `project.pbxproj`），旧系统没有这套 API，
/// 退回 `.ultraThinMaterial`：同样是半透明模糊，但没有折射与形变。
/// 两条路径的**调用点完全一致**——换玻璃只改这一个文件。
///
/// 用法边界（quiet-v2 §1「设计简单」）：
/// 液态玻璃给**卡片与浮层**：卡页的卡片（`PICard`）、横幅、toast、
/// 次级按钮、通知条。这些都是「一块独立表面」，玻璃的折射与镜面边缘在
/// 它们身上成立。
///
/// 分组容器（`PIGroup`）也走液态玻璃：它是「一叠行」，行与行靠发丝线分隔，
/// 玻璃只负责**表面质感**，不负责分层——厚玻璃会让行看起来陷进一块料子里，
/// 所以行内仍用发丝线，玻璃本身保持薄。
///
/// 契约约束（quiet-v2）：
/// - 玻璃是**材质**不是**颜色**。中性表面只用 `.regular`；只有**状态表面**
///   （横幅）才用 `tint` 染色，染的是状态自己的 soft token，
///   不新增语义——状态色仍然只由图标和这一处颜色表达。
/// - 层次仍靠留白、字重、发丝线；玻璃只负责表面质感，不负责分层。
///
/// **玻璃必须挂在内容上，不能挂在背景层**（实测结论）：
/// 背景层写法是 `content.background { Color.clear.glassEffect(...) }`，
/// `Color.clear` 没有内容可折射，系统退回一层近乎不透明的材质色——
/// 卡片就成了白板。实测透射率（中性灰探针 89，卡内取样）：
/// | 写法 | 卡内 | 白纱 | 透射率 |
/// |---|---|---|---|
/// | `content.glassEffect(.regular)` | 89 | +0 | **100%** |
/// | 背景层 + `Color.clear` + `.clear` | 117 | +28 | 17% |
/// | 背景层 + `.ultraThinMaterial` | 153 | +64 | 39% |
/// | `content.glassEffect(.regular.tint(soft))` | 180 | +94 | 56% |
///
/// 只有「内容 + 玻璃」才是真正的透。玻璃自带的折射与镜面边缘仍然在——
/// 视觉上卡片边缘有折射高光，内部能透出页面底色的层次。
struct PIGlassSurface: ViewModifier {
    /// 圆角。玻璃的边界由形状决定，所以这里必须与内容裁剪一致。
    var cornerRadius: CGFloat
    /// 玻璃档位。
    ///
    /// - `.regular`：标准玻璃。折射背后的内容，卡片与分组用这一档
    ///   （实测卡内白纱 0，透射 100%，页面底色能透出来）。
    /// - `.clear`：清透玻璃。**浅色模式下实测卡内是纯白**，只适合压在大面积
    ///   内容上的浮层，不要拿它做卡片。
    var style: PIGlassStyle = .regular
    /// 可点表面：按下时玻璃自身液态形变，替代自绘缩放。
    var isInteractive: Bool = false
    /// 玻璃染色。只给状态表面用（错误 / 警告 / 成功），中性表面留 nil。
    var tint: Color? = nil
    /// iOS 17–25 的替代外观。中性表面用 `.ultraThinMaterial`，
    /// 状态表面用状态自己的 soft token 实底。
    var fallback: AnyShapeStyle? = nil
    /// 旧系统上的发丝描边。
    ///
    /// iOS 26+ **不描**：玻璃自带镜面边缘（rim），再叠一条手绘线只会把它压脏。
    /// 旧系统没有玻璃边缘，用发丝线把卡片从页面底上分出来。
    var hairline: Color? = nil

    @ViewBuilder
    func body(content: Content) -> some View {
        nativeBody(content)
    }

    @ViewBuilder
    private func nativeBody(_ content: Content) -> some View {
        if #available(iOS 26.0, *) {
            // 玻璃挂在**内容**上，不是背景层。
            //
            // 这是「卡片透得出底色」的关键。实测（中性灰探针 89，卡内取样）：
            //   内容 + glassEffect(.regular) → 89（白纱 0，透射 100%）
            //   背景 + Color.clear + glassEffect(.clear) → 117（白纱 28）
            //   背景 + .ultraThinMaterial → 153（白纱 64）
            //
            // 背景层的 `Color.clear` 没有内容可折射，系统退回一层近乎不透明的
            // 材质色，卡片就成了白板。玻璃必须**裹住内容**才会折射背后的页面。
            content.glassEffect(
                nativeGlass,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
        } else {
            content.background(
                fallback ?? AnyShapeStyle(.ultraThinMaterial),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay(
                Group {
                    if let hairline {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(hairline, lineWidth: PIMetrics.hairline)
                    }
                }
            )
        }
    }

    @available(iOS 26.0, *)
    private var nativeGlass: Glass {
        var glass: Glass = switch style {
        case .clear: Glass.clear
        case .regular: Glass.regular
        }
        if isInteractive {
            glass = glass.interactive()
        }
        if let tint {
            glass = glass.tint(tint)
        }
        return glass
    }

}



extension View {
    /// 给内容加液态玻璃表面。
    ///
    /// iOS 26+ 走系统 `glassEffect`；iOS 17–25 走 `fallback` 指定的替代外观。
    func piGlassSurface(
        cornerRadius: CGFloat,
        style: PIGlassStyle = .regular,
        isInteractive: Bool = false,
        tint: Color? = nil,
        fallback: @autoclosure () -> AnyShapeStyle? = nil,
        hairline: @autoclosure () -> Color? = nil
    ) -> some View {
        var surface = PIGlassSurface(
            cornerRadius: cornerRadius,
            style: Self.resolvedGlassStyle(style),
            isInteractive: isInteractive,
            tint: tint
        )
        if #unavailable(iOS 26.0) {
            surface.fallback = fallback()
            surface.hairline = hairline()
        }
        return modifier(surface)
    }

    /// 给胶囊浮层（悬浮输入栏、回到最新按钮、状态浮层）加液态玻璃表面。
    func piGlassCapsule(
        style: PIGlassStyle = .regular,
        isInteractive: Bool = false,
        tint: Color? = nil,
        fallback: @autoclosure () -> AnyShapeStyle? = nil,
        hairline: @autoclosure () -> Color? = nil
    ) -> some View {
        var surface = PIGlassCapsuleSurface(
            style: Self.resolvedGlassStyle(style),
            isInteractive: isInteractive,
            tint: tint
        )
        if #unavailable(iOS 26.0) {
            surface.fallback = fallback()
            surface.hairline = hairline()
        }
        return modifier(surface)
    }

    /// 给输入控件（输入框、输入槽、悬浮输入栏）加统一液态玻璃表面。
    ///
    /// iOS 26+ 使用可交互原生 Liquid Glass（折射 + 镜面高光边），
    /// iOS 17–25 回退为柔和实底 + 发丝描边。
    func piGlassInputSurface(
        cornerRadius: CGFloat = PIRadius.control,
        isInteractive: Bool = true,
        tint: Color? = nil,
        fallback: @autoclosure () -> AnyShapeStyle? = nil,
        hairline: @autoclosure () -> Color? = nil
    ) -> some View {
        piGlassSurface(
            cornerRadius: cornerRadius,
            style: .regular,
            isInteractive: isInteractive,
            tint: tint,
            fallback: fallback() ?? AnyShapeStyle(PIColor.surface),
            hairline: hairline() ?? PIColor.separator
        )
    }

    /// 点击当前区域内的非输入位置（空白处、标签、卡片标题或非文本控件）时自动收起键盘。
    ///
    /// 不拦截按钮、开关、选择器与滑动手势，也不影响在输入框内移动光标或切换输入框。
    func piDismissKeyboardOnTap() -> some View {
        background(
            PIKeyboardDismissTapInstaller()
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        )
    }

    /// DEBUG 下允许用环境变量切换玻璃档位，供视觉验收做 A/B 取样。
    private static func resolvedGlassStyle(_ style: PIGlassStyle) -> PIGlassStyle {
        #if DEBUG
        if let override = PIGlassStyle.debugOverride { return override }
        #endif
        return style
    }
}

private struct PIKeyboardDismissTapInstaller: UIViewRepresentable {
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var anchorView: UIView?
        weak var hostView: UIView?
        var recognizer: UITapGestureRecognizer?

        @objc func handleTap() {
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder),
                to: nil,
                from: nil,
                for: nil
            )
        }

        func installIfNeeded(anchor: UIView) {
            anchorView = anchor
            guard let target = Self.enclosingHostView(for: anchor) else { return }
            if hostView === target, recognizer != nil { return }
            uninstall()
            let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
            tap.cancelsTouchesInView = false
            tap.delegate = self
            target.addGestureRecognizer(tap)
            hostView = target
            recognizer = tap
        }

        func uninstall() {
            if let hostView, let recognizer {
                hostView.removeGestureRecognizer(recognizer)
            }
            hostView = nil
            recognizer = nil
        }

        private static func enclosingHostView(for view: UIView) -> UIView? {
            var responder: UIResponder? = view
            while let next = responder?.next {
                if let vc = next as? UIViewController {
                    return vc.view
                }
                responder = next
            }
            return view.window ?? view.superview
        }

        private static func isTextInput(_ view: UIView?) -> Bool {
            var current = view
            while let node = current {
                if node is UITextField || node is UITextView || node is UITextInput {
                    return true
                }
                current = node.superview
            }
            return false
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let anchorView else { return false }
            let location = touch.location(in: anchorView)
            guard anchorView.bounds.contains(location) else { return false }
            if Self.isTextInput(touch.view) { return false }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }

    final class AnchorView: UIView {
        var onAttach: ((UIView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil {
                onAttach?(self)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView(frame: .zero)
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        view.onAttach = { [weak coordinator = context.coordinator] attached in
            coordinator?.installIfNeeded(anchor: attached)
        }
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        if uiView.window != nil {
            context.coordinator.installIfNeeded(anchor: uiView)
        }
    }

    static func dismantleUIView(_ uiView: AnchorView, coordinator: Coordinator) {
        uiView.onAttach = nil
        coordinator.uninstall()
    }
}

/// 胶囊形态的液态玻璃表面：与 `PIGlassSurface` 共用同一套降级逻辑。
private struct PIGlassCapsuleSurface: ViewModifier {
    var style: PIGlassStyle = .regular
    var isInteractive: Bool = false
    var tint: Color? = nil
    var fallback: AnyShapeStyle? = nil
    var hairline: Color? = nil

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(nativeGlass, in: Capsule())
        } else {
            content
                .background(fallback ?? AnyShapeStyle(.ultraThinMaterial), in: Capsule())
                .overlay {
                    if let hairline {
                        Capsule().strokeBorder(hairline, lineWidth: PIMetrics.hairline)
                    }
                }
        }
    }

    @available(iOS 26.0, *)
    private var nativeGlass: Glass {
        var glass: Glass = switch style {
        case .clear: Glass.clear
        case .regular: Glass.regular
        }
        if isInteractive { glass = glass.interactive() }
        if let tint { glass = glass.tint(tint) }
        return glass
    }
}

/// 液态玻璃的两种档位。
enum PIGlassStyle: String {
    #if DEBUG
    fileprivate static let debugOverride = ProcessInfo.processInfo.environment["PI_IOS_GLASS_STYLE"]
        .flatMap(Self.init(rawValue:))
    #endif

    /// 标准：折射背后的内容，卡片与分组用这一档（实测白纱 0，真透）。
    case regular
    /// 清透：浅色模式下实测卡内是纯白，只适合浮层。
    case clear
}
