import Foundation

/// A reference-type node for tree UIs (NSOutlineView needs stable object identity).
///
/// Children are created lazily, so opening a huge file only builds the rows that are shown.
/// Nodes are editable through `JSONTreeEditor`: once a container's children exist they are
/// its source of truth, and `value` rebuilds (and caches) the subtree from them.
public final class JSONNode {
    public enum Label: Equatable, Sendable {
        case root
        case key(String)
        case index(Int)
    }

    public private(set) var label: Label
    /// Position among the parent's children (0 for the root).
    public private(set) var indexInParent: Int
    public private(set) weak var parent: JSONNode?
    public private(set) var kind: JSONKind

    /// Scalars: the value. Containers: the subtree until children are built, then unused.
    private var storedValue: JSONValue
    private var cachedChildren: [JSONNode]?
    /// Rebuilt subtree for containers with children; cleared by any edit below.
    private var cachedValue: JSONValue?

    public convenience init(root value: JSONValue) {
        self.init(label: .root, value: value, index: 0, parent: nil)
    }

    private init(label: Label, value: JSONValue, index: Int, parent: JSONNode?) {
        self.label = label
        self.storedValue = value
        self.kind = value.kind
        self.indexInParent = index
        self.parent = parent
    }

    // MARK: Reading

    /// The current value of this subtree, including edits.
    public var value: JSONValue {
        guard let children = cachedChildren else { return storedValue }
        if let cachedValue { return cachedValue }
        let built: JSONValue
        switch kind {
        case .object: built = .object(children.map { JSONMember(key: $0.key ?? "", value: $0.value) })
        case .array: built = .array(children.map(\.value))
        default: built = storedValue
        }
        cachedValue = built
        return built
    }

    public var key: String? {
        if case .key(let key) = label { return key }
        return nil
    }

    public var isContainer: Bool { kind == .object || kind == .array }
    public var childCount: Int { cachedChildren?.count ?? storedValue.childCount }

    /// Searchable/plain text of a scalar; nil for containers.
    public var scalarText: String? { isContainer ? nil : storedValue.scalarText }

    /// Short one-line text for the Value column.
    public var summary: String {
        switch kind {
        case .object: childCount == 1 ? "{ 1 key }" : "{ \(childCount) keys }"
        case .array: childCount == 1 ? "[ 1 item ]" : "[ \(childCount) items ]"
        default: storedValue.summary
        }
    }

    public var children: [JSONNode] {
        if let cachedChildren { return cachedChildren }
        let built: [JSONNode]
        switch storedValue {
        case .object(let members):
            built = members.enumerated().map {
                JSONNode(label: .key($0.element.key), value: $0.element.value, index: $0.offset, parent: self)
            }
        case .array(let elements):
            built = elements.enumerated().map {
                JSONNode(label: .index($0.offset), value: $0.element, index: $0.offset, parent: self)
            }
        default:
            built = []
        }
        cachedChildren = built
        if isContainer {
            // The children now hold the data; don't keep a second copy of the subtree.
            storedValue = .null
        }
        return built
    }

    /// Child positions from the root down to this node (empty for the root).
    public var indexPath: [Int] {
        var path: [Int] = []
        var node: JSONNode? = self
        while let n = node, n.parent != nil {
            path.append(n.indexInParent)
            node = n.parent
        }
        return path.reversed()
    }

    /// The descendant at `indexPath`, building intermediate children as needed.
    public func node(at indexPath: [Int]) -> JSONNode? {
        var node = self
        for index in indexPath {
            let children = node.children
            guard children.indices.contains(index) else { return nil }
            node = children[index]
        }
        return node
    }

    /// 0 for the root.
    public var depth: Int {
        var d = 0
        var node = parent
        while let n = node {
            d += 1
            node = n.parent
        }
        return d
    }

    /// Labels from the root (exclusive) down to this node.
    public var pathLabels: [Label] {
        var labels: [Label] = []
        var node: JSONNode? = self
        while let n = node, n.label != .root {
            labels.append(n.label)
            node = n.parent
        }
        return labels.reversed()
    }

    /// JSONPath for this node, e.g. `$.users[3].email` or `$["first name"]`.
    public var path: String { JSONPath.string(for: pathLabels) }

    /// Whether this object already has a member called `key` (other than `except`).
    public func containsKey(_ key: String, except: JSONNode? = nil) -> Bool {
        guard kind == .object else { return false }
        return children.contains { $0 !== except && $0.key == key }
    }

    // MARK: Editing (use JSONTreeEditor, which records undo)

    func replaceValue(_ newValue: JSONValue) {
        storedValue = newValue
        kind = newValue.kind
        cachedChildren = nil
        invalidate()
    }

    func setKey(_ key: String) {
        label = .key(key)
        invalidate()
    }

    @discardableResult
    func insertChild(_ value: JSONValue, key: String?, at index: Int) -> JSONNode {
        precondition(isContainer, "Only objects and arrays have children")
        var kids = children
        let label: Label = kind == .object ? .key(key ?? "") : .index(index)
        let node = JSONNode(label: label, value: value, index: index, parent: self)
        kids.insert(node, at: index)
        cachedChildren = kids
        renumberChildren(from: index)
        invalidate()
        return node
    }

    @discardableResult
    func removeChild(at index: Int) -> JSONNode {
        var kids = children
        let removed = kids.remove(at: index)
        cachedChildren = kids
        removed.parent = nil
        renumberChildren(from: index)
        invalidate()
        return removed
    }

    private func renumberChildren(from start: Int) {
        guard let kids = cachedChildren, start < kids.count else { return }
        for i in start..<kids.count {
            kids[i].indexInParent = i
            if kind == .array { kids[i].label = .index(i) }
        }
    }

    /// Clears cached subtree values on this node and its ancestors.
    private func invalidate() {
        var node: JSONNode? = self
        while let n = node {
            n.cachedValue = nil
            node = n.parent
        }
    }
}

public enum JSONPath {
    public static func string(for labels: [JSONNode.Label]) -> String {
        var out = "$"
        for label in labels {
            switch label {
            case .root:
                continue
            case .index(let i):
                out += "[\(i)]"
            case .key(let key):
                if isIdentifier(key) {
                    out += "." + key
                } else {
                    out += "[" + JSONWriter.quoted(key) + "]"
                }
            }
        }
        return out
    }

    private static func isIdentifier(_ key: String) -> Bool {
        guard let first = key.unicodeScalars.first else { return false }
        func isStart(_ c: Unicode.Scalar) -> Bool {
            ("a"..."z").contains(c) || ("A"..."Z").contains(c) || c == "_" || c == "$"
        }
        guard isStart(first) else { return false }
        return key.unicodeScalars.dropFirst().allSatisfy { isStart($0) || ("0"..."9").contains($0) }
    }
}
