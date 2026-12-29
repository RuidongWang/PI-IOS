import XCTest
import PIiOSCore
@testable import PI_IOS

final class WorkspaceBotModelEditorTests: XCTestCase {
    @MainActor
    func testScopedModelSelectionAndLegacyFallback() throws {
        let data = #"""
        {"id":"first","name":"Service","vendorKey":"local","type":"local","protocol":"local","baseUrl":"https://first.invalid",
         "authKind":"none","hasApiKey":false,"isDefault":true,"createdAt":"","updatedAt":"",
         "models":[{"id":"shared","displayName":"Model","contextWindow":50000,"maxTokens":5000,"thinkingLevels":["high","max"],"supportsImages":false},
                   {"id":"other","displayName":"Model","contextWindow":50000,"maxTokens":5000,"thinkingLevels":[],"supportsImages":false}]}
        """#
        let first = try JSONDecoder().decode(RACPV2Provider.self, from: Data(data.utf8))
        var second = first
        second.id = "second"
        second.name = "Second service"
        second.baseUrl = "https://second.invalid"
        let services = [first, second]
        let json = #"""
        {"id":"pi-chief","name":"Pi","prompt":"lead","skill":"","thinking":"high","modelId":"shared","version":1}
        """#
        let oldBot = try JSONDecoder().decode(WorkspaceBoard.Bot.self, from: Data(json.utf8))
        var draft = WorkspaceBotModelDraft(bot: oldBot)
        XCTAssertTrue(draft.legacyModel)
        func save(_ draft: WorkspaceBotModelDraft, modern: Bool) -> WorkspaceCommand {
            var command = WorkspaceCommand(.bot, id: oldBot.id)
            draft.configure(&command, supportsPinning: modern)
            return command
        }
        for modern in [true, false] {
            let legacy = save(draft, modern: modern)
            XCTAssertNil(legacy.providerId)
            XCTAssertNil(legacy.baseUrl)
            XCTAssertEqual(legacy.modelId, "shared")
            XCTAssertEqual(legacy.thinking, "high")
        }
        draft.chooseProvider(first)
        XCTAssertNotNil(draft.issue(in: services, supportsPinning: true))
        draft.chooseModel("shared")
        draft.thinking = "max"
        XCTAssertNil(draft.issue(in: services, supportsPinning: true))
        let original = draft
        draft.chooseProvider(second)
        XCTAssertEqual(draft.modelID, "")
        XCTAssertEqual(draft.thinking, "")
        draft.chooseModel("shared")
        draft.thinking = "high"
        XCTAssertNil(draft.issue(in: services, supportsPinning: true))
        XCTAssertEqual(original.provider(in: services)?.id, first.id)
        XCTAssertEqual(draft.provider(in: services)?.id, second.id)
        XCTAssertTrue(draft.summary(in: services).contains("Second service"))
        XCTAssertTrue(draft.summary(in: services).contains("shared"))
        let pinned = save(draft, modern: true)
        XCTAssertEqual(pinned.providerId, second.id)
        XCTAssertEqual(pinned.baseUrl, second.baseUrl)
        XCTAssertEqual(pinned.modelId, "shared")
        XCTAssertEqual(pinned.thinking, "high")
        XCTAssertNotNil(draft.issue(in: [first], supportsPinning: true))
        var changed = second
        changed.baseUrl = "https://changed.invalid"
        XCTAssertNotNil(draft.issue(in: [first, changed], supportsPinning: true))
        XCTAssertEqual(save(draft, modern: true).baseUrl, second.baseUrl)
        changed = second
        changed.models.removeFirst()
        XCTAssertNotNil(draft.issue(in: [first, changed], supportsPinning: true))
        draft.chooseModel("other")
        XCTAssertEqual(draft.thinking, "")
        draft.thinking = "high"
        XCTAssertNotNil(draft.issue(in: services, supportsPinning: true))
        draft.thinking = "off"
        XCTAssertNil(draft.issue(in: services, supportsPinning: true))
        draft.chooseProvider(second)
        XCTAssertEqual(draft.modelID, "other")
        draft.chooseProvider(nil)
        XCTAssertTrue(draft.followsDefault)
        let reset = save(draft, modern: true)
        XCTAssertEqual(reset.providerId, "")
        XCTAssertEqual(reset.baseUrl, "")
        XCTAssertEqual(reset.modelId, "")
        XCTAssertEqual(reset.thinking, "")
        XCTAssertNil(save(draft, modern: false).providerId)
    }
}
