import Foundation
import Testing
@testable import JSONCore

@MainActor
@Suite("Editing")
struct JSONEditingTests {
    let source = #"{"name": "Ada", "tags": ["a", "b", "c"], "nested": {"x": 1}}"#

    private func makeEditor() throws -> (JSONTreeEditor, UndoManager) {
        let editor = JSONTreeEditor(value: try JSONParser.parse(source))
        let undo = UndoManager()
        undo.groupsByEvent = false
        editor.undoManager = undo
        return (editor, undo)
    }

    @discardableResult
    private func step<T>(_ undo: UndoManager, _ body: () throws -> T) rethrows -> T {
        undo.beginUndoGrouping()
        defer { undo.endUndoGrouping() }
        return try body()
    }

    private func json(_ editor: JSONTreeEditor) -> String {
        JSONWriter.string(from: editor.root.value, style: .minified)
    }

    @Test func setValueAndUndoRedo() throws {
        let (editor, undo) = try makeEditor()
        let name = try #require(editor.root.node(at: [0]))
        step(undo) { editor.setValue(.string("Grace"), of: name) }
        #expect(json(editor) == #"{"name":"Grace","tags":["a","b","c"],"nested":{"x":1}}"#)
        #expect(undo.undoActionName == "Edit Value")
        undo.undo()
        #expect(json(editor) == #"{"name":"Ada","tags":["a","b","c"],"nested":{"x":1}}"#)
        undo.redo()
        #expect(json(editor) == #"{"name":"Grace","tags":["a","b","c"],"nested":{"x":1}}"#)
        #expect(editor.version == 3)
    }

    @Test func renameKeyRejectsDuplicates() throws {
        let (editor, undo) = try makeEditor()
        let name = try #require(editor.root.node(at: [0]))
        #expect(throws: JSONEditError.duplicateKey("tags")) { try editor.renameKey(of: name, to: "tags") }
        try step(undo) { try editor.renameKey(of: name, to: "first") }
        #expect(json(editor).hasPrefix(#"{"first":"Ada""#))
        undo.undo()
        #expect(json(editor).hasPrefix(#"{"name":"Ada""#))
        #expect(throws: JSONEditError.notEditable) {
            try editor.renameKey(of: editor.root.node(at: [1, 0])!, to: "x")
        }
    }

    @Test func insertIntoArrayRenumbersAndUndoes() throws {
        let (editor, undo) = try makeEditor()
        let tags = try #require(editor.root.node(at: [1]))
        let inserted = try step(undo) { try editor.insert(.string("new"), into: tags, at: 1) }
        #expect(json(editor).contains(#""tags":["a","new","b","c"]"#))
        #expect(inserted.label == .index(1))
        #expect(tags.children.map(\.label) == [.index(0), .index(1), .index(2), .index(3)])
        #expect(tags.children[3].path == "$.tags[3]")
        #expect(editor.nodeCount == 9)
        undo.undo()
        #expect(json(editor).contains(#""tags":["a","b","c"]"#))
        #expect(editor.nodeCount == 8)
    }

    @Test func insertIntoObjectUsesUniqueKey() throws {
        let (editor, undo) = try makeEditor()
        let nested = try #require(editor.root.node(at: [2]))
        try step(undo) { try editor.insert(.null, key: "x", into: nested, at: 1) }
        try step(undo) { try editor.insert(.null, key: "x", into: nested, at: 2) }
        #expect(nested.children.map(\.key) == ["x", "x 2", "x 3"])
    }

    @Test func removeAndUndoRestoresSubtree() throws {
        let (editor, undo) = try makeEditor()
        let nested = try #require(editor.root.node(at: [2]))
        _ = nested.children // build children so the edit happens on materialised nodes
        try step(undo) { try editor.remove(editor.root.node(at: [1])!) }
        #expect(json(editor) == #"{"name":"Ada","nested":{"x":1}}"#)
        #expect(nested.indexInParent == 1)
        undo.undo()
        #expect(json(editor) == #"{"name":"Ada","tags":["a","b","c"],"nested":{"x":1}}"#)
        #expect(throws: JSONEditError.notEditable) { try editor.remove(editor.root) }
    }

    @Test func duplicate() throws {
        let (editor, undo) = try makeEditor()
        try step(undo) { try editor.duplicate(editor.root.node(at: [2])!) }
        #expect(json(editor) == #"{"name":"Ada","tags":["a","b","c"],"nested":{"x":1},"nested copy":{"x":1}}"#)
        try step(undo) { try editor.duplicate(editor.root.node(at: [1, 2])!) }
        #expect(json(editor).contains(#""tags":["a","b","c","c"]"#))
    }

    @Test func changeType() throws {
        let (editor, undo) = try makeEditor()
        step(undo) { editor.changeType(of: editor.root.node(at: [1])!, to: .object) }
        #expect(json(editor).contains(#""tags":{"0":"a","1":"b","2":"c"}"#))
        #expect(undo.undoActionName == "Change Type")
        undo.undo()
        #expect(json(editor).contains(#""tags":["a","b","c"]"#))
    }

    /// Undo steps refer to paths, so they still work after nodes were recreated by other undos.
    @Test func longUndoChainAcrossRecreatedNodes() throws {
        let (editor, undo) = try makeEditor()
        let original = json(editor)
        step(undo) { editor.setValue(.number("2"), of: editor.root.node(at: [2, 0])!) }
        try step(undo) { try editor.remove(editor.root.node(at: [2])!) }
        try step(undo) { try editor.insert(.bool(true), key: "flag", into: editor.root, at: 0) }
        try step(undo) { try editor.renameKey(of: editor.root.node(at: [1])!, to: "who") }
        let edited = json(editor)
        #expect(edited == #"{"flag":true,"who":"Ada","tags":["a","b","c"]}"#)
        for _ in 0..<4 { undo.undo() }
        #expect(json(editor) == original)
        for _ in 0..<4 { undo.redo() }
        #expect(json(editor) == edited)
    }

    @Test func changeNotifications() throws {
        let (editor, undo) = try makeEditor()
        var changes: [String] = []
        editor.onChange = { change in
            switch change {
            case .replaced(let n): changes.append("replaced \(n.path)")
            case .renamed(let n): changes.append("renamed \(n.path)")
            case .inserted(let p, let i, _): changes.append("inserted \(p.path) \(i)")
            case .removed(let p, let i, _): changes.append("removed \(p.path) \(i)")
            }
        }
        try step(undo) { try editor.insert(.null, into: editor.root.node(at: [1])!, at: 0) }
        undo.undo()
        #expect(changes == ["inserted $.tags 0", "removed $.tags 0"])
    }

    @Test func editingWithoutUndoManagerStillWorks() throws {
        let editor = JSONTreeEditor(value: try JSONParser.parse("[1]"))
        try editor.insert(.number("2"), into: editor.root, at: 1)
        #expect(json(editor) == "[1,2]")
    }
}

