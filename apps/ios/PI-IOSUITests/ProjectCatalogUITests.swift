import XCTest

final class ProjectCatalogUITests: XCTestCase {
    func testTaskCenterOpensWithNoActiveTasksAndOffline() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["PI_IOS_UI_FIXTURE_ROOT"] = "projects"
        app.launchEnvironment["PI_IOS_UI_FIXTURE_SIDEBAR"] = "0"
        for (scenario, status) in [("online-project-lifecycle", "暂无运行中的任务"),
                                   ("offline-two-hosts", "离线只读 · 缓存可能已过期"),
                                   ("empty-state", "添加服务器后可查看任务")] {
            app.launchEnvironment["PI_IOS_UI_FIXTURE_SCENARIO"] = scenario
            app.launch()
            defer { app.terminate() }
            if scenario == "empty-state" {
                app.buttons["打开侧边栏"].tap()
                app.buttons["sidebar.root.projects"].tap()
            }
            let entry = app.buttons["tasks.center"]
            XCTAssertTrue(entry.waitForExistence(timeout: 8), scenario)
            XCTAssertEqual(entry.label, "任务中心")
            entry.tap()
            XCTAssertTrue(app.navigationBars["任务中心"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts[status].exists)
            app.navigationBars["任务中心"].buttons["完成"].tap()
            XCTAssertTrue(app.navigationBars["任务中心"].waitForNonExistence(timeout: 5))
            XCTAssertTrue(entry.exists)
        }
    }

    func testTaskCenterShowsOnlyActiveSessionsAndOpensTheSelectedTask() {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launchEnvironment["PI_IOS_UI_FIXTURE_SCENARIO"] = "online-two-sessions"
        app.launchEnvironment["PI_IOS_UI_FIXTURE_ROOT"] = "projects"
        app.launchEnvironment["PI_IOS_UI_FIXTURE_SIDEBAR"] = "0"
        app.launch()
        defer { app.terminate() }
        let entry = app.buttons["tasks.center"]
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
        XCTAssertEqual(entry.label, "任务中心")
        XCTAssertFalse(app.buttons["tasks.open.S2"].exists)
        XCTAssertFalse(app.buttons["projects.session.S2"].exists)
        XCTAssertTrue(app.buttons["projects.row.fixture-online-project"].exists)
        entry.tap()
        XCTAssertTrue(app.navigationBars["任务中心"].waitForExistence(timeout: 5))
        let task = app.buttons["tasks.center.open.S2"]
        XCTAssertFalse(app.buttons["tasks.center.open.S1"].exists)
        XCTAssertTrue(task.waitForExistence(timeout: 3))
        XCTAssertTrue(task.isHittable)
        task.tap()
        XCTAssertTrue(app.navigationBars["Fixture S2 Beta"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.navigationBars["任务中心"].exists)
    }

    func testCatalogProgressKeepsExistingProjectsAndRetriesAfterTimeout() {
        let app = XCUIApplication()
        app.launchEnvironment["PI_IOS_UI_FIXTURE_SCENARIO"] = "online-project-catalog-retry"
        app.launchArguments += ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        defer { app.terminate() }
        let projectsRoot = app.buttons["sidebar.root.projects"]
        XCTAssertTrue(projectsRoot.waitForExistence(timeout: 5))
        projectsRoot.tap()

        let projectsStage = app.descendants(matching: .any)["projects.catalog.projects"].firstMatch
        let sessionsStage = app.descendants(matching: .any)["projects.catalog.sessions"].firstMatch
        let row = app.buttons["projects.row.P1"]
        XCTAssertTrue(projectsStage.waitForExistence(timeout: 3))
        XCTAssertTrue(sessionsStage.waitForExistence(timeout: 5))
        XCTAssertTrue(row.exists)
        let retry = app.buttons["projects.catalog.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        XCTAssertTrue(row.exists)
        XCTAssertTrue(app.buttons["tasks.center"].exists)

        retry.tap()
        XCTAssertTrue(projectsStage.waitForExistence(timeout: 3))
        XCTAssertTrue(sessionsStage.waitForExistence(timeout: 5))
        XCTAssertTrue(sessionsStage.waitForNonExistence(timeout: 5))
        XCTAssertTrue(row.exists)
        XCTAssertFalse(retry.exists)
        XCTAssertTrue(app.buttons["tasks.center"].exists)
    }
}
