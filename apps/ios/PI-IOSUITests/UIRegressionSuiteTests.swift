import XCTest
import UIKit

/// Executable coverage for `docs/qa/ui-regression-suite.md`.
///
/// The suite is intentionally split into a small number of scenario-based tests so
/// one fixture launch can cover the related cases without changing App code.
final class UIRegressionSuiteTests: XCTestCase {
    private var app: XCUIApplication!
    private let evidenceDirectory = "/tmp/pi-ui-regression-evidence"

    override func setUpWithError() throws {
        continueAfterFailure = true
        app = XCUIApplication()
        addUIInterruptionMonitor(withDescription: "System alerts") { alert in
            for label in ["允许", "Allow", "好", "OK"] where alert.buttons[label].exists {
                alert.buttons[label].tap()
                return true
            }
            return false
        }
    }

    override func tearDownWithError() throws {
        UIPasteboard.general.string = nil
        app?.terminate()
    }

    // MARK: - Navigation and settings

    func testG01EmptyState() {
        // 用空夹具隔离模拟器上可能残留的 state-v1.json（G-01 的前提是干净首启）。
        launch("empty-state")
        expect("G-01", app.navigationBars["设置"].waitForExistence(timeout: 8), "首屏为设置")
        expect("G-01", app.buttons["打开侧边栏"].exists, "左上角菜单可打开")
        expect("G-01", text("还没有服务器"), "服务器空态")
        expect("G-01", text("添加服务器"), "添加入口")
        expect("G-01", textContaining("还没有服务器"), "无服务器连接说明")
        // 契约 §5.1 / Q9：撤销配对归服务器域，在服务器列表页的「当前连接」分组里；
        // 空态没有当前主机，所以设置根不出现这一行（SET-04 覆盖有主机时的行为）。
        expect("G-01", !app.descendants(matching: .any)["servers.revokePairing"].exists, "空态不出现撤销配对行")
        snapshot("G-01", step: 1)
    }

    func testG02RootNavigation() {
        launch("online-two-sessions", closeSidebar: false)
        expect("G-02", app.buttons["sidebar.close"].waitForExistence(timeout: 8), "夹具启动时侧边栏打开")
        expect("G-02", app.buttons["切换服务器"].exists, "侧边栏 host 切换器")
        expect("G-02", text("Fixture Online PI-adaptor"), "当前 host 名")

        let conversationRoot = app.buttons["sidebar.root.conversation"]
        let projectsRoot = app.buttons["sidebar.root.projects"]
        let settingsRoot = app.buttons["sidebar.root.settings"]
        expect("G-02", !conversationRoot.exists && projectsRoot.exists && settingsRoot.exists, "会话从列表打开，不重复设置根入口")
        expect("G-02", app.buttons["sidebar.tasks"].exists && !projectsRoot.isSelected && !settingsRoot.isSelected, "会话中保留任务中心")
        let newSession = app.buttons["sidebar.newSession"]
        expect("G-02", newSession.exists && newSession.label == "新建任务", "底部只有新建任务一个主操作")
        expect("G-02", !app.staticTexts["先选择项目（作为工作区）"].exists, "新建会话不带重复说明")

        app.buttons["sidebar.close"].tap()
        expect("G-02", app.buttons["sidebar.close"].waitForNonExistence(timeout: 5), "关闭按钮收起侧边栏")

        openRoot("项目")
        expect("G-02", app.navigationBars["项目"].exists, "项目根页")
        expect("G-02", app.buttons["projects.add"].exists, "项目页右上加号")
        app.buttons["打开侧边栏"].tap()
        expect("G-02", projectsRoot.waitForExistence(timeout: 5) && projectsRoot.isSelected, "项目根入口单选")
        expect("G-02", !settingsRoot.isSelected, "切换后只选中项目")
        app.buttons["sidebar.close"].tap()
        openRoot("设置")
        expect("G-02", app.navigationBars["设置"].exists, "设置根页")
        openSession("S1", title: "Fixture S1 Alpha")
        expect("G-02", app.navigationBars["会话"].exists || app.navigationBars["Fixture S1 Alpha"].exists, "会话根页")
        snapshot("G-02", step: 1)
    }

