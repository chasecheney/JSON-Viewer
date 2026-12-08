import JSONCore
import SwiftUI

struct DocumentView: View {
    let document: JSONDocument
    @State private var tree = TreeController()
    @AppStorage(AppSettings.wrapLongValues) private var wrapLongValues = AppSettings.wrapLongValuesDefault

    var body: some View {
        VStack(spacing: 0) {
            switch document.result {
            case .success:
                // The outline stays alive under the raw view so expansion state survives switching.
                ZStack {
                    JSONOutlineView(controller: tree, wraps: wrapLongValues)
                    if tree.mode == .raw {
                        RawTextView(text: document.text, wraps: wrapLongValues)
                            .background(Color(nsColor: .textBackgroundColor))
                    }
                }
            case .failure(let error):
                ParseErrorBanner(error: error)
                RawTextView(text: document.text, wraps: wrapLongValues, highlight: (error.line, error.column))
            }
            Divider()
            StatusBar(document: document, tree: tree)
        }
        .frame(minWidth: 500, minHeight: 300)
        .toolbar {
            ToolbarItemGroup {
                if case .success = document.result {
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

                Toggle(isOn: $wrapLongValues) {
                    Label("Wrap Long Values", systemImage: "text.justify.left")
                }
                .help("Wrap long values onto several lines in every window (⌥⌘L)")
            }
        }
        .focusedSceneValue(\.treeController, tree)
        .onAppear {
            if case .success(let value) = document.result { tree.load(value) }
        }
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
        HStack(spacing: 12) {
            if let node = tree.selectedNode {
                Text(node.path)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(node.path)
            }
            Spacer(minLength: 0)
            if tree.root != nil {
                Text("\(tree.nodeCount.formatted()) values")
            }
            Text(ByteCountFormatter.string(fromByteCount: Int64(document.data.count), countStyle: .file))
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }
}
