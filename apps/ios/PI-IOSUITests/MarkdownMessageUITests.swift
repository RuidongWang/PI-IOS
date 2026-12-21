import XCTest
import UIKit

/// Agent 消息的 Markdown 渲染。
///
/// 夹具 `online-markdown-message` 给出模型最常见的输出形态：`##` 标题、`**粗体**`、
/// 行内代码、管道表格、列表与围栏代码块。纯 `Text` 会把标记原样画在气泡里；
/// 这里断言标记被消化，块级内容仍可读。
///
/// quiet-v2：消息不再有气泡，Agent 正文直接排在页面上；定位优先走消息 identifier。
final class MarkdownMessageUITests: XCTestCase {
    private let app = XCUIApplication()
    private let originalUserText = "请用 Markdown 展示磁盘信息"
    private let originalMarkdown = """
    ## 磁盘信息

    **磁盘使用情况（df -h）**

    | 文件系统 | 大小 | 使用率 |
    | --- | --- | --- |
    | /dev/sda1 | 194G | 23% |

    - `sda1` — 199.9G 主磁盘
    - 剩余约 **150G** 可用

    ```bash
    df -h
    ```
    """

    override func setUpWithError() throws {
        continueAfterFailure = false
        app.launchEnvironment["PI_IOS_UI_FIXTURE_SCENARIO"] = "online-markdown-message"
        app.launchEnvironment["PI_IOS_UI_CLIPBOARD_PROBE"] = "1"
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.buttons["sidebar.session.S1"].waitForExistence(timeout: 8))
    }

    override func tearDownWithError() throws {
        UIPasteboard.general.string = nil
        app.terminate()
    }

    func testAssistantMarkdownRendersBlocksWithoutRawMarkers() {
        openSession()
        UIPasteboard.general.string = nil

        let message = app.descendants(matching: .any)["conversation.agentMessage.markdown-message"]
        XCTAssertTrue(message.waitForExistence(timeout: 5), "Agent 消息必须有稳定 identifier")

        XCTAssertTrue(app.staticTexts["磁盘信息"].waitForExistence(timeout: 5), "标题应去掉 ## 标记")
        XCTAssertTrue(app.staticTexts["磁盘使用情况（df -h）"].exists, "粗体段落应去掉 ** 标记")

        XCTAssertTrue(app.staticTexts["/dev/sda1"].exists, "表格单元格应逐格渲染")
        XCTAssertTrue(app.staticTexts["23%"].exists, "表格数值单元格")
        XCTAssertTrue(textContaining("199.9G"), "列表项正文")
        XCTAssertTrue(app.staticTexts["df -h"].exists, "围栏代码块正文")

        for marker in ["**", "| 文件系统 |", "```"] {
            XCTAssertFalse(
                app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", marker)).firstMatch.exists,
                "原始 Markdown 标记 \(marker) 不应出现在正文里"
            )
        }

        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "markdown-message"
        attachment.lifetime = .keepAlways
        add(attachment)
        // 复制应写入完整原文。先核对渲染没有把正文自动写入剪贴板。
        XCTAssertNotNil(app.waitForClipboard { $0 == "<empty>" }, "仅渲染消息不得自动复制")

        copyMessage(from: app.staticTexts["磁盘信息"])
        XCTAssertNotNil(app.waitForClipboard { $0 == self.originalMarkdown }, "必须复制完整 Markdown 原文")

        UIPasteboard.general.string = nil
        let userMessage = visibleUserMessage()
        copyMessage(from: userMessage)
        XCTAssertNotNil(app.waitForClipboard { $0 == self.originalUserText }, "必须复制 user 的非空原始正文")
    }

    func testWideTablePreservesVerticalAndHorizontalOverflow() {
        app.terminate()
        app.launchEnvironment["PI_IOS_UI_FIXTURE_SCENARIO"] = "online-markdown-wide-table"
        app.launch()
        XCTAssertTrue(app.buttons["sidebar.session.S1"].waitForExistence(timeout: 8))
        openSession()
        XCTAssertTrue(app.staticTexts["左右滑动查看完整表格"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["printf value | wc -c"].exists)
        let longCell = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "它的末尾也必须完整显示")).firstMatch
        XCTAssertTrue(longCell.exists)
        XCTAssertGreaterThan(longCell.frame.height, 28, "长表格单元格必须按实际换行撑高")
        let table = app.scrollViews["conversation.timeline"].scrollViews.firstMatch
        let last = app.staticTexts["额外列末尾"]
        for _ in 0..<5 where !last.isHittable { table.swipeLeft() }
        XCTAssertTrue(last.isHittable, "横向滚动必须能到达表头没有声明的最后一列")
        XCTAssertTrue(app.staticTexts["表格最右列"].exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "wide-markdown-table-right-edge"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    func testTableRowsFitWrappedTextAndExplicitBreaksThroughLastLine() {
        checkTableRowHeights(accessibilitySize: false)
    }

    func testTableRowsFitAtLargestAccessibilitySize() {
        checkTableRowHeights(accessibilitySize: true)
    }

    private func checkTableRowHeights(accessibilitySize: Bool) {
        app.terminate()
        if accessibilitySize {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launchEnvironment["PI_IOS_UI_FIXTURE_SCENARIO"] = "online-markdown-row-height"
        app.launch()
        XCTAssertTrue(app.buttons["sidebar.session.S1"].waitForExistence(timeout: 8))
        openSession()

        let reference = app.staticTexts["单行基准"]
        let wrapped = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "自然换行的末尾")).firstMatch
        let final = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "最后一行完整可见")).firstMatch
        let table = app.scrollViews["conversation.timeline"].scrollViews.firstMatch
        let right = table.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "处理中")).firstMatch
        XCTAssertTrue(final.waitForExistence(timeout: 5))
        XCTAssertTrue(reference.exists && wrapped.exists && right.exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = accessibilitySize ? "markdown-table-row-height-AX5" : "markdown-table-row-height"
        shot.lifetime = .keepAlways
        add(shot)

        let line = reference.frame.height
        XCTAssertGreaterThan(line, accessibilitySize ? 30 : 0, "验收时应实际采用指定的动态字号")
        XCTAssertGreaterThanOrEqual(right.frame.height, line * 3, "非首列的换行也要撑高整行")
        XCTAssertGreaterThanOrEqual(wrapped.frame.minY - right.frame.maxY, 22, "右侧最高单元格不能被下一行覆盖")
        XCTAssertGreaterThanOrEqual(wrapped.frame.height, line * 3, "长说明必须换行，不能省略末尾")
        XCTAssertGreaterThanOrEqual(final.frame.minY - wrapped.frame.maxY, 22, "相邻数据行要各自保留上下内边距")
        XCTAssertGreaterThanOrEqual(final.frame.height, line * 4, "四行内容须获得至少四行高度")
        XCTAssertGreaterThanOrEqual(table.frame.maxY - final.frame.maxY, 11, "最后一行与表格底边之间应保留内边距")
        XCTAssertFalse(final.label.lowercased().contains("<br"))
    }

    func testFullReplyLoadsTheMissingTableRowsOnDemand() {
        app.terminate()
        app.launchEnvironment["PI_IOS_UI_FIXTURE_SCENARIO"] = "online-markdown-truncated"
        app.launch()
        XCTAssertTrue(app.buttons["sidebar.session.S1"].waitForExistence(timeout: 8))
        openSession()
        let full = app.buttons["conversation.fullReply.markdown-truncated"]
        XCTAssertTrue(full.waitForExistence(timeout: 5))
        let tail = app.staticTexts["完整表格的末行"]
        XCTAssertFalse(tail.exists)
        full.tap()
        XCTAssertTrue(app.navigationBars["完整回复"].waitForExistence(timeout: 5))
        XCTAssertTrue(tail.waitForExistence(timeout: 5))
        app.buttons["关闭"].tap()
        XCTAssertTrue(full.waitForExistence(timeout: 5))
        XCTAssertFalse(tail.exists)
    }

    /// 无正文不等于 kind、工具名或占位文案。当前若返回非空值，应将实际 UI 表现
    /// 交回 Lead 修 Screen，测试不得把显示 fallback 错认为原始正文。
    func testEmptyToolCopyDoesNotInventRawBody() {
        openSession()
        UIPasteboard.general.string = nil
        let group = app.descendants(matching: .any)["toolGroup.markdown-empty-tool.toggle"]
        XCTAssertTrue(group.waitForExistence(timeout: 5))
        group.tap()
        let tool = app.descendants(matching: .any)["toolCard.markdown-empty-tool.toggle"]
        XCTAssertTrue(tool.waitForExistence(timeout: 5))
        tool.tap()
        copyMessage(from: app.descendants(matching: .any)["toolCard.markdown-empty-tool.emptyBody"].firstMatch)
        XCTAssertNotNil(
            app.waitForClipboard { $0 == "<empty>" },
            "无正文工具行不得复制 kind/toolName/占位文案"
        )
    }

    func testUserMessageLongPressPresentsSystemTextSelection() {
        openSession()
        let userMessage = visibleUserMessage()
        userMessage.press(forDuration: 1.2)
        XCTAssertTrue(waitForSystemSelectionMenu(), "简单长按必须出现系统选择/拷贝菜单")
    }

    func testUserMessageLongPressDragPresentsSystemTextSelection() {
        openSession()
        let userMessage = visibleUserMessage()
        let start = userMessage.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
        let end = userMessage.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5))
        start.press(forDuration: 1.0, thenDragTo: end)
        XCTAssertTrue(waitForSystemSelectionMenu(), "长按拖动必须出现系统选择/拷贝菜单")
    }

    private func visibleUserMessage() -> XCUIElement {
        let userMessage = app.descendants(matching: .any)["conversation.userMessage.markdown-user-message"].firstMatch
        let timeline = app.scrollViews["conversation.timeline"]
        XCTAssertTrue(timeline.waitForExistence(timeout: 5))
        if !userMessage.exists || userMessage.frame.minY < timeline.frame.minY { timeline.swipeDown() }
        XCTAssertTrue(userMessage.waitForExistence(timeout: 5) && userMessage.isHittable)
        return userMessage
    }

    private func openSession() {
        app.buttons["sidebar.session.S1"].tap()
        XCTAssertTrue(app.navigationBars["Fixture S1 Alpha"].waitForExistence(timeout: 8))
    }

    private func copyMessage(from message: XCUIElement) {
        XCTAssertTrue(message.waitForExistence(timeout: 4))
        if !message.isHittable { app.scrollViews["conversation.timeline"].swipeDown() }
        message.press(forDuration: 0.8)
        let copy = app.descendants(matching: .any)["复制消息"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 4), "长按消息可复制完整原文")
        copy.tap()
    }

    private func waitForSystemSelectionMenu() -> Bool {
        for label in ["拷贝", "Copy", "复制", "全选", "Select All", "选择", "Select"] {
            let candidate = app.descendants(matching: .any)[label]
            if candidate.waitForExistence(timeout: 0.4) { return true }
        }
        return false
    }

    private func textContaining(_ value: String) -> Bool {
        app.staticTexts
            .matching(NSPredicate(format: "label CONTAINS %@", value))
            .firstMatch
            .exists
    }
}
