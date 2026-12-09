import Foundation

/// Serializes `JSONValue` back to text without changing number formatting or key order.
public enum JSONWriter {
    public enum Style: Sendable, Equatable {
        case pretty(indent: Int)
        case tabs
        case minified
    }

    public static func string(
        from value: JSONValue,
        style: Style = .pretty(indent: 2),
        sortKeys: Bool = false
    ) -> String {
        var out = ""
        write(value, into: &out, style: style, sortKeys: sortKeys, level: 0)
        return out
    }

    /// The JSON string literal for `s`, including surrounding quotes.
    public static func quoted(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.utf8.count + 2)
        appendQuoted(s, into: &out)
        return out
    }

    private static func write(_ value: JSONValue, into out: inout String, style: Style, sortKeys: Bool, level: Int) {
        switch value {
        case .null: out += "null"
        case .bool(let b): out += b ? "true" : "false"
        case .number(let n): out += n
        case .string(let s): appendQuoted(s, into: &out)
        case .array(let elements):
            if elements.isEmpty { out += "[]"; return }
            out += "["
            for (index, element) in elements.enumerated() {
                if index > 0 { out += "," }
                newline(into: &out, style: style, level: level + 1)
                write(element, into: &out, style: style, sortKeys: sortKeys, level: level + 1)
            }
            newline(into: &out, style: style, level: level)
            out += "]"
        case .object(let members):
            if members.isEmpty { out += "{}"; return }
            let ordered = sortKeys ? members.sorted { $0.key < $1.key } : members
            out += "{"
            for (index, member) in ordered.enumerated() {
                if index > 0 { out += "," }
                newline(into: &out, style: style, level: level + 1)
                appendQuoted(member.key, into: &out)
                out += style == .minified ? ":" : ": "
                write(member.value, into: &out, style: style, sortKeys: sortKeys, level: level + 1)
            }
            newline(into: &out, style: style, level: level)
            out += "}"
        }
    }

    private static func newline(into out: inout String, style: Style, level: Int) {
        switch style {
        case .pretty(let indent):
            out += "\n"
            out += String(repeating: " ", count: indent * level)
        case .tabs:
            out += "\n"
            out += String(repeating: "\t", count: level)
        case .minified:
            break
        }
    }

    private static func appendQuoted(_ s: String, into out: inout String) {
        out += "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "\u{00}"..."\u{1F}":
                out += String(format: "\\u%04x", scalar.value)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
    }
}
