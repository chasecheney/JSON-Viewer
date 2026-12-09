import JSONCore
import SwiftUI

struct DocumentView: View {
    let document: JSONDocument
    @State private var tree = TreeController()
    @Environment(\.undoManager) private var undoManager
    @AppStorage(AppSettings.wrapLongValues) private var wrapLongValues = AppSettings.wrapLongValuesDefault

    var body: some View {
        VStack(spacing: 0) {
            if let error = document.parseError {
                ParseErrorBanner(error: error)
                RawTextView(text: document.originalText, wraps: wrapLongValues, highlight: (error.line, error.column),
                            onCreate: { tree.rawTextView = $0 })
            } else {
                // The outline stays alive under the raw view so expansion state survives switching.
                ZStack {
                    JSONOutlineView(controller: tree, wraps: wrapLongValues)
                    if tree.mode == .raw {
                        // Shows the text that would be saved, so edits and the save format are visible here.
                        let _ = tree.contentVersion
                        RawTextView(text: document.currentText, wraps: wrapLongValues, focusOnAppear: true,
                                    onCreate: { tree.rawTextView = $0 })
                            .background(Color(nsColor: .textBackgroundColor))
                    }
                }
                .searchable(text: $tree.searchText, isPresented: $tree.isSearchPresented,
                            placement: .toolbar, prompt: "Search keys and values")
                .searchScopes($tree.searchOptions.scope) {
                    ForEach(JSONSearchOptions.Scope.allCases) { Text($0.title).tag($0) }
                }
                .onSubmit(of: .search) { tree.nextMatch() }
                .onChange(of: tree.searchText) { tree.scheduleSearch() }
                .onChange(of: tree.searchOptions) { tree.scheduleSearch() }
            }
            Divider()
            StatusBar(document: document, tree: tree)
        }
        .frame(minWidth: 500, minHeight: 300)
        .toolbar {
            ToolbarItemGroup {
                if document.parseError == nil {
                    Picker("View", selection: $tree.mode) {
                        ForEach(TreeController.Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .help("Switch between the tree and the raw text")

                    Button { tree.collapseAll() } label: {
                        Label("Collapse All", systemImage: "arrow.down.right.and.arrow.up.left")
                    }
                    .help("Collapse All (⌥⌘←)")
                    .disabled(!tree.canUseTree)

                    Button { tree.expandAll() } label: {
                        Label("Expand All", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    .help("Expand All (⌥⌘→)")
                    .disabled(!tree.canUseTree)
                }

                if document.parseError == nil {
                    Menu {
                        Toggle("Match Case", isOn: $tree.searchOptions.caseSensitive)
                        Toggle("Regular Expression", isOn: $tree.searchOptions.regularExpression)
                    } label: {
                        Label("Search Options", systemImage: "line.3.horizontal.decrease.circle")
                    }
                    .help("Search options: match case, regular expression")
                }

                Toggle(isOn: $wrapLongValues) {
                    Label("Wrap Long Values", systemImage: "text.justify.left")
                }
                .help("Wrap long values onto several lines in every window (⌥⌘L)")
            }
        }
        .focusedSceneValue(\.treeController, tree)
        .onAppear {
            tree.document = document
            tree.undoManager = undoManager
            if let editor = document.editor { tree.load(editor) }
        }
        .onChange(of: undoManager) { tree.undoManager = undoManager }
    }
}

private struct ParseErrorBanner: View {
    let error: JSONParseError

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 2) {
                Text("This file is not valid JSON")
                    .font(.headline)
                Text("\(error.message) — line \(error.line), column \(error.column)")
                    .font(.callout)
                    .textSelection(.enabled)
            }
            Spacer()
        }
        .padding(10)
        .background(.red.opacity(0.12))
    }
}

private struct StatusBar: View {
    let document: JSONDocument
    let tree: TreeController

    var body: some View {
        // Re-read after edits: a rename changes the selected row's path without changing the selection.
        let _ = tree.contentVersion
        HStack(spacing: 12) {
            if tree.hasSearch {
                SearchStatus(tree: tree)
                Divider().frame(height: 12)
            }
            if let node = tree.selectedNode {
                Text(node.path)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(node.path)
            }
            Spacer(minLength: 0)
            if let message = tree.statusMessage {
                Label(message.text, systemImage: message.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(message.isError ? .red : .green)
                    .lineLimit(1)
                    .transition(.opacity)
            }
            if tree.root != nil {
                Text("\(tree.nodeCount.formatted()) values")
            }
            if document.saveFormat != .original || document.sortKeysOnSave {
                Text("Saves: \(document.saveFormat == .original ? "original format" : document.saveFormat.title.lowercased())\(document.sortKeysOnSave ? ", sorted keys" : "")")
                    .help("Change in File > Save Format")
            }
            if document.isJSONLines {
                Text("JSON Lines")
                    .help("One JSON value per line. Shown as an array; saved one value per line.")
            }
            Text(ByteCountFormatter.string(fromByteCount: Int64(document.originalData.count), countStyle: .file))
                .help("Size of the file as opened")
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }
}

private struct SearchStatus: View {
    let tree: TreeController

    var body: some View {
        HStack(spacing: 6) {
            if let error = tree.searchError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            } else if tree.isSearching {
                ProgressView().controlSize(.mini)
                Text("Searching…")
            } else if tree.matches.isEmpty {
                Text("No matches")
            } else {
                // Arrows first so they don't shift as the count changes width.
                Button { tree.previousMatch() } label: { Image(systemName: "chevron.up") }
                    .help("Previous Match (⇧⌘G)")
                Button { tree.nextMatch() } label: { Image(systemName: "chevron.down") }
                    .help("Next Match (⌘G)")
                Text(countText)
                    .monospacedDigit()
            }
        }
        .buttonStyle(.borderless)
        .fixedSize()
    }

    private var countText: String {
        let total = tree.matches.count.formatted() + (tree.resultsTruncated ? "+" : "")
        guard let index = tree.currentMatchIndex else { return "\(total) matches" }
        return "\((index + 1).formatted()) of \(total)"
    }
}
