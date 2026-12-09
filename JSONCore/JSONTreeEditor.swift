import Foundation

/// What changed in the tree, so a UI can update just the affected rows.
public enum JSONTreeChange {
    /// The node's value (and possibly its type and children) was replaced.
    case replaced(JSONNode)
    case renamed(JSONNode)
    case inserted(parent: JSONNode, index: Int, node: JSONNode)
    case removed(parent: JSONNode, index: Int, node: JSONNode)

    /// The node to select after the change, if it is still in the tree.
    public var focusNode: JSONNode? {
        switch self {
        case .replaced(let node), .renamed(let node), .inserted(_, _, let node): node
        case .removed: nil
        }
    }
}

public enum JSONEditError: Error, LocalizedError, Equatable {
    case duplicateKey(String)
    case notEditable

    public var errorDescription: String? {
        switch self {
        case .duplicateKey(let key): "An item named “\(key)” already exists here"
        case .notEditable: "This item can’t be changed that way"
        }
    }
}

/// Applies edits to a `JSONNode` tree and records each one with an `UndoManager`.
///
/// Undo actions refer to nodes by index path, not by object. Undo is last-in-first-out,
/// so when an action is undone the tree is exactly as that action left it and its paths are valid,
/// even if nodes were recreated by other undo steps in between.
@MainActor
public final class JSONTreeEditor {
    public let root: JSONNode
    public weak var undoManager: UndoManager?
    /// Called after every change, including undo and redo.
    public var onChange: ((JSONTreeChange) -> Void)?
    /// Total number of values in the document.
    public private(set) var nodeCount: Int
    /// Increments on every change (also on undo and redo).
    public private(set) var version = 0

    public init(value: JSONValue) {
        root = JSONNode(root: value)
        nodeCount = value.nodeCount
    }

    // MARK: Public operations

    public func setValue(_ value: JSONValue, of node: JSONNode, actionName: String = "Edit Value") {
        guard value != node.value else { return }
        perform(.setValue(path: node.indexPath, value: value), actionName: actionName)
    }

    public func renameKey(of node: JSONNode, to key: String) throws {
        guard let parent = node.parent, parent.kind == .object, let old = node.key else {
            throw JSONEditError.notEditable
        }
        guard key != old else { return }
        if parent.containsKey(key, except: node) { throw JSONEditError.duplicateKey(key) }
        perform(.renameKey(path: node.indexPath, key: key), actionName: "Rename Key")
    }

    /// Inserts into an object or array. `key` is required for objects and made unique.
    @discardableResult
    public func insert(_ value: JSONValue, key: String? = nil, into parent: JSONNode, at index: Int,
                       actionName: String = "Add Item") throws -> JSONNode {
        guard parent.isContainer, (0...parent.childCount).contains(index) else { throw JSONEditError.notEditable }
        let finalKey = parent.kind == .object ? uniqueKey(key ?? "newKey", in: parent) : nil
        perform(.insert(parentPath: parent.indexPath, index: index, key: finalKey, value: value), actionName: actionName)
        return parent.children[index]
    }

    public func remove(_ node: JSONNode) throws {
        guard node.parent != nil else { throw JSONEditError.notEditable }
        perform(.remove(path: node.indexPath), actionName: "Delete")
    }

    /// Inserts a copy right after `node`; object keys get a " copy" suffix.
    @discardableResult
    public func duplicate(_ node: JSONNode) throws -> JSONNode {
        guard let parent = node.parent else { throw JSONEditError.notEditable }
        let key = node.key.map { $0 + " copy" }
        return try insert(node.value, key: key, into: parent, at: node.indexInParent + 1, actionName: "Duplicate")
    }

    public func changeType(of node: JSONNode, to kind: JSONKind) {
        guard node.kind != kind else { return }
        setValue(node.value.converted(to: kind), of: node, actionName: "Change Type")
    }

    /// `base`, or `base 2`, `base 3`… so it is unique among the object's keys.
    public func uniqueKey(_ base: String, in parent: JSONNode) -> String {
        guard parent.containsKey(base) else { return base }
        var n = 2
        while parent.containsKey("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    // MARK: Undoable primitives

    private enum Operation: Sendable {
        case setValue(path: [Int], value: JSONValue)
        case renameKey(path: [Int], key: String)
        case insert(parentPath: [Int], index: Int, key: String?, value: JSONValue)
        case remove(path: [Int])
    }

    private func perform(_ operation: Operation, actionName: String) {
        guard let (inverse, change) = apply(operation) else { return }
        version += 1
        if let undoManager {
            undoManager.registerUndo(withTarget: self) { editor in
                editor.perform(inverse, actionName: actionName)
            }
            undoManager.setActionName(actionName)
        }
        onChange?(change)
    }

    private func apply(_ operation: Operation) -> (Operation, JSONTreeChange)? {
        switch operation {
        case .setValue(let path, let value):
            guard let node = root.node(at: path) else { return nil }
            let old = node.value
            nodeCount += value.nodeCount - old.nodeCount
            node.replaceValue(value)
            return (.setValue(path: path, value: old), .replaced(node))

        case .renameKey(let path, let key):
            guard let node = root.node(at: path), let old = node.key else { return nil }
            node.setKey(key)
            return (.renameKey(path: path, key: old), .renamed(node))

        case .insert(let parentPath, let index, let key, let value):
            guard let parent = root.node(at: parentPath), parent.isContainer else { return nil }
            let node = parent.insertChild(value, key: key, at: index)
            nodeCount += value.nodeCount
            return (.remove(path: parentPath + [index]), .inserted(parent: parent, index: index, node: node))

        case .remove(let path):
            guard let node = root.node(at: path), let parent = node.parent else { return nil }
            let index = node.indexInParent
            let key = node.key
            let value = node.value
            parent.removeChild(at: index)
            nodeCount -= value.nodeCount
            return (.insert(parentPath: Array(path.dropLast()), index: index, key: key, value: value),
                    .removed(parent: parent, index: index, node: node))
        }
    }
}
