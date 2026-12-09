import Foundation
import Testing
@testable import JSONCore

@Suite("Search")
struct JSONSearchTests {
    let document = try! JSONParser.parse(#"""
    {
      "name": "Ada Lovelace",
      "Email": "ada@example.com",
      "tags": ["math", "Engines"],
      "age": 36,
      "active": true,
      "spouse": null,
      "notes": { "email": "secondary@example.com", "ADA": "upper" }
    }
    """#)

    private func search(_ query: String, _ options: JSONSearchOptions = .init(), limit: Int = JSONSearch.defaultLimit) throws -> JSONSearchResult {
        try JSONSearch.find(in: document, matcher: JSONMatcher(query: query, options: options), limit: limit)
    }

    @Test func caseInsensitiveByDefault() throws {
        let result = try search("ada")
        // "name" value, "Email" value, notes.email? no; notes.ADA key.
        #expect(result.matches.map(\.indexPath) == [[0], [1], [6, 1]])
        #expect(result.matches[0] == JSONSearchMatch(indexPath: [0], inKey: false, inValue: true))
        #expect(result.matches[2] == JSONSearchMatch(indexPath: [6, 1], inKey: true, inValue: false))
        #expect(!result.isTruncated)
    }

    @Test func caseSensitive() throws {
        let result = try search("ADA", JSONSearchOptions(caseSensitive: true))
        #expect(result.matches.map(\.indexPath) == [[6, 1]])
    }

    @Test func keyAndValueInSameMatch() throws {
        let result = try search("email")
        #expect(result.matches.contains(JSONSearchMatch(indexPath: [1], inKey: true, inValue: false)))
        #expect(result.matches.contains(JSONSearchMatch(indexPath: [6, 0], inKey: true, inValue: false)))
    }

    @Test func scopes() throws {
        #expect(try search("email", JSONSearchOptions(scope: .keys)).matches.map(\.indexPath) == [[1], [6, 0]])
        #expect(try search("example", JSONSearchOptions(scope: .keys)).matches.isEmpty)
        #expect(try search("example", JSONSearchOptions(scope: .values)).matches.map(\.indexPath) == [[1], [6, 0]])
        #expect(try search("tags", JSONSearchOptions(scope: .values)).matches.isEmpty)
    }

    @Test func scalarsOfEveryType() throws {
        #expect(try search("36").matches.map(\.indexPath) == [[3]])
        #expect(try search("true").matches.map(\.indexPath) == [[4]])
        #expect(try search("null").matches.map(\.indexPath) == [[5]])
        #expect(try search("engines").matches.map(\.indexPath) == [[2, 1]])
    }

    @Test func regularExpression() throws {
        let options = JSONSearchOptions(regularExpression: true)
        #expect(try search(#"^\w+@example\.com$"#, options).matches.map(\.indexPath) == [[1], [6, 0]])
        #expect(try search("^a", options).matches.map(\.indexPath) == [[0], [1], [3], [4], [6, 1]])
    }

    @Test func invalidRegularExpression() {
        #expect(throws: JSONMatcherError.invalidRegularExpression) {
            try JSONMatcher(query: "(unclosed", options: JSONSearchOptions(regularExpression: true))
        }
        #expect(throws: JSONMatcherError.emptyQuery) {
            try JSONMatcher(query: "", options: JSONSearchOptions())
        }
    }

    @Test func limitTruncates() throws {
        let result = try search("a", limit: 2)
        #expect(result.matches.count == 2)
        #expect(result.isTruncated)
    }

    @Test func indexPathsResolveToNodes() throws {
        let root = JSONNode(root: document)
        for match in try search("e").matches {
            let node = try #require(root.node(at: match.indexPath))
            #expect(node.indexPath == match.indexPath)
        }
        #expect(root.node(at: [6, 1])?.label == .key("ADA"))
        #expect(root.node(at: [99]) == nil)
        #expect(root.node(at: []) === root)
    }

    @Test func rangesForHighlighting() throws {
        let plain = try JSONMatcher(query: "an", options: JSONSearchOptions())
        #expect(plain.ranges(in: "banana AN") == [NSRange(location: 1, length: 2), NSRange(location: 3, length: 2), NSRange(location: 7, length: 2)])
        let regex = try JSONMatcher(query: "a*", options: JSONSearchOptions(regularExpression: true))
        #expect(regex.ranges(in: "baab") == [NSRange(location: 1, length: 2)])
        #expect(plain.ranges(in: "😀an") == [NSRange(location: 2, length: 2)])
    }

    @Test func deepNestingIsSafe() throws {
        var text = "\"needle\""
        for _ in 0..<JSONParser.maxDepth - 1 { text = "[" + text + "]" }
        let value = try JSONParser.parse(text)
        let result = try JSONSearch.find(in: value, matcher: JSONMatcher(query: "needle", options: .init()))
        #expect(result.matches.first?.indexPath.count == JSONParser.maxDepth - 1)
    }

    @Test func largeDocument() throws {
        let items = (0..<100_000).map { #"{"id": \#($0), "name": "item \#($0)"}"# }
        let value = try JSONParser.parse("[" + items.joined(separator: ",") + "]")
        let result = try JSONSearch.find(in: value, matcher: JSONMatcher(query: "item 9999", options: .init()))
        // "item 9999" plus "item 99990" ... "item 99999"
        #expect(result.matches.count == 11)
    }
}
