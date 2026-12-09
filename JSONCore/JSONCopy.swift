import Foundation

/// The ways a node can be copied to the clipboard.
public enum JSONCopyFormat: String, Sendable, CaseIterable, Identifiable {
    /// Scalars as plain text (strings without quotes or escapes); objects and arrays as pretty JSON.
    case value
    /// The member key, or the element index for array items.
    case key
    /// JSONPath, e.g. `$.users[0].email`.
    case path
    /// The node as pretty-printed JSON (strings keep their quotes).
    case json
    /// The node as minified JSON.
    case minifiedJSON

    public var id: Self { self }

    public var title: String {
        switch self {
        case .value: "Copy Value"
        case .key: "Copy Key"
        case .path: "Copy Path"
        case .json: "Copy as JSON"
        case .minifiedJSON: "Copy as Minified JSON"
        }
    }
}

extension JSONNode {
    /// Text for `format`, or nil when it does not apply (the root has no key).
    public func copyText(_ format: JSONCopyFormat) -> String? {
        switch format {
        case .value:
            if isContainer { return JSONWriter.string(from: value) }
            return value.scalarText
        case .key:
            switch label {
            case .root: return nil
            case .key(let key): return key
            case .index(let index): return String(index)
            }
        case .path:
            return path
        case .json:
            return JSONWriter.string(from: value)
        case .minifiedJSON:
            return JSONWriter.string(from: value, style: .minified)
        }
    }

    /// Menu title for `format`, e.g. "Copy Index" for array items.
    public func copyTitle(_ format: JSONCopyFormat) -> String {
        if format == .key, case .index = label { return "Copy Index" }
        return format.title
    }
}
