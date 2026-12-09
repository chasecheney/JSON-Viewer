import Foundation
import UniformTypeIdentifiers

/// JSON Lines (.jsonl) and NDJSON (.ndjson): one JSON value per line.
/// Opened as an array with one item per line; saved back as one minified value per line.
public enum JSONLines {
    public static func parse(_ text: String) throws -> JSONValue {
        try JSONParser.parseLines(text)
    }

    /// One minified value per line, each ending in a line break. A non-array root
    /// (only possible if the user changed the root's type) is written as a single line.
    public static func string(from value: JSONValue, sortKeys: Bool = false) -> String {
        let items: [JSONValue]
        if case .array(let array) = value { items = array } else { items = [value] }
        var out = ""
        for item in items {
            out += JSONWriter.string(from: item, style: .minified, sortKeys: sortKeys)
            out += "\n"
        }
        return out
    }
}

/// The file types the app and its Quick Look extension handle.
public enum JSONFileTypes {
    /// .geojson; declared by the system, conforms to public.json.
    public static let geoJSON = UTType("public.geojson") ?? UTType(importedAs: "public.geojson", conformingTo: .json)
    /// .ndjson; declared by the system.
    public static let ndjson = UTType("public.ndjson") ?? UTType(importedAs: "public.ndjson", conformingTo: .utf8PlainText)
    /// .jsonl; macOS doesn't declare it, so the app imports this type in its Info.plist.
    public static let jsonLines = UTType(importedAs: "org.jsonlines.jsonl", conformingTo: .utf8PlainText)

    public static let all: [UTType] = [.json, geoJSON, jsonLines, ndjson]

    public static func isJSONLines(_ type: UTType) -> Bool {
        type.conforms(to: jsonLines) || type.conforms(to: ndjson)
    }

    /// For callers that only have a file name (e.g. Quick Look before the type is known).
    public static func isJSONLines(_ url: URL) -> Bool {
        if let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType, isJSONLines(type) {
            return true
        }
        return ["jsonl", "ndjson"].contains(url.pathExtension.lowercased())
    }
}
