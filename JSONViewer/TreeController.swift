import AppKit
import JSONCore
import Observation

/// Per-window state shared by the toolbar, menu commands and the outline view.
@MainActor
@Observable
final class TreeController {
    enum Mode: String, CaseIterable, Identifiable {
        case tree = "Tree"
        case raw = "Raw"
        var id: Self { self }
    }

    var mode: Mode = .tree
    private(set) var root: JSONNode?
    private(set) var nodeCount = 0
    var selectedNode: JSONNode?

    // MARK: Search state
    var searchText = ""
    var searchOptions = JSONSearchOptions()
    var isSearchPresented = false
    private(set) var matches: [JSONSearchMatch] = []
    private(set) var currentMatchIndex: Int?
    private(set) var resultsTruncated = false
    private(set) var isSearching = false
    private(set) var searchError: String?
    /// Matcher for the current results; the outline uses it to highlight visible rows.
    @ObservationIgnored private(set) var activeMatcher: JSONMatcher?
    @ObservationIgnored private var searchTask: Task<Void, Never>?

    /// Short message in the status bar, e.g. "Copied Path" or an editing error.
    struct StatusMessage: Equatable {
        let text: String
        let isError: Bool
    }
    private(set) var statusMessage: StatusMessage?
    @ObservationIgnored private var statusMessageTask: Task<Void, Never>?

    /// Increments on every edit, undo and redo, so views showing derived text refresh.
    private(set) var contentVersion = 0

    // MARK: Editing state
    @ObservationIgnored private(set) var editor: JSONTreeEditor?
    @ObservationIgnored weak var document: JSONDocument?
    @ObservationIgnored weak var undoManager: UndoManager? {
        didSet { editor?.undoManager = undoManager }
    }

    @ObservationIgnored weak var outlineView: NSOutlineView?
    @ObservationIgnored weak var rawTextView: NSTextView?

    var canUseTree: Bool { root != nil && mode == .tree }

    func load(_ editor: JSONTreeEditor) {
        guard root == nil else { return }
        self.editor = editor
        root = editor.root
        nodeCount = editor.nodeCount
        editor.undoManager = undoManager
        editor.onChange = { [weak self] change in self?.apply(change) }
    }

    func expandAll() {
        guard let outlineView, let root else { return }
        outlineView.expandItem(root, expandChildren: true)
    }

    func collapseAll() {
        guard let outlineView, let root else { return }
        outlineView.collapseItem(root, collapseChildren: true)
        outlineView.expandItem(root)
    }

    /// Level 1 shows the root's direct children; level 2 their children, and so on.
    func expand(toLevel level: Int) {
        guard let outlineView, let root else { return }
        outlineView.collapseItem(root, collapseChildren: true)
        func expand(_ node: JSONNode, depth: Int) {
            guard depth < level, node.isContainer else { return }
            outlineView.expandItem(node)
            for child in node.children where child.isContainer {
                expand(child, depth: depth + 1)
            }
        }
        expand(root, depth: 0)
    }

    // MARK: Copy

    var canCopy: Bool { mode == .tree && selectedNode != nil }

