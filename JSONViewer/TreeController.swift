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

    /// Short confirmation shown in the status bar after copying, e.g. "Copied Path".
    private(set) var copyMessage: String?
    @ObservationIgnored private var copyMessageTask: Task<Void, Never>?

    @ObservationIgnored weak var outlineView: NSOutlineView?
    @ObservationIgnored weak var rawTextView: NSTextView?

    var canUseTree: Bool { root != nil && mode == .tree }

    func load(_ value: JSONValue) {
        guard root == nil else { return }
        root = JSONNode(root: value)
        nodeCount = value.nodeCount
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
        copyMessage = "Copied " + title.replacingOccurrences(of: "Copy ", with: "")
            .replacingOccurrences(of: "as ", with: "")
        copyMessageTask?.cancel()
        copyMessageTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.copyMessage = nil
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
    func scheduleSearch() {
        searchTask?.cancel()
        searchError = nil
        guard !searchText.isEmpty, let value = root?.value else {
            clearResults()
            return
        }
        if mode == .raw { mode = .tree }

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
            self.apply(result, matcher: matcher)
        }
    }

    private func apply(_ result: JSONSearchResult, matcher: JSONMatcher) {
        isSearching = false
        activeMatcher = matcher
        matches = result.matches
        resultsTruncated = result.isTruncated
        currentMatchIndex = matches.isEmpty ? nil : 0
        refreshVisibleRows()
        if let currentMatchIndex { reveal(matches[currentMatchIndex]) }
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
        guard let outlineView, let root, let node = root.node(at: match.indexPath) else { return }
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
        scrollToCenter(row: row, in: outlineView)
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
