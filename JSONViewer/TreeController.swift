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

    @ObservationIgnored weak var outlineView: NSOutlineView?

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
}
