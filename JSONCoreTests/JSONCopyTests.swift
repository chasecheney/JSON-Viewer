import Foundation
import Testing
@testable import JSONCore

@Suite("Copy")
struct JSONCopyTests {
    let root = JSONNode(root: try! JSONParser.parse(#"""
    {"name": "Ada \"the\" Countess\nof Lovelace", "big": 1.50, "on": false, "none": null,
     "first name": "x", "list": [10, {"k": "v"}]}
    """#))

    private func child(_ path: [Int]) -> JSONNode { root.node(at: path)! }

    @Test func valueOfScalarsIsPlainText() {
        #expect(child([0]).copyText(.value) == "Ada \"the\" Countess\nof Lovelace")
        #expect(child([1]).copyText(.value) == "1.50")
        #expect(child([2]).copyText(.value) == "false")
        #expect(child([3]).copyText(.value) == "null")
    }

    @Test func valueOfContainerIsPrettyJSON() {
        #expect(child([5, 1]).copyText(.value) == "{\n  \"k\": \"v\"\n}")
    }

    @Test func keyAndIndex() {
        #expect(child([4]).copyText(.key) == "first name")
        #expect(child([5, 0]).copyText(.key) == "0")
        #expect(root.copyText(.key) == nil)
        #expect(child([5, 0]).copyTitle(.key) == "Copy Index")
        #expect(child([4]).copyTitle(.key) == "Copy Key")
    }

    @Test func path() {
        #expect(child([4]).copyText(.path) == #"$["first name"]"#)
        #expect(child([5, 1, 0]).copyText(.path) == "$.list[1].k")
        #expect(root.copyText(.path) == "$")
    }

    @Test func jsonKeepsQuotesAndEscapes() {
        #expect(child([0]).copyText(.json) == #""Ada \"the\" Countess\nof Lovelace""#)
        #expect(child([5]).copyText(.minifiedJSON) == #"[10,{"k":"v"}]"#)
        #expect(child([5]).copyText(.json) == "[\n  10,\n  {\n    \"k\": \"v\"\n  }\n]")
    }

    @Test func copiedJSONParsesBackToTheSameValue() throws {
        let text = try #require(root.copyText(.json))
        #expect(try JSONParser.parse(text) == root.value)
    }
}