    /// Copies `node` (default: the selected row) to the clipboard in `format`.
    func copy(_ format: JSONCopyFormat, of node: JSONNode? = nil) {
        guard let node = node ?? selectedNode, let text = node.copyText(format) else {
            NSSound.beep()
            return
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        let title = node.copyTitle(format)
        showStatus("Copied " + title.replacingOccurrences(of: "Copy ", with: "")
            .replacingOccurrences(of: "as ", with: ""))
    }

    func showStatus(_ text: String, isError: Bool = false) {
        statusMessage = StatusMessage(text: text, isError: isError)
        statusMessageTask?.cancel()
        statusMessageTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(isError ? 4 : 2))
            guard !Task.isCancelled else { return }
            self?.statusMessage = nil
        }
    }

    // MARK: Editing

    enum EditField { case key, value }

    var canEdit: Bool { mode == .tree && editor != nil }

    func canEdit(_ field: EditField, of node: JSONNode?) -> Bool {
        guard canEdit, let node else { return false }
        switch field {
        case .key: return node.parent?.kind == .object
        case .value: return !node.isContainer
        }
    }

    func canAddChild(to node: JSONNode?) -> Bool { canEdit && node?.isContainer == true }
    func canAddSibling(after node: JSONNode?) -> Bool { canEdit && node?.parent != nil }
    func canDelete(_ node: JSONNode?) -> Bool { canEdit && node?.parent != nil }

    /// Return key: edit the value of scalars, the key of objects/arrays inside an object.
    func editSelected() {
        guard let node = selectedNode else { NSSound.beep(); return }
        if canEdit(.value, of: node) {
            beginEditing(.value, of: node)
        } else if canEdit(.key, of: node) {
            beginEditing(.key, of: node)
        } else {
            NSSound.beep()
        }
    }

    func beginEditing(_ field: EditField, of node: JSONNode? = nil) {
        guard let node = node ?? selectedNode, canEdit(field, of: node), let outlineView else {
            NSSound.beep()
            return
        }
        select(node)
        let row = outlineView.row(forItem: node)
        let identifier = field == .key ? JSONOutlineView.Column.key.identifier : JSONOutlineView.Column.value.identifier
        let column = outlineView.column(withIdentifier: identifier)
        guard row >= 0, column >= 0,
              let cell = outlineView.view(atColumn: column, row: row, makeIfNecessary: true) as? JSONCellView
        else { return }
        let text = field == .key ? (node.key ?? "") : node.value.editText
        cell.beginEditing(text: text) { [weak self, weak node] outcome in
            guard let self, let node else { return }
            self.finishEditing(field, of: node, outcome: outcome)
        }
    }

    private func finishEditing(_ field: EditField, of node: JSONNode, outcome: JSONCellView.EditOutcome) {
        guard let editor, let outlineView else { return }
        defer {
            // Put the display text back (the field showed the raw editing text).
            if outlineView.row(forItem: node) >= 0 { outlineView.reloadItem(node) }
            if outlineView.window?.firstResponder !== outlineView {
                outlineView.window?.makeFirstResponder(outlineView)
            }
        }
        guard case .commit(let text, let movement) = outcome else { return }

        switch field {
        case .key:
            do {
                try editor.renameKey(of: node, to: text)
            } catch {
                NSSound.beep()
                showStatus(error.localizedDescription, isError: true)
                return
            }
            // Tab moves on from the key to the value, as in a form.
            if movement == .tab, canEdit(.value, of: node) {
                DispatchQueue.main.async { [weak self, weak node] in
                    guard let node else { return }
                    self?.beginEditing(.value, of: node)
                }
            }
        case .value:
            guard let value = JSONValue.parsingEdit(text, replacing: node.value) else {
                NSSound.beep()
                showStatus("Not valid: enter a number, true, false, null, a \"quoted string\" or JSON", isError: true)
                return
            }
            editor.setValue(value, of: node)
        }
    }

    /// Adds an empty item at the end of an object or array and starts editing it.
    /// With nothing selected it adds to the root, so an empty new document can be filled in.
    func addChild(to node: JSONNode? = nil) {
        guard let parent = node ?? selectedNode ?? root, canAddChild(to: parent) else { NSSound.beep(); return }
        insertNewItem(into: parent, at: parent.childCount)
    }

    /// Adds an empty item right after `node` in its parent and starts editing it.
    func addSibling(after node: JSONNode? = nil) {
        guard let node = node ?? selectedNode, let parent = node.parent, canEdit else { NSSound.beep(); return }
        insertNewItem(into: parent, at: node.indexInParent + 1)
    }

    private func insertNewItem(into parent: JSONNode, at index: Int) {
        guard let editor else { return }
        do {
            let node = try editor.insert(.string(""), key: "newKey", into: parent, at: index)
            DispatchQueue.main.async { [weak self, weak node] in
                guard let self, let node else { return }
                self.beginEditing(parent.kind == .object ? .key : .value, of: node)
            }
        } catch {
            NSSound.beep()
        }
    }

    func duplicate(_ node: JSONNode? = nil) {
        guard let node = node ?? selectedNode, canDelete(node), let editor else { NSSound.beep(); return }
        _ = try? editor.duplicate(node)
    }

    func delete(_ node: JSONNode? = nil) {
        guard let node = node ?? selectedNode, canDelete(node), let editor else { NSSound.beep(); return }
        try? editor.remove(node)
    }

    func changeType(_ kind: JSONKind, of node: JSONNode? = nil) {
        guard let node = node ?? selectedNode, canEdit, let editor else { NSSound.beep(); return }
        editor.changeType(of: node, to: kind)
    }

    func setSaveFormat(_ format: SaveFormat) {
        document?.setSaveFormat(format, undoManager: undoManager)
        contentVersion += 1
    }

    func setSortKeysOnSave(_ sort: Bool) {
        document?.setSortKeysOnSave(sort, undoManager: undoManager)
        contentVersion += 1
    }

    /// Updates only the rows an edit affected, keeping expanded rows open.
    private func apply(_ change: JSONTreeChange) {
        nodeCount = editor?.nodeCount ?? nodeCount
        contentVersion += 1
        document?.refreshSnapshot()
        defer { if hasSearch { scheduleSearch(revealFirst: false) } }
        guard let outlineView else { return }

        switch change {
        case .replaced(let node):
            let wasExpanded = outlineView.isItemExpanded(node)
            outlineView.reloadItem(node, reloadChildren: true)
            if wasExpanded, node.isContainer { outlineView.expandItem(node) }
            let row = outlineView.row(forItem: node)
            if row >= 0 { outlineView.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row)) }

        case .renamed(let node):
            outlineView.reloadItem(node)

        case .inserted(let parent, let index, _):
            if outlineView.isItemExpanded(parent) {
                outlineView.insertItems(at: IndexSet(integer: index), inParent: parent, withAnimation: .effectFade)
            } else {
                outlineView.reloadItem(parent, reloadChildren: true)
                outlineView.expandItem(parent)
            }
            outlineView.reloadItem(parent)
            refreshVisibleRows()

        case .removed(let parent, let index, let removed):
            let selectionWasRemoved = selectedNode.map { isNode($0, inside: removed) } ?? false
            if outlineView.isItemExpanded(parent) {
                outlineView.removeItems(at: IndexSet(integer: index), inParent: parent, withAnimation: .effectFade)
            } else {
                outlineView.reloadItem(parent, reloadChildren: true)
            }
            outlineView.reloadItem(parent)
            refreshVisibleRows()
            if selectionWasRemoved {
                let siblings = parent.children
                select(siblings.isEmpty ? parent : siblings[min(index, siblings.count - 1)])
            }
        }

        if let focus = change.focusNode { select(focus) }
    }

    private func isNode(_ node: JSONNode, inside ancestor: JSONNode) -> Bool {
        var current: JSONNode? = node
        while let n = current {
            if n === ancestor { return true }
            current = n.parent
        }
        return false
    }

    /// Expands ancestors, selects the row and scrolls it into view.
    func select(_ node: JSONNode, center: Bool = false) {
        guard let outlineView else { return }
        var ancestors: [JSONNode] = []
        var parent = node.parent
        while let p = parent {
            ancestors.append(p)
            parent = p.parent
        }
        for ancestor in ancestors.reversed() { outlineView.expandItem(ancestor) }
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }
        outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        if center {
            scrollToCenter(row: row, in: outlineView)
        } else {
            outlineView.scrollRowToVisible(row)
        }
    }

    // MARK: Search

    var hasSearch: Bool { !searchText.isEmpty }

    /// Raw text (and invalid documents) use the text view's own find bar; the tree uses the toolbar search.
    private var usesTextFinder: Bool { mode == .raw || root == nil }

    func showFind() {
        if usesTextFinder { textFinder(.showFindInterface) } else { isSearchPresented = true }
    }

    func findNext() {
        if usesTextFinder { textFinder(.nextMatch) } else { nextMatch() }
    }

    func findPrevious() {
        if usesTextFinder { textFinder(.previousMatch) } else { previousMatch() }
    }

    private func textFinder(_ action: NSTextFinder.Action) {
        guard let textView = rawTextView else { return }
        textView.window?.makeFirstResponder(textView)
        let sender = NSMenuItem()
        sender.tag = action.rawValue
        textView.performTextFinderAction(sender)
    }

    /// Runs the search in the background after a short pause in typing.
    /// After an edit, `revealFirst` is false so the selection stays where the user is working.
    func scheduleSearch(revealFirst: Bool = true) {
        searchTask?.cancel()
        searchError = nil
        guard !searchText.isEmpty, let value = root?.value else {
            clearResults()
            return
        }
        if mode == .raw, revealFirst { mode = .tree }

        let matcher: JSONMatcher
        do {
            matcher = try JSONMatcher(query: searchText, options: searchOptions)
        } catch {
            clearResults()
            searchError = error.localizedDescription
            return
        }

        isSearching = true
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let work = Task.detached(priority: .userInitiated) {
                try? JSONSearch.find(in: value, matcher: matcher)
            }
            let result = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard !Task.isCancelled, let self, let result else { return }
            self.apply(result, matcher: matcher, revealFirst: revealFirst)
        }
    }

    private func apply(_ result: JSONSearchResult, matcher: JSONMatcher, revealFirst: Bool) {
        isSearching = false
        activeMatcher = matcher
        matches = result.matches
        resultsTruncated = result.isTruncated
        currentMatchIndex = matches.isEmpty ? nil : 0
        refreshVisibleRows()
        if revealFirst, let currentMatchIndex { reveal(matches[currentMatchIndex]) }
    }

    private func clearResults() {
        isSearching = false
        let hadHighlights = activeMatcher != nil
        activeMatcher = nil
        matches = []
        resultsTruncated = false
        currentMatchIndex = nil
        if hadHighlights { refreshVisibleRows() }
    }

    func nextMatch() { stepMatch(by: 1) }
    func previousMatch() { stepMatch(by: -1) }

    private func stepMatch(by offset: Int) {
        guard !matches.isEmpty else { NSSound.beep(); return }
        if mode == .raw { mode = .tree }
        let current = currentMatchIndex ?? (offset > 0 ? -1 : 0)
        let next = (current + offset + matches.count) % matches.count
        currentMatchIndex = next
        reveal(matches[next])
    }

    /// Expands the match's ancestors, selects its row and scrolls it into view.
    private func reveal(_ match: JSONSearchMatch) {
        guard let root, let node = root.node(at: match.indexPath) else { return }
        select(node, center: true)
    }

    private func scrollToCenter(row: Int, in outlineView: NSOutlineView) {
        guard let clip = outlineView.enclosingScrollView?.contentView else {
            outlineView.scrollRowToVisible(row)
            return
        }
        let rowRect = outlineView.rect(ofRow: row)
        if clip.documentVisibleRect.contains(rowRect) { return }
        let y = max(rowRect.midY - clip.bounds.height / 2, 0)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        outlineView.enclosingScrollView?.reflectScrolledClipView(clip)
    }

    /// Redraws visible rows so highlights match the current search.
    private func refreshVisibleRows() {
        guard let outlineView, outlineView.numberOfRows > 0 else { return }
        let visible = outlineView.rows(in: outlineView.visibleRect)
        guard visible.length > 0 else { return }
        outlineView.reloadData(
            forRowIndexes: IndexSet(integersIn: visible.location..<(visible.location + visible.length)),
            columnIndexes: IndexSet(integersIn: 0..<outlineView.numberOfColumns)
        )
    }
}
