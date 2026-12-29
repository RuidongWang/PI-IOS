import Foundation
import PIiOSCore

/// A model question is a reply to a checkpoint. It cannot authorize a tool.
struct PersistentQuestion: Equatable {
    struct Choice: Equatable, Identifiable {
        let id: String
        let text: String
        var answer: String { "选择 \(id)：\(text)" }
    }

    let text: String
    let choices: [Choice]

    // The host stores the first 480 UTF-16 code units of a decision. Only use
    // a longer answer when the original assistant directive matches that prefix.
    init?(turn: RACPTurnRef, items: [RACPItem]) {
        guard let state = turn.persistent, state.phase == "needs_input" else { return nil }
        let prompt = state.nextAction.trimmingCharacters(in: .whitespacesAndNewlines)
        let limited = state.nextAction.utf16.count >= 480
        let answer = items.last { item in
            item.role == "assistant" && !item.isToolItem && (item.turnId == turn.id || item.turnId == nil)
        }
        if limited, let answer, answer.status != "streaming", answer.historyTextByteLength == nil,
           let full = Self.reason(in: answer.text),
           String(decoding: full.utf16.prefix(480), as: UTF16.self).utf8.elementsEqual(state.nextAction.utf8) {
            text = full
            choices = Self.parse(full)
        } else {
            text = prompt.isEmpty || prompt == "needs_input" ? "请核对会话内容，补充继续执行所需的信息。" : prompt
            choices = limited ? [] : Self.parse(prompt)
        }
    }

    static func reason(in message: String?) -> String? {
        guard let message, message.utf8.count <= 128 * 1024 else { return nil }
        var json = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if json.hasPrefix("```"), json.hasSuffix("```"), json.count >= 6 {
            json = String(json.dropFirst(3).dropLast(3))
            if json.prefix(4).lowercased() == "json" { json.removeFirst(4) }
            json = json.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard json.first == "{", json.last == "}",
              let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              root.count == 1, let directive = root["persistent"] as? [String: Any],
              directive["action"] as? String == "needs_input",
              let value = directive["reason"] as? String else { return nil }
        let question = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return question.isEmpty ? nil : question
    }

    // Labels have to form one ordered list. Ambiguous prose stays free-form.
    private static let label = try! NSRegularExpression(
        pattern: #"(?:^|[\s：:；;。！？!?])(?:[-*] +)?(?:\*\*)?[（(]?([A-ZＡ-Ｚ1-9１-９])[.．、:：)）](?![0-9])(?:\*\*)?[ \t]*"#)
    private static func parse(_ text: String) -> [Choice] {
        let source = text as NSString
        let matches = label.matches(in: text, range: NSRange(location: 0, length: source.length))
        guard (2...9).contains(matches.count) else { return [] }
        var choices: [Choice] = []
        for (index, match) in matches.enumerated() {
            let id = source.substring(with: match.range(at: 1)).folding(options: .widthInsensitive, locale: nil)
            let ordinal = (choices.first?.id ?? id) == "1" ? 49 : 65
            guard id == String(UnicodeScalar(ordinal + index)!) else { return [] }
            let start = NSMaxRange(match.range)
            let end = index + 1 < matches.count ? matches[index + 1].range.location : source.length
            var body = source.substring(with: NSRange(location: start, length: end - start))
            if let suffix = body.range(of: #"[。！？；;\n]\s*(?:我(?:的)?|个人)?(?:建议|推荐|请(?:你)?选择|请选择|请回复|请确认)"#, options: .regularExpression) {
                body = String(body[..<suffix.lowerBound])
            }
            let value = body.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "；;")))
            guard !value.isEmpty else { return [] }
            choices.append(.init(id: id, text: value))
        }
        return choices
    }
}

/// Freeze both the question and the destination while the user is deciding.
struct PersistentInputRequest: Identifiable {
    let id = UUID()
    let turnID: String
    let revision: Int?
    let question: PersistentQuestion
    let original: String
    let intent: SendIntent
    let fromSend: Bool

    @MainActor init?(session: SessionController, turn: RACPTurnRef, fromSend: Bool) {
        guard let intent = session.makeSendIntent(), intent.sessionID == turn.sessionId,
              intent.persistent?.resumeTurnId == nil, let question = PersistentQuestion(turn: turn, items: session.view.items) else { return nil }
        self.turnID = turn.id
        self.revision = turn.persistent?.revision
        self.question = question
        self.original = session.draftText
        self.intent = intent
        self.fromSend = fromSend
    }

    @MainActor func isCurrent(session: SessionController, tasks: TaskInbox) -> Bool {
        guard !session.isBusy, !session.isTurnRunning, !session.isAttaching, session.pendingApprovals.isEmpty,
              session.sendAdmission.isAllowed, session.matchesComposerDraft(intent, original: original),
              let current = tasks.persistentTurn(for: session), current.id == turnID,
              current.persistent?.revision == revision else { return false }
        return PersistentQuestion(turn: current, items: session.view.items) == question
    }

    func reply(selecting choice: PersistentQuestion.Choice?, supplement: String) -> String {
        guard let choice else { return supplement }
        let answer = choice.answer
        if supplement == answer || supplement.hasPrefix(answer + "\n") { return supplement }
        return supplement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? answer : answer + "\n\n" + supplement
    }

    @MainActor func prepare(reply: String, session: SessionController, tasks: TaskInbox) -> Bool {
        guard !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              isCurrent(session: session, tasks: tasks) else { return false }
        session.nextPersistent = .resume(confirmedTurnID: turnID)
        if !reply.utf8.elementsEqual(original.utf8) { session.draftText = reply }
        return true
    }
}
