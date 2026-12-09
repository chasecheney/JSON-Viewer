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
        outline.target = context.coordinator
        outline.doubleAction = #selector(Coordinator.doubleClicked(_:))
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
            let summary = node.summary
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

        // MARK: Double-click and context menu

        /// Double-click edits the clicked key or value; on objects and arrays it opens or closes them.
        @objc func doubleClicked(_ sender: NSOutlineView) {
            let row = sender.clickedRow
            guard row >= 0, let node = sender.item(atRow: row) as? JSONNode else { return }
            let column = sender.clickedColumn >= 0 ? Column(sender.tableColumns[sender.clickedColumn].identifier) : nil
            if column == .key, controller.canEdit(.key, of: node) {
                controller.beginEditing(.key, of: node)
            } else if column == .value, controller.canEdit(.value, of: node) {
                controller.beginEditing(.value, of: node)
            } else if node.isContainer {
                if sender.isItemExpanded(node) { sender.collapseItem(node) } else { sender.expandItem(node) }
            }
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            guard let outline = controller.outlineView,
                  let node = outline.item(atRow: outline.clickedRow) as? JSONNode else { return }
            let tree = controller

            if tree.canEdit {
                add(to: menu, "Edit Key", enabled: tree.canEdit(.key, of: node)) { tree.beginEditing(.key, of: node) }
                add(to: menu, "Edit Value", enabled: tree.canEdit(.value, of: node)) { tree.beginEditing(.value, of: node) }
                menu.addItem(.separator())
                add(to: menu, "Add Item Below", enabled: tree.canAddSibling(after: node)) { tree.addSibling(after: node) }
                add(to: menu, "Add Child", enabled: tree.canAddChild(to: node)) { tree.addChild(to: node) }
                add(to: menu, "Duplicate", enabled: tree.canDelete(node)) { tree.duplicate(node) }

                let typeItem = NSMenuItem(title: "Change Type", action: nil, keyEquivalent: "")
                let typeMenu = NSMenu()
                for kind in JSONKind.allCases {
                    let item = add(to: typeMenu, kind.displayName, enabled: true) { tree.changeType(kind, of: node) }
                    item.state = node.kind == kind ? .on : .off
                }
                typeItem.submenu = typeMenu
                menu.addItem(typeItem)
                menu.addItem(.separator())
                add(to: menu, "Delete", enabled: tree.canDelete(node)) { tree.delete(node) }
                menu.addItem(.separator())
            }

            for format in JSONCopyFormat.allCases {
                if format == .json { menu.addItem(.separator()) }
                let item = add(to: menu, node.copyTitle(format), enabled: node.copyText(format) != nil) {
                    tree.copy(format, of: node)
                }
                switch format {
                case .value: item.keyEquivalent = "c"; item.keyEquivalentModifierMask = .command
                case .path: item.keyEquivalent = "c"; item.keyEquivalentModifierMask = [.command, .option]
                case .json: item.keyEquivalent = "c"; item.keyEquivalentModifierMask = [.command, .shift]
                default: break
                }
            }
        }

        @discardableResult
        private func add(to menu: NSMenu, _ title: String, enabled: Bool, action: @escaping @MainActor () -> Void) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: enabled ? #selector(runMenuAction(_:)) : nil, keyEquivalent: "")
            item.target = self
            item.representedObject = MenuAction(action)
            item.isEnabled = enabled
            menu.addItem(item)
            return item
        }

        @objc private func runMenuAction(_ sender: NSMenuItem) {
            (sender.representedObject as? MenuAction)?.run()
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
    /// The font NSTableView gives a cell's text field at the default row size; measuring and
    /// search highlighting must use the same one or wrapped rows get the wrong height.
    static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)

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

    // MARK: In-place editing

    enum EditOutcome {
        case commit(String, movement: NSTextMovement)
        case cancel
    }

    private var editCompletion: ((EditOutcome) -> Void)?
    private var editCancelled = false

    /// Turns the label into an editable field showing `text`, all selected.
    /// Return, Tab or clicking elsewhere commits; Escape cancels. ⌥↩ inserts a line break.
    func beginEditing(text: String, completion: @escaping (EditOutcome) -> Void) {
        editCompletion = completion
        editCancelled = false
        field.attributedStringValue = NSAttributedString(string: "")
        field.stringValue = text
        field.textColor = .labelColor
        field.isEditable = true
        field.isSelectable = true
        field.drawsBackground = true
        field.backgroundColor = .textBackgroundColor
        field.cell?.isScrollable = !wraps
        field.delegate = self
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    private func endEditingAppearance() {
        field.isEditable = false
        field.isSelectable = false
        field.drawsBackground = false
        field.delegate = nil
        Self.configure(field, wraps: wraps)
    }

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

extension JSONCellView: NSTextFieldDelegate {
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            editCancelled = true
            // Moving focus away ends editing; controlTextDidEndEditing then reports the cancel.
            window?.makeFirstResponder(enclosingOutline)
            return true
        }
        return false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let completion = editCompletion else { return }
        editCompletion = nil
        let raw = notification.userInfo?["NSTextMovement"] as? Int ?? NSTextMovement.other.rawValue
        let movement = NSTextMovement(rawValue: raw) ?? .other
        let text = field.stringValue
        endEditingAppearance()
        completion(editCancelled ? .cancel : .commit(text, movement: movement))
    }

    private var enclosingOutline: NSView? {
        var view = superview
        while let v = view, !(v is NSOutlineView) { view = v.superview }
        return view
    }
}

/// Boxes a context-menu action (NSMenuItem.representedObject needs an object).
private final class MenuAction: NSObject {
    let run: @MainActor () -> Void

    init(_ run: @escaping @MainActor () -> Void) {
        self.run = run
    }
}

/// Outline view with the editing keys: Return edits, Delete removes, ⌘C copies the value.
final class JSONOutlineTableView: NSOutlineView, NSMenuItemValidation {
    weak var controller: TreeController?

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        switch event.keyCode {
        case 36 where plain, 76 where plain: // Return, Enter
            controller?.editSelected()
        case 51 where plain, 117 where plain: // Delete, Forward Delete
            controller?.delete()
        default:
            super.keyDown(with: event)
        }
    }

    @objc func copy(_ sender: Any?) {
        controller?.copy(.value)
    }

    @objc func delete(_ sender: Any?) {
        controller?.delete()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copy(_:)): controller?.selectedNode != nil
        case #selector(delete(_:)): controller?.canDelete(controller?.selectedNode) == true
        default: true
        }
    }
}
