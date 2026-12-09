import Foundation

extension JSONValue {
    /// Converts to another type, keeping as much as sensibly possible:
    /// e.g. `"42"` → `42`, `[1, 2]` → `{"0": 1, "1": 2}`, `{"a": 1}` → `[1]`, anything → its text as a string.
    public func converted(to kind: JSONKind) -> JSONValue {
        guard kind != self.kind else { return self }
        switch kind {
        case .string:
            switch self {
            case .object, .array: return .string(JSONWriter.string(from: self, style: .minified))
            case .null: return .string("")
            default: return .string(scalarText ?? "")
            }
        case .number:
            switch self {
            case .string(let s):
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if case .number(let n)? = try? JSONParser.parse(trimmed) { return .number(n) }
                return .number("0")
            case .bool(let b): return .number(b ? "1" : "0")
            default: return .number("0")
            }
        case .bool:
            switch self {
            case .string(let s): return .bool(["true", "yes", "1"].contains(s.lowercased().trimmingCharacters(in: .whitespaces)))
            case .number(let n): return .bool((Double(n) ?? 0) != 0)
            case .object, .array: return .bool(childCount > 0)
            default: return .bool(false)
            }
        case .null:
            return .null
        case .object:
            switch self {
            case .array(let elements):
                return .object(elements.enumerated().map { JSONMember(key: String($0.offset), value: $0.element) })
            case .string(let s):
                if case .object(let members)? = try? JSONParser.parse(s) { return .object(members) }
                return .object([])
            default:
                return .object([])
            }
        case .array:
            switch self {
            case .object(let members):
                return .array(members.map(\.value))
            case .string(let s):
                if case .array(let elements)? = try? JSONParser.parse(s) { return .array(elements) }
                return .array([])
            default:
                return .array([])
            }
        }
    }

    /// The value for text typed into an existing value's cell, or nil if it isn't valid.
    /// Strings stay strings (the text is taken literally); other values accept any JSON,
    /// so typing `"x"`, `[1, 2]` or `{}` changes the type on purpose.
    public static func parsingEdit(_ text: String, replacing old: JSONValue) -> JSONValue? {
        if case .string = old { return .string(text) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased() == "true" { return .bool(true) }
        if trimmed.lowercased() == "false" { return .bool(false) }
        if trimmed.lowercased() == "null" { return .null }
        return try? JSONParser.parse(trimmed)
    }

    /// Text shown in a cell when editing starts (strings without quotes or escapes).
    public var editText: String {
        switch self {
        case .object, .array: JSONWriter.string(from: self, style: .minified)
        default: scalarText ?? ""
        }
    }
}

/// How a JSON file is laid out, so saving can keep the original look.
public struct JSONTextFormat: Sendable, Equatable {
    public var style: JSONWriter.Style
    public var trailingNewline: Bool

    public init(style: JSONWriter.Style, trailingNewline: Bool) {
        self.style = style
        self.trailingNewline = trailingNewline
    }

    public static let standard = JSONTextFormat(style: .pretty(indent: 2), trailingNewline: true)

    /// Detects indentation (spaces, tabs or none) from the first indented line.
    public static func detect(in text: String) -> JSONTextFormat {
        let trailingNewline = text.hasSuffix("\n")
        let body = text.utf8.prefix(256 * 1024)
        var sawNewline = false
        var afterNewline = false
        var spaces = 0
        for byte in body {
            if byte == 0x0A {
                sawNewline = true
                afterNewline = true
                spaces = 0
                continue
            }
            guard afterNewline else { continue }
            switch byte {
            case 0x0D:
                continue
            case 0x09:
                if spaces == 0 { return JSONTextFormat(style: .tabs, trailingNewline: trailingNewline) }
                afterNewline = false
            case 0x20:
                spaces += 1
            default:
                if spaces > 0 {
                    return JSONTextFormat(style: .pretty(indent: min(spaces, 8)), trailingNewline: trailingNewline)
                }
                afterNewline = false
            }
        }
        // One line (a trailing newline doesn't count): minified.
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        if !sawNewline || lines.count <= 1 {
            return JSONTextFormat(style: .minified, trailingNewline: trailingNewline)
        }
        return JSONTextFormat(style: .pretty(indent: 2), trailingNewline: trailingNewline)
    }

    public func string(from value: JSONValue, sortKeys: Bool = false) -> String {
        JSONWriter.string(from: value, style: style, sortKeys: sortKeys) + (trailingNewline ? "\n" : "")
    }
}
