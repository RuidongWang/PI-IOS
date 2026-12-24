import Foundation
import XCTest
@testable import PIiOSCore

final class SidebarFilterPolicyTests: XCTestCase {
    func testSearchMatchesTitlesAndProjectsAndControlsGroupVisibilityAndEmptyState() {
        XCTAssertEqual(SidebarFilterPolicy.normalizedQuery("  Alpha  "), "alpha")
        XCTAssertEqual(SidebarFilterPolicy.normalizedQuery("\n\t"), "")
        XCTAssertEqual(SidebarFilterPolicy.normalizedQuery(""), "")
        XCTAssertEqual(SidebarFilterPolicy.normalizedQuery("修复 登录"), "修复 登录")

        let matches = [
            ("任意", "任意项目", "", true),
            ("Alpha One", "Workspace", "alpha", true),
            ("alpha one", "Workspace", "ALPHA", true),
            ("Beta One", "Workspace", "alpha", false),
            ("随便的标题", "Fixture Workspace", "workspace", true),
        ]
        for (title, project, query, expected) in matches {
            XCTAssertEqual(SidebarFilterPolicy.matches(title: title, projectName: project, query: query),
                           expected, "\(title) / \(project) / \(query)")
        }
        let empty = "尚未连接服务器，本机也没有缓存的历史。"
        let messages = [(false, "", empty), (false, "alpha", empty), (true, "alpha", "本机缓存中无匹配。"), (true, "", empty)]
        for (cached, query, message) in messages {
            XCTAssertEqual(SidebarFilterPolicy.offlineEmptyMessage(hasCachedSessions: cached, query: query),
                           message, "cached=\(cached), query=\(query)")
        }

        let groups: [(String, [String], String, Bool)] = [
            ("Workspace", [], "", true),
            ("Fixture Workspace", ["Alpha One"], "fixture", true),
            ("Workspace", ["Alpha One", "Beta Two"], "beta", true),
            ("Workspace", ["Alpha One"], "gamma", false),
        ]
        for (project, titles, query, expected) in groups {
            XCTAssertEqual(SidebarFilterPolicy.keepsGroup(projectName: project, sessionTitles: titles, query: query),
                           expected, "\(project) / \(query)")
        }

        for (query, collapsed) in [("alpha", false), ("", true)] {
            XCTAssertEqual(SidebarFilterPolicy.isCollapsed(storedCollapsed: true, query: query), collapsed, query)
            XCTAssertEqual(SidebarFilterPolicy.canToggleGroup(query: query), collapsed, query)
        }
        XCTAssertFalse(SidebarFilterPolicy.isCollapsed(storedCollapsed: false, query: ""))
    }
}
