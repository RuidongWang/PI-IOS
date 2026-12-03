import Foundation

/// 协议保真的 JSON 容器。
///
/// 契约只冻结了部分对象的形状（`docs/api/ios-client.md` §3.1 说明「参数形状以上游
/// operations.ts 的 typebox schema 为准」）。对未冻结形状的部分（事件帧、`items[]`、
/// `project/browse` 的 `entries[]`），客户端**不得**臆造字段名：这里保留原始 JSON，
/// 需要时再用 `value(at:)` 读已知键，避免把猜测写进类型。
public enum JSONValue: Equatable, Sendable {
    private static let maxSafeJSONInteger: Int64 = 9_007_199_254_740_991

    case null
    case bool(Bool)
    case number(Double)
    case integer(Int64)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    /// 按路径读取嵌套字段（对象键序列）。任何一段类型不符即返回 nil。
    public func value(at path: [String]) -> JSONValue? {
        var current = self
        for key in path {
            guard case let .object(dict) = current, let next = dict[key] else { return nil }
            current = next
        }
        return current
    }

    public var stringValue: String? {
        if case let .string(value) = self { return value }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case let .number(value):
            return Int(exactly: value)
        case let .integer(value):
            return Int(exactly: value)
        case let .string(text):
            return Int(text)
        default:
            return nil
        }
    }

    public var boolValue: Bool? {
        if case let .bool(value) = self { return value }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case let .array(value) = self { return value }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case let .object(value) = self { return value }
        return nil
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): return true
        case let (.bool(lhs), .bool(rhs)): return lhs == rhs
        case let (.number(lhs), .number(rhs)): return lhs == rhs
        case let (.integer(lhs), .integer(rhs)): return lhs == rhs
        case let (.number(number), .integer(integer)), let (.integer(integer), .number(number)):
            return Int64(exactly: number) == integer
        case let (.string(lhs), .string(rhs)): return equalUTF8(lhs, rhs)
        case let (.array(lhs), .array(rhs)): return lhs == rhs
        case let (.object(lhs), .object(rhs)):
            // Dictionary uses canonical-equivalent keys. Inspect stored spellings
            // so comparing two JSON objects does not erase a change on the wire.
            return lhs.count == rhs.count && lhs.allSatisfy { key, value in
                guard let index = rhs.index(forKey: key) else { return false }
                return equalUTF8(key, rhs[index].key) && value == rhs[index].value
            }
        default: return false
        }
    }

    private static func equalUTF8(_ lhs: String, _ rhs: String) -> Bool {
        // Preserve wire spelling and reuse shared storage for large payloads.
        var lhs = lhs
        var rhs = rhs
        return lhs.withUTF8 { left in
            rhs.withUTF8 { right in
                guard left.count == right.count else { return false }
                guard let leftStart = left.baseAddress, let rightStart = right.baseAddress else {
                    return left.isEmpty
                }
                return leftStart == rightStart || memcmp(leftStart, rightStart, left.count) == 0
            }
        }
    }
}

extension JSONValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self),
                  !(-Self.maxSafeJSONInteger...Self.maxSafeJSONInteger).contains(value) {
            // Beyond this range the shortest decimal encoding of a Double can
            // change the integer even when the Double itself represents it exactly.
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "不支持的 JSON 值"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case let .bool(value): try container.encode(value)
        case let .number(value): try container.encode(value)
        case let .integer(value): try container.encode(value)
        case let .string(value): try container.encode(value)
        case let .array(value): try container.encode(value)
        case let .object(value): try container.encode(value)
        }
    }
}

public extension Decodable {
    /// 从原始 JSON 值解出具体类型（先重编码再解码，用于「保留原样 + 需要时解析」的场景）。
    static func decoded(from value: JSONValue) throws -> Self {
        let data = try JSONEncoder().encode(value)
        return try JSONDecoder().decode(Self.self, from: data)
    }
}
