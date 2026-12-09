import Foundation

/// A JSON value that preserves everything a round trip needs:
/// object key order, duplicate keys, and the exact source text of numbers.
public enum JSONValue: Sendable, Equatable {
    case object([JSONMember])
    case array([JSONValue])
    case string(String)
    /// The number exactly as written in the source (e.g. `1.0`, `1e400`, `12345678901234567890`).
    case number(String)
    case bool(Bool)
    case null

    public var kind: JSONKind {
        switch self {
        case .object: .object
        case .array: .array
        case .string: .string
        case .number: .number
        case .bool: .bool
        case .null: .null
        }
    }

    public var isContainer: Bool {
        switch self {
        case .object, .array: true
        default: false
        }
    }

    /// Number of direct children (members or elements); 0 for scalars.
    public var childCount: Int {
        switch self {
        case .object(let members): members.count
        case .array(let elements): elements.count
        default: 0
        }
    }

    /// The searchable text of a scalar (string contents, number text, `true`, `false`, `null`); nil for containers.
    public var scalarText: String? {
        switch self {
        case .object, .array: nil
        case .string(let s): s
        case .number(let n): n
        case .bool(let b): b ? "true" : "false"
        case .null: "null"
        }
    }

    /// Total number of values in this tree, including this one.
    public var nodeCount: Int {
        switch self {
        case .object(let members): 1 + members.reduce(0) { $0 + $1.value.nodeCount }
        case .array(let elements): 1 + elements.reduce(0) { $0 + $1.nodeCount }
        default: 1
        }
    }

    /// Short one-line text for display next to a key in a tree.
    public var summary: String {
        switch self {
        case .object(let members):
            members.count == 1 ? "{ 1 key }" : "{ \(members.count) keys }"
        case .array(let elements):
            elements.count == 1 ? "[ 1 item ]" : "[ \(elements.count) items ]"
        case .string(let s):
            JSONWriter.quoted(s)
        case .number(let n):
            n
        case .bool(let b):
            b ? "true" : "false"
        case .null:
            "null"
        }
    }
}

public struct JSONMember: Sendable, Equatable {
    public var key: String
    public var value: JSONValue

    public init(key: String, value: JSONValue) {
        self.key = key
        self.value = value
    }
}

public enum JSONKind: String, Sendable, CaseIterable {
    case object, array, string, number, bool, null

    public var displayName: String {
        switch self {
        case .object: "Object"
        case .array: "Array"
        case .string: "String"
        case .number: "Number"
        case .bool: "Boolean"
        case .null: "Null"
        }
    }
}
