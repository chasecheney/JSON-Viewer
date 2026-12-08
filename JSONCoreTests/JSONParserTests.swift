import Foundation
import Testing
@testable import JSONCore

@Suite("Parser")
struct JSONParserTests {
    @Test func scalars() throws {
        #expect(try JSONParser.parse("null") == .null)
        #expect(try JSONParser.parse("true") == .bool(true))
        #expect(try JSONParser.parse(" false ") == .bool(false))
        #expect(try JSONParser.parse("\"hi\"") == .string("hi"))
        #expect(try JSONParser.parse("-12.5e+3") == .number("-12.5e+3"))
        #expect(try JSONParser.parse("0") == .number("0"))
    }

    @Test func nested() throws {
        let value = try JSONParser.parse(#"{"a": [1, {"b": null}], "c": {}}"#)
        #expect(value == .object([
            JSONMember(key: "a", value: .array([.number("1"), .object([JSONMember(key: "b", value: .null)])])),
            JSONMember(key: "c", value: .object([])),
        ]))
        #expect(value.nodeCount == 6)
    }

    @Test func keepsKeyOrder() throws {
        let value = try JSONParser.parse(#"{"zebra": 1, "apple": 2, "mango": 3}"#)
        guard case .object(let members) = value else { Issue.record("not an object"); return }
        #expect(members.map(\.key) == ["zebra", "apple", "mango"])
    }

    @Test func keepsDuplicateKeys() throws {
        let value = try JSONParser.parse(#"{"a": 1, "a": 2}"#)
        guard case .object(let members) = value else { Issue.record("not an object"); return }
        #expect(members.count == 2)
        #expect(members.map(\.value) == [.number("1"), .number("2")])
    }

    @Test(arguments: ["1.0", "12345678901234567890123", "1e400", "-0", "0.000001", "1E-7"])
    func keepsNumberText(_ text: String) throws {
        #expect(try JSONParser.parse("[\(text)]") == .array([.number(text)]))
    }

    @Test func stringEscapes() throws {
        let value = try JSONParser.parse(#""a\"b\\c\/d\n\t\r\b\f\u00e9\ud83d\ude00""#)
        #expect(value == .string("a\"b\\c/d\n\t\r\u{08}\u{0C}é😀"))
    }

    @Test func loneSurrogatesBecomeReplacementCharacter() throws {
        #expect(try JSONParser.parse(#""\ud83dx""#) == .string("\u{FFFD}x"))
        #expect(try JSONParser.parse(#""\ude00""#) == .string("\u{FFFD}"))
        #expect(try JSONParser.parse(#""\ud83d\u0041""#) == .string("\u{FFFD}A"))
    }

    @Test func unicodeContent() throws {
        #expect(try JSONParser.parse(#"{"名前": "café 😀"}"#)
            == .object([JSONMember(key: "名前", value: .string("café 😀"))]))
    }

    @Test func byteOrderMarks() throws {
        let utf8BOM = Data([0xEF, 0xBB, 0xBF]) + Data("[1]".utf8)
        #expect(try JSONParser.parse(utf8BOM) == .array([.number("1")]))

        var utf16LE = Data([0xFF, 0xFE])
        utf16LE.append("{\"a\":true}".data(using: .utf16LittleEndian)!)
        #expect(try JSONParser.parse(utf16LE) == .object([JSONMember(key: "a", value: .bool(true))]))
    }

    // MARK: Errors

    private func parseError(_ text: String) -> JSONParseError? {
        do {
            _ = try JSONParser.parse(text)
            return nil
        } catch let error as JSONParseError {
            return error
        } catch {
            return nil
        }
    }

    @Test(arguments: [
        "",
        "   ",
        "[1,]",
        "{\"a\":1,}",
        "01",
        "1.",
        "1e",
        "-",
        "'single'",
        "{a: 1}",
        "\"unterminated",
        "\"tab\there\"",
        "[1 2]",
        "{\"a\" 1}",
        "tru",
        "nul",
        "[1] x",
        "\"\\x\"",
        "\"\\u12G4\"",
        "NaN",
        "[",
        "{",
    ])
    func rejectsInvalid(_ text: String) {
        #expect(parseError(text) != nil, "should reject \(text.debugDescription)")
    }

    @Test func errorPosition() throws {
        let text = """
        {
          "a": 1,
          "b": 2,
        }
        """
        let error = try #require(parseError(text))
        #expect(error.line == 4)
        #expect(error.column == 1)
        #expect(error.message.contains("Trailing comma"))
    }

    @Test func errorColumnCountsCharactersNotBytes() throws {
        let error = try #require(parseError(#"{"é😀": x}"#))
        #expect(error.line == 1)
        #expect(error.column == 8)
    }

    @Test func errorAfterCRLF() throws {
        let error = try #require(parseError("[1,\r\n  ?]"))
        #expect(error.line == 2)
        #expect(error.column == 3)
    }

    @Test func unterminatedStringPointsAtOpeningQuote() throws {
        let error = try #require(parseError(#"[1, "abc"#))
        #expect(error.column == 5)
    }

    @Test func depthLimit() throws {
        let ok = String(repeating: "[", count: JSONParser.maxDepth) + String(repeating: "]", count: JSONParser.maxDepth)
        #expect(throws: Never.self) { try JSONParser.parse(ok) }

        let tooDeep = String(repeating: "[", count: JSONParser.maxDepth + 1)
            + String(repeating: "]", count: JSONParser.maxDepth + 1)
        let error = try #require(parseError(tooDeep))
        #expect(error.message.contains("Nesting"))
    }

    @Test func largeDocument() throws {
        let items = (0..<50_000).map { #"{"id": \#($0), "name": "item \#($0)", "tags": ["a", "b"], "ok": true}"# }
        let text = "[" + items.joined(separator: ",") + "]"
        let value = try JSONParser.parse(text)
        #expect(value.childCount == 50_000)
        #expect(value.nodeCount == 1 + 50_000 * 7)
    }
}
