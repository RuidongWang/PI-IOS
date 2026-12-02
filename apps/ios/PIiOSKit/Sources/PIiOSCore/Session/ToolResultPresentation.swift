import Foundation

/// Bounded presentation for tool results. The model payload may be very large,
/// but SwiftUI should never be asked to lay out the entire result on first draw.
public struct ToolResultPresentation: Equatable, Sendable {
    public let preview: String
    public let originalUTF8Bytes: Int
    public let previewUTF8Bytes: Int
    public let maxPreviewUTF8Bytes: Int

    public var isTruncated: Bool { originalUTF8Bytes > previewUTF8Bytes }

    public init(
        text: String,
        maxPreviewUTF8Bytes: Int = 32 * 1024
    ) {
        let cap = max(0, maxPreviewUTF8Bytes)
        let prefix = Self.prefix(text, withinUTF8Bytes: cap)
        preview = String(prefix.text)
        previewUTF8Bytes = prefix.bytes
        originalUTF8Bytes = text.utf8.count
        self.maxPreviewUTF8Bytes = cap
    }

    private static func prefix(_ text: String, withinUTF8Bytes cap: Int) -> (text: Substring, bytes: Int) {
        var used = 0
        var end = text.startIndex
        for index in text.indices {
            let next = text.index(after: index)
            let byteCount = text[index..<next].utf8.count
            guard byteCount <= cap - used else { break }
            used += byteCount
            end = next
            if used == cap { break }
        }
        return (text[..<end], used)
    }

    public var truncationNotice: String? {
        guard isTruncated else { return nil }
        return "结果过长：共 \(Self.byteCount(originalUTF8Bytes))，当前仅渲染前 \(Self.byteCount(previewUTF8Bytes))。"
    }

    /// 折叠态一行摘要：取正文第一段有意义的行（跳过空行与代码围栏），
    /// 超过 `maxCharacters` 个字符时截断并补省略号。
    /// 摘要限于前 4 KiB，额外读取至多一个 UTF-8 标量的字节来判断边界。
    public func summary(maxCharacters: Int = 80) -> String? {
        guard maxCharacters > 0 else { return nil }
        let budget = 4 * 1024
        // A lookahead scalar tells the grapheme iterator whether the cutoff
        // lies inside a cluster without scanning a potentially huge suffix.
        let boundedPreview = String(decoding: preview.utf8.prefix(budget + 4), as: UTF8.self)
        let window = Self.prefix(boundedPreview, withinUTF8Bytes: budget).text
        let line = window
            .split(whereSeparator: \.isNewline)
            .lazy
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("```") }
        guard let line else { return nil }
        if line.count > maxCharacters {
            let ellipsis = "…"
            let shortened = String(line.prefix(maxCharacters))
            return Self.prefix(shortened, withinUTF8Bytes: budget - ellipsis.utf8.count).text
                .trimmingCharacters(in: .whitespaces) + ellipsis
        }
        return line
    }

    private static func byteCount(_ value: Int) -> String {
        if value >= 1024 * 1024 {
            return String(format: "%.1f MB", Double(value) / Double(1024 * 1024))
        }
        if value >= 1024 {
            return String(format: "%.1f KB", Double(value) / 1024)
        }
        return "\(value) B"
    }
}