    /// 覆盖 SET-01/02/03/05/06/07。
    func testSettingsCases() {
        launch("online-host-unit-active")
        openSettings()
        // 定稿 IA（契约 §5.1）：设置根 = 当前连接摘要（读）+ 三行目录。
        expect("SET-01", text("当前连接"), "当前连接摘要区")
        expect("SET-01", text("管理"), "管理目录组")
        expect("SET-01", text("服务器") && text("本机偏好") && text("运行日志"), "设置根三行目录")
        expect(
            "SET-01",
            !text("模型服务") && !text("全局 Skill") && !text("外观")
                && !text("离线缓存上限") && !text("更新提醒")
                && !text("模型元数据") && !text("默认模型")
                && !app.buttons["settings.extensions"].exists,
            "设置根不再承载模型、能力与本机偏好"
        )
        expect("SET-01", text("在线"), "在线状态")
        expect("SET-01", text("active"), "systemd active")
        let actualVersion = app.descendants(matching: .any)["settings.hostVersion"]
        expect(
            "SET-07",
            actualVersion.waitForExistence(timeout: 5) && actualVersion.label == "vfixture-only",
            "连接状态卡显示实际版本"
        )
        let mismatch = app.descendants(matching: .any)["settings.runtimeVersionMismatch"].firstMatch
        scrollUntilHittable(mismatch)
        expect("SET-07", mismatch.waitForExistence(timeout: 5), "版本不匹配行")
        // 期望版本随发布包变化，这里只校验「展示了期望 pi-adaptor X.Y.Z」的结构，
        // 不写死具体版本号（写死会在每次升版后误报）。
        let showsExpectedVersion = mismatch.label.range(
            of: #"期望 pi-adaptor \d+\.\d+\.\d+"#,
            options: .regularExpression
        ) != nil
        expect(
            "SET-07",
            showsExpectedVersion && mismatch.label.contains("实际 Fixture Lifecycle fixture-only"),
            "版本不匹配展示期望与实际版本"
        )
        expect("SET-07", mismatch.label.contains("重新安装") && mismatch.isHittable, "整行提供重新安装入口")
        mismatch.tap()
        expect("SET-07", app.navigationBars["安装 PI-adaptor"].waitForExistence(timeout: 5), "重新安装进入安装页")
        app.buttons["BackButton"].tap()
        expect("SET-07", app.navigationBars["设置"].waitForExistence(timeout: 5), "从安装页返回设置")
        expect("SET-07", app.descendants(matching: .any)["settings.runtimeVersionMismatch"].exists, "版本不匹配稳定标识")
        expect("SET-07", text("在线"), "版本不匹配时仍显示在线状态")
        expect("SET-01", app.descendants(matching: .any)["settings.connectionState"].exists, "连接状态卡稳定标识")
        expect("SET-01", !app.descendants(matching: .any)["settings.restartCommand"].exists, "在线时不显示重启命令")
        expect(
            "SET-01",
            !app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "自动重连")).firstMatch.exists,
            "不显示已删除的自动重连说明"
        )
        snapshot("SET-01", step: 1)
        snapshot("SET-07", step: 1)

        let unit = app.descendants(matching: .any)["settings.hostUnit"].firstMatch
        if unit.waitForExistence(timeout: 5) {
            unit.tap()
            expect("SET-06", text("查询中") || unit.label.contains("查询中") || unit.label.contains("active"), "点击后出现查询态")
            let settled = NSPredicate(format: "NOT (label CONTAINS[c] %@) AND NOT (label CONTAINS[c] %@)", "查询中", "未查询")
            let expectation = XCTNSPredicateExpectation(predicate: settled, object: unit)
            _ = XCTWaiter.wait(for: [expectation], timeout: 5)
            expect("SET-06", unit.label.contains("active"), "查询最终回到 active")
        } else {
            expect("SET-06", false, "systemd 行可见")
        }

        launch("online-host-unit-stopped")
        openSettings()
        expect(
            "SET-05",
            app.descendants(matching: .any)["settings.connectionState"].exists && text("未连接"),
            "离线连接状态卡"
        )
        let restart = app.descendants(matching: .any)["settings.restartCommand"]
        expect(
            "SET-05",
            restart.waitForExistence(timeout: 5) && restart.label.contains("systemctl --user restart pi-adaptor.service"),
            "离线重启命令与稳定标识"
        )
        expect("SET-05", text("inactive"), "systemd inactive")
        snapshot("SET-05", step: 1)

        launch("online-two-hosts")
        openSettings()
        // 契约 §5.1：外观在本机偏好之下，是独立子页而非浮层。
        openListRow("本机偏好", requireExact: false)
        expect("SET-02", app.navigationBars["本机偏好"].waitForExistence(timeout: 5), "进入本机偏好")
        let appearance = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "外观")).firstMatch
        expect("SET-02", appearance.waitForExistence(timeout: 5), "外观行")
        appearance.tap()
        expect("SET-02", app.navigationBars["外观"].waitForExistence(timeout: 5), "进入外观子页")
        expect("SET-02", text("跟随系统") && text("浅色") && text("深色"), "三种外观")
        app.buttons["preferences.appearance.dark"].firstMatch.tap()
        snapshot("SET-02", step: 1)
        goBack()
        expect("SET-02", appearance.waitForExistence(timeout: 3) && appearance.label.contains("深色"), "外观行显示深色")
        app.terminate()
        launch("online-two-hosts")
        openSettings()
        openListRow("本机偏好", requireExact: false)
        let appearanceAfterRestart = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "外观")).firstMatch
        scrollUntilHittable(appearanceAfterRestart)
        expect("SET-02", appearanceAfterRestart.label.contains("深色"), "重启后保留深色")
        appearanceAfterRestart.tap()
        app.buttons["preferences.appearance.system"].firstMatch.tap()
        goBack()
        expect("SET-02", appearanceAfterRestart.waitForExistence(timeout: 3) && appearanceAfterRestart.label.contains("跟随系统"), "可切回跟随系统")

        launch("offline-cache-205")
        openSettings()
        scrollUntil(text: "离线缓存上限")
        // 缓存上限现在在本机偏好之下（契约 §5.1），且是独立子页而非浮层。
        openListRow("本机偏好", requireExact: false)
        expect("SET-03", app.navigationBars["本机偏好"].waitForExistence(timeout: 5), "进入本机偏好")
        let cacheLimit = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "离线缓存上限")).firstMatch
        expect("SET-03", cacheLimit.waitForExistence(timeout: 5), "缓存上限行")
        cacheLimit.tap()
        expect("SET-03", app.navigationBars["离线缓存上限"].waitForExistence(timeout: 5), "进入缓存上限子页")
        expect("SET-03", text("100 轮") && text("200 轮") && text("500 轮") && text("1000 轮"), "缓存四档以轮次计")
        expect("SET-03", !text("100 条") && !text("200 条"), "不显示旧 item 条数单位")
        app.buttons["preferences.cacheLimit.100"].firstMatch.tap()
        expect("SET-03", app.staticTexts["100 轮"].waitForExistence(timeout: 5), "缓存上限已更新")
        snapshot("SET-03", step: 1)

    }

    func testModelCatalogSettingsEntry() {
        launch("empty-state")
        openSettings()

        // 「模型元数据」在「设置 › 服务器 › 模型服务」之下（契约 §5.1）。
        openServersPage()
        expect("MDL-META", app.navigationBars["服务器"].waitForExistence(timeout: 5), "进入服务器")
        let modelsEntry = app.buttons["servers.models"].firstMatch
        expect("MDL-META", modelsEntry.waitForExistence(timeout: 8), "模型服务入口")
        modelsEntry.tap()
        expect("MDL-META", app.navigationBars["模型服务"].waitForExistence(timeout: 5), "进入模型服务")

        let advanced = app.descendants(matching: .any)["models.advanced"].firstMatch
        scrollUntilHittable(advanced)
        advanced.tap()
        let row = app.descendants(matching: .any)["models.catalog"].firstMatch
        scrollUntilHittable(row)
        expect("MDL-META", row.waitForExistence(timeout: 8), "模型元数据入口")
        expect("MDL-META", textContaining("内置快照"), "入口显示内置快照来源")
        row.tap()

        expect("MDL-META", app.navigationBars["模型元数据"].waitForExistence(timeout: 5), "进入模型元数据")
        expect("MDL-META", app.buttons["modelsCatalog.update"].waitForExistence(timeout: 5), "立即更新按钮")

        let coverage = app.descendants(matching: .any)["modelsCatalog.coverage"]
        expect(
            "MDL-META",
            coverage.waitForExistence(timeout: 8) && coverage.label.contains("个服务"),
            "展示目录覆盖范围"
        )
        let source = app.descendants(matching: .any)["modelsCatalog.source"]
        expect("MDL-META", source.exists && source.label.contains("内置快照"), "展示内置快照来源")

        let reset = app.buttons["modelsCatalog.reset"]
        expect("MDL-META", reset.exists && !reset.isEnabled, "内置快照时恢复按钮禁用")
    }

    func testUpdateRemindersCanBeDisabledAndEnabledAfterAuthorization() {
        launch("online-host-unit-active")
        openSettings()
        openListRow("本机偏好", requireExact: false)
        openListRow("任务提醒", requireExact: false)
        let toggle = app.switches["preferences.updateReminders.toggle"]
        scrollUntilHittable(toggle)
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        if toggle.value as? String == "0" { tapSwitch(toggle) }
        XCTAssertEqual(toggle.value as? String, "1")
        tapSwitch(toggle)
        XCTAssertEqual(toggle.value as? String, "0")

        launch("online-host-unit-active")
        openSettings()
        openListRow("本机偏好", requireExact: false)
        openListRow("任务提醒", requireExact: false)
        let restored = app.switches["preferences.updateReminders.toggle"]
        scrollUntilHittable(restored)
        XCTAssertTrue(restored.waitForExistence(timeout: 5))
        XCTAssertEqual(restored.value as? String, "0")
        tapSwitch(restored)
        XCTAssertEqual(restored.value as? String, "1")
    }

    func testSettingsRevokePairing() {
        launch("online-two-sessions")
        openSettings()
        // 契约 §5.1 / Q9：撤销配对在服务器列表页的「当前连接」分组里。
        app.buttons["settings.servers"].firstMatch.tap()
        // PIDangerRow 用 .accessibilityElement(children: .combine) 合并整行，
        // 合并后的元素类型不一定是 button，按 any 匹配才稳。
        let revoke = app.descendants(matching: .any)["servers.revokePairing"].firstMatch
        scrollUntilHittable(revoke)
        expect("SET-04", revoke.waitForExistence(timeout: 5), "撤销配对入口")
        revoke.tap()
        // 契约 §4：破坏性确认统一为系统 alert，取消/确认都有稳定标识。
        expect("SET-04", app.alerts["撤销本机配对？"].waitForExistence(timeout: 5), "确认框")
        expect(
            "SET-04",
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "将清除本机的配对记录与设备凭证。")).firstMatch.exists,
            "确认框后果"
        )
        expect("SET-04", app.buttons["servers.revokePairing.confirm"].firstMatch.exists, "确认框显示撤销操作")
        app.buttons["servers.revokePairing.cancel"].firstMatch.tap()
        expect("SET-04", hostRow("Fixture Online PI-adaptor").label.contains("已配对"), "取消后仍配对")
        revoke.tap()
        app.buttons["servers.revokePairing.confirm"].firstMatch.tap()
        let unpaired = NSPredicate(format: "NOT (label CONTAINS %@)", "已配对")
        let unpairedExpectation = XCTNSPredicateExpectation(
            predicate: unpaired,
            object: hostRow("Fixture Online PI-adaptor")
        )
        expect("SET-04", XCTWaiter.wait(for: [unpairedExpectation], timeout: 8) == .completed, "确认后取消配对")
        snapshot("SET-04", step: 1)
    }

    // MARK: - Servers and installation

    func testServerFormValidationAndVisibility() {
        launch("empty-state")
        expect("SRV-01", app.navigationBars["设置"].waitForExistence(timeout: 8), "空状态设置页")
        // 契约 §5.5：无主机时「服务器」目录行不出现（避免同一件事两个入口），
        // 添加入口只在服务器页内。
        expect("SRV-01", !app.buttons["settings.servers"].exists, "无主机时不出现服务器目录行")
        expect("SRV-01", text("还没有服务器"), "空态说明")
        openListRow("本机偏好", requireExact: false)
        goBack()
        openListRow("运行日志", requireExact: false)
        goBack()
        // 空主机时从摘要区进入服务器页
        let addServer = app.buttons["settings.addServer"].firstMatch
        expect("SRV-01", addServer.waitForExistence(timeout: 5), "空态添加入口")
        addServer.tap()
        // 契约 §5.1：设置根的「添加服务器」先进服务器列表页，
        // 列表页里的「添加服务器」才进新增表单。
        expect("SRV-01", app.navigationBars["服务器"].waitForExistence(timeout: 5), "进入服务器列表页")
        let addServerInList = app.buttons["servers.addServer"].firstMatch
        expect("SRV-01", addServerInList.waitForExistence(timeout: 5), "服务器列表页添加入口")
        addServerInList.tap()
        expect("SRV-01", app.navigationBars["服务器"].waitForExistence(timeout: 5), "进入新增服务器")
        let save = app.buttons["servers.saveAndTest"].firstMatch
        scrollUntilHittable(save)
        save.tap()
        expect("SRV-01", text("请填写服务器地址"), "地址必填")
        expect("SRV-01", text("请填写用户名"), "用户名必填")
        expect("SRV-01", text("请填写服务器密码"), "密码必填")
        expect("SRV-01", !text("正在测试连接"), "校验失败不发请求")

        let address = app.textFields["192.168.1.10"].firstMatch
        expect("SRV-01", address.waitForExistence(timeout: 5), "地址输入框")
        address.tap()
        address.typeText("ssh://example.com")
        dismissKeyboard()
        scrollUntilHittable(save)
        save.tap()
        expect("SRV-01", text("只填主机名或 IP，不要包含协议前缀"), "协议前缀被拒绝")

        replace(address, with: "example.com")
        let port = app.textFields["22"].firstMatch
        let username = app.textFields["pi"].firstMatch
        replace(port, with: "70000")
        dismissKeyboard()
        scrollUntilHittable(save)
        save.tap()
        expect("SRV-01", text("端口需为 1–65535 之间的整数"), "非法端口")
        expect("SRV-01", text("请填写用户名"), "用户名仍为空")
        replace(port, with: "22")
        replace(username, with: "pi")
        dismissKeyboard()
        scrollUntilHittable(save)
        save.tap()
        expect("SRV-01", text("请填写服务器密码"), "只剩密码错误")
        snapshot("SRV-01", step: 1)

        // 新增表单的私钥入口与普通非法文本：保留原 PrivateKeyImportUITests 的独立场景。
        switchToPrivateKey()
        expect("SRV-04", app.buttons["servers.pickKey"].waitForExistence(timeout: 5), "新增页选择私钥文件入口")
        let newKeyPaste = app.buttons["servers.pasteKey"].firstMatch
        scrollUntilHittable(newKeyPaste)
        expect("SRV-04", newKeyPaste.waitForExistence(timeout: 5), "新增页粘贴私钥入口")
        newKeyPaste.tap()
        let newKeyEditor = app.textViews["servers.pasteKey.text"]
        expect("SRV-04", newKeyEditor.waitForExistence(timeout: 5), "新增页私钥文本输入")
        newKeyEditor.tap()
        newKeyEditor.typeText("not-a-private-key")
        app.buttons["servers.pasteKey.import"].tap()
        let newKeyError = app.staticTexts["servers.pasteKey.error"]
        let newKeyMessage = NSPredicate(format: "label CONTAINS %@", "没有找到私钥块")
        let newKeyExpectation = XCTNSPredicateExpectation(predicate: newKeyMessage, object: newKeyError)
        expect(
            "SRV-04",
            XCTWaiter.wait(for: [newKeyExpectation], timeout: 3) == .completed,
            "新增页普通非法文本显示稳定错误标识与具体原因"
        )
        expect("SRV-04", newKeyEditor.exists, "新增页校验失败时弹层不关闭")
        app.buttons["取消"].firstMatch.tap()
        expect("SRV-04", app.navigationBars["服务器"].waitForExistence(timeout: 5), "新增页取消私钥粘贴")

        // 新增表单在服务器列表页之下，返回一次先回列表页，再返回才回设置根。
        goBack()
        expect("SRV-05", app.buttons["servers.addServer"].firstMatch.waitForExistence(timeout: 5), "返回服务器列表页")
        goBack()
        expect("SRV-05", app.navigationBars["设置"].waitForExistence(timeout: 5), "返回设置")
        launch("offline-two-hosts")
        openSettings()
        // 有主机时设置根显示「服务器」目录行，添加入口在服务器列表页里。
        app.buttons["settings.servers"].firstMatch.tap()
        app.buttons["servers.addServer"].firstMatch.tap()
        expect("SRV-05", app.navigationBars["服务器"].waitForExistence(timeout: 5), "新增服务器页")
        expect("SRV-05", !text("主机指纹") && !text("PI-adaptor 连接") && !app.staticTexts["servers.pi.version"].exists && !text("危险操作"), "新增页隐藏已有主机区块")
        goBack()
        let host = hostRow("Fixture PI-adaptor B")
        expect("SRV-05", host.waitForExistence(timeout: 5), "已有 host 行")
        host.tap()
        expect("SRV-05", app.navigationBars["服务器"].waitForExistence(timeout: 5), "编辑服务器页")
        // 这台 host 用私钥认证；先切到密码认证，才能验证「留空沿用」写进了占位符。
        app.buttons["密码"].firstMatch.tap()
        expect(
            "SRV-05",
            app.secureTextFields["servers.password"].waitForExistence(timeout: 5)
                && app.secureTextFields["servers.password"].placeholderValue == "留空沿用已保存凭证",
            "沿用已保存凭证写进占位符"
        )
        scrollUntil(text: "主机指纹")
        expect("SRV-05", text("主机指纹") && text("PI-adaptor 连接") && text("危险操作"), "编辑页显示已有主机区块")
        let piVersionRow = app.staticTexts["servers.pi.version"].firstMatch
        scrollUntilHittable(piVersionRow)
        expect("SRV-05", piVersionRow.exists && piVersionRow.label.contains("未连接"), "未连接时 Pi 版本展示未连接")
        expect("SRV-05", !app.buttons["servers.pi.check"].exists && !app.buttons["servers.pi.upgrade"].exists, "不再显示独立 Pi CLI 查询/升级操作")

        switchToPrivateKey()
        let paste = app.buttons["servers.pasteKey"].firstMatch
        scrollUntilHittable(paste)
        expect("SRV-04", paste.waitForExistence(timeout: 5), "粘贴私钥入口")
        paste.tap()
        expect("SRV-04", app.navigationBars["粘贴私钥"].waitForExistence(timeout: 5), "粘贴私钥弹层")
        expect("SRV-04", text("私钥全文（以 -----BEGIN 开头）"), "私钥全文标题")
        let editor = app.textViews["servers.pasteKey.text"]
        expect("SRV-04", editor.waitForExistence(timeout: 5), "私钥文本输入")
        app.buttons["servers.pasteKey.import"].tap()
        expect("SRV-04", app.staticTexts["先粘贴私钥全文。"].waitForExistence(timeout: 3), "空私钥错误")
        editor.tap()
        editor.typeText("PuTTY-User-Key-File-3: ssh-ed25519")
        app.buttons["servers.pasteKey.import"].tap()
        expect("SRV-04", app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "PuTTY")).firstMatch.waitForExistence(timeout: 3), "PPK 错误")
        expect("SRV-04", editor.exists, "错误时弹层不关闭")
        app.buttons["取消"].firstMatch.tap()
        expect("SRV-04", app.navigationBars["服务器"].waitForExistence(timeout: 5), "取消返回服务器")
        expect("SRV-04", app.staticTexts["servers.keyFileName"].label == "未选择文件", "私钥仍为空")
        snapshot("SRV-04", step: 1)

        let delete = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "删除这台服务器")).firstMatch
        scrollUntilHittable(delete)
        delete.tap()
        expect("SRV-06", text("删除「Fixture PI-adaptor B」的本机记录？"), "删除确认标题")
        expect("SRV-06", textContaining("只清本机记录") && textContaining("不会撤销服务器授权"), "本机删除后果")
        // 契约 §4：破坏性确认统一为系统 alert，取消/确认都有稳定标识。
        expect("SRV-06", app.buttons["servers.delete.confirm"].firstMatch.exists, "确认框显示删除操作")
        app.buttons["servers.delete.cancel"].firstMatch.tap()
        expect("SRV-06", app.navigationBars["服务器"].exists, "取消后仍在编辑页")
        delete.tap()
        app.buttons["servers.delete.confirm"].firstMatch.tap()
        // 删除的是服务器列表页里的行，删完回列表页（设置根的服务器目录行也随最后
        // 一台主机被删而消失，所以这里断言列表页）。
        expect("SRV-06", app.buttons["servers.addServer"].firstMatch.waitForExistence(timeout: 8), "删除后返回服务器列表页")
        expect("SRV-06", hostRow("Fixture PI-adaptor B").waitForNonExistence(timeout: 5), "删除后行消失")
        snapshot("SRV-06", step: 1)

        launch("online-two-sessions")
        openSettings()
        // 在线 host 在服务器列表页里，不在设置根。
        app.buttons["settings.servers"].firstMatch.tap()
        let onlineHost = hostRow("Fixture Online PI-adaptor")
        expect("SRV-05", onlineHost.waitForExistence(timeout: 5), "在线 host 行")
        onlineHost.tap()
        expect("SRV-05", app.navigationBars["服务器"].waitForExistence(timeout: 5), "在线服务器页")
        let onlinePiVersion = app.staticTexts["servers.pi.version"].firstMatch
        scrollUntilHittable(onlinePiVersion)
        expect("SRV-05", onlinePiVersion.exists && onlinePiVersion.label.contains("1.6.0"), "在线时展示 PI-adaptor 返回的 Pi 版本")
    }

    func testInstallValidationAndFailurePages() {
        launch("offline-two-hosts")
        openInstall()
        expect("INS-01", text("目标服务器") && text("安装参数"), "安装分组与目标服务器卡")
        let field = app.textFields["installHost.port"].firstMatch
        expect("INS-01", field.waitForExistence(timeout: 5), "端口输入")
        replace(field, with: "")
        let start = app.buttons["installHost.start"]
        expect("INS-01", !start.isEnabled, "空端口禁用开始安装")
        expect("INS-01", text("安装必须填写 PI-adaptor 常驻端口"), "空端口提示")
        replace(field, with: "99999")
        expect("INS-01", text("端口需为 1–65535 之间的整数（留空表示只测 SSH）"), "非法端口提示")
        replace(field, with: "44271")
        expect("INS-01", start.isEnabled, "合法端口允许安装")
        expect("INS-01", text("强制重装") && text("安装日志"), "安装操作")
        snapshot("INS-01", step: 1)

        let log = app.buttons["installHost.log"]
        scrollUntilHittable(log)
        log.tap()
        expect("INS-05", app.navigationBars["安装日志"].waitForExistence(timeout: 5), "安装日志弹层")
        expect(
            "INS-05",
            textContaining("正在读取日志") || text("日志读取失败"),
            "日志读取三态"
        )
        app.buttons["刷新"].firstMatch.tap()
        app.buttons["完成"].firstMatch.tap()
        expect("INS-05", app.navigationBars["安装 PI-adaptor"].waitForExistence(timeout: 5), "关闭后安装页")

        goBack()
        expect("G-03", app.navigationBars["服务器"].waitForExistence(timeout: 5), "安装页返回服务器")
        goBack()
        // 契约 §5.1：服务器详情页在服务器列表页之下，再返回一次才回设置根。
        expect("G-03", app.buttons["servers.addServer"].firstMatch.waitForExistence(timeout: 5), "服务器返回服务器列表页")
        goBack()
        expect("G-03", app.navigationBars["设置"].waitForExistence(timeout: 5), "服务器列表页返回设置")
        snapshot("G-03", step: 1)

        // INS-02/03/04 的失败页断言由 `InstallRecoveryUITests` 独占维护：
        // 同一夹具、同一页面，原先在这里再启动三次 App 属于纯重复。
    }

    // MARK: - Models, providers, and skills

    func testConfiguredProviderModelUpdate() {
        launch("online-model-update")
        openSettings()
        openServersPage()
        openListRow("模型服务", requireExact: false)
        let provider = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Alpha Models")).firstMatch
        expect("MDL-08", provider.waitForExistence(timeout: 5), "Alpha Models 服务行")
        provider.tap()
        expect("MDL-08", app.navigationBars["模型服务详情"].waitForExistence(timeout: 5), "已配置服务详情")
        expect("MDL-08", textContaining("2 个模型"), "详情模型计数")
        expect("MDL-08", text("Alpha Pro") && text("Alpha Mini"), "每个模型独立成行")

        let editMini = app.buttons["models.provider.editModel.alpha-mini"]
        let setMiniDefault = app.buttons["models.provider.setDefault.alpha-mini"]
        let setProDefault = app.buttons["models.provider.setDefault.alpha-pro"]
        expect("MDL-08", editMini.exists && editMini.label == "编辑模型", "编辑按钮文案")
        expect("MDL-08", setMiniDefault.exists && setMiniDefault.label == "设为默认", "默认按钮文案")
        expect("MDL-08", !setProDefault.exists, "编辑前默认模型为 Alpha Pro")
        expect("MDL-08", !textContaining("只改这一个模型") && !textContaining("本机记录"), "详情省略重复说明")
        expect("MDL-08", app.descendants(matching: .any)["models.provider.delete"].waitForExistence(timeout: 5), "删除入口标识")

        scrollUntilHittable(editMini)
        editMini.tap()
        expect("MDL-08", app.navigationBars["编辑模型"].waitForExistence(timeout: 5), "单模型编辑表单")
        expect("MDL-08", text("alpha-mini"), "模型 ID 只读展示")
        let updatedName = "Alpha Mini Next"
        let displayName = app.textFields["模型显示名"].firstMatch
        expect("MDL-08", displayName.waitForExistence(timeout: 5), "显示名字段")
        replaceText(displayName, with: updatedName)
        let contextWindow = app.textFields["models.provider.contextWindow"]
        replaceText(contextWindow, with: "64000")
        app.buttons["models.provider.thinkingLevels"].tap()
        let highLevel = app.buttons["high"].firstMatch
        expect("MDL-08", highLevel.waitForExistence(timeout: 5), "思考档位下拉复选")
        highLevel.tap()
        app.buttons["保存这个模型"].tap()
        expect("MDL-08", app.alerts["模型服务已更新"].waitForExistence(timeout: 8), "更新成功提示")
        app.alerts["模型服务已更新"].buttons["知道了"].tap()
        snapshot("MDL-08", step: 1)
        expect("MDL-08", text(updatedName), "只更新被编辑的模型")
        expect("MDL-08", textContaining("64K ctx"), "上下文上限写入")
        expect("MDL-08", setMiniDefault.exists && !setProDefault.exists, "编辑后默认模型仍是 Alpha Pro")

        scrollUntilHittable(setMiniDefault)
        setMiniDefault.tap()
        expect("MDL-08", app.alerts["模型服务已更新"].waitForExistence(timeout: 8), "设为默认成功提示")
        app.alerts["模型服务已更新"].buttons["知道了"].tap()
        expect("MDL-08", setProDefault.waitForExistence(timeout: 5) && !setMiniDefault.exists, "默认模型切到 Alpha Mini")

        app.buttons["完成"].tap()
        expect("MDL-08", app.navigationBars["模型服务"].waitForExistence(timeout: 5), "关闭详情后回到模型服务")
        expect("MDL-08", provider.waitForExistence(timeout: 5), "更新后仍可打开服务详情")
        provider.tap()
        expect("MDL-08", app.navigationBars["模型服务详情"].waitForExistence(timeout: 5), "重新打开详情")
        expect("MDL-08", setProDefault.waitForExistence(timeout: 5) && !setMiniDefault.exists, "重开详情后默认模型仍为 Alpha Mini")
        expect("MDL-08", text("当前"), "默认模型在详情页标记为当前")
        app.buttons["完成"].tap()
        expect("MDL-08", app.navigationBars["模型服务"].waitForExistence(timeout: 5), "关闭详情")
        goBack()
        // 契约 §5.1：模型服务在服务器页之下，返回一次先回服务器列表页。
        expect("MDL-08", app.buttons["servers.models"].firstMatch.waitForExistence(timeout: 5), "回到服务器列表页")
        goBack()
        expect("MDL-08", app.navigationBars["设置"].waitForExistence(timeout: 5), "回到设置")
        expect("MDL-08", !text("默认模型"), "设置页不再重复展示默认模型")
    }

    func testModelsProvidersAndSkills() {
        launch("online-model-config")
        openSettings()
        openServersPage()
        openListRow("模型服务", requireExact: false)
        expect("MDL-01", app.navigationBars["模型服务"].waitForExistence(timeout: 5), "模型服务页")
        expect("MDL-01", text("已配置"), "已配置服务分组")
        expect("MDL-01", !text("还没有模型服务"), "有服务时隐藏空态")
        let alphaRow = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Alpha Models")).firstMatch
        expect("MDL-01", alphaRow.waitForExistence(timeout: 5), "Alpha Models 行")
        expect("MDL-01", alphaRow.label.contains("1 个模型") && !alphaRow.label.contains("https://alpha.invalid"), "服务地址收进详情")
        for removedCopy in ["点一条服务可查看详情并删除", "Base URL 填模型请求根地址", "四种线路协议", "用于模型选择器分组"] {
            expect("MDL-01", !textContaining(removedCopy), "省略重复说明 \(removedCopy)")
        }
        snapshot("MDL-01", step: 1)

        app.buttons["models.addService"].tap()
        let nameField = app.textFields["models.serviceName"]
        let baseField = app.textFields["models.baseURL"]
        let keyField = app.secureTextFields["models.apiKey"]
        scrollUntilHittable(app.buttons["models.servicePreset"])
        expect("MDL-02", nameField.value as? String == "localhost", "服务名默认 localhost")
        expect("MDL-02", baseField.value as? String == "http://localhost:8080", "Base URL 默认指向本机")
        expect("MDL-02", baseField.isEnabled && keyField.isEnabled, "API Key 与 Base URL 始终可编辑")
        let apiKeyNote = app.staticTexts["models.apiKeyNote"]
        expect("MDL-02", apiKeyNote.exists && apiKeyNote.label.contains("只存本机") && apiKeyNote.label.contains("不落盘"), "密钥归属说明")
        let fetchModels = app.buttons["models.fetchModels"]
        expect("MDL-02", fetchModels.exists && !fetchModels.isEnabled, "空 Key 禁用获取")
        expect("MDL-02", !app.buttons["models.selectAll"].exists, "获取前隐藏全选按钮")

        // MDL-03：只保留四种线路协议，没有订阅登录入口。
        expect("MDL-03", !segmentedButton("订阅账号登录").exists, "订阅账号登录已移除")
        expect("MDL-03", !textContaining("订阅"), "页面不再出现订阅相关文案")
        for protocolName in [
            "OpenAI Chat Completions",
            "OpenAI Responses",
            "Anthropic Messages",
            "Google Generative AI",
        ] {
            app.buttons["models.servicePreset"].tap()
            let option = app.buttons[protocolName].firstMatch
            expect("MDL-03", option.waitForExistence(timeout: 5), "协议选项 \(protocolName)")
            option.tap()
            expect("MDL-03", nameField.value as? String == "localhost", "\(protocolName) 下服务名保持 localhost")
            expect("MDL-03", baseField.value as? String == "http://localhost:8080", "\(protocolName) 下 Base URL 保持本机地址")
        }

        scrollUntilHittable(baseField)
        replace(baseField, with: "http://example.org/v1")
        let addressWarning = app.descendants(matching: .any)["models.baseURLWarning"].firstMatch
        expect("MDL-02", addressWarning.waitForExistence(timeout: 5) && addressWarning.label.contains("allowedHttpProviderOrigins"), "远程 HTTP 地址显示服务器配置项")

        for _ in 0..<8 { app.swipeDown() }
        expect("MDL-04", alphaRow.waitForExistence(timeout: 5), "Alpha Models 可详情")
        alphaRow.tap()
        if !app.navigationBars["模型服务详情"].waitForExistence(timeout: 2) {
            alphaRow.tap()
        }
        expect("MDL-04", app.navigationBars["模型服务详情"].waitForExistence(timeout: 5), "模型服务详情")
        expect("MDL-04", text("1 个模型"), "详情摘要")
        scrollUntil(textContaining: "200K ctx · 8192 output · 思考 off/low/high")
        expect(
            "MDL-04",
            textContaining("alpha-pro") && textContaining("200K ctx · 8192 output · 思考 off/low/high"),
            "模型参数"
        )
        expect("MDL-04", text("当前"), "默认标记")
        scrollUntilHittable(app.buttons["models.provider.delete"])
        expect("MDL-04", app.buttons["models.provider.delete"].exists, "删除区")
        snapshot("MDL-04", step: 1)
        app.buttons["models.provider.delete"].tap()
        expect("MDL-05", text("删除「Alpha Models」？"), "删除确认标题")
        expect("MDL-05", textContaining("服务器记录与本机密钥都会删除"), "删除确认正文")
        app.buttons["model.delete.cancel"].firstMatch.tap()
        expect("MDL-05", app.navigationBars["模型服务详情"].exists, "取消后停留详情")
        app.buttons["models.provider.delete"].tap()
        app.buttons["model.delete.confirm"].firstMatch.tap()
        expect("MDL-05", text("删除未完成") || text("模型服务已清理"), "删除结果可见")
        expect("MDL-05", app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Alpha Models")).firstMatch.exists, "夹具无传输时 alpha 仍在")
        snapshot("MDL-05", step: 1)

        launch("online-model-update")
        openSettings()
        openServersPage()
        openListRow("模型服务", requireExact: false)
        openServerRecords()
        expect("HPR-01", app.navigationBars["PI-adaptor Provider"].waitForExistence(timeout: 8), "服务器记录页")
        expect(
            "HPR-01",
            text("新增 provider")
                && app.textFields["localhost"].exists
                && app.textFields["https://api.example.com/v1"].exists
                && app.secureTextFields["sk-…"].exists
                && app.textFields["model-id"].exists,
            "新增 provider 四字段"
        )
        let saveProvider = app.buttons["保存到 PI-adaptor"]
        scrollUntilHittable(saveProvider)
        expect("HPR-01", saveProvider.exists && !saveProvider.isEnabled, "新增 provider 禁用")
        snapshot("HPR-01", step: 1)
        returnToSettingsFromServerRecords()

        // 在同一次离线启动中检查服务器记录、导入提示和 Skill 安装门禁。
        launch("offline-two-hosts")
        openSettings()
        openServersPage()
        openListRow("模型服务", requireExact: false)
        expect("HPR-01", app.navigationBars["模型服务"].waitForExistence(timeout: 8), "离线模型服务页")
        if app.buttons["models.addService"].exists { app.buttons["models.addService"].tap() }
        expect("HPR-01", !app.descendants(matching: .any)["models.serverRecords"].exists, "离线不提供服务器记录入口")
        expect(
            "MDL-07",
            app.descendants(matching: .any)["models.importBlocked"].waitForExistence(timeout: 5),
            "离线导入横幅"
        )
        expect("MDL-07", textContaining("无法导入模型服务"), "添加模型服务表单内离线导入提示")
        expect("MDL-07", textContaining("PI-adaptor 当前离线"), "离线导入原因")
        goBack()
        // 契约 §5.1：模型服务在服务器页之下，返回一次先回服务器列表页。
        expect("G-03", app.buttons["servers.models"].firstMatch.waitForExistence(timeout: 5), "模型服务可返回服务器列表页")

        // 契约 §5.1：全局 Skill 归服务器页。
        expect(
            "SKL-01",
            app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "全局 Skill")).firstMatch.exists,
            "服务器页全局 Skill 入口"
        )
        openListRow("全局 Skill", requireExact: false)
        expect("SKL-01", app.navigationBars["全局 Skill"].waitForExistence(timeout: 5), "Skill 页")
        expect("SKL-01", app.descendants(matching: .any)["skills.listState"].exists, "离线列表状态可见")
        expect("SKL-01", !text("Skill 操作失败") && !textContaining("RACPV2Error"), "离线不暴露原始请求错误")
        let referenceType = app.descendants(matching: .any)["skills.refType"].firstMatch
        let reference = app.textFields["skills.ref"]
        expect(
            "SKL-01",
            text("安装来源") && text("公开 Git") && text("服务器目录")
                && referenceType.exists && reference.exists && text("同名覆盖"),
            "Skill 安装来源控件"
        )
        let installSkill = app.buttons["安装 Skill"]
        scrollUntilHittable(installSkill)
        expect("SKL-01", installSkill.exists && !installSkill.isEnabled, "Skill 安装禁用")
        snapshot("SKL-01", step: 1)
    }

    // MARK: - Projects

    func testProjectsLifecycleAndNavigation() {
        launch("online-project-lifecycle")
        openRoot("项目")
        expect(
            "PRJ-01",
            text("Fixture Lifecycle PI-adaptor")
                && !textContaining("fixture@fixture-lifecycle.invalid:22 · 已配对"),
            "只显示当前服务器名称"
        )
        expect("PRJ-01", app.buttons["projects.row.P1"].label.contains("Alpha Workspace，当前项目，2 个会话"), "P1 当前和计数")
        expect("PRJ-01", app.buttons["projects.row.P2"].label.contains("Beta Workspace，1 个会话"), "P2 计数")
        expect("PRJ-01", !app.buttons["projects.details.P1"].exists && app.buttons["projects.row.P2"].exists, "项目行收敛为单一点击目标")
        expect("PRJ-01", app.buttons["projects.add"].exists && app.buttons["projects.add"].isEnabled, "目录注册入口")
        expect("PRJ-01", !text("Alpha One") && !text("Alpha Two"), "项目列表不重复展示会话")
        snapshot("PRJ-01", step: 1)

        app.buttons["projects.row.P1"].tap()
        expect("PRJ-05", app.navigationBars["Alpha Workspace"].waitForExistence(timeout: 5), "进入项目")
        expect("PRJ-05", text("/fixture/alpha") && app.buttons["projectDetail.session.S1"].exists, "工作区路径和会话")
        let actions = app.buttons["projectDetail.actions"]
        actions.tap()
        app.buttons["重命名项目"].tap()
        let name = app.alerts.textFields.firstMatch
        expect("PRJ-05", name.waitForExistence(timeout: 5), "项目名称字段")
        replace(name, with: "Beta Workspace")
        app.alerts.buttons["保存"].firstMatch.tap()
        expect("PRJ-05", app.staticTexts["项目名称不能为空，且同一 PI-adaptor 内不能重名"].waitForExistence(timeout: 3), "重名拦截")
        actions.tap()
        app.buttons["重命名项目"].tap()
        replace(name, with: "Alpha Renamed")
        app.alerts.buttons["保存"].firstMatch.tap()
        expect("PRJ-05", app.navigationBars["Alpha Renamed"].waitForExistence(timeout: 3), "改名成功")
        app.buttons["完成"].firstMatch.tap()
        expect("PRJ-05", app.buttons["projects.row.P1"].label.contains("Alpha Renamed"), "列表名称更新")
        expect("PRJ-05", app.buttons["projects.row.P1"].label.contains("/fixture/alpha") == false, "路径不显示在行内也不改变")
        snapshot("PRJ-05", step: 1)

        app.buttons["projects.row.P2"].tap()
        actions.tap()
        app.buttons["归档项目"].tap()
        expect("PRJ-06", app.navigationBars["Beta Workspace"].waitForNonExistence(timeout: 5), "归档后关闭详情")
        expect("PRJ-06", text("已归档 · 1"), "已归档分组")
        let archived = app.descendants(matching: .any)["projects.archived.P2"]
        expect("PRJ-06", archived.waitForExistence(timeout: 5), "归档项目行")
        expect("PRJ-06", archived.label.contains("恢复"), "归档行只留恢复动作")
        archived.tap()
        expect("PRJ-06", app.buttons["projects.row.P2"].waitForExistence(timeout: 5), "恢复项目")

        app.buttons["projects.row.P1"].tap()
        expect("PRJ-08", app.navigationBars["Alpha Renamed"].waitForExistence(timeout: 5), "项目行直接打开会话列表")
        let alphaTwo = app.buttons["projectDetail.session.S2"]
        scrollUntilHittable(alphaTwo)
        alphaTwo.tap()
        expect("PRJ-08", app.navigationBars["Alpha Two"].waitForExistence(timeout: 5), "打开 Alpha Two")
        openRoot("项目")
        app.buttons["projects.row.P1"].tap()
        actions.tap()
        app.buttons["从本机删除项目"].tap()
        let deleteAlert = app.alerts["删除「Alpha Renamed」？"]
        expect("PRJ-07", deleteAlert.waitForExistence(timeout: 5), "项目删除确认")
        expect("PRJ-07", deleteAlert.staticTexts["本机的项目记录、会话记录与缓存都会清除。"].exists, "删除范围说明")
        // 用稳定标识定位取消：按文案匹配会同时命中 alert 与其容器里的同名元素。
        app.buttons["project.delete.cancel"].firstMatch.tap()
        expect("PRJ-07", app.navigationBars["Alpha Renamed"].exists, "取消保留项目")
        actions.tap()
        app.buttons["从本机删除项目"].tap()
        app.buttons["project.delete.confirm"].firstMatch.tap()
        expect("PRJ-07", app.buttons["projects.row.P1"].waitForNonExistence(timeout: 5), "确认后行消失")
        expect("PRJ-07", app.buttons["projects.row.P2"].exists, "其他项目保留")
        app.buttons["打开侧边栏"].tap()
        expect("PRJ-07", app.buttons["sidebar.project.P2"].label.contains("当前项目"), "删除当前项目后切换到下一条")
        snapshot("PRJ-07", step: 1)

        launch("offline-two-hosts")
        openRoot("项目")
        expect("PRJ-02", textContaining("离线只读"), "离线项目空态")
        expect("PRJ-02", app.buttons["tasks.reconnect"].exists, "提供恢复连接操作")
        expect("PRJ-03", !app.buttons["projects.add"].exists, "离线隐藏加号")
        snapshot("PRJ-02", step: 1)
    }

    // MARK: - Sidebar and conversation

    func testSidebarCases() {
        launch("online-two-sessions", closeSidebar: false)
        expect("SID-01", app.buttons["sidebar.project.fixture-online-project"].label.hasPrefix("Fixture Workspace，2 个会话"), "分组计数")
        expect("SID-01", app.buttons["sidebar.project.fixture-online-project"].label.contains("当前项目"), "当前项目")
        expect("SID-01", app.buttons["sidebar.session.S2"].frame.minY < app.buttons["sidebar.session.S1"].frame.minY, "S2 排在 S1 前")
        expect("SID-01", app.buttons["sidebar.session.S2"].label.contains("运行中") && app.buttons["sidebar.session.S2"].label.contains("2 条"), "S2 副信息")
        app.buttons["sidebar.session.S1"].tap()
        expect("SID-01", app.buttons["sidebar.close"].waitForNonExistence(timeout: 5), "S1 选择后关闭抽屉")
        expect("SID-01", app.staticTexts["Fixture S1 Alpha"].waitForExistence(timeout: 5), "打开 S1")
        expect("SID-05", !textContaining("在线 · Fixture Online PI-adaptor"), "单服务器无需显示在线状态")
        app.buttons["打开侧边栏"].tap()
        expect("SID-01", hasCurrentMarker(near: "S1"), "S1 当前标记")
        snapshot("SID-01", step: 1)

        let group = app.buttons["sidebar.project.fixture-online-project"]
        let search = app.textFields["sidebar.search"]
        replace(search, with: "Fixture Workspace")
        expect("SID-02", app.buttons["sidebar.session.S1"].exists && app.buttons["sidebar.session.S2"].exists, "按项目名搜索")
        replace(search, with: "ALPHA")
        expect("SID-02", app.buttons["sidebar.session.S1"].exists && !app.buttons["sidebar.session.S2"].exists, "搜索 ALPHA")
        expect("SID-02", group.label.hasPrefix("Fixture Workspace，1 个会话"), "搜索计数 1")
        replace(search, with: "no-such-keyword")
        expect("SID-02", text("没有匹配"), "搜索无结果")
        expect("SID-02", !group.exists && !app.buttons["sidebar.session.S1"].exists && !app.buttons["sidebar.session.S2"].exists, "无结果时组和会话均消失")
        replace(search, with: "")
        expect("SID-02", app.buttons["sidebar.session.S1"].exists && app.buttons["sidebar.session.S2"].exists, "清空恢复")
        expect("SID-02", hasCurrentMarker(near: "S1"), "清空后当前不变")

        group.tap()
        expect("SID-03", group.label.contains("已折叠") && !app.buttons["sidebar.session.S1"].exists, "折叠组")
        replace(search, with: "Beta")
        expect("SID-03", app.buttons["sidebar.session.S2"].exists && !app.buttons["sidebar.session.S1"].exists, "搜索强制展开")
        replace(search, with: "")
        expect("SID-03", group.label.contains("已折叠") && !app.buttons["sidebar.session.S2"].exists, "清空恢复折叠")
        expect("SID-03", group.frame.height >= 44 && group.frame.width >= 44, "折叠按钮至少 44pt 触达")
        group.tap()
        expect("SID-03", app.buttons["sidebar.session.S1"].exists && app.buttons["sidebar.session.S2"].exists, "再点展开")

        // SID-04 由 `SidebarPinUITests` 在独立的初始活动顺序下覆盖。
        // 本场景前面已打开 S1，不能再用固定顺序断言替代该隔离前提。

        app.buttons["sidebar.session.S2"].tap()
        expect(
            "SID-05",
            app.navigationBars["Fixture S2 Beta"].waitForExistence(timeout: 5)
                && app.buttons["conversation.interrupt"].exists,
            "S2 运行状态（空输入时显示中止按钮）"
        )
        snapshot("SID-05", step: 1)

        // SID-06 由 `OnlineTwoHostsUITests` 独占覆盖：除相同的 B→A→B 会话记忆外，
        // 还验证项目与模型 provider 随 Host 隔离，无需在这里重复启动。

        launch("offline-two-hosts", closeSidebar: false)
        expect("SID-07", app.buttons["sidebar.project.fixture-project-B"].exists, "B 项目组")
        expect("SID-07", app.buttons["sidebar.cachedSession.fixture-session-B"].exists, "缓存会话 B")
        expect("SID-07", app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "本机缓存（只读）")).firstMatch.exists, "只读副标题")
        expect("SID-07", !app.buttons["sidebar.newSession"].isEnabled, "离线新建会话禁用")
        snapshot("SID-07", step: 1)
    }

    func testConversationBasics() {
        launch("online-two-sessions")
        expect("CNV-01", text("还没有打开会话"), "未打开会话空态")
        app.buttons["选择会话"].tap()
        expect("CNV-01", app.buttons["sidebar.session.S1"].waitForExistence(timeout: 5), "直接选择会话")
        snapshot("CNV-01", step: 1)

        openSession("S1", title: "Fixture S1 Alpha")
        expect("CNV-10", text("模型暂不可用") && text("选择其他模型"), "模型不可用只有一个出口")
        let modelWarning = app.descendants(matching: .any)["composer.modelAvailabilityWarning"].firstMatch
        let timeline = app.scrollViews["conversation.timeline"]
        expect("CNV-10", modelWarning.exists && timeline.exists && modelWarning.frame.minY >= timeline.frame.maxY,
               "模型原因固定在输入区，位于聊天滚动区下方")
        expect("CNV-10", !app.buttons["发送"].isEnabled, "模型不可用禁用发送")
        app.buttons["选择其他模型"].tap()
        expect("CNV-10", app.navigationBars["模型服务"].waitForExistence(timeout: 8), "恢复入口直达模型服务")
        goBack()
        snapshot("CNV-10", step: 1)

        launch("online-reading-two-sessions")
        openSession("S1", title: "Fixture S1 Alpha")
        expect("CNV-02", app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Reading S1 item 040")).firstMatch.exists, "打开落在最新")
        expect(
            "CNV-02",
            !textContaining("在线 · Fixture Online PI-adaptor")
                && app.buttons["composer.modelChip"].exists,
            "正常在线不重复提示，模型状态只在配置入口展示"
        )
        app.scrollViews.firstMatch.swipeDown()
        let backToLatest = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "回到最新")).firstMatch
        expect("CNV-02", backToLatest.exists, "回到最新入口")
        snapshot("CNV-02", step: 1)
        backToLatest.tap()
        expect("CNV-14", backToLatest.waitForNonExistence(timeout: 5), "点击后按钮消失")
        expect(
            "CNV-14",
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Reading S1 item 040")).firstMatch.waitForExistence(timeout: 5),
            "点击后回到最新内容"
        )
        snapshot("CNV-14", step: 1)

        // CNV-03（工具卡正文/运行中文案）由 `ToolCardBodyUITests` 用同一夹具独占覆盖：
        // 那里的断言更精确（预览标识 + 全文匹配），这里不再重复启动一次 App。

        launch("online-model-config")
        openSession("S2", title: "Alpha Two")
        let interrupt = app.buttons["conversation.interrupt"]
        let streaming = app.staticTexts["conversation.streamingCount"]
        expect("CNV-04", interrupt.waitForExistence(timeout: 5) && interrupt.isEnabled, "运行中和中止")
        expect("CNV-04", !text("正在运行 turn-s2"), "顶部不再显示运行文案")
        expect("CNV-04", streaming.exists, "运行中状态常驻可见")
        let interruptedAt = Date()
        interrupt.tap()
        let terminal = app.staticTexts["已中止"]
        expect("CNV-04", terminal.waitForExistence(timeout: 2), "两秒内显示中止结果")
        expect("CNV-04", Date().timeIntervalSince(interruptedAt) < 2, "中止反馈延迟小于两秒")
        expect("CNV-04", app.staticTexts["conversation.notice"].exists, "中止反馈短暂显示")
        expect(
            "CNV-04",
            interrupt.waitForNonExistence(timeout: 1)
                && streaming.waitForNonExistence(timeout: 1)
                && terminal.waitForNonExistence(timeout: 4),
            "运行态消失，短提示自动收起"
        )
        snapshot("CNV-04", step: 1)

        openSession("S1", title: "Alpha One")
        expect("CNV-04", !terminal.exists, "中止提示不带入新会话")
        // CNV-11 的绑定与配置覆盖在 ModelConfigChipUITests。
        app.buttons["会话操作"].tap()
        app.buttons["重命名会话"].tap()
        expect("CNV-12", app.alerts["重命名会话"].waitForExistence(timeout: 5), "重命名弹窗")
        let title = app.textFields["会话标题"]
        replace(title, with: "")
        // alert 内的 TextField 写回 @State 有延迟，立刻保存会拿到旧值。
        sleep(1)
        app.buttons["保存"].tap()
        // 拒绝提示是顶部 toast；它同时会盖住工具栏按钮，必须等它自己消失再继续，
        // 否则下一次「会话操作」点到的其实是 toast。
        let emptyToast = app.staticTexts["会话标题不能为空"]
        expect("CNV-12", emptyToast.waitForExistence(timeout: 5), "空标题给出提示")
        _ = emptyToast.waitForNonExistence(timeout: 6)
        expect("CNV-12", app.navigationBars["Alpha One"].waitForExistence(timeout: 5), "空标题被拒绝，标题不变")
        // 合法重命名、归档和恢复共用 ProjectSessionLifecycleUITests 的会话夹具。
        snapshot("CNV-12", step: 1)

        let composer = app.textFields["conversation.composer"]
        expect("CNV-15", !app.buttons["发送"].isEnabled, "空输入禁用发送")
        replace(composer, with: "   ")
        expect("CNV-15", !app.buttons["发送"].isEnabled, "空格禁用发送")
        replace(composer, with: "hi")
        expect("CNV-15", app.buttons["发送"].isEnabled, "有文本可发送")
        expect(
            "CNV-16",
            app.buttons["composer.actions"].exists && app.buttons["composer.actions"].isEnabled,
            "附件入口可点"
        )
        snapshot("CNV-16", step: 1)

        launch("online-long-history-pending-approval")
        openSession("S1", title: "Fixture S1 Alpha")
        let card = app.descendants(matching: .any)["conversation.approval.approval-bash-1"]
        let kind = app.staticTexts["conversation.approval.approval-bash-1.kind"]
        let allowOnce = app.buttons["conversation.approval.approval-bash-1.allowOnce"]
        let allowSession = app.buttons["本会话允许"]
        let deny = app.buttons["conversation.approval.approval-bash-1.deny"]
        expect("CNV-05", card.waitForExistence(timeout: 15), "审批卡使用稳定标识")
        expect("CNV-05", allowOnce.waitForExistence(timeout: 5) && allowOnce.isHittable, "审批卡首屏可见")
        expect(
            "CNV-05",
            kind.label == "请求执行 · bash" && textContaining("$ echo test"),
            "审批类型与工具摘要"
        )
        expect(
            "CNV-05",
            allowOnce.label == "允许一次" && !allowSession.exists && deny.label == "拒绝",
            "首屏只显示一次性决策"
        )
        let window = app.windows.firstMatch.frame
        expect("CNV-05", window.intersects(allowOnce.frame), "审批卡首屏位于视口内")
        expect("CNV-05", allowOnce.isHittable && deny.isHittable, "首屏允许和拒绝均可点")
        app.buttons["conversation.approval.approval-bash-1.more"].tap()
        allowSession.tap()
        expect("CNV-05", app.alerts.firstMatch.waitForExistence(timeout: 3) && textContaining("同名工具"), "授权同名工具前须确认")
        app.alerts.buttons["取消"].tap()
        timeline.swipeDown()
        timeline.swipeDown()
        expect("CNV-05", window.intersects(allowOnce.frame) && allowOnce.isHittable && deny.isHittable, "翻历史后审批卡仍可点")
        expect("CNV-05", deny.frame.maxX < allowOnce.frame.minX && deny.frame.height >= 44, "拒绝按钮独立且热区充足")
        snapshot("CNV-05", step: 1)
    }

    func testOfflineCases() {
        launch("offline-two-hosts", closeSidebar: false)
        // 离线行标题现在是「本机保存的标题」（U01），按稳定 identifier 定位而不是标题里的会话 ID。
        app.buttons["sidebar.cachedSession.fixture-session-B"].tap()
        expect("OFF-01", textContaining("离线只读 · 缓存可能已过期"), "会话操作区上方离线提示")
        expect("OFF-01", app.buttons["tasks.reconnect"].exists, "恢复连接入口")
        expect("OFF-01", text("缓存的待审批（1）"), "缓存审批说明")
        expect("OFF-01", text("未发送草稿") && text("Fixture B unsent draft"), "缓存草稿")
        expect("OFF-01", text("Fixture B private history"), "缓存历史文本")
        expect("OFF-01", !app.buttons["允许一次"].exists && !app.buttons["本会话允许"].exists && !app.buttons["拒绝"].exists, "审批按钮隐藏")
        // OFF-02「离线发送与审批禁用」已包含发送禁用，合并回同一编号。
        expect("OFF-02", app.descendants(matching: .any)["conversation.offlineNotice"].exists, "离线状态常驻可见")
        expect("OFF-02", !app.textFields["conversation.composer"].exists && !app.buttons["发送"].exists, "离线不展示发送控件")

        let offlineMessage = app.descendants(matching: .any)["conversation.offlineMessage.fixture-item"]
        expect("OFF-01", offlineMessage.waitForExistence(timeout: 5), "离线正文稳定 identifier")
        UIPasteboard.general.string = nil
        expect("OFF-01", app.waitForClipboard(matches: { $0 == "<empty>" }) != nil, "离线渲染不自动复制")
        offlineMessage.press(forDuration: 0.8)
        let offlineCopy = app.buttons["复制消息"].firstMatch
        expect("OFF-01", offlineCopy.waitForExistence(timeout: 4), "长按可复制离线原文")
        if offlineCopy.exists { offlineCopy.tap() }
        expect("OFF-01", app.waitForClipboard(matches: { $0 == "Fixture B private history" }) != nil, "离线复制完整非空原文")

        let emptyTool = app.descendants(matching: .any)["conversation.offlineMessage.fixture-empty-tool"]
        expect("OFF-01", emptyTool.waitForExistence(timeout: 5), "离线无正文工具行")
        UIPasteboard.general.string = nil
        emptyTool.press(forDuration: 0.8)
        let emptyCopy = app.buttons["复制消息"].firstMatch
        expect("OFF-01", emptyCopy.waitForExistence(timeout: 4), "无正文工具行仍提供显式复制动作")
        if emptyCopy.exists { emptyCopy.tap() }
        expect(
            "OFF-01",
            app.waitForClipboard(matches: { $0 == "<empty>" }) != nil,
            "无正文不得复制 kind/toolName/显示占位"
        )
        UIPasteboard.general.string = nil
        snapshot("OFF-01", step: 1)

        launch("offline-cache-205", closeSidebar: false)
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "fixture-cache-session")).firstMatch.tap()
        expect("OFF-02", app.descendants(matching: .any)["conversation.offlineNotice"].exists, "离线状态稳定标识")
        expect("OFF-02", textContaining("离线只读 · 缓存可能已过期"), "缓存横幅")
        for legacy in ["恢复在线后会按服务器快照重建", "离线时不可提交，恢复在线后再操作"] {
            expect("OFF-02", !textContaining(legacy), "不显示旧说明：\(legacy)")
        }
        expect("OFF-02", !text("Cache item 005") && !text("Cache reply 005"), "005 user+assistant 整轮淘汰")
        expect("OFF-02", text("Cache item 006") && text("Cache reply 006"), "006 user+assistant 整轮保留")
        let mounted = app.staticTexts.matching(NSPredicate(
            format: "identifier BEGINSWITH %@", "conversation.offlineMessage."
        )).count
        expect("OFF-02", mounted > 0 && mounted < 400, "离线历史惰性挂载，不能同时布局全部 400 条消息")
        let timeline = app.scrollViews["conversation.timeline"]
        expect("OFF-02", timeline.exists, "可定位离线时间线")
        let replies = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Cache reply "))
        let lastUser = app.staticTexts["Cache item 205"]
        let lastReply = app.staticTexts["Cache reply 205"]
        let deadline = Date().addingTimeInterval(180)
        var lastMountedRound = 6
        var stalledBatches = 0
        while Date() < deadline, stalledBatches < 4 {
            if lastMountedRound == 205, lastUser.isHittable, lastReply.isHittable { break }
            for _ in 0..<4 {
                timeline.swipeUp(velocity: .fast)
            }
            // 让 SwiftUI 把这一批的行实例化出来再判断进展：连续甩动时
            // 惰性行的创建会滞后，误判成「停滞」。
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            let mountedRound = replies.allElementsBoundByIndex.last.flatMap { Int($0.label.suffix(3)) } ?? lastMountedRound
            stalledBatches = mountedRound > lastMountedRound ? 0 : stalledBatches + 1
            lastMountedRound = max(lastMountedRound, mountedRound)
        }
        // 退出原因要分清：**超时**是滚动预算不够（内容变高导致），
        // **停滞**是滚不动（真问题）。两者修法完全不同。
        let timedOut = Date() >= deadline
        let reason = timedOut ? "超时" : "停滞"
        expect("OFF-02", lastUser.exists && lastReply.exists && lastUser.isHittable && lastReply.isHittable,
               "205 user+assistant 整轮可滚动到达（已挂载至第 \(lastMountedRound) 轮；\(reason)；停滞批次 \(stalledBatches)）")
        snapshot("OFF-02", step: 1)
    }

    // MARK: - Real PI-adaptor substitute (Simulator + live SSH/RACP PI-adaptor)

    func testLiveHostSubstitute() throws {
        continueAfterFailure = false
        let environment = ProcessInfo.processInfo.environment
        guard environment["PI_IOS_RUN_LIVE"] == "1",
              let host = environment["PI_IOS_LIVE_HOST"], !host.isEmpty,
              let sshPort = environment["PI_IOS_LIVE_SSH_PORT"], !sshPort.isEmpty,
              let username = environment["PI_IOS_LIVE_USER"], !username.isEmpty,
              let hostPort = environment["PI_IOS_LIVE_HOST_PORT"], !hostPort.isEmpty,
              let fingerprint = environment["PI_IOS_LIVE_FINGERPRINT"], fingerprint.hasPrefix("SHA256:"),
              let keyFileName = environment["PI_IOS_LIVE_KEY_FILENAME"], !keyFileName.isEmpty,
              let tokenFile = environment["PI_IOS_LIVE_PAIR_TOKEN_FILE"], !tokenFile.isEmpty,
              let fixtureHome = environment["PI_IOS_LIVE_FIXTURE_HOME"], fixtureHome.hasPrefix("/"), fixtureHome != "/"
        else {
            throw XCTSkip("Provide a fresh simulator, isolated PI-adaptor fixture home, SSH key filename and pairing token file.")
        }

        // SRV-02: first-use trust and pairing. Keep the private key out of XCTest typing and logs.
        launch()
        openSettings()
        expect("SRV-02", app.buttons["settings.addServer"].firstMatch.waitForExistence(timeout: 8), "空状态模拟器")
        openServersPage()
        app.buttons["servers.addServer"].firstMatch.tap()
        expect("SRV-02", app.textFields["servers.host"].waitForExistence(timeout: 8), "新增服务器")
        let hostName = "UI Regression PI-adaptor"
        replace(app.textFields["servers.name"], with: hostName)
        replace(app.textFields["servers.host"], with: host)
        replace(app.textFields["servers.port"], with: sshPort)
        replace(app.textFields["servers.username"], with: username)
        replace(app.textFields["servers.adaptorPort"], with: hostPort)
        dismissKeyboard()
        switchToPrivateKey()
        let pickKey = app.buttons["servers.pickKey"].firstMatch
        scrollUntilHittable(pickKey)
        pickKey.tap()
        selectLiveKeyFile(named: keyFileName)
        let keyReceipt = app.staticTexts["servers.keyFileName"].firstMatch
        let keyLoaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", keyFileName), object: keyReceipt)
        expect("SRV-02", XCTWaiter.wait(for: [keyLoaded], timeout: 12) == .completed, "私钥文件已载入")

        let save = app.buttons["servers.saveAndTest"].firstMatch
        scrollUntilHittable(save)
        save.tap()
        let trustHost = app.buttons["servers.hostKey.trust"].firstMatch
        expect("SRV-02", trustHost.waitForExistence(timeout: 45), "首次指纹确认")
        expect("SRV-02", app.staticTexts[fingerprint].firstMatch.exists, "显示已知的 SSH 主机指纹")
        trustHost.tap()
        let sshReceipt = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "测试结果：SSH 连接成功")).firstMatch
        expect("SRV-02", sshReceipt.waitForExistence(timeout: 90), "SSH 连接测试成功")
        let field = app.secureTextFields["servers.pairing.token"].firstMatch
        scrollUntilHittable(field)
        let token = try String(contentsOfFile: tokenFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(token.hasPrefix("ppt2."), "配对令牌文件格式错误")
        let pair = app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "servers.pairing.submit", "配对并连接"
        )).firstMatch
        pasteLivePairingToken(token, into: field, submit: pair)
        dismissKeyboard()
        scrollUntilHittable(pair)
        expect("SRV-02", pair.isHittable && pair.isEnabled, "配对令牌可提交")
        pair.tap()
        expect("SRV-02", app.staticTexts["配对成功；设备令牌已保存"].firstMatch.waitForExistence(timeout: 40), "保存设备令牌")
        app.assertCurrentHostIsOnline(hostName)
        expect("SRV-02", app.serverRows(named: hostName).firstMatch.label.contains("已配对"), "已配对且在线")

        // MDL-06: the adaptor rejects an unlisted HTTP origin without creating a model draft.
        app.buttons["servers.models"].firstMatch.tap()
        expect("MDL-06", app.navigationBars["模型服务"].waitForExistence(timeout: 8), "模型服务页")
        if app.buttons["models.addService"].exists { app.buttons["models.addService"].tap() }
        replace(app.textFields["models.serviceName"].firstMatch, with: "UI Regression Invalid")
        replace(app.textFields["models.baseURL"].firstMatch, with: "http://198.51.100.10:9")
        replace(app.secureTextFields["models.apiKey"].firstMatch, with: "fixture-only")
        let fetch = app.buttons["models.fetchModels"].firstMatch
        scrollUntilHittable(fetch)
        expect("MDL-06", fetch.isHittable && fetch.isEnabled, "提交模型发现")
        fetch.tap()
        expect("MDL-06", app.staticTexts["模型请求地址不合法"].firstMatch.waitForExistence(timeout: 25), "拒绝不允许的 HTTP 端点")
        expect("MDL-06", !app.buttons["models.importModels"].firstMatch.exists, "失败不生成可导入模型")

        // HPR-02/HPR-03 use real RACP CRUD, not a real upstream model credential.
        openServerRecords()
        expect("HPR-02", app.navigationBars["PI-adaptor Provider"].waitForExistence(timeout: 10), "PI-adaptor Provider")
        dismissFixtureSavePasswordPrompt()
        expect("HPR-02", app.staticTexts["还没有 provider"].firstMatch.waitForExistence(timeout: 15), "隔离实例没有已有 provider")
        let providerName = "l4-provider"
        replace(app.textFields["providers.createName"].firstMatch, with: providerName)
        replace(app.textFields["providers.createBaseURL"].firstMatch, with: "https://example.com/v1")
        replace(app.secureTextFields["providers.createAPIKey"].firstMatch, with: "fixture-only")
        replace(app.textFields["providers.createModelID"].firstMatch, with: "l4-model")
        let saveProvider = app.buttons["providers.createSave"].firstMatch
        scrollUntilHittable(saveProvider)
        expect("HPR-02", saveProvider.isHittable && saveProvider.isEnabled, "provider 四字段已填")
        saveProvider.tap()
        let providerDelete = app.buttons["providers.delete.\(providerName)"].firstMatch
        expect("HPR-02", providerDelete.waitForExistence(timeout: 30), "provider 在重新读取的服务器列表中")
        expect("HPR-02", (app.textFields["providers.createName"].firstMatch.value as? String) != providerName, "创建后表单清空")
        scrollUntilHittable(providerDelete)
        providerDelete.tap()
        let providerAlert = app.alerts["删除「\(providerName)」？"].firstMatch
        expect("HPR-03", providerAlert.waitForExistence(timeout: 8) && textContaining("默认模型不会自动转移"), "删除确认说明后果")
        providerAlert.buttons["取消"].firstMatch.tap()
        expect("HPR-03", providerDelete.waitForExistence(timeout: 10), "取消保留 provider")
        providerDelete.tap()
        expect("HPR-03", providerAlert.waitForExistence(timeout: 8), "再次确认删除")
        providerAlert.buttons["删除"].firstMatch.tap()
        expect("HPR-03", app.staticTexts["还没有 provider"].firstMatch.waitForExistence(timeout: 20), "确认后服务器列表为空")
        returnToSettingsFromServerRecords()

        // SKL-02: install a prepared SKILL.md from the isolated server directory and remove its installed copy.
        app.buttons["servers.skills"].firstMatch.tap()
        expect("SKL-02", app.navigationBars["全局 Skill"].waitForExistence(timeout: 8), "全局 Skill 页")
        let directorySource = segmentedButton("服务器目录")
        scrollUntilHittable(directorySource)
        directorySource.tap()
        replace(app.textFields["skills.sourceValue"].firstMatch, with: fixtureHome + "/l4-skill")
        let install = app.buttons["skills.install"].firstMatch
        scrollUntilHittable(install)
        expect("SKL-02", install.isHittable && install.isEnabled, "可安装目录来源")
        install.tap()
        // 合并后的整行也继承了删除标识；标签为「删除」的子按钮才可执行。
        let skillDelete = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label == %@", "skills.delete.l4-sample", "删除"
        )).firstMatch
        expect("SKL-02", skillDelete.waitForExistence(timeout: 30), "服务器返回已安装副本")
        scrollUntilHittable(skillDelete)
        skillDelete.tap()
        let skillAlert = app.alerts.firstMatch
        expect("SKL-02", skillAlert.staticTexts["PI-adaptor 上的安装副本会被删除。"].firstMatch.waitForExistence(timeout: 8), "删除 Skill 确认")
        skillAlert.buttons["删除安装副本"].firstMatch.tap()
        expect("SKL-02", app.staticTexts["还没有全局 Skill"].firstMatch.waitForExistence(timeout: 20), "删除后服务器 Skill 列表为空")
        goBack()
        goBack()

        // PRJ-04: register one server directory twice and verify the same project is selected.
        openRoot("项目")
        let projectName = "L4 Workspace"
        let rows = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "projects.row.", projectName
        ))
        registerLiveProject(named: projectName, in: fixtureHome)
        expect("PRJ-04", rows.firstMatch.waitForExistence(timeout: 20), "注册项目出现在列表")
        let projectID = rows.firstMatch.identifier
        registerLiveProject(named: projectName, in: fixtureHome)
        expect("PRJ-04", rows.count == 1 && rows.firstMatch.identifier == projectID, "重复注册保留同一项目 ID")
    }

    // MARK: - Helpers

    private func launch(
        _ scenario: String? = nil,
        closeSidebar: Bool = true
    ) {
        app.terminate()
        app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        if let scenario {
            app.launchEnvironment["PI_IOS_UI_FIXTURE_SCENARIO"] = scenario
            if scenario == "offline-two-hosts" {
                app.launchEnvironment["PI_IOS_UI_CLIPBOARD_PROBE"] = "1"
            }
        }
        app.launch()
        _ = app.wait(for: .runningForeground, timeout: 10)
        if closeSidebar, app.buttons["sidebar.close"].waitForExistence(timeout: 1) {
            app.buttons["sidebar.close"].tap()
        }
        if scenario == nil, app.navigationBars["设置"].exists {
            for _ in 0..<8 { app.swipeDown() }
        }
    }

    private func openRoot(_ title: String) {
        if app.navigationBars[title].exists { return }
        if !app.buttons["打开侧边栏"].exists, app.buttons["sidebar.close"].exists {
            app.buttons["sidebar.close"].tap()
        }
        app.buttons["打开侧边栏"].tap()
        let root = app.buttons[title].firstMatch
        expect("NAV", root.waitForExistence(timeout: 5), "侧边栏 \(title) 入口")
        root.tap()
        expect("NAV", app.navigationBars[title].waitForExistence(timeout: 8), "切换到 \(title)")
    }

    private func openSettings() {
        openRoot("设置")
    }

    /// 契约 §5.1：模型服务与全局 Skill 归服务器页，不在设置根目录里。
    /// 空态（无主机）时设置根没有「服务器」目录行，添加入口走 `settings.addServer`。
    private func openServersPage() {
        let serversRow = app.buttons["settings.servers"].firstMatch
        if serversRow.exists {
            serversRow.tap()
        } else {
            app.buttons["settings.addServer"].firstMatch.tap()
        }
        expect("NAV", app.navigationBars["服务器"].waitForExistence(timeout: 5), "进入服务器页")
    }

    private func openListRow(_ label: String, requireExact: Bool = true) {
        let row = requireExact
            ? app.buttons[label].firstMatch
            : app.buttons.matching(NSPredicate(format: "label CONTAINS %@", label)).firstMatch
        scrollUntilHittable(row)
        expect("NAV", row.waitForExistence(timeout: 5), "设置行 \(label)")
        row.tap()
    }

    private func openInstall() {
        openSettings()
        // 契约 §5.1：主机行在服务器列表页里；「安装或修复 PI-adaptor」在该主机的详情页。
        openServersPage()
        let host = hostRow("Fixture PI-adaptor B")
        expect("NAV", host.waitForExistence(timeout: 5), "安装夹具 host")
        host.tap()
        expect("NAV", app.navigationBars["服务器"].waitForExistence(timeout: 5), "进入服务器页")
        let install = app.buttons
            .matching(NSPredicate(format: "label CONTAINS %@", "安装或修复 PI-adaptor"))
            .firstMatch
        scrollUntilHittable(install)
        expect("NAV", install.waitForExistence(timeout: 5), "安装入口")
        install.tap()
        expect("NAV", app.navigationBars["安装 PI-adaptor"].waitForExistence(timeout: 5), "安装页")
    }

    private func openSession(_ id: String, title: String) {
        let row = app.buttons["sidebar.session.\(id)"]
        if !row.exists {
            app.buttons["打开侧边栏"].tap()
        }
        expect("NAV", row.waitForExistence(timeout: 5), "会话行 \(id)")
        row.tap()
        expect("NAV", app.navigationBars[title].waitForExistence(timeout: 8), "打开会话 \(title)")
    }

    private func hasCurrentMarker(near sessionID: String) -> Bool {
        let row = app.buttons["sidebar.session.\(sessionID)"]
        guard row.exists else { return false }
        return app.staticTexts.matching(NSPredicate(format: "label == %@", "当前"))
            .allElementsBoundByIndex
            .contains { abs($0.frame.midY - row.frame.midY) < 12 }
    }

    private func segmentedButton(_ label: String) -> XCUIElement {
        let scoped = app.segmentedControls.buttons[label].firstMatch
        return scoped.exists ? scoped : app.buttons[label].firstMatch
    }

    private func switchToPrivateKey() {
        let picker = app.segmentedControls["servers.authKind"].firstMatch
        if picker.waitForExistence(timeout: 3) {
            scrollUntilHittable(picker)
            picker.buttons["私钥"].firstMatch.tap()
            return
        }
        let legacy = app.buttons["认证方式"].firstMatch
        if legacy.waitForExistence(timeout: 3) {
            scrollUntilHittable(legacy)
            legacy.tap()
        }
        let option = app.buttons["私钥"].firstMatch
        if option.waitForExistence(timeout: 3) { option.tap() }
    }

    private func replace(_ field: XCUIElement, with value: String) {
        // 保存失败后页面会滚动，字段可能停在状态栏/导航栏下面：isHittable 仍为
        // true，但点击落不到输入框，后续 typeText 报 "no keyboard focus"。
        // 先把字段滚到导航栏下方。
        for _ in 0..<8 where field.exists && field.frame.minY < 130 {
            app.swipeDown()
        }
        field.tap()
        _ = app.keyboards.firstMatch.waitForExistence(timeout: 3)
        sleep(1)
        // 不能拿 value 和 placeholder 比较后再决定删不删：SSH 端口默认值「22」
        // 与占位符完全相同，会被误判成空字段，输入变成「2222」并连到错误端口。
        // 空字段里发删除键是无害的，所以一律先清空。
        field.replaceFocusedText(with: value)
    }

    /// 键盘会挡住表单底部的「保存并测试连接」；滚动一次即可收起（页面已设
    /// `.scrollDismissesKeyboard(.immediately)`），再点保存才会真正触发校验。
    private func dismissKeyboard() {
        guard app.keyboards.firstMatch.exists else { return }
        app.swipeUp()
        _ = app.keyboards.firstMatch.waitForNonExistence(timeout: 2)
    }

    /// 打开「服务器记录」：入口现在在「模型服务」页内部，不再是一级设置行。
    private func openServerRecords() {
        expect("NAV", app.navigationBars["模型服务"].waitForExistence(timeout: 8), "模型服务页")
        let advanced = app.descendants(matching: .any)["models.advanced"].firstMatch
        scrollUntilHittable(advanced)
        advanced.tap()
        let row = app.descendants(matching: .any)["models.serverRecords"].firstMatch
        scrollUntilHittable(row)
        row.tap()
    }

    private func returnToSettingsFromServerRecords() {
        goBack()
        expect("NAV", app.navigationBars["模型服务"].waitForExistence(timeout: 8), "服务器记录返回模型服务")
        goBack()
        // 契约 §5.1：模型服务在服务器页之下，返回一次先回服务器列表页。
        expect("NAV", app.buttons["servers.models"].firstMatch.waitForExistence(timeout: 8), "模型服务返回服务器列表页")
    }

    private func goBack() {
        let back = app.navigationBars.buttons.element(boundBy: 0)
        if back.exists {
            back.tap()
        } else {
            app.swipeRight()
        }
    }

    private func hostRow(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
    }

    private func selectLiveKeyFile(named name: String) {
        let stem = (name as NSString).deletingPathExtension
        let keyLabel = app.staticTexts.matching(NSPredicate(format: "label == %@ OR label == %@", name, stem)).firstMatch
        if !keyLabel.waitForExistence(timeout: 4) {
            // 刚安装应用时「最近项目」可能为空，从 Files 的本机目录打开文件。
            let browse = app.buttons.matching(NSPredicate(format: "label IN %@", ["浏览", "Browse"])).firstMatch
            if browse.waitForExistence(timeout: 5), browse.isHittable { browse.tap() }
            let device = app.descendants(matching: .any).matching(NSPredicate(
                format: "label BEGINSWITH %@ OR label BEGINSWITH %@", "我的", "On My iPhone"
            )).allElementsBoundByIndex.first { $0.isHittable }
            if let device { device.tap() }
            if !keyLabel.waitForExistence(timeout: 3) {
                let folder = app.staticTexts["PI-IOS"].firstMatch
                if folder.waitForExistence(timeout: 6), folder.isHittable {
                    folder.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                        .withOffset(CGVector(dx: 0, dy: -50)).tap()
                }
            }
        }
        expect("SRV-02", keyLabel.waitForExistence(timeout: 10) && keyLabel.isHittable, "在系统文件选择器找到私钥文件")
        // Files 的网格会把文件名单列为 StaticText；点标题不会选文件，缩略图才是命中区。
        keyLabel.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: 0, dy: -54)).tap()
    }

    private func pasteLivePairingToken(_ token: String, into field: XCUIElement, submit: XCUIElement) {
        // typeText 会把实际字符写进 XCTest 活动；只把令牌短暂放进剪贴板和 SecureField。
        UIPasteboard.general.string = token
        defer { UIPasteboard.general.string = nil }
        field.tap()
        field.typeKey("v", modifierFlags: .command)
        let enabled = NSPredicate(format: "enabled == true")
        if XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: enabled, object: submit)], timeout: 3) == .completed { return }
        // 部分模拟器的软键盘不接收快捷键；保留剪贴板直到编辑菜单粘贴完成。
        field.press(forDuration: 1)
        let paste = app.menuItems.matching(NSPredicate(format: "label IN %@", ["粘贴", "Paste"])).firstMatch
        if paste.waitForExistence(timeout: 4) { paste.tap() }
        expect("SRV-02", XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: enabled, object: submit)], timeout: 5) == .completed, "已将令牌粘贴进安全输入框")
    }

    private func dismissFixtureSavePasswordPrompt() {
        // 退出模型页时，iOS 可能把测试用 SecureField 当作密码并弹出保存建议。
        // 只在指定的系统提示里点「以后」，绝不把测试值保存到系统密码库。
        let predicate = NSPredicate(format: "label == %@ OR label == %@", "以后", "Not Now")
        for owner in [app, XCUIApplication(bundleIdentifier: "com.apple.springboard")].compactMap({ $0 }) {
            let dismiss = owner.buttons.matching(predicate).firstMatch
            if dismiss.waitForExistence(timeout: 2) {
                dismiss.tap()
                return
            }
        }
    }

    private func registerLiveProject(named name: String, in fixtureHome: String) {
        let add = app.buttons["projects.add"].firstMatch
        expect("PRJ-04", add.waitForExistence(timeout: 10) && add.isEnabled, "项目加号可用")
        add.tap()
        let register = app.buttons["projectBrowser.register"].firstMatch
        let current = app.staticTexts["projectBrowser.currentPath"].firstMatch
        let target = fixtureHome + "/l4-workspace"
        expect("PRJ-04", current.waitForExistence(timeout: 15) && register.exists, "读取服务器目录")
        if current.label != target {
            expect("PRJ-04", current.label == fixtureHome, "目录浏览必须从隔离实例开始")
            let entry = app.buttons["projectBrowser.entry.\(target)"].firstMatch
            let browser = app.collectionViews["projectBrowser.sheet"].firstMatch
            for _ in 0..<8 {
                if entry.isHittable, entry.frame.maxY < register.frame.minY - 4 { break }
                browser.swipeUp()
            }
            expect("PRJ-04", entry.isHittable && entry.frame.maxY < register.frame.minY - 4, "选择夹具工作目录")
            entry.tap()
            let browsed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", target), object: current)
            expect("PRJ-04", XCTWaiter.wait(for: [browsed], timeout: 12) == .completed, "完整工作目录路径")
        }
        let field = app.textFields["projectBrowser.name"].firstMatch
        for _ in 0..<8 where !field.isHittable { app.collectionViews.firstMatch.swipeDown() }
        replace(field, with: name)
        if app.keyboards.firstMatch.exists { field.typeText("\n") }
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: register)
        expect("PRJ-04", XCTWaiter.wait(for: [ready], timeout: 10) == .completed, "目录校验通过后可注册")
        register.tap()
        expect("PRJ-04", register.waitForNonExistence(timeout: 20), "服务器确认后关闭目录浏览器")
    }

    private func text(_ value: String) -> Bool {
        app.staticTexts[value].exists || app.buttons[value].exists || app.otherElements[value].exists
    }

    private func textContaining(_ value: String) -> Bool {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", value))
            .firstMatch.exists
    }

    private func scrollUntil(text value: String) {
        let element = app.staticTexts[value]
        for _ in 0..<10 where !element.exists || !element.isHittable {
            app.swipeUp()
        }
    }

    private func scrollUntil(textContaining value: String) {
        let element = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", value))
            .firstMatch
        for _ in 0..<10 where !element.exists || !element.isHittable {
            app.swipeUp()
        }
    }

    private func replaceText(_ element: XCUIElement, with newText: String) {
        element.tap()
        if let text = element.value as? String, !text.isEmpty {
            let delete = String(repeating: XCUIKeyboardKey.delete.rawValue, count: text.count)
            element.typeText(delete)
        }
        element.typeText(newText)
    }
    private func scrollUntilHittable(_ element: XCUIElement) {
        for _ in 0..<12 {
            if element.exists, element.isHittable { return }
            if element.exists, element.frame.midY < app.windows.firstMatch.frame.height * 0.45 {
                app.swipeDown()
            } else {
                app.swipeUp()
            }
        }
    }

    /// 点开关本体。
    ///
    /// SwiftUI 的 `Toggle` 在无障碍树里是**整行一个元素**（标签 + 开关），
    /// 元素中心落在标签与开关之间的空白处，点那里什么也不会发生。
    /// 开关本体在行的最右端，所以要点行宽的 ~92% 处。
    private func tapSwitch(_ element: XCUIElement) {
        element.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    }

    private func expect(_ id: String, _ condition: @autoclosure () -> Bool, _ message: String) {
        let ok = condition()
        print("CASE \(id) \(ok ? "PASS" : "FAIL"): \(message)")
        XCTAssertTrue(ok, "\(id): \(message)")
    }

    private func snapshot(_ id: String, step: Int) {
        try? FileManager.default.createDirectory(
            atPath: evidenceDirectory,
            withIntermediateDirectories: true
        )
        let screenshot = XCUIScreen.main.screenshot()
        let path = "\(evidenceDirectory)/\(id)-\(String(format: "%02d", step))-01-20261101.png"
        try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: path))
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "\(id)-step-\(step)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
