import SwiftUI
import SwiftMath
import PIiOSCore

@MainActor
final class PIMarkdownMath {
    let image: UIImage
    let descent: CGFloat

    private init(image: UIImage, descent: CGFloat) {
        self.image = image
        self.descent = descent
    }

    private static let cache: NSCache<NSString, PIMarkdownMath> = {
        let cache = NSCache<NSString, PIMarkdownMath>()
        cache.countLimit = 256
        cache.totalCostLimit = 12 * 1024 * 1024
        return cache
    }()

    static func render(_ formula: MarkdownFormula, fontSize: CGFloat) -> PIMarkdownMath? {
        let latex = formula.latex
        guard !latex.isEmpty, latex.utf8.count <= 4096 else { return nil }
        let key = "\(fontSize)|\(formula.isDisplay)|\(latex)" as NSString
        if let cached = cache.object(forKey: key) { return cached }

        var nesting = 0
        var commands = 0
        var escaped = false
        for character in latex {
            if escaped {
                escaped = false
                continue
            }
            switch character {
            case "{": nesting += 1
            case "}": nesting -= 1
            case "\\":
                commands += 1
                escaped = true
            default: continue
            }
            guard (0...48).contains(nesting), commands <= 192 else { return nil }
        }
        guard nesting == 0, !escaped,
              latex.range(of: #"\\(rule|raisebox|raise|lower|bbox)\b"#, options: .regularExpression) == nil else { return nil }

        let label = MTMathUILabel()
        label.displayErrorInline = false
        label.fontSize = fontSize
        label.labelMode = formula.isDisplay ? .display : .text
        label.latex = latex
        guard label.error == nil else { return nil }
        let size = label.intrinsicContentSize
        guard size.width > 0, size.height > 0, size.width <= 4096, size.height <= 1024,
              size.width * size.height <= 320_000 else { return nil }

        let inset = ceil(fontSize / 12)
        var renderer = MathImage(latex: latex, fontSize: fontSize, textColor: .black, labelMode: label.labelMode)
        renderer.contentInsets = UIEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        let (error, image, layout) = renderer.asImage()
        guard error == nil, let image, let layout, let bitmap = image.cgImage else { return nil }
        let result = PIMarkdownMath(image: image.withRenderingMode(.alwaysTemplate), descent: layout.descent + inset)
        cache.setObject(result, forKey: key, cost: bitmap.bytesPerRow * bitmap.height)
        return result
    }
}

struct PIMarkdownDisplayMath: View {
    let formula: MarkdownFormula
    let fontSize: CGFloat

    var body: some View {
        if let math = PIMarkdownMath.render(formula, fontSize: fontSize) {
            ViewThatFits(in: .horizontal) {
                equation(math).fixedSize()
                PIMarkdownMathOverflow(content: equation(math))
            }
            .frame(maxWidth: .infinity, alignment: .center)
        } else {
            Text(verbatim: formula.source)
                .font(.system(size: fontSize, design: .monospaced))
                .foregroundStyle(PIColor.text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func equation(_ math: PIMarkdownMath) -> some View {
        HStack(spacing: 0) {
            Image(uiImage: math.image)
                .renderingMode(.template)
                .accessibilityLabel(Text(verbatim: formula.latex))
            if !formula.trailingPunctuation.isEmpty {
                Text(verbatim: formula.trailingPunctuation).font(.system(size: fontSize))
            }
        }
        .foregroundStyle(PIColor.text)
    }
}

struct PIMarkdownMathOverflow<Content: View>: View {
    let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: PISpacing.s4) {
            Label("左右滑动查看完整公式", systemImage: "arrow.left.and.right")
                .font(PIFont.metaSmall)
                .foregroundStyle(PIColor.text2)
            ScrollView(.horizontal) { content }
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
