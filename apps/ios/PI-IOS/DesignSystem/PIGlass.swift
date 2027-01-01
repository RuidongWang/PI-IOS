import SwiftUI
import UIKit

#if DEBUG
private let useClearGlass = ProcessInfo.processInfo.environment["PI_IOS_GLASS_STYLE"] == "clear"
#endif

/// 玻璃用于导航、输入与交互控件、浮层。内容分组使用 piContentSurface。
/// 将效果直接挂在内容上以保留系统折射，旧系统回退到指定表面或系统材质。
private struct PIGlassSurface<Outline: InsettableShape>: ViewModifier {
    let shape: Outline
    let isInteractive: Bool
    let tint: Color?
    var fallback: AnyShapeStyle?
    var hairline: Color?

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.displayScale) private var displayScale

    func body(content: Content) -> some View {
        let lineWidth = 1 / max(displayScale, 1)
        if reduceTransparency {
            content
                .background(tint.map { AnyShapeStyle($0) } ?? fallback ?? AnyShapeStyle(PIColor.surface), in: shape)
                .overlay(shape.strokeBorder(hairline ?? PIColor.separator, lineWidth: lineWidth).allowsHitTesting(false))
        } else if #available(iOS 26.0, *) {
            content.glassEffect(nativeGlass, in: shape)
        } else {
            content
                .background(fallback ?? AnyShapeStyle(.ultraThinMaterial), in: shape)
                .overlay {
                    if let hairline {
                        shape.strokeBorder(hairline, lineWidth: lineWidth).allowsHitTesting(false)
                    }
                }
        }
    }

    @available(iOS 26.0, *)
    private var nativeGlass: Glass {
        var glass = Glass.regular
        #if DEBUG
        if useClearGlass { glass = .clear }
        #endif
        if isInteractive { glass = glass.interactive() }
        if let tint { glass = glass.tint(tint) }
        return glass
    }
}

extension View {
    func piGlassSurface<Outline: InsettableShape>(
        in shape: Outline,
        isInteractive: Bool = false,
        tint: Color? = nil,
        fallback: @autoclosure () -> AnyShapeStyle? = AnyShapeStyle(PIColor.surface),
        hairline: @autoclosure () -> Color = PIColor.separator
    ) -> some View {
        modifier(PIGlassSurface(
            shape: shape,
            isInteractive: isInteractive,
            tint: tint,
            fallback: fallback(),
            hairline: hairline()
        ))
    }

    func piGlassSurface(
        cornerRadius: CGFloat,
        isInteractive: Bool = false,
        tint: Color? = nil,
        fallback: @autoclosure () -> AnyShapeStyle? = AnyShapeStyle(PIColor.surface),
        hairline: @autoclosure () -> Color = PIColor.separator
    ) -> some View {
        piGlassSurface(
            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
            isInteractive: isInteractive, tint: tint, fallback: fallback(), hairline: hairline()
        )
    }

    func piGlassCapsule(isInteractive: Bool = false, accented: Bool = false) -> some View {
        piGlassSurface(
            in: Capsule(), isInteractive: isInteractive, tint: accented ? PIColor.accentSoft : nil,
            fallback: AnyShapeStyle(accented ? PIColor.accentSoft : PIColor.surface),
            hairline: accented ? PIColor.accent.opacity(0.28) : PIColor.separator
        )
    }

    func piGlassInputSurface(cornerRadius: CGFloat = PIRadius.control, isInteractive: Bool = true, inset: Bool = false) -> some View {
        piGlassSurface(
            cornerRadius: cornerRadius, isInteractive: isInteractive,
            fallback: AnyShapeStyle(inset ? PIColor.surface2 : PIColor.surface)
        )
    }

    func piGlassAccentControl() -> some View {
        piGlassSurface(
            cornerRadius: PIRadius.control, isInteractive: true, tint: PIColor.accentSoft,
            fallback: AnyShapeStyle(PIColor.accentSoft), hairline: PIColor.accent.opacity(0.28)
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
