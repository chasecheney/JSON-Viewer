import AppKit
import JSONCore
import Quartz

/// Quick Look preview for JSON files: the same collapsible Key / Value / Type tree as the app,
/// read-only. Space bar in Finder shows it; the tree can be expanded, scrolled and copied from.
final class PreviewViewController: NSViewController, QLPreviewingController {
    /// Larger files show the start of their text instead of a tree, to stay within
    /// the memory and time Quick Look allows an extension.
    static let treeSizeLimit = 32 * 1024 * 1024
    static let textPreviewLimit = 512 * 1024

    private let stack = NSStackView()
    private var outline: PreviewOutline?

    override func loadView() {
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        stack.distribution = .fill
        stack.setHuggingPriority(.defaultLow, for: .horizontal)
        view = stack
        preferredContentSize = NSSize(width: 800, height: 600)
    }

    func preparePreviewOfFile(at url: URL) async throws {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let size = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)

        if data.count > Self.treeSizeLimit {
            let head = JSONText.decode(data.prefix(Self.textPreviewLimit))
            show(banner: "Large file (\(size)): showing the start of the text. Open it in JSON Viewer to browse the tree.",
                 isError: false)
            show(text: head + "\n…")
            show(status: size)
            return
        }

        // Parse off the main thread so Quick Look stays responsive on big files.
        let asLines = JSONFileTypes.isJSONLines(url)
        // The flag says whether the file was read as JSON Lines.
        let result = await Task.detached(priority: .userInitiated) { () -> Result<(JSONValue, Bool), Error> in
            guard asLines else { return Result { (try JSONParser.parse(data), false) } }
            let text = JSONText.decode(data)
            let lines = Result { (try JSONLines.parse(text), true) }
            // A .jsonl file holding one ordinary (e.g. pretty-printed) JSON document still previews.
            if case .failure = lines, let value = try? JSONParser.parse(text) { return .success((value, false)) }
            return lines
        }.value

        switch result {
        case .success(let (value, isLines)):
            let outline = PreviewOutline(root: JSONNode(root: value))
            self.outline = outline
            add(outline.scrollView)
            // Wrapped rows were measured at the initial column width; re-measure once laid out.
            view.layoutSubtreeIfNeeded()
            outline.refreshRowHeights()
            let lineCount = isLines ? value.childCount : nil
            show(status: (lineCount.map { "JSON Lines · \($0.formatted()) lines · " } ?? "")
                 + "\(value.nodeCount.formatted()) values · \(size)")
        case .failure(let error):
            let message = (error as? JSONParseError)?.errorDescription ?? error.localizedDescription
            show(banner: "Not valid JSON: \(message)", isError: true)
            show(text: JSONText.decode(data.prefix(Self.textPreviewLimit)))
            show(status: size)
        }
    }

    // MARK: Layout pieces

    private func add(_ child: NSView, fill: Bool = true) {
        stack.addArrangedSubview(child)
        child.translatesAutoresizingMaskIntoConstraints = false
        child.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        child.setContentHuggingPriority(fill ? .defaultLow : .required, for: .vertical)
        child.setContentCompressionResistancePriority(fill ? .defaultLow : .required, for: .vertical)
    }

    private func show(banner text: String, isError: Bool) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.textColor = isError ? .systemRed : .secondaryLabelColor
        label.font = .systemFont(ofSize: NSFont.systemFontSize, weight: isError ? .medium : .regular)
        label.isSelectable = true
        let box = NSView()
        box.wantsLayer = true
        box.layer?.backgroundColor = (isError ? NSColor.systemRed.withAlphaComponent(0.12)
                                              : NSColor.quaternaryLabelColor).cgColor
        box.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
        ])
        add(box, fill: false)
    }

    private func show(text: String) {
        let scroll = NSTextView.scrollableTextView()
        if let textView = scroll.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            textView.textContainerInset = NSSize(width: 6, height: 6)
            textView.string = text
        }
        add(scroll)
    }

    private func show(status text: String) {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.alignment = .right
        let bar = NSView()
        bar.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: bar.topAnchor, constant: 4),
            label.bottomAnchor.constraint(equalTo: bar.bottomAnchor, constant: -4),
        ])
        add(bar, fill: false)
    }
}

