import AppKit
import JSONCore
import SwiftUI

/// Collapsible JSON tree backed by NSOutlineView, which only builds visible rows
/// and stays responsive on files with hundreds of thousands of values.
struct JSONOutlineView: NSViewRepresentable {
    let controller: TreeController

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = NSOutlineView()
        outline.headerView = NSTableHeaderView()
        outline.usesAlternatingRowBackgroundColors = true
        outline.style = .fullWidth
        outline.allowsMultipleSelection = false
        outline.autoresizesOutlineColumn = false
        outline.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        outline.rowSizeStyle = .default

        for column in Column.allCases {
            let tableColumn = NSTableColumn(identifier: column.identifier)
            tableColumn.title = column.title
            tableColumn.width = column.width
            tableColumn.minWidth = 40
            outline.addTableColumn(tableColumn)
            if column == .key { outline.outlineTableColumn = tableColumn }
        }

        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator
        outline.autosaveName = "JSONOutlineColumns"
        outline.autosaveTableColumns = true

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true

        controller.outlineView = outline
        context.coordinator.reload(outline)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let outline = scroll.documentView as? NSOutlineView else { return }
        controller.outlineView = outline
        if context.coordinator.shownRoot !== controller.root {
            context.coordinator.reload(outline)
        }
    }

    enum Column: CaseIterable {
        case key, value, type

        var identifier: NSUserInterfaceItemIdentifier {
            switch self {
            case .key: NSUserInterfaceItemIdentifier("key")
            case .value: NSUserInterfaceItemIdentifier("value")
            case .type: NSUserInterfaceItemIdentifier("type")
            }
        }

        var title: String {
            switch self {
            case .key: "Key"
            case .value: "Value"
            case .type: "Type"
            }
        }

        var width: CGFloat {
            switch self {
            case .key: 240
            case .value: 420
            case .type: 80
            }
        }

        init?(_ identifier: NSUserInterfaceItemIdentifier?) {
            guard let match = Self.allCases.first(where: { $0.identifier == identifier }) else { return nil }
            self = match
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
        let controller: TreeController
        private(set) var shownRoot: JSONNode?

        init(controller: TreeController) {
            self.controller = controller
        }

        func reload(_ outline: NSOutlineView) {
            shownRoot = controller.root
            outline.reloadData()
            if let root = shownRoot {
                outline.expandItem(root)
            }
        }

        // MARK: Data source

        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            guard let node = item as? JSONNode else { return shownRoot == nil ? 0 : 1 }
            return node.childCount
        }

        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            guard let node = item as? JSONNode else { return shownRoot! }
            return node.children[index]
        }

        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            (item as? JSONNode)?.childCount ?? 0 > 0
        }

        // MARK: Delegate

        func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
            guard let node = item as? JSONNode, let column = Column(tableColumn?.identifier) else { return nil }
            let cell = makeCell(in: outlineView, identifier: column.identifier)
            guard let field = cell.textField else { return cell }

            switch column {
            case .key:
                switch node.label {
                case .root:
                    field.stringValue = "root"
                    field.textColor = .secondaryLabelColor
                case .key(let key):
                    field.stringValue = key
                    field.textColor = .labelColor
                case .index(let index):
                    field.stringValue = String(index)
                    field.textColor = .secondaryLabelColor
                }
                field.toolTip = node.path
            case .value:
                let summary = node.value.summary
                // Keep rows single-line and cheap to lay out for very long strings.
                field.stringValue = summary.count > 2_000 ? String(summary.prefix(2_000)) + "…" : summary
                field.textColor = Self.color(for: node.kind)
                field.toolTip = nil
            case .type:
                field.stringValue = node.kind.displayName
                field.textColor = .tertiaryLabelColor
                field.toolTip = nil
            }
            return cell
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard let outline = notification.object as? NSOutlineView else { return }
            controller.selectedNode = outline.item(atRow: outline.selectedRow) as? JSONNode
        }

        private func makeCell(in outline: NSOutlineView, identifier: NSUserInterfaceItemIdentifier) -> NSTableCellView {
            if let reused = outline.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView {
                return reused
            }
            let cell = NSTableCellView()
            cell.identifier = identifier
            let field = NSTextField(labelWithString: "")
            field.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            field.lineBreakMode = .byTruncatingTail
            field.cell?.truncatesLastVisibleLine = true
            field.maximumNumberOfLines = 1
            field.translatesAutoresizingMaskIntoConstraints = false
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            cell.addSubview(field)
            cell.textField = field
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }

        private static func color(for kind: JSONKind) -> NSColor {
            switch kind {
            case .object, .array: .secondaryLabelColor
            case .string: .systemRed
            case .number: .systemBlue
            case .bool: .systemPurple
            case .null: .systemGray
            }
        }
    }
}
