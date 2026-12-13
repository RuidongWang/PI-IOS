import Foundation

public struct MarkdownFormula: Equatable, Sendable {
    public let source: String
    public let latex: String
    public let isDisplay: Bool
    public let trailingPunctuation: String

    init(_ span: ArraySlice<Character>, followedBy suffix: ArraySlice<Character> = []) {
        isDisplay = span.starts(with: "$$") || span.starts(with: #"\["#)
        let width = span.first == "$" && !isDisplay ? 1 : 2
        latex = String(span.dropFirst(width).dropLast(width)).trimmingCharacters(in: .whitespacesAndNewlines)
        trailingPunctuation = isDisplay ? String(suffix.prefix { "，。！？；：、,.!?;:".contains($0) }) : ""
        source = String(span) + trailingPunctuation
    }
}

extension MarkdownParser {
    public static func inlineMath(in text: String, placeholder: Character) -> (markdown: String, formulas: [MarkdownFormula]) {
        guard text.utf8.contains(UInt8(ascii: "$")) || text.utf8.contains(UInt8(ascii: "\\")) else { return (text, []) }
        let chars = Array(text)
        var formulas: [MarkdownFormula] = []
        var markdown = ""
        var start = 0
        scanMath(in: chars) { range, complete in
            markdown += chars[start..<range.lowerBound]
            if complete {
                markdown.append(placeholder)
                formulas.append(MarkdownFormula(chars[range]))
            } else {
                for character in chars[range] {
                    if character.isASCII && (character.isPunctuation || character.isSymbol) { markdown.append("\\") }
                    markdown.append(character)
                }
            }
            start = range.upperBound
        }
        guard start > 0 else { return (text, []) }
        markdown += chars[start...]
        return (markdown, formulas)
    }

    static func appendParagraph(_ text: String, to blocks: inout [MarkdownBlock]) {
        guard text.contains("$$") || text.contains(#"\["#) else {
            blocks.append(.paragraph(text: text))
            return
        }
        let chars = Array(text)
        var start = 0
        func appendText(until end: Int) {
            let part = String(chars[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !part.isEmpty { blocks.append(.paragraph(text: part)) }
        }
        scanMath(in: chars) { range, complete in
            guard complete else { return }
            let formula = MarkdownFormula(chars[range], followedBy: chars[range.upperBound...])
            guard formula.isDisplay else { return }
            appendText(until: range.lowerBound)
            blocks.append(.math(formula))
            start = range.upperBound + formula.trailingPunctuation.count
        }
        appendText(until: chars.count)
    }

    private static func scanMath(in chars: [Character], visit: (Range<Int>, Bool) -> Void) {
        let codeEnds = codeSpanEnds(in: chars)
        var cursor = 0
        while cursor < chars.count {
            if chars[cursor] == "`" {
                if let end = codeEnds[cursor] {
                    cursor = end
                } else {
                    repeat { cursor += 1 } while cursor < chars.count && chars[cursor] == "`"
                }
            } else if let end = linkDestinationEnd(in: chars, at: cursor) {
                cursor = end
            } else if let end = formulaEnd(in: chars, at: cursor) {
                visit(cursor..<end, true)
                cursor = end
            } else if isExplicitOpener(in: chars, at: cursor) {
                let start = cursor
                while cursor < chars.count, !chars[cursor].isNewline { cursor += 1 }
                visit(start..<cursor, false)
            } else {
                cursor += chars[cursor] == "\\" ? 2 : 1
            }
        }
    }

    private static func isExplicitOpener(in chars: [Character], at start: Int) -> Bool {
        guard start + 1 < chars.count else { return false }
        switch (chars[start], chars[start + 1]) {
        case ("$", "$"), ("\\", "("), ("\\", "["): return true
        default: return false
        }
    }

    static func linkDestinationEnd(in chars: [Character], at start: Int) -> Int? {
        guard chars[start] == "]", start + 1 < chars.count, chars[start + 1] == "(" else { return nil }
        var cursor = start + 2
        var depth = 1
        while cursor < chars.count, !chars[cursor].isNewline {
            if chars[cursor] == "(" { depth += 1 }
            if chars[cursor] == ")" { depth -= 1 }
            if depth == 0 { return cursor + 1 }
            cursor += chars[cursor] == "\\" ? 2 : 1
        }
        return nil
    }

    static func displayMath(lines: [String], startingAt index: Int) -> (formula: MarkdownFormula, next: Int)? {
        let first = lines[index].trimmingCharacters(in: .whitespaces)
        guard first.hasPrefix("$$") || first.hasPrefix(#"\["#) else { return nil }
        let close = first.hasPrefix("$$") ? "$$" : #"\]"#
        var chars = Array(first)
        var next = index + 1
        if !first.dropFirst(2).contains(close) {
            while next < lines.count, chars.count < 4096 {
                let line = lines[next].trimmingCharacters(in: .whitespaces)
                guard !line.isEmpty, !line.hasPrefix("```"), !line.hasPrefix("~~~") else { return nil }
                chars.append("\n")
                chars.append(contentsOf: line)
                next += 1
                if line.contains(close) { break }
            }
        }
        guard let end = formulaEnd(in: chars, at: 0) else { return nil }
        let formula = MarkdownFormula(chars[..<end], followedBy: chars[end...])
        guard end + formula.trailingPunctuation.count == chars.count else { return nil }
        return (formula, next)
    }

    static func formulaEnd(in chars: [Character], at start: Int) -> Int? {
        let first = chars[start]
        guard (first == "$" || first == "\\"), start + 1 < chars.count else { return nil }
        let second = chars[start + 1]
        let single = !isExplicitOpener(in: chars, at: start)
        if single, first != "$" || second.isWhitespace || (start > 0 && chars[start - 1] == "$") { return nil }
        let body = start + (single ? 1 : 2)
        let display = !single && second != "("
        let possiblePrice = single && second.isNumber
        var cursor = body
        var hasContent = false
        while cursor < chars.count {
            let character = chars[cursor]
            if character == "`" || (!display && character.isNewline) { return nil }
            if possiblePrice, !character.isASCII, character.isPunctuation { return nil }
            if character == "\\", cursor + 1 < chars.count {
                let next = chars[cursor + 1]
                if !display, next.isNewline { return nil }
                if single, next == "(" || next == "[" { return nil }
                if first == "\\" {
                    if next == (second == "(" ? ")" : "]") { return hasContent ? cursor + 2 : nil }
                    if next == second { return nil }
                }
                hasContent = true
                cursor += 2
                continue
            }
            if character == "$", first == "$" {
                if single {
                    guard hasContent, !chars[cursor - 1].isWhitespace,
                          cursor + 1 == chars.count || (!chars[cursor + 1].isNumber && chars[cursor + 1] != "$") else { return nil }
                    if possiblePrice, chars[cursor - 1] == "|",
                       chars[body..<(cursor - 1)].allSatisfy({ $0.isNumber || $0 == "." || $0 == "," }) { return nil }
                    return cursor + 1
                }
                if cursor + 1 < chars.count, chars[cursor + 1] == "$" { return hasContent ? cursor + 2 : nil }
            }
            if !character.isWhitespace { hasContent = true }
            cursor += 1
        }
        return nil
    }
}
