import JSONCore
import SwiftUI

@main
struct JSONViewerApp: App {
    var body: some Scene {
        DocumentGroup(viewing: JSONDocument.self) { file in
            DocumentView(document: file.document)
        }
        .commands {
            ViewerCommands()
        }
    }
}

struct ViewerCommands: Commands {
    @FocusedValue(\.treeController) private var tree
    @AppStorage(AppSettings.wrapLongValues) private var wrapLongValues = AppSettings.wrapLongValuesDefault

    var body: some Commands {
        // Replaces the standard Find submenu so ⌘F / ⌘G drive the tree search,
        // and pass through to the text view's find bar in Raw mode.
        CommandGroup(replacing: .textEditing) {
            Menu("Find") {
                Button("Find…") { tree?.showFind() }
                    .keyboardShortcut("f", modifiers: .command)
                Button("Find Next") { tree?.findNext() }
                    .keyboardShortcut("g", modifiers: .command)
                Button("Find Previous") { tree?.findPrevious() }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Divider()
                Toggle("Match Case", isOn: searchOption(\.caseSensitive))
                    .disabled(tree?.root == nil)
                Toggle("Regular Expression", isOn: searchOption(\.regularExpression))
                    .disabled(tree?.root == nil)
            }
            .disabled(tree == nil)
        }

        // Extra copy formats beside Edit > Copy (⌘C copies the selected value).
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Copy Key") { tree?.copy(.key) }
                .disabled(tree?.canCopy != true)
            Button("Copy Path") { tree?.copy(.path) }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(tree?.canCopy != true)
            Button("Copy as JSON") { tree?.copy(.json) }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(tree?.canCopy != true)
            Button("Copy as Minified JSON") { tree?.copy(.minifiedJSON) }
                .disabled(tree?.canCopy != true)
        }

        CommandGroup(before: .toolbar) {
            Button("Show Tree") { tree?.mode = .tree }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(tree == nil)
            Button("Show Raw Text") { tree?.mode = .raw }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(tree == nil)

            Divider()

            // App-wide setting: applies to every open window and is remembered between launches.
            Toggle("Wrap Long Values", isOn: $wrapLongValues)
                .keyboardShortcut("l", modifiers: [.command, .option])

            Divider()

            Button("Expand All") { tree?.expandAll() }
                .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(tree?.canUseTree != true)
            Button("Collapse All") { tree?.collapseAll() }
                .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(tree?.canUseTree != true)
            Menu("Expand to Level") {
                ForEach(1...5, id: \.self) { level in
                    Button("Level \(level)") { tree?.expand(toLevel: level) }
                }
            }
            .disabled(tree?.canUseTree != true)

            Divider()
        }
    }
}

extension ViewerCommands {
    private func searchOption(_ keyPath: WritableKeyPath<JSONSearchOptions, Bool>) -> Binding<Bool> {
        Binding(
            get: { tree?.searchOptions[keyPath: keyPath] ?? false },
            set: { tree?.searchOptions[keyPath: keyPath] = $0 }
        )
    }
}

enum AppSettings {
    static let wrapLongValues = "wrapLongValues"
    static let wrapLongValuesDefault = true
}

extension FocusedValues {
    @Entry var treeController: TreeController?
}