/// Read-only outline of a JSON tree. Rows are built lazily, so large files open quickly.
@MainActor
final class PreviewOutline: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    /// Open the first level automatically when the tree is small enough to take in at a glance.
    static let autoExpandLimit = 200

    let root: JSONNode
    let scrollView = NSScrollView()
    private let outline = PreviewOutlineView()
    private var heightRefreshPending = false

    private enum Column: String, CaseIterable {
        case key = "Key", value = "Value", type = "Type"
        var identifier: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier(rawValue) }
        var width: CGFloat { self == .key ? 220 : self == .value ? 440 : 70 }
    }

    init(root: JSONNode) {
        self.root = root
        super.init()

        outline.headerView = NSTableHeaderView()
        outline.usesAlternatingRowBackgroundColors = true
        outline.style = .fullWidth
        outline.autoresizesOutlineColumn = false
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outline.rowSizeStyle = .default
        for column in Column.allCases {
            let tableColumn = NSTableColumn(identifier: column.identifier)
            tableColumn.title = column.rawValue
            tableColumn.width = column.width
            tableColumn.minWidth = 40
            tableColumn.resizingMask = column == .value ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            outline.addTableColumn(tableColumn)
            if column == .key { outline.outlineTableColumn = tableColumn }
        }
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(doubleClicked(_:))

        scrollView.documentView = outline
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true

        outline.reloadData()
        outline.expandItem(root)
        if root.childCount <= Self.autoExpandLimit {
            var rows = root.childCount
            for child in root.children where child.isContainer {
                guard rows + child.childCount <= Self.autoExpandLimit else { break }
                rows += child.childCount
                outline.expandItem(child)
            }
        }
    }

    // MARK: Data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? JSONNode)?.childCount ?? 1
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? JSONNode)?.children[index] ?? root
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? JSONNode)?.childCount ?? 0 > 0
    }

    // MARK: Delegate

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? JSONNode, let id = tableColumn?.identifier,
              let column = Column(rawValue: id.rawValue) else { return nil }
        let cell = outlineView.makeView(withIdentifier: id, owner: self) as? PreviewCell ?? PreviewCell(identifier: id)
        cell.wraps = column == .value
        let field = cell.field
        field.toolTip = nil
        switch column {
        case .key:
            switch node.label {
            case .root: set(field, "root", .secondaryLabelColor)
            case .key(let key): set(field, key, .labelColor)
            case .index(let index): set(field, String(index), .secondaryLabelColor)
            }
            field.toolTip = node.path
        case .value:
            set(field, Self.displayText(for: node), Self.color(for: node.kind))
        case .type:
            set(field, node.kind.displayName, .tertiaryLabelColor)
        }
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        let base = outlineView.rowHeight
        guard let node = item as? JSONNode, node.kind == .string,
              let column = outlineView.tableColumn(withIdentifier: Column.value.identifier) else { return base }
        return max(base, PreviewCell.wrappedRowHeight(for: Self.displayText(for: node), cellWidth: column.width))
    }

    func outlineViewColumnDidResize(_ notification: Notification) {
        guard !heightRefreshPending else { return }
        heightRefreshPending = true
        DispatchQueue.main.async { [weak self] in
            self?.heightRefreshPending = false
            self?.refreshRowHeights()
        }
    }

    func refreshRowHeights() {
        guard outline.numberOfRows > 0 else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            outline.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<outline.numberOfRows))
        }
    }

    @objc private func doubleClicked(_ sender: NSOutlineView) {
        guard let node = sender.item(atRow: sender.clickedRow) as? JSONNode, node.isContainer else { return }
        if sender.isItemExpanded(node) { sender.collapseItem(node) } else { sender.expandItem(node) }
    }

    private func set(_ field: NSTextField, _ text: String, _ color: NSColor) {
        field.stringValue = text
        field.textColor = color
    }

    private static func displayText(for node: JSONNode) -> String {
        let summary = node.summary
        return summary.count > 5_000 ? String(summary.prefix(5_000)) + "…" : summary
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

/// ⌘C copies the selected row's value (strings without quotes, objects and arrays as JSON).
final class PreviewOutlineView: NSOutlineView, NSMenuItemValidation {
    @objc func copy(_ sender: Any?) {
        guard let node = item(atRow: selectedRow) as? JSONNode,
              let text = node.copyText(.value) else { NSSound.beep(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action == #selector(copy(_:)) ? selectedRow >= 0 : true
    }
}

/// Cell with one label: a truncated single line, or wrapped text filling the row
/// (frame layout keeps it in step with `wrappedRowHeight`).
final class PreviewCell: NSTableCellView {
    /// The font NSTableView gives a cell's text field at the default row size; measuring and
    /// search highlighting must use the same one or wrapped rows get the wrong height.
    static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    static let horizontalInset: CGFloat = 2
    static let verticalInset: CGFloat = 3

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

    private static let measuringField: NSTextField = {
        let field = NSTextField(labelWithString: "")
        field.font = font
        configure(field, wraps: true)
        return field
    }()

    private static let characterWidth = ("M" as NSString).size(withAttributes: [.font: font]).width

    static func wrappedRowHeight(for text: String, cellWidth: CGFloat) -> CGFloat {
        let width = max(cellWidth - 2 * horizontalInset, 20)
        if CGFloat(text.utf16.count) * characterWidth * 2 < width, !text.contains("\n") { return 0 }
        measuringField.stringValue = text
        let size = measuringField.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude))
        return ceil(size?.height ?? 0) + 2 * verticalInset
    }
}
