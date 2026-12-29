import UIKit
import XCTest
@testable import PI_IOS

final class WorkspaceStockTemplateTests: XCTestCase {
    @MainActor
    func testStockRolesAndTeamArePortableAndDistinct() throws {
        let templates = WorkspaceStarterTemplate.stockCatalog
        let catalog = WorkspaceStarterTemplate.catalog
        XCTAssertEqual(Set(catalog.map(\.id)).count, catalog.count)
        let names = catalog.flatMap { $0.bots.map(\.name) }
        XCTAssertEqual(Set(names).count, names.count)
        XCTAssertTrue(catalog.contains { $0.name == "简报编辑组" })
        XCTAssertTrue(catalog.contains { $0.name == "写作助手" })
        XCTAssertGreaterThanOrEqual(templates.filter { $0.groups.isEmpty }.count, 4)

        var symbols = Set<String>()
        for item in templates {
            let bytes = try item.encoded()
            XCTAssertLessThan(bytes.count, 384 * 1024)
            let doc = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            XCTAssertEqual(Set(doc.keys), ["format", "version", "bots", "groups"])
            XCTAssertEqual(doc["format"] as? String, "pibot-team")
            XCTAssertEqual(doc["version"] as? Int, 3)
            let roles = try XCTUnwrap(doc["bots"] as? [[String: String]])
            XCTAssertEqual(roles.count, item.bots.count)
            for role in roles {
                XCTAssertEqual(Set(role.keys), ["ref", "name", "systemPrompt", "skillText"])
                let name = try XCTUnwrap(role["name"])
                let skill = try XCTUnwrap(role["skillText"])
                for term in ["用户提供", "来源", "时点", "单位", "复权", "不杜撰", "风险", "不执行交易", "不承诺收益"] {
                    XCTAssertTrue(skill.contains(term), "\(name) 缺少 \(term)")
                }
                let icon = WorkspaceBotGlyph.resolve(name: name, prompt: role["systemPrompt"] ?? "", id: UUID().uuidString)
                XCTAssertEqual(icon, WorkspaceBotGlyph.resolve(name: name))
                XCTAssertNotNil(UIImage(systemName: icon.symbol), name)
                XCTAssertTrue(symbols.insert(icon.symbol).inserted, name)
            }
        }

        let team = try XCTUnwrap(templates.first { $0.name == "股票投研组" })
        let group = try XCTUnwrap(team.groups.first)
        XCTAssertEqual(group.members, team.bots.map(\.ref))
        XCTAssertEqual(group.coordinator, group.members.first)
        XCTAssertEqual(Set(group.members).count, group.members.count)
        XCTAssertTrue((4...6).contains(group.members.count))
        XCTAssertEqual(Array(team.bots.prefix(3).map(\.name)), ["投研主笔", "财务核验员", "风险审查员"])
    }
}