@Suite("Conversion and format")
struct JSONConversionTests {
    @Test func conversions() {
        #expect(JSONValue.string("42").converted(to: .number) == .number("42"))
        #expect(JSONValue.string("abc").converted(to: .number) == .number("0"))
        #expect(JSONValue.number("1.5").converted(to: .string) == .string("1.5"))
        #expect(JSONValue.null.converted(to: .string) == .string(""))
        #expect(JSONValue.bool(true).converted(to: .number) == .number("1"))
        #expect(JSONValue.number("0").converted(to: .bool) == .bool(false))
        #expect(JSONValue.string("Yes").converted(to: .bool) == .bool(true))
        #expect(JSONValue.array([.null, .bool(true)]).converted(to: .object)
            == .object([JSONMember(key: "0", value: .null), JSONMember(key: "1", value: .bool(true))]))
        #expect(JSONValue.object([JSONMember(key: "a", value: .number("1"))]).converted(to: .array) == .array([.number("1")]))
        #expect(JSONValue.array([.number("1")]).converted(to: .string) == .string("[1]"))
        #expect(JSONValue.string("[1,2]").converted(to: .array) == .array([.number("1"), .number("2")]))
        #expect(JSONValue.string("x").converted(to: .null) == .null)
    }

    @Test func parsingEdits() {
        #expect(JSONValue.parsingEdit("hello \"world\"", replacing: .string("")) == .string("hello \"world\""))
        #expect(JSONValue.parsingEdit(" 12.50 ", replacing: .number("1")) == .number("12.50"))
        #expect(JSONValue.parsingEdit("TRUE", replacing: .null) == .bool(true))
        #expect(JSONValue.parsingEdit("[1]", replacing: .null) == .array([.number("1")]))
        #expect(JSONValue.parsingEdit("\"text\"", replacing: .number("1")) == .string("text"))
        #expect(JSONValue.parsingEdit("abc", replacing: .number("1")) == nil)
        #expect(JSONValue.parsingEdit("01", replacing: .number("1")) == nil)
    }

    @Test func editText() {
        #expect(JSONValue.string("a\nb").editText == "a\nb")
        #expect(JSONValue.number("1e5").editText == "1e5")
        #expect(JSONValue.null.editText == "null")
    }

    @Test(arguments: [
        ("{\n  \"a\": 1\n}\n", JSONTextFormat(style: .pretty(indent: 2), trailingNewline: true)),
        ("{\n    \"a\": [\n        1\n    ]\n}", JSONTextFormat(style: .pretty(indent: 4), trailingNewline: false)),
        ("{\n\t\"a\": 1\n}\n", JSONTextFormat(style: .tabs, trailingNewline: true)),
        ("{\"a\":1,\"b\":[1,2]}", JSONTextFormat(style: .minified, trailingNewline: false)),
        ("{\"a\":1}\n", JSONTextFormat(style: .minified, trailingNewline: true)),
        ("{\r\n   \"a\": 1\r\n}", JSONTextFormat(style: .pretty(indent: 3), trailingNewline: false)),
    ])
    func detectsFormat(_ text: String, _ expected: JSONTextFormat) {
        #expect(JSONTextFormat.detect(in: text) == expected)
    }

    @Test func roundTripsOriginalLayout() throws {
        for text in ["{\n    \"a\": [\n        1,\n        true\n    ]\n}\n", "{\n\t\"a\": {\n\t\t\"b\": null\n\t}\n}", "[1,{\"x\":\"y\"}]"] {
            let format = JSONTextFormat.detect(in: text)
            #expect(format.string(from: try JSONParser.parse(text)) == text)
        }
    }
}
