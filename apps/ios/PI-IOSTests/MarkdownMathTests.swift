import SwiftUI
import XCTest
import PIiOSCore
@testable import PI_IOS

@MainActor
final class MarkdownMathTests: XCTestCase {
    func testReplyTypesetsCompleteFormulasWithoutChangingCodePricesOrTables() throws {
        let fraction = try checkInlineParsing()
        checkBlockParsing()
        checkPartialReplies()
        try checkTypesetting(fraction: fraction)
        try checkRenderedReply()
    }

    private func checkInlineParsing() throws -> MarkdownFormula {
        let source = #"**结果 $x_1^2$** 和 \(\frac{1}{2}\)，`$code$`、``a`\(b\)``、\$8、$5 到 $10。"#
        let (markdown, formulas) = MarkdownParser.inlineMath(in: source, placeholder: "◊")
        XCTAssertEqual(markdown, #"**结果 ◊** 和 ◊，`$code$`、``a`\(b\)``、\$8、$5 到 $10。"#)
        XCTAssertEqual(formulas.map(\.latex), ["x_1^2", #"\frac{1}{2}"#])
        XCTAssertTrue(formulas.allSatisfy { !$0.isDisplay })
        let styled = PIMarkdownInline.attributed(markdown, role: .body, dynamicTypeSize: .large)
        XCTAssertTrue(styled.runs.first?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true)
        XCTAssertTrue(String(styled.characters).contains(#"`\(b\)"#))

        let linked = MarkdownParser.inlineMath(in: #"[价格](https://example.org/$USD$) 与 $a+b$"#, placeholder: "◊")
        XCTAssertEqual(linked.formulas.map(\.latex), ["a+b"])
        let linkText = PIMarkdownInline.attributed(linked.markdown, role: .body, dynamicTypeSize: .large)
        XCTAssertEqual(linkText.runs.first?.link?.absoluteString, "https://example.org/$USD$")

        let prices = MarkdownParser.inlineMath(in: #"现价$5，原价$10，差额是$10-5=5$。"#, placeholder: "◊")
        XCTAssertEqual(prices.markdown, "现价$5，原价$10，差额是◊。")
        XCTAssertEqual(prices.formulas.map(\.latex), ["10-5=5"])
        return try XCTUnwrap(formulas.last)
    }

    private func checkBlockParsing() {
        let mixed = MarkdownParser.blocks(from: #"区间 $[a,b]$ 的长度：$$b-a$$。下一步用 \[a + b\]。"#)
        guard mixed.count == 4, case let .math(length) = mixed[1], case let .math(sum) = mixed[3] else {
            return XCTFail("段落里的公式或标点丢失：\(mixed)")
        }
        XCTAssertEqual(mixed[0], .paragraph(text: "区间 $[a,b]$ 的长度："))
        XCTAssertEqual(length.source, "$$b-a$$。")
        XCTAssertEqual(length.latex, "b-a")
        XCTAssertEqual(mixed[2], .paragraph(text: "下一步用"))
        XCTAssertEqual(sum.trailingPunctuation, "。")

        let blocks = MarkdownParser.blocks(from: #"""
        先计算：
        $$\sqrt{x^2+y^2}$$
        - 再积分
        \[
        \int_0^1 x^2\,dx
        = \frac{1}{3}
        \]
        ```tex
        $$x$$
        ```
        | 式 | 事件 |
        | - | - |
        | $|x|$ | \(P(A|B)\) |
        |$5|$|x|$|
        """#)
        guard blocks.count == 6, case let .math(root) = blocks[1], case let .math(integral) = blocks[3] else {
            return XCTFail("未正确切分公式：\(blocks)")
        }
        XCTAssertEqual(blocks[0], .paragraph(text: "先计算："))
        XCTAssertEqual(blocks[2], .list(items: [.init(marker: .bullet, indent: 0, text: "再积分")]))
        XCTAssertEqual(root.latex, #"\sqrt{x^2+y^2}"#)
        XCTAssertTrue(root.isDisplay && integral.isDisplay)
        XCTAssertEqual(integral.latex, "\\int_0^1 x^2\\,dx\n= \\frac{1}{3}")
        XCTAssertEqual(blocks[4], .codeBlock(language: "tex", code: "$$x$$"))
        XCTAssertEqual(blocks.last, .table(header: ["式", "事件"], rows: [["$|x|$", #"\(P(A|B)\)"#], ["$5", "$|x|$"]]))
        XCTAssertNotNil(PIMarkdownMath.render(integral, fontSize: 16))
    }

    private func checkPartialReplies() {
        for partial in [#"\(x_1"#, "$x", "$$x", #"\[\frac{1}"#] {
            let (pending, matches) = MarkdownParser.inlineMath(in: partial, placeholder: "◊")
            XCTAssertTrue(matches.isEmpty)
            let text = PIMarkdownInline.attributed(pending, role: .body, dynamicTypeSize: .large)
            XCTAssertEqual(String(text.characters), partial)
            XCTAssertEqual(MarkdownParser.blocks(from: partial + "\n# 下一段"), [
                .paragraph(text: partial), .heading(level: 1, text: "下一段"),
            ])
        }
    }

    private func checkTypesetting(fraction: MarkdownFormula) throws {
        let small = try XCTUnwrap(PIMarkdownMath.render(fraction, fontSize: 16))
        let large = try XCTUnwrap(PIMarkdownMath.render(fraction, fontSize: 32))
        XCTAssertGreaterThan(large.image.size.height, small.image.size.height)
        XCTAssertGreaterThan(small.descent, 0)
        let invalid = try XCTUnwrap(MarkdownParser.inlineMath(in: #"$\unknowncommand{x}$"#, placeholder: "◊").formulas.first)
        XCTAssertNil(PIMarkdownMath.render(invalid, fontSize: 16))
        let inline = PIMarkdownInline(fraction.source, role: .body, dynamicTypeSize: .large)
        let rendered = try XCTUnwrap(ImageRenderer(content: inline).uiImage)
        XCTAssertEqual(rendered.size.width, small.image.size.width, accuracy: 2)
        XCTAssertGreaterThanOrEqual(rendered.size.height + 1, small.image.size.height)
    }

    private func checkRenderedReply() throws {
        let series = (1...14).map { "x_{\($0)}^2" }.joined(separator: "+")
        let wide = "$\(series)$"
        let cell = PIMarkdownInline(wide, role: .tableCell, dynamicTypeSize: .large)
        XCTAssertGreaterThan(cell.widestFormula, 220)
        let reply = PIMarkdownView(text: #"""
        **勾股定理** 若直角边为 $a$ 和 $b$，则斜边为 $c = \sqrt{a^2+b^2}$。

        例如，$x_1^2$ 与 \(\frac{1}{2}\) 都可以在行内显示。

        计算定积分：\[\int_0^1 x^2\,dx = \frac{1}{3}\]。

        | 名称 | 公式 | 示例 |
        | --- | --- | --- |
        | 绝对值 | $|x|$ | $|-2|=2$ |
        | 分式 | $\frac{a}{b}$ | $\frac{1}{2}$ |

        $$\sum_{i=1}^{14} x_i^2 = \#(series)$$

        预算 $5 到 $10，代码 `$x$`，参考 [链接](https://example.org/$USD$) 和 $\alpha$。

        期望值 $\mathbb{E}[X]$，收益率 $\frac{\text{收益}}{\text{成本}}$。
        """#)
        let host = UIHostingController(rootView: reply.padding(16).frame(width: 360))
        host.safeAreaRegions = []
        let size = host.sizeThatFits(in: CGSize(width: 360, height: 2000))
        XCTAssertEqual(size.width, 360, accuracy: 1)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        for style in [UIUserInterfaceStyle.light, .dark] {
            window.overrideUserInterfaceStyle = style
            window.layoutIfNeeded()
            let snapshot = UIGraphicsImageRenderer(size: size).image { _ in
                XCTAssertTrue(host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true))
            }
            let attachment = XCTAttachment(image: snapshot)
            attachment.name = style == .light ? "markdown-math-light" : "markdown-math-dark"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
