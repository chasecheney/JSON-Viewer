import Foundation
import JSONCore
import Testing

@Suite("JSON Lines")
struct JSONLinesTests {
    @Test func parsesOneValuePerLine() throws {
        let value = try JSONLines.parse("{\"a\":1}\n[1,2]\n\"text\"\n42\n")
        #expect(value == .array([
            .object([JSONMember(key: "a", value: .number("1"))]),
            .array([.number("1"), .number("2")]),
            .string("text"),
            .number("42"),
        ]))
    }

    @Test func skipsBlankLinesAndHandlesCRLF() throws {
        let value = try JSONLines.parse("\r\n{\"a\":true}\r\n   \r\n\nnull")
        #expect(value == .array([.object([JSONMember(key: "a", value: .bool(true))]), .null]))
    }

    @Test func emptyFileIsEmptyArray() throws {
        #expect(try JSONLines.parse("") == .array([]))
        #expect(try JSONLines.parse("\n\n") == .array([]))
    }

    @Test func errorsReportTheLineInTheFile() {
        #expect(throws: JSONParseError(message: "Trailing comma before '}' is not allowed", line: 3, column: 8)) {
            try JSONLines.parse("{\"a\":1}\n\n{\"b\":2,}\n")
        }
    }

    @Test func twoValuesOnOneLineIsAnError() {
        #expect(throws: JSONParseError.self) { try JSONLines.parse("1 2\n") }
    }

    @Test func prettyPrintedJSONIsNotJSONLines() {
        #expect(throws: JSONParseError.self) { try JSONLines.parse("{\n  \"a\": 1\n}\n") }
    }

    @Test func writesOneMinifiedValuePerLine() throws {
        let text = "{\"b\": 1, \"a\": [1, 2]}\n\"x\"\n"
        let value = try JSONLines.parse(text)
        #expect(JSONLines.string(from: value) == "{\"b\":1,\"a\":[1,2]}\n\"x\"\n")
        #expect(JSONLines.string(from: value, sortKeys: true) == "{\"a\":[1,2],\"b\":1}\n\"x\"\n")
        #expect(JSONLines.string(from: .array([])) == "")
        #expect(JSONLines.string(from: .object([])) == "{}\n")
    }

    @Test func roundTripsCompactFilesUnchanged() throws {
        let text = "{\"id\":1,\"name\":\"Ada\"}\n{\"id\":2,\"tags\":[\"x\"]}\n"
        #expect(JSONLines.string(from: try JSONLines.parse(text)) == text)
    }

    @Test func recognisesFileTypes() {
        #expect(JSONFileTypes.isJSONLines(URL(fileURLWithPath: "/tmp/a.jsonl")))
        #expect(JSONFileTypes.isJSONLines(URL(fileURLWithPath: "/tmp/a.NDJSON")))
        #expect(!JSONFileTypes.isJSONLines(URL(fileURLWithPath: "/tmp/a.json")))
        #expect(!JSONFileTypes.isJSONLines(URL(fileURLWithPath: "/tmp/a.geojson")))
        #expect(JSONFileTypes.geoJSON.conforms(to: .json))
        #expect(JSONFileTypes.isJSONLines(JSONFileTypes.ndjson))
    }
}
