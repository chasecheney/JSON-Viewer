import Foundation

/// A reference-type node for tree UIs (NSOutlineView needs stable object identity).
/// Children are created lazily, so opening a huge file only builds the rows that are shown.
public final class JSONNode {
    public enum Label: Equatable, Sendable {
        case root
        case key(String)
        case index(Int)
    }

    public let label: Label
    public let value: JSONValue
    public private(set) weak var parent: JSONNode?
    private var cachedChildren: [JSONNode]?

    public convenience init(root value: JSONValue) {
        self.init(label: .root, value: value, parent: nil)
    }

    private init(label: Label, value: JSONValue, parent: JSONNode?) {
        self.label = label
        self.value = value
        self.parent = parent
    }

    public var kind: JSONKind { value.kind }
    public var isContainer: Bool { value.isContainer }
    public var childCount: Int { value.childCount }

    public var children: [JSONNode] {
        if let cachedChildren { return cachedChildren }
        let built: [JSONNode]
        switch value {
        case .object(let members):
            built = members.map { JSONNode(label: .key($0.key), value: $0.value, parent: self) }
        case .array(let elements):
            built = elements.enumerated().map { JSONNode(label: .index($0.offset), value: $0.element, parent: self) }
        default:
            built = []
        }
        cachedChildren = built
        return built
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
