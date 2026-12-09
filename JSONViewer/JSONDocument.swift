import JSONCore
import Observation
import os
import SwiftUI
import UniformTypeIdentifiers

/// How to lay out the file when saving.
enum SaveFormat: String, CaseIterable, Identifiable, Sendable {
    case original, twoSpaces, fourSpaces, tabs, minified

    var id: Self { self }

    var title: String {
        switch self {
        case .original: "Keep Original Format"
        case .twoSpaces: "Indent with 2 Spaces"
        case .fourSpaces: "Indent with 4 Spaces"
        case .tabs: "Indent with Tabs"
        case .minified: "Minified"
        }
    }
}

/// What gets written to disk; built on the main thread, serialised in the background.
enum JSONSnapshot: Sendable {
    case original(Data)
    case edited(JSONValue, JSONTextFormat, sortKeys: Bool)
}

/// An editable JSON file. Invalid JSON still opens (read-only), so the error can be shown in context.
@MainActor
@Observable
final class JSONDocument: ReferenceFileDocument {
    nonisolated static let readableContentTypes: [UTType] = [.json]
    nonisolated static let writableContentTypes: [UTType] = [.json]

    nonisolated let originalData: Data
    nonisolated let originalText: String
    nonisolated let originalFormat: JSONTextFormat
    nonisolated let initialResult: Result<JSONValue, JSONParseError>
    /// What Save writes. Kept up to date on the main thread after every change, because
    /// SwiftUI asks for the snapshot on a background thread while AppKit blocks the main
    /// thread during saving, so it can't be built on demand.
    nonisolated private let latestSnapshot: OSAllocatedUnfairLock<JSONSnapshot>

    var saveFormat: SaveFormat = .original
    var sortKeysOnSave = false
    /// Increments when anything that affects the saved text changes.
    private(set) var changeCount = 0

    @ObservationIgnored private var editorStorage: JSONTreeEditor?
    @ObservationIgnored private var rawTextCache: (version: Int, text: String)?

    /// A new, empty document.
    nonisolated init() {
        let text = "{\n}\n"
        originalData = Data(text.utf8)
        originalText = text
        originalFormat = .standard
        initialResult = .success(.object([]))
        latestSnapshot = OSAllocatedUnfairLock(initialState: .original(originalData))
    }

    nonisolated init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        originalData = data
        originalText = JSONText.decode(data)
        originalFormat = JSONTextFormat.detect(in: originalText)
        do {
            initialResult = .success(try JSONParser.parse(originalText))
        } catch let error as JSONParseError {
            initialResult = .failure(error)
        } catch {
            initialResult = .failure(JSONParseError(message: error.localizedDescription, line: 1, column: 1))
        }
        latestSnapshot = OSAllocatedUnfairLock(initialState: .original(data))
    }

    var parseError: JSONParseError? {
        if case .failure(let error) = initialResult { return error }
        return nil
    }

    /// The editable tree, created on first use (nil when the file isn't valid JSON).
    var editor: JSONTreeEditor? {
        if let editorStorage { return editorStorage }
        guard case .success(let value) = initialResult else { return nil }
        let editor = JSONTreeEditor(value: value)
        editorStorage = editor
        return editor
    }

    /// True once the content or save format differs from the file as opened.
    var hasChanges: Bool { (editorStorage?.version ?? 0) > 0 || changeCount > 0 }

    var effectiveFormat: JSONTextFormat {
        switch saveFormat {
        case .original: originalFormat
        case .twoSpaces: JSONTextFormat(style: .pretty(indent: 2), trailingNewline: originalFormat.trailingNewline)
        case .fourSpaces: JSONTextFormat(style: .pretty(indent: 4), trailingNewline: originalFormat.trailingNewline)
        case .tabs: JSONTextFormat(style: .tabs, trailingNewline: originalFormat.trailingNewline)
        case .minified: JSONTextFormat(style: .minified, trailingNewline: originalFormat.trailingNewline)
        }
    }

    /// The text that would be saved now (the original text until something changes).
    var currentText: String {
        guard hasChanges, let editor else { return originalText }
        let version = editor.version &+ changeCount << 32
        if let rawTextCache, rawTextCache.version == version { return rawTextCache.text }
        let text = effectiveFormat.string(from: editor.root.value, sortKeys: sortKeysOnSave)
        rawTextCache = (version, text)
        return text
    }

    /// Changes the save format as an undoable edit, so the document is marked as changed.
    func setSaveFormat(_ format: SaveFormat, undoManager: UndoManager?) {
        guard format != saveFormat else { return }
        let old = saveFormat
        saveFormat = format
        changeCount += 1
        refreshSnapshot()
        undoManager?.registerUndo(withTarget: self) { $0.setSaveFormat(old, undoManager: undoManager) }
        undoManager?.setActionName("Change Save Format")
    }

    func setSortKeysOnSave(_ sort: Bool, undoManager: UndoManager?) {
        guard sort != sortKeysOnSave else { return }
        sortKeysOnSave = sort
        changeCount += 1
        refreshSnapshot()
        undoManager?.registerUndo(withTarget: self) { $0.setSortKeysOnSave(!sort, undoManager: undoManager) }
        undoManager?.setActionName(sort ? "Sort Keys" : "Keep Key Order")
    }

    // MARK: Saving

    /// Call after every edit, undo or redo (cheap: unchanged subtrees are cached).
    func refreshSnapshot() {
        let snapshot: JSONSnapshot
        if hasChanges, let editor {
            snapshot = .edited(editor.root.value, effectiveFormat, sortKeys: sortKeysOnSave)
        } else {
            snapshot = .original(originalData)
        }
        latestSnapshot.withLock { $0 = snapshot }
    }

    nonisolated func snapshot(contentType: UTType) throws -> JSONSnapshot {
        latestSnapshot.withLock { $0 }
    }

    nonisolated func fileWrapper(snapshot: JSONSnapshot, configuration: WriteConfiguration) throws -> FileWrapper {
        switch snapshot {
        case .original(let data):
            return FileWrapper(regularFileWithContents: data)
        case .edited(let value, let format, let sortKeys):
            return FileWrapper(regularFileWithContents: Data(format.string(from: value, sortKeys: sortKeys).utf8))
        }
    }
}
