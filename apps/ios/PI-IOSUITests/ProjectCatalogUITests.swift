import XCTest

final class ProjectCatalogUITests: XCTestCase {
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

        retry.tap()
        XCTAssertTrue(projectsStage.waitForExistence(timeout: 3))
        XCTAssertTrue(sessionsStage.waitForExistence(timeout: 5))
        XCTAssertTrue(sessionsStage.waitForNonExistence(timeout: 5))
        XCTAssertTrue(row.exists)
        XCTAssertFalse(retry.exists)
    }
}
