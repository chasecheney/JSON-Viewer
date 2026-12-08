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

enum AppSettings {
    static let wrapLongValues = "wrapLongValues"
    static let wrapLongValuesDefault = true
}

extension FocusedValues {
    @Entry var treeController: TreeController?
}
