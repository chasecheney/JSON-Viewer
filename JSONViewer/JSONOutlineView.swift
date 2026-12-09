import AppKit
import JSONCore
import SwiftUI

/// Collapsible JSON tree backed by NSOutlineView, which only builds visible rows
/// and stays responsive on files with hundreds of thousands of values.
struct JSONOutlineView: NSViewRepresentable {
    let controller: TreeController
    /// Wrap long string values onto several lines (row heights grow to fit).
    let wraps: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller, wraps: wraps)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let outline = JSONOutlineTableView()
        outline.controller = controller
        outline.headerView = NSTableHeaderView()
        outline.usesAlternatingRowBackgroundColors = true
        outline.style = .fullWidth
        outline.allowsMultipleSelection = false
        outline.autoresizesOutlineColumn = false
        // Only the Value column grows with the window, so wrapped text gets the extra width.
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.rowSizeStyle = .default

        for column in Column.allCases {
            let tableColumn = NSTableColumn(identifier: column.identifier)
            tableColumn.title = column.title
            tableColumn.width = column.width
            tableColumn.minWidth = 40
            tableColumn.resizingMask = column == .value ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            outline.addTableColumn(tableColumn)
            if column == .key { outline.outlineTableColumn = tableColumn }
        }

        outline.dataSource = context.coordinator
        outline.delegate = context.coordinator

        let menu = NSMenu()
        menu.delegate = context.coordinator
        outline.menu = menu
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
        let coordinator = context.coordinator
        if coordinator.shownRoot !== controller.root {
            coordinator.reload(outline)
        }
        if coordinator.wraps != wraps {
            coordinator.wraps = wraps
            coordinator.refreshValueCells(outline)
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
    final class Coordinator: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate {
        let controller: TreeController
        var wraps: Bool
        private(set) var shownRoot: JSONNode?
        private var heightRefreshPending = false

        init(controller: TreeController, wraps: Bool) {
            self.controller = controller
            self.wraps = wraps
        }

        /// Re-render the Value column after the wrap setting changes.
        func refreshValueCells(_ outline: NSOutlineView) {
            let valueColumn = outline.column(withIdentifier: Column.value.identifier)
            guard valueColumn >= 0, outline.numberOfRows > 0 else { return }
            let rows = IndexSet(integersIn: 0..<outline.numberOfRows)
            outline.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: valueColumn))
            refreshRowHeights(outline)
        }

        private func refreshRowHeights(_ outline: NSOutlineView) {
            guard outline.numberOfRows > 0 else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                outline.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<outline.numberOfRows))
            }
        }

        private func displayText(for node: JSONNode) -> String {
            let summary = node.value.summary
            // Cap what is drawn so a multi-megabyte string can't stall layout.
            let limit = wraps ? 20_000 : 2_000
            return summary.count > limit ? String(summary.prefix(limit)) + "…" : summary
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
            cell.wraps = column == .value && wraps
            let field = cell.field
            let matcher = controller.activeMatcher

            switch column {
            case .key:
                switch node.label {
                case .root:
                    setText(field, "root", color: .secondaryLabelColor)
                case .key(let key):
                    let highlight = matcher?.options.searchesKeys == true ? matcher : nil
                    setText(field, key, color: .labelColor, highlight: highlight)
                case .index(let index):
                    setText(field, String(index), color: .secondaryLabelColor)
                }
                field.toolTip = node.path
            case .value:
                let highlight = matcher?.options.searchesValues == true && !node.isContainer ? matcher : nil
                setText(field, displayText(for: node), color: Self.color(for: node.kind),
                        highlight: highlight, wraps: cell.wraps)
                field.toolTip = nil
            case .type:
                setText(field, node.kind.displayName, color: .tertiaryLabelColor)
                field.toolTip = nil
            }
            return cell
        }

        /// Sets plain text, or text with search matches marked like Xcode/Safari find results.
        private func setText(_ field: NSTextField, _ text: String, color: NSColor,
                             highlight matcher: JSONMatcher? = nil, wraps: Bool = false) {
            let ranges = matcher?.ranges(in: text) ?? []
            guard !ranges.isEmpty else {
                field.stringValue = text
                field.textColor = color
                return
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
            let attributed = NSMutableAttributedString(string: text, attributes: [
                .font: JSONCellView.font,
                .foregroundColor: color,
                .paragraphStyle: paragraph,
            ])
            for range in ranges {
                attributed.addAttributes([
                    .backgroundColor: NSColor.findHighlightColor,
                    .foregroundColor: NSColor.black,
                ], range: range)
            }
            field.attributedStringValue = attributed
        }

        func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
            let base = outlineView.rowHeight
            guard wraps, let node = item as? JSONNode, node.kind == .string,
                  let column = outlineView.tableColumn(withIdentifier: Column.value.identifier)
            else { return base }
            return max(base, JSONCellView.wrappedRowHeight(for: displayText(for: node), cellWidth: column.width))
        }

        func outlineViewColumnDidResize(_ notification: Notification) {
            // Coalesce the burst of notifications from a drag or window resize into one pass.
            guard wraps, !heightRefreshPending, let outline = notification.object as? NSOutlineView else { return }
            heightRefreshPending = true
            Task { @MainActor [weak self, weak outline] in
                guard let self else { return }
                self.heightRefreshPending = false
                if let outline { self.refreshRowHeights(outline) }
            }
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let outline = controller.outlineView,
                  let node = outline.item(atRow: outline.clickedRow) as? JSONNode else { return }
            for format in JSONCopyFormat.allCases {
                if format == .json { menu.addItem(.separator()) }
                let item = NSMenuItem(title: node.copyTitle(format), action: #selector(copyFromMenu(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = CopyRequest(node: node, format: format)
                item.isEnabled = node.copyText(format) != nil
                switch format {
                case .value: item.keyEquivalent = "c"; item.keyEquivalentModifierMask = .command
                case .path: item.keyEquivalent = "c"; item.keyEquivalentModifierMask = [.command, .option]
                case .json: item.keyEquivalent = "c"; item.keyEquivalentModifierMask = [.command, .shift]
                default: break
                }
                menu.addItem(item)
            }
        }

        @objc private func copyFromMenu(_ sender: NSMenuItem) {
            guard let request = sender.representedObject as? CopyRequest else { return }
            controller.copy(request.format, of: request.node)
        }

        func outlineViewSelectionDidChange(_ notification: Notification) {
            guard let outline = notification.object as? NSOutlineView else { return }
            controller.selectedNode = outline.item(atRow: outline.selectedRow) as? JSONNode
        }

        private func makeCell(in outline: NSOutlineView, identifier: NSUserInterfaceItemIdentifier) -> JSONCellView {
            if let reused = outline.makeView(withIdentifier: identifier, owner: self) as? JSONCellView {
                return reused
            }
            return JSONCellView(identifier: identifier)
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

/// Table cell with one label that is either a single truncated line, vertically centred,
/// or wrapped text filling the row. Frame-based layout keeps it in step with `wrappedRowHeight`.
final class JSONCellView: NSTableCellView {
    static let horizontalInset: CGFloat = 2
    static let verticalInset: CGFloat = 3
    static let font = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)

    let field = NSTextField(labelWithString: "")

    var wraps = false {
        didSet {
            guard wraps != oldValue else { return }
            Self.configure(field, wraps: wraps)
            needsLayout = true
        }
    }

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        field.font = Self.font
        Self.configure(field, wraps: false)
        addSubview(field)
        textField = field
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layout() {
        super.layout()
        let width = max(bounds.width - 2 * Self.horizontalInset, 0)
        if wraps {
            field.frame = NSRect(x: Self.horizontalInset, y: Self.verticalInset,
                                 width: width, height: max(bounds.height - 2 * Self.verticalInset, 0))
        } else {
            let height = field.cell?.cellSize.height ?? bounds.height
            field.frame = NSRect(x: Self.horizontalInset, y: ((bounds.height - height) / 2).rounded(),
                                 width: width, height: height)
        }
    }

    private static func configure(_ field: NSTextField, wraps: Bool) {
        field.usesSingleLineMode = !wraps
        field.maximumNumberOfLines = wraps ? 0 : 1
        field.lineBreakMode = wraps ? .byWordWrapping : .byTruncatingTail
        field.cell?.wraps = wraps
        field.cell?.isScrollable = false
        field.cell?.truncatesLastVisibleLine = true
    }

    /// Measures with an identically configured label so the row matches what the cell draws.
    private static let measuringField: NSTextField = {
        let field = NSTextField(labelWithString: "")
        field.font = font
        configure(field, wraps: true)
        return field
    }()

    private static let characterWidth: CGFloat = ("M" as NSString).size(withAttributes: [.font: font]).width

    static func wrappedRowHeight(for text: String, cellWidth: CGFloat) -> CGFloat {
        let width = max(cellWidth - 2 * horizontalInset, 20)
        // Fast path: clearly fits on one line (wide characters count double).
        if CGFloat(text.utf16.count) * characterWidth * 2 < width, !text.contains("\n") {
            return 0
        }
        measuringField.stringValue = text
        let size = measuringField.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude))
        return ceil(size?.height ?? 0) + 2 * verticalInset
    }
}

/// Boxes a context-menu action's target (NSMenuItem.representedObject needs an object).
private final class CopyRequest: NSObject {
    let node: JSONNode
    let format: JSONCopyFormat

    init(node: JSONNode, format: JSONCopyFormat) {
        self.node = node
        self.format = format
    }
}

/// Outline view that answers Edit > Copy (⌘C) with the selected row's value.
final class JSONOutlineTableView: NSOutlineView, NSMenuItemValidation {
    weak var controller: TreeController?

    @objc func copy(_ sender: Any?) {
        controller?.copy(.value)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(copy(_:)) {
            return controller?.selectedNode != nil
        }
        return true
    }
}
