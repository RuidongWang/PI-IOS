import PIHistoryTestSupport
import XCTest
@testable import PIiOSCore

final class HistoricalPresentationPropertyTests: XCTestCase {
    func testToolPreviewIsLongestWholeCharacterPrefixWithinTheByteBudget() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let pieces = ["x", "界", "e\u{301}", "🇨🇳", "👩🏽‍💻", "\r\n", "❤️"]
            let length = trial.index == 0 ? 1_024 : random.int(in: 0...128)
            let text = (0..<length).map { _ in random.pick(pieces) }.joined()
            let bytes = text.utf8.count
            let randomCap = random.int(in: 0...(bytes + 1))
            for budget in [-1, 0, 1, randomCap, max(0, bytes - 1), bytes, bytes + 1] {
                let view = ToolResultPresentation(text: text, maxPreviewUTF8Bytes: budget)
                let note = "\(trial.label) budget=\(budget) sourceBytes=\(bytes)"
                XCTAssertEqual(view.originalUTF8Bytes, bytes, note)
                XCTAssertEqual(view.previewUTF8Bytes, view.preview.utf8.count, note)
                XCTAssertLessThanOrEqual(view.previewUTF8Bytes, max(0, budget), note)
                XCTAssertEqual(Array(view.preview.utf8), Array(text.prefix(view.preview.count).utf8), note)
                if let next = text.dropFirst(view.preview.count).first {
                    XCTAssertGreaterThan(view.previewUTF8Bytes + String(next).utf8.count, max(0, budget), note)
                    XCTAssertTrue(view.isTruncated, note)
                    XCTAssertNotNil(view.truncationNotice, note)
                } else {
                    XCTAssertEqual(view.preview, text, note)
                    XCTAssertFalse(view.isTruncated, note)
                    XCTAssertNil(view.truncationNotice, note)
                }
            }
        }
    }

    func testToolUpdatesKeepStreamedBodyToolNameAndNativeCopyReference() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let session = SessionViewModel()
            let id = "tool-\(trial.index)"
            let name = random.pick(["read", "run", "查找"])
            let nativeID = "native-\(random.int(in: 1...9999))"
            let chunks = (0..<random.int(in: 1...16)).map { _ in random.pick(["abc", "\n", "🕯️", "内容"]) }
            let text = chunks.joined()
            let start = RACPItem(id: id, payload: .object(["id": .string(id), "itemType": .string("tool"), "toolName": .string(name)]))
            session.applySnapshot(.init(cursor: .init(epoch: "e", sequence: 1), revision: 1, items: [start]), replayComplete: true)
            func deliver(_ seq: Int, _ kind: String, data: [String: JSONValue]) throws {
                let envelope: JSONValue = .object(["kind": .string(kind), "sequence": .number(Double(seq)), "epoch": .string("e"),
                    "itemId": .string(id), "payload": .object(data)])
                let event = try JSONDecoder().decode(RACPEvent.self, from: JSONEncoder().encode(envelope))
                session.applyEvents([event, event])
            }
            for (index, chunk) in chunks.enumerated() {
                try deliver(index + 2, "tool.updated", data: ["itemId": .string(id), "delta": .string(chunk)])
            }
            XCTAssertEqual(session.item(id: id)?.text, text, trial.label)
            let completed: JSONValue = .object(["historyItemId": .string(nativeID), "textByteLength": .number(Double(text.utf8.count)),
                "content": .array(chunks.map { .object(["type": .string("text"), "text": .string($0)]) })])
            try deliver(chunks.count + 2, "tool.completed", data: ["itemId": .string(id), "status": .string("completed"), "result": completed])
            let result = try XCTUnwrap(session.item(id: id), trial.label)
            XCTAssertEqual(session.items.map(\.id), [id], trial.label)
            XCTAssertEqual(result.toolName, name, trial.label)
            XCTAssertEqual(result.text, text, trial.label)
            XCTAssertEqual(result.historyItemID, nativeID, trial.label)
            XCTAssertEqual(result.historyTextByteLength, text.utf8.count, trial.label)
        }
    }

    func testInterleavedToolsKeepStableAnchorsAndAttachmentOnlyFinalReplyStaysVisible() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let user = message("user-\(trial.index)", role: "user", text: "check")
            var items = [user]
            var groupMembers: [String] = []
            let tools = trial.index == 0 ? 1 : random.int(in: 1...14)
            for index in 0..<tools {
                if random.bool() {
                    items.append(message("blank-\(index)", role: "assistant", text: " \n\t"))
                }
                if index > 0 && random.bool() {
                    let transition = message("transition-\(index)", role: "assistant", text: "Working")
                    items.append(transition)
                    groupMembers.append(transition.id)
                }
                let tool = message("tool-\(index)", role: "tool", text: random.pick(["", "output"]))
                items.append(tool)
                groupMembers.append(tool.id)
                let current = ConversationRowIndex(items: items)
                XCTAssertEqual(current.rows.map(\.id), [user.id, "tool-group:turn:\(user.id)"], trial.label)
            }
            let filename = "图\(trial.index).png"
            let attachment: JSONValue = .object(["id": .string("image"), "sessionId": .string("session"), "kind": .string("image"),
                "fileName": .string(filename), "mimeType": .string("image/png"), "byteLength": .number(22),
                "sha256": .string(String(repeating: "a", count: 64)), "state": .string("ready"), "createdAt": .string("2026-01-01T00:00:00Z")])
            let final = RACPItem(id: "final", payload: .object(["id": .string("final"), "role": .string("assistant"), "attachments": .array([attachment])]))
            items.append(final)
            let display = ConversationRowIndex(items: items)
            XCTAssertEqual(final.attachments.map(\.fileName), [filename], trial.label)
            XCTAssertEqual(display.rows.map(\.id), [user.id, "tool-group:turn:\(user.id)", final.id], trial.label)
            let folded = try XCTUnwrap(display.rows.compactMap { row -> ToolCallGroup? in
                if case let .toolGroup(group) = row { return group }; return nil
            }.first, trial.label)
            XCTAssertEqual(folded.items.map(\.id), groupMembers, trial.label)
            XCTAssertEqual(folded.count, tools, trial.label)
            XCTAssertEqual(display.indexedItemCount, groupMembers.count + 2, trial.label)
            for member in groupMembers { XCTAssertEqual(display.anchorItemID(for: member), groupMembers[0], trial.label) }
            XCTAssertEqual(display.anchorItemID(for: final.id), final.id, trial.label)
        }
    }

    func testAgentMarkdownKeepsTableCellsAndLiteralFencedContentSeparate() throws {
        let run = try HistoryStressRun()
        for trial in run.trials {
            var random = trial.random
            let width = random.int(in: 2...6)
            let columns = (0..<width).map { "列\($0)" }
            let cells = (0..<random.int(in: 1...12)).map { row in
                (0..<width).map { column in "\(row)-\(column)-\(random.pick(["α", "值", "🦉"]))" }
            }
            let literal = random.pick(["| raw | cells |", "# literal heading", "- not a list", "**unparsed**"])
            let heading = "Run \(trial.index)"
            let lines = [["# \(heading)", "", columns.joined(separator: " | "), Array(repeating: "---", count: width).joined(separator: " | ")],
                         cells.map { $0.joined(separator: " | ") }, ["", "```text", literal, "```"]].flatMap { $0 }
            XCTAssertEqual(MarkdownParser.blocks(from: lines.joined(separator: "\n")), [
                .heading(level: 1, text: heading), .table(header: columns, rows: cells), .codeBlock(language: "text", code: literal),
            ], trial.label)
        }
    }

    func testLongRaggedTablesKeepEscapesAndStopBeforeQuote() {
        let cell = String(repeating: #"名\|字🧑🏽‍💻"#, count: 3_500)
        let rows = String(repeating: "| ``a`b | c`` | 值 | 末列 |\n", count: 2_500)
        let input = "A | B\n- | -\n" + #"p\\|q\|"# + "\n| \(cell) | 终 |\n" + rows + "> 引用 | 结束"
        let blocks = MarkdownParser.blocks(from: input)
        guard blocks.count == 2, case let .table(header, cells) = blocks[0] else {
            return XCTFail("Expected a table followed by a quote")
        }
        XCTAssertEqual(header, ["A", "B"])
        XCTAssertEqual(cells.count, 2_502)
        XCTAssertEqual(cells.first, [#"p\\"#, #"q\|"#])
        XCTAssertTrue(cells.dropFirst().first == [cell, "终"])
        XCTAssertTrue(cells.dropFirst(2).allSatisfy { $0 == ["``a`b | c``", "值", "末列"] })
        XCTAssertEqual(blocks[1], .quote(text: "引用 | 结束"))
    }

    private func message(_ id: String, role: String, text: String) -> RACPItem {
        .init(id: id, payload: .object(["id": .string(id), "role": .string(role), "text": .string(text)]))
    }
}
