import XCTest

/// 静 v2 视觉验收夹具：**一个测试方法截一屏**，截图随 xcresult 落盘、可复跑。
///
/// 用法：
/// ```bash
/// bash scripts/pi-test.sh PI-IOSUITests/VisualReviewUITests
/// arch -arm64 env DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
///   xcrun xcresulttool export attachments \
///     --path /tmp/pi-uitest.xcresult --output-path .tmp/visual-review
/// ```
///
/// 设计约束：
/// 1. 每条用例自己 `launch()`，不依赖执行顺序、不共享可变状态，可单条复跑
///    （`bash scripts/pi-test.sh PI-IOSUITests/VisualReviewUITests/test07…`）。
/// 2. 只按 accessibilityIdentifier 定位，不认中文文案——本轮文案正在被整体收敛。
/// 3. 找不到 identifier 一律 `XCTSkip` 并打印缺失项：其他域的 identifier 还在变动，
///    视觉夹具是证据工具，不是「谁改名谁红」的回归门禁。
/// 4. 日志里每屏一行，便于 grep：
///    `VISUAL-REVIEW CAPTURED name=…` / `VISUAL-REVIEW SKIP screen=… missing=…`。
final class VisualReviewUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["PI_IOS_VISUAL_REVIEW"] == "1",
            "运行 bash scripts/pi-test.sh PI-IOSUITests/VisualReviewUITests 生成视觉证据"
        )
    }

    override func tearDownWithError() throws {
        app?.terminate()
        app = nil
    }

    // MARK: - 01 侧边栏

    func test01SidebarOnlineHosts() throws {
        launch("online-two-hosts")
        try require("sidebar.close", screen: "01-sidebar-online-hosts")
        capture("01-sidebar-online-hosts")
    }

    // MARK: - 02 项目根页

    func test02ProjectsRoot() throws {
        launch("online-project-lifecycle")
        try tap("sidebar.root.projects", screen: "02-projects-root")
        try require("projects.add", screen: "02-projects-root")
        capture("02-projects-root")
    }

    // MARK: - 03 项目详情浮层

    func test03ProjectDetailSheet() throws {
        launch("online-project-lifecycle")
        try tap("sidebar.root.projects", screen: "03-project-detail")
        try require("projects.add", screen: "03-project-detail")
        try tap("projects.row.P1", screen: "03-project-detail")
        try require("projectDetail.actions", screen: "03-project-detail")
        try require("projectDetail.session.S1", screen: "03-project-detail")
        capture("03-project-detail")
    }

    // MARK: - 04 设置根页

    func test04SettingsRoot() throws {
        launch("online-two-hosts")
        try tap("sidebar.root.settings", screen: "04-settings-root")
        try require("settings.servers", screen: "04-settings-root", scrollIfNeeded: true)
        capture("04-settings-root")
    }

    // MARK: - 05 服务器表单

    func test05ServerForm() throws {
        launch("online-two-hosts")
        try tap("sidebar.root.settings", screen: "05-servers-form")
        try tap("settings.servers", screen: "05-servers-form", scrollIfNeeded: true)
        try tap("servers.addServer", screen: "05-servers-form", scrollIfNeeded: true)
        try require("servers.name", screen: "05-servers-form")
        capture("05-servers-form")
    }

    // MARK: - 06 模型服务列表

    func test06ModelsServices() throws {
        launch("online-model-config")
        try tap("sidebar.root.settings", screen: "06-models-services")
        try tap("settings.servers", screen: "06-models-services", scrollIfNeeded: true)
        try tap("servers.models", screen: "06-models-services", scrollIfNeeded: true)
        try require("models.providerRow.prv_alpha", screen: "06-models-services")
        capture("06-models-services")
    }

    // MARK: - 07 模型服务详情

    func test07ModelProviderDetail() throws {
        launch("online-model-config")
        try tap("sidebar.root.settings", screen: "07-model-provider-detail")
        try tap("settings.servers", screen: "07-model-provider-detail", scrollIfNeeded: true)
        try tap("servers.models", screen: "07-model-provider-detail", scrollIfNeeded: true)
        try tap("models.providerRow.prv_alpha", screen: "07-model-provider-detail")
        // 详情浮层里「状态/密钥/删除」按数据条件出现，取任一即可成屏。
        try requireAny(
            [
                "models.provider.delete",
                "models.provider.keyStatus",
                "models.provider.editService",
                "models.provider.status",
            ],
            screen: "07-model-provider-detail"
        )
        capture("07-model-provider-detail")
    }

    // MARK: - 08 PI-adaptor v2 Provider

    func test08AdaptorV2Provider() throws {
        launch("online-model-update")
        try tap("sidebar.root.settings", screen: "08-adaptor-v2-provider")
        try tap("settings.servers", screen: "08-adaptor-v2-provider", scrollIfNeeded: true)
        try tap("servers.models", screen: "08-adaptor-v2-provider", scrollIfNeeded: true)
        try tap("models.advanced", screen: "08-adaptor-v2-provider", scrollIfNeeded: true)
        // Let XCTest scroll the expanded disclosure row into view before tapping it.
        let records = try require("models.serverRecords", screen: "08-adaptor-v2-provider", scrollIfNeeded: true)
        records.tap()
        XCTAssertTrue(app.navigationBars["PI-adaptor Provider"].waitForExistence(timeout: 8))
        // 夹具下这里可能只有「新增 provider」表单，也可能读到真实 provider 列表；
        // 两者取其一即可成屏，缺两者才算 skip。
        try requireAny(
            ["providers.createName", "providers.warning", "providers.edit.Alpha Models"],
            screen: "08-adaptor-v2-provider"
        )
        capture("08-adaptor-v2-provider")
    }

    // MARK: - 09 全局 Skill

    func test09SkillsGlobal() throws {
        launch("online-two-hosts")
        try tap("sidebar.root.settings", screen: "09-skills-global")
        try tap("settings.servers", screen: "09-skills-global", scrollIfNeeded: true)
        try tap("servers.skills", screen: "09-skills-global", scrollIfNeeded: true)
        try require("skills.ref", screen: "09-skills-global")
        capture("09-skills-global")
    }

    // MARK: - 10 安装 PI-adaptor

    func test10InstallAdaptor() throws {
        launch("online-two-hosts")
        try tap("sidebar.root.settings", screen: "10-install-adaptor")
        try tap("settings.servers", screen: "10-install-adaptor", scrollIfNeeded: true)
        try tap("servers.host.0", screen: "10-install-adaptor")
        try tap("servers.install", screen: "10-install-adaptor", scrollIfNeeded: true)
        try require("installHost.target", screen: "10-install-adaptor")
        capture("10-install-adaptor")
    }

    // MARK: - 11 会话页 · 待审批卡

    func test11ConversationApproval() throws {
        launch("online-long-history-pending-approval")
        try tap("sidebar.session.S1", screen: "11-conversation-approval")
        try require("conversation.approval.approval-bash-1", screen: "11-conversation-approval")
        try require("conversation.approval.approval-bash-1.deny", screen: "11-conversation-approval")
        capture("11-conversation-approval")
    }

    // 工具卡折叠和展开的截图随 ToolBatchGroupUITests 一起生成。

    // MARK: - 14 会话页 · Markdown

    func test14ConversationMarkdown() throws {
        launch("online-markdown-message")
        try tap("sidebar.session.S1", screen: "14-conversation-markdown")
        try require("conversation.agentMessage.markdown-message", screen: "14-conversation-markdown")
        capture("14-conversation-markdown")
    }

    // MARK: - 15 设置页 · 标准浅色和深色

    func test15SettingsLightStandard() throws {
        try captureSettingsVariant(appearance: "light")
    }

    func test15SettingsDarkStandard() throws {
        try captureSettingsVariant(appearance: "dark")
    }

    private func captureSettingsVariant(appearance: String) throws {
        launch("online-two-hosts", appearance: appearance)
        try tap("sidebar.root.settings", screen: "15-settings-colors", allowsSkip: false)
        try require("settings.preferences", screen: "15-settings-colors", scrollIfNeeded: true, allowsSkip: false)
        try tap("settings.preferences", screen: "15-settings-colors", scrollIfNeeded: true, allowsSkip: false)
        try require("preferences.appearance", screen: "15-settings-colors", scrollIfNeeded: true, allowsSkip: false)

        // 通过 App 自己的外观设置再确认一次，避免启动参数或持久化状态造成误标。
        try tap("preferences.appearance", screen: "15-settings-colors", scrollIfNeeded: true, allowsSkip: false)
        let title = appearance == "dark" ? "深色" : "浅色"
        let modeID = appearance == "dark" ? "dark" : "light"
        let option = app.buttons["preferences.appearance.\(modeID)"].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 3), "找不到外观选项 \(title)")
        option.tap()
        settle()
        // 外观是独立子页（系统返回，没有「完成」按钮）；选择即时生效，
        // 返回后偏好页应显示当前值。
        goBack()
        XCTAssertTrue(app.navigationBars["本机偏好"].waitForExistence(timeout: 5), "返回本机偏好")
        let appearanceRow = app.buttons["preferences.appearance"]
        XCTAssertTrue(appearanceRow.waitForExistence(timeout: 3) && appearanceRow.label.contains(title), "偏好页当前值不是 \(title)")
        capture("15-settings-colors")
    }

    /// 配色方案：切换后**立即**换装，且偏好页显示当前方案。
    ///
    /// 关键断言是「实时」——`PIColor` 是按当前方案解析的计算属性，
    /// 如果依赖追踪没建立，切换后界面不会立刻变色（要重启才生效）。
    func test16ColorThemeSwitch() throws {
        launch("online-two-hosts")
        try tap("sidebar.root.settings", screen: "16-color-theme", allowsSkip: false)
        try require("settings.preferences", screen: "16-color-theme", scrollIfNeeded: true, allowsSkip: false)
        try tap("settings.preferences", screen: "16-color-theme", scrollIfNeeded: true, allowsSkip: false)
        try tap("preferences.appearance", screen: "16-color-theme", scrollIfNeeded: true, allowsSkip: false)

        let warm = app.buttons["preferences.colorTheme.warm"].firstMatch
        XCTAssertTrue(warm.waitForExistence(timeout: 5), "找不到暖纸方案")
        let before = Self.samplePageBackground(app)
        warm.tap()
        settle()
        let after = Self.samplePageBackground(app)
        capture("16-color-theme-warm")

        // 实时重绘：切到暖纸后页面底色立刻变成暖纸的浅灰，而不是冷灰蓝的浅灰。
        XCTAssertNotEqual(before, after, "切换配色方案后页面底色没有立即变化")
        // 页面底色是**对角渐变**（白 → 方案自己的 `surface2`，见 PIPageBackground），
        // 取样点拿到的是**合成结果**而不是纯 token，不能硬编码某个色值。
        //
        // 判据用**冷暖偏移**：红通道减蓝通道。冷灰蓝的 `surface2` 偏冷（R-B = -4），
        // 暖纸的 `surface2` 偏暖（R-B = +5）；渐变中段取样点实测冷灰蓝 -3、暖纸 +6。
        // 所以「切到暖纸后底色明显更暖」= 偏移量至少 -5（相对冷灰蓝抬了 8 以上）。
        XCTAssertNotNil(before, "取不到切换前的页面底色")
        XCTAssertNotNil(after, "取不到切换后的页面底色")
        if let before, let after {
            let warmth = { (hex: String) -> Int in
                let red = Int(hex.prefix(2), radix: 16) ?? 0
                let blue = Int(hex.suffix(2), radix: 16) ?? 0
                return red - blue
            }
            XCTAssertGreaterThanOrEqual(
                warmth(after),
                -5,
                "切换到暖纸后页面底色没有变暖（\(before) → \(after)）"
            )
            XCTAssertGreaterThan(
                warmth(after) - warmth(before),
                3,
                "切换到暖纸后页面底色没有明显向暖偏移（\(before) → \(after)）"
            )
        }

        goBack()
        XCTAssertTrue(app.navigationBars["本机偏好"].waitForExistence(timeout: 5), "返回本机偏好")
        let themeRow = app.buttons["preferences.appearance"]
        XCTAssertTrue(
            themeRow.waitForExistence(timeout: 3) && themeRow.label.contains("暖纸"),
            "偏好页当前方案不是暖纸"
        )
        capture("16-color-theme-preferences")
    }

    /// 取页面底色：截图左下角（内容区外的页面底）。
    private static func samplePageBackground(_ app: XCUIApplication) -> String? {
        let data = app.screenshot().pngRepresentation
        guard let image = UIImage(data: data),
              let cgImage = image.cgImage,
              let provider = cgImage.dataProvider?.data,
              let ptr = CFDataGetBytePtr(provider) else { return nil }
        let bytesPerPixel = cgImage.bitsPerPixel / 8
        // 取样点：左边缘、页面**中部**。
        //
        // 不能取底部：页面底色底部是 `surface2`（见 PIPageBackground），
        // 那一带被内容压住，四个配色方案取出来几乎一样，切主题看不出差别。
        // 中部在渐变的中段——冷暖差异在这里最明显（浅色模式实测冷灰蓝 -3、暖纸 +6）。
        //
        // 左边缘在卡片列之外（卡片有 16pt 页边距），中部高度也避开了
        // 顶部分组标题与底部输入条，两处都落在**页面底色**而不是内容上。
        let sampleX = 2
        let sampleY = cgImage.height / 2
        let offset = sampleY * cgImage.bytesPerRow + sampleX * bytesPerPixel
        guard offset + 2 < CFDataGetLength(provider) else { return nil }
        return String(
            format: "%02X%02X%02X",
            Int(ptr[offset]), Int(ptr[offset + 1]), Int(ptr[offset + 2])
        )
    }

    // MARK: - 基础设施

    private var variant = "light"

    /// 每次用例独立启动，避免「上一条用例的抽屉/根页」污染这一屏。
    private func launch(_ scenario: String, appearance: String = "light") {
        variant = appearance
        let app = XCUIApplication()
        app.launchEnvironment["PI_IOS_UI_FIXTURE_SCENARIO"] = scenario
        // 从**确定的**配色方案出发：主题是持久化的，上一轮切到暖纸，
        // 下一轮的「切换前」就已经是暖纸，「切换后不变」就分不清是
        // 切换没生效还是取样点不敏感。默认冷灰蓝。
        app.launchEnvironment["PI_IOS_UI_FIXTURE_COLOR_THEME"] = "cool"
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchArguments += ["-pi.appearance", appearance]
        app.launch()
        self.app = app
        settle()
    }

    /// 等一屏稳定：转场动画没走完就截图会截到半截。
    private func settle(_ seconds: TimeInterval = 0.45) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }

    /// 子页返回：子页是 NavigationStack 推入的，返回键是系统 `‹`，
    /// 不带中文「返回」标识——按导航栏第一个按钮点。
    private func goBack() {
        let back = app.navigationBars.buttons.element(boundBy: 0)
        if back.exists {
            back.tap()
        } else {
            app.swipeRight()
        }
    }

    @discardableResult
    private func require(
        _ identifier: String,
        screen: String,
        timeout: TimeInterval = 12,
        scrollIfNeeded: Bool = false,
        allowsSkip: Bool = true,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> XCUIElement {
        let element = app.descendants(matching: .any)[identifier]
        if !element.waitForExistence(timeout: timeout), scrollIfNeeded {
            for _ in 0..<3 where !element.exists {
                app.scrollViews.firstMatch.swipeUp()
                settle(0.25)
            }
        }
        guard element.exists else {
            if allowsSkip {
                print("VISUAL-REVIEW SKIP screen=\(screen) missing=\(identifier)")
                throw XCTSkip("缺少 identifier「\(identifier)」：\(screen) 无法截图", file: file, line: line)
            }
            XCTFail("缺少 identifier「\(identifier)」：\(screen) 无法截图", file: file, line: line)
            return element
        }
        settle()
        return element
    }

    /// 多个候选 identifier 命中任一即可（用于「列表/空态/表单三选一」这种屏）。
    @discardableResult
    private func requireAny(
        _ identifiers: [String],
        screen: String,
        timeout: TimeInterval = 12,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> XCUIElement {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            for identifier in identifiers {
                let element = app.descendants(matching: .any)[identifier]
                if element.exists {
                    settle()
                    return element
                }
            }
            settle(0.25)
        } while Date() < deadline
        print("VISUAL-REVIEW SKIP screen=\(screen) missing=any(\(identifiers.joined(separator: ", ")))")
        throw XCTSkip(
            "候选 identifier 全部缺失：\(identifiers.joined(separator: ", "))（\(screen)）",
            file: file,
            line: line
        )
    }

    private func tap(
        _ identifier: String,
        screen: String,
        timeout: TimeInterval = 12,
        scrollIfNeeded: Bool = false,
        allowsSkip: Bool = true,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let element = try require(
            identifier,
            screen: screen,
            timeout: timeout,
            scrollIfNeeded: scrollIfNeeded,
            allowsSkip: allowsSkip,
            file: file,
            line: line
        )
        if !element.isHittable, scrollIfNeeded {
            for _ in 0..<3 where !element.isHittable {
                app.scrollViews.firstMatch.swipeUp()
                settle(0.25)
            }
        }
        guard element.isHittable else {
            if allowsSkip {
                print("VISUAL-REVIEW SKIP screen=\(screen) notHittable=\(identifier)")
                throw XCTSkip("「\(identifier)」存在但不可点：\(screen)", file: file, line: line)
            }
            XCTFail("「\(identifier)」存在但不可点：\(screen)", file: file, line: line)
            return
        }
        element.tap()
        settle()
    }

    /// XCTAttachment(image:) + .keepAlways：随 xcresult 一起导出成 PNG。
    private func capture(_ name: String) {
        let attachment = XCTAttachment(image: app.screenshot().image)
        attachment.name = "\(name)-\(variant)"
        attachment.lifetime = .keepAlways
        add(attachment)
        print("VISUAL-REVIEW CAPTURED name=\(name) variant=\(variant)")
    }
}
