import XCTest

@testable import PIiOSCore

final class MarkdownParserTests: XCTestCase {
    func testTextCodeListsAndTablesPreserveBlockAndContinuationBoundaries() {
        checkBlockBoundariesPreservePlainTextHeadingsAndFencedCode()
        checkTablesPreserveCellsAndStopAtFollowingBlocks()
        checkBulletOrderedTaskAndNestedLists()
        checkQuoteAndLooseList()
        checkIndentedContinuationStaysInListItem()
    }

    private func checkBlockBoundariesPreservePlainTextHeadingsAndFencedCode() {
        let blocks = MarkdownParser.blocks(from: """
        # 一级标题
        ## 二级标题 ##

        第一段第一行
        第一段第二行

        ---
        """)

        XCTAssertEqual(blocks, [
            .heading(level: 1, text: "一级标题"),
            .heading(level: 2, text: "二级标题"),
            .paragraph(text: "第一段第一行\n第一段第二行"),
            .thematicBreak,
        ])

        do {
            let blocks = MarkdownParser.blocks(from: """
            前文

            ```bash
            df -h
            | not | a | table |
            ```

            后文
            """)

            XCTAssertEqual(blocks, [
                .paragraph(text: "前文"),
                .codeBlock(language: "bash", code: "df -h\n| not | a | table |"),
                .paragraph(text: "后文"),
            ])
            let unclosed = MarkdownParser.blocks(from: "```\nls -la\n")
            XCTAssertEqual(unclosed, [.codeBlock(language: nil, code: "ls -la")])
        }

        let text = "这里是当前系统的磁盘信息：\n根分区已用 23%。"

        XCTAssertEqual(MarkdownParser.blocks(from: text), [.paragraph(text: text)])
    }

    private func checkTablesPreserveCellsAndStopAtFollowingBlocks() {
        func assertBlocks(_ source: String, _ expected: [MarkdownBlock], line: UInt = #line) {
            XCTAssertEqual(MarkdownParser.blocks(from: source), expected, line: line)
        }

        assertBlocks("""
        | 文件系统 | 大小 | 使用率 |
        |----------|------|--------|
        | /dev/sda1 | 194G | 23% |
        | /dev/sda15 | 98M | 7% |
        """, [
            .table(
                header: ["文件系统", "大小", "使用率"],
                rows: [["/dev/sda1", "194G", "23%"], ["/dev/sda15", "98M", "7%"]]
            ),
        ])

        assertBlocks("""
        | a | b | c |
        | - | - | - |
        | 1 |
        """, [
            .table(header: ["a", "b", "c"], rows: [["1", "", ""]]),
        ])

        assertBlocks(#"""
        | Key \| Alias | Command | Result |
        | --- | --- | --- |
        | alpha \| beta | `ls | wc` | Last column |
        | x | ``a`b | c`` | Preserved | Extra value |
        | path | `a\|b` | escaped in code |
        | streamed | `incomplete | Still a cell |
        """#, [.table(header: [#"Key \| Alias"#, "Command", "Result"], rows: [
            [#"alpha \| beta"#, "`ls | wc`", "Last column"],
            ["x", "``a`b | c``", "Preserved", "Extra value"],
            ["path", "`a|b`", "escaped in code"],
            ["streamed", "`incomplete", "Still a cell"],
        ])])

        assertBlocks("""
        A | B
        - | -
        x | y
        - keep | this
        ```txt
        a | b
        ```
        """, [
            .table(header: ["A", "B"], rows: [["x", "y"]]),
            .list(items: [.init(marker: .bullet, indent: 0, text: "keep | this")]),
            .codeBlock(language: "txt", code: "a | b"),
        ])

        // <br> 只在未转义且不属于代码的表格单元格内换行。
        assertBlocks(#"""
        | 部署<br>环境 | 详情 |
        | --- | --- |
        | 第一行<br/>第二行<BR />第三行<br  >第四行 | `literal<br>` 和 \<br> |
        | **备注**<br><br>结束 | ``<br /> | ` `` 与 <branch> |

        表外<br>原文
        """#, [
            .table(header: ["部署\n环境", "详情"], rows: [
                ["第一行\n第二行\n第三行\n第四行", #"`literal<br>` 和 \<br>"#],
                ["**备注**\n\n结束", "``<br /> | ` `` 与 <branch>"],
            ]),
            .paragraph(text: "表外<br>原文"),
        ])
    }

    private func checkBulletOrderedTaskAndNestedLists() {
        let blocks = MarkdownParser.blocks(from: """
        - 第一项
          - 嵌套项
        1. 有序项
        - [x] 已完成
        - [ ] 未完成
        """)

        guard case .list(let items) = blocks.first, blocks.count == 1 else {
            return XCTFail("应解析为一个列表块，实际 \(blocks)")
        }
        XCTAssertEqual(items, [
            MarkdownListItem(marker: .bullet, indent: 0, text: "第一项"),
            MarkdownListItem(marker: .bullet, indent: 1, text: "嵌套项"),
            MarkdownListItem(marker: .ordered(1), indent: 0, text: "有序项"),
            MarkdownListItem(marker: .task(checked: true), indent: 0, text: "已完成"),
            MarkdownListItem(marker: .task(checked: false), indent: 0, text: "未完成"),
        ])
    }

    private func checkQuoteAndLooseList() {
        let blocks = MarkdownParser.blocks(from: """
        > 引用第一行
        > 引用第二行

        - 第一项

        - 第二项

        段落
        """)

        XCTAssertEqual(blocks, [
            .quote(text: "引用第一行\n引用第二行"),
            .list(items: [
                MarkdownListItem(marker: .bullet, indent: 0, text: "第一项"),
                MarkdownListItem(marker: .bullet, indent: 0, text: "第二项"),
            ]),
            .paragraph(text: "段落"),
        ])
    }

    private func checkIndentedContinuationStaysInListItem() {
        let blocks = MarkdownParser.blocks(from: """
        - 第一行
          第二行
        - 下一项
        """)

        XCTAssertEqual(blocks, [
            .list(items: [
                MarkdownListItem(marker: .bullet, indent: 0, text: "第一行\n第二行"),
                MarkdownListItem(marker: .bullet, indent: 0, text: "下一项"),
            ]),
        ])
    }
}
