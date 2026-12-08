import Foundation
import Testing
@testable import JSONCore

@Suite("Writer")
struct JSONWriterTests {
    let sample = #"{"z": [1.0, 2e10, {"x": null}], "a": "line\nbreak \"q\" é", "e": {}, "f": [], "d": true}"#

    @Test func minified() throws {
        let value = try JSONParser.parse(sample)
        #expect(JSONWriter.string(from: value, style: .minified)
            == #"{"z":[1.0,2e10,{"x":null}],"a":"line\nbreak \"q\" é","e":{},"f":[],"d":true}"#)
    }

    @Test func pretty() throws {
        let value = try JSONParser.parse(#"{"a": [1, {"b": null}], "c": {}}"#)
        let expected = """
        {
          "a": [
            1,
            {
              "b": null
            }
          ],
          "c": {}
        }
        """
        #expect(JSONWriter.string(from: value) == expected)
    }

    @Test func sortKeys() throws {
        let value = try JSONParser.parse(#"{"b": 1, "a": {"d": 1, "c": 2}}"#)
        #expect(JSONWriter.string(from: value, style: .minified, sortKeys: true) == #"{"a":{"c":2,"d":1},"b":1}"#)
    }

    @Test(arguments: [JSONWriter.Style.minified, .pretty(indent: 2), .pretty(indent: 4)])
    func roundTrip(style: JSONWriter.Style) throws {
        let value = try JSONParser.parse(sample)
        #expect(try JSONParser.parse(JSONWriter.string(from: value, style: style)) == value)
    }

    @Test func escapesControlCharacters() {
        #expect(JSONWriter.quoted("a\u{01}b\u{1F}") == #""a\u0001b\u001f""#)
    }

    @Test func summaries() {
        #expect(JSONValue.object([]).summary == "{ 0 keys }")
        #expect(JSONValue.array([.null]).summary == "[ 1 item ]")
        #expect(JSONValue.string("a\"b").summary == #""a\"b""#)
        #expect(JSONValue.number("1.50").summary == "1.50")
    }
}

@Suite("Node and path")
struct JSONNodeTests {
    @Test func childrenAndLabels() throws {
        let root = JSONNode(root: try JSONParser.parse(#"{"users": [{"email": "a@b.c"}], "first name": "x"}"#))
        #expect(root.label == .root)
        #expect(root.childCount == 2)
        let users = root.children[0]
        #expect(users.label == .key("users"))
        #expect(users.kind == .array)
        let email = users.children[0].children[0]
        #expect(email.label == .key("email"))
        #expect(email.depth == 3)
        #expect(email.path == "$.users[0].email")
        #expect(root.children[1].path == #"$["first name"]"#)
        #expect(root.path == "$")
        #expect(email.parent === users.children[0])
    }

    @Test func childrenAreCached() throws {
        let root = JSONNode(root: try JSONParser.parse("[1, 2]"))
        #expect(root.children[0] === root.children[0])
    }

    @Test func pathQuoting() {
        #expect(JSONPath.string(for: [.key("$id"), .key("_x9"), .key("9x"), .key(""), .key("a\"b"), .index(2)])
            == #"$.$id._x9["9x"][""]["a\"b"][2]"#)
    }
}
