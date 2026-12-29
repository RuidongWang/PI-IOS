import Foundation
import PIiOSCore

extension RACPClient {
    func readSnapshot<Row: Sendable>(
        _ title: String, limit: Int, id: KeyPath<Row, String>,
        fetch: ([String: JSONValue]) async throws -> (rows: [Row], total: Int, nextCursor: String?)
    ) async throws -> [Row] {
        let source = socket
        var restarted = false
        while true {
            var params: [String: JSONValue] = ["limit": .number(Double(limit))]
            var seen = Set<Data>()
            var cursors = Set<String>()
            var rows: [Row] = []
            var expected: Int?
            do {
                while true {
                    try Task.checkCancellation()
                    guard socket === source else { throw RACPClientError.notConnected }
                    let page = try await fetch(params)
                    try Task.checkCancellation()
                    guard socket === source else { throw RACPClientError.notConnected }
                    guard page.total >= 0, expected == nil || page.total == expected, page.rows.count <= limit,
                          page.rows.allSatisfy({ row in
                              let key = row[keyPath: id]
                              return !key.isEmpty && seen.insert(Data(key.utf8)).inserted
                          }) else { throw RACPClientError.protocolMismatch("\(title)分页不一致") }
                    expected = page.total
                    rows.append(contentsOf: page.rows)
                    guard let cursor = page.nextCursor else {
                        guard rows.count == page.total else { throw RACPClientError.protocolMismatch("\(title)不完整") }
                        return rows
                    }
                    guard !page.rows.isEmpty, rows.count < page.total, !cursor.isEmpty, cursors.insert(cursor).inserted else {
                        throw RACPClientError.protocolMismatch("\(title)游标无效")
                    }
                    params["cursor"] = .string(cursor)
                }
            } catch RACPClientError.server(.cursorExpired, _) where !restarted && params["cursor"] != nil {
                restarted = true
            }
        }
    }
}
