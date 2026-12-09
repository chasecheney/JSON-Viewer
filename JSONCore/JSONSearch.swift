import Foundation

public struct JSONSearchOptions: Sendable, Equatable {
    public enum Scope: String, Sendable, CaseIterable, Identifiable {
        case all, keys, values

        public var id: Self { self }

        public var title: String {
            switch self {
            case .all: "Keys & Values"
            case .keys: "Keys"
            case .values: "Values"
            }
        }
    }

    public var caseSensitive: Bool
    public var regularExpression: Bool
    public var scope: Scope

    public init(caseSensitive: Bool = false, regularExpression: Bool = false, scope: Scope = .all) {
        self.caseSensitive = caseSensitive
        self.regularExpression = regularExpression
        self.scope = scope
    }

    public var searchesKeys: Bool { scope != .values }
    public var searchesValues: Bool { scope != .keys }
}

public enum JSONMatcherError: Error, LocalizedError, Equatable {
    case emptyQuery
    case invalidRegularExpression

    public var errorDescription: String? {
        switch self {
        case .emptyQuery: "Enter text to search for"
        case .invalidRegularExpression: "Invalid regular expression"
        }
    }
}

/// Matches text against a plain or regular-expression query.
/// `NSRegularExpression` is immutable and documented as thread-safe, hence `@unchecked Sendable`.
public struct JSONMatcher: @unchecked Sendable {
    public let query: String
    public let options: JSONSearchOptions
    private let regex: NSRegularExpression?
    private let compareOptions: NSString.CompareOptions

    public init(query: String, options: JSONSearchOptions) throws {
        guard !query.isEmpty else { throw JSONMatcherError.emptyQuery }
        self.query = query
        self.options = options
        compareOptions = options.caseSensitive ? [] : [.caseInsensitive]
        if options.regularExpression {
            do {
                regex = try NSRegularExpression(pattern: query, options: options.caseSensitive ? [] : [.caseInsensitive])
            } catch {
                throw JSONMatcherError.invalidRegularExpression
            }
        } else {
            regex = nil
        }
    }

    public func matches(_ text: String) -> Bool {
        let ns = text as NSString
        if let regex {
            return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
        }
        return ns.range(of: query, options: compareOptions).location != NSNotFound
    }

    /// Non-empty match ranges in `text` (UTF-16, for attributed strings), at most `limit`.
    public func ranges(in text: String, limit: Int = 500) -> [NSRange] {
        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        if let regex {
            var result: [NSRange] = []
            regex.enumerateMatches(in: text, range: whole) { match, _, stop in
                if let range = match?.range, range.length > 0 { result.append(range) }
                if result.count >= limit { stop.pointee = true }
            }
            return result
        }
        var result: [NSRange] = []
        var searchRange = whole
        while result.count < limit {
            let found = ns.range(of: query, options: compareOptions, range: searchRange)
            if found.location == NSNotFound { break }
            result.append(found)
            let next = found.location + max(found.length, 1)
            guard next < ns.length else { break }
            searchRange = NSRange(location: next, length: ns.length - next)
        }
        return result
    }
}

public struct JSONSearchMatch: Sendable, Equatable {
    /// Child positions from the root, as in `JSONNode.indexPath`.
    public let indexPath: [Int]
    public let inKey: Bool
    public let inValue: Bool

    public init(indexPath: [Int], inKey: Bool, inValue: Bool) {
        self.indexPath = indexPath
        self.inKey = inKey
        self.inValue = inValue
    }
}

public struct JSONSearchResult: Sendable, Equatable {
    public let matches: [JSONSearchMatch]
    /// True when the search stopped at the match limit.
    public let isTruncated: Bool
}

public enum JSONSearch {
    public static let defaultLimit = 100_000

    /// Finds every value whose key or scalar text matches, in document order.
    /// Iterative (no recursion), so it is safe on any thread whatever the nesting depth.
    /// Throws `CancellationError` if the surrounding task is cancelled.
    public static func find(in root: JSONValue, matcher: JSONMatcher, limit: Int = defaultLimit) throws -> JSONSearchResult {
        let searchKeys = matcher.options.searchesKeys
        let searchValues = matcher.options.searchesValues
        var matches: [JSONSearchMatch] = []
        var visited = 0

        // Returns false when the limit is reached.
        func check(_ value: JSONValue, key: String?, path: [Int]) -> Bool {
            let inKey = searchKeys && (key.map(matcher.matches) ?? false)
            let inValue = searchValues && (value.scalarText.map(matcher.matches) ?? false)
            guard inKey || inValue else { return true }
            guard matches.count < limit else { return false }
            matches.append(JSONSearchMatch(indexPath: path, inKey: inKey, inValue: inValue))
            return true
        }

        guard check(root, key: nil, path: []) else { return JSONSearchResult(matches: matches, isTruncated: true) }

        struct Frame {
            let value: JSONValue
            var next = 0
        }
        var frames: [Frame] = root.childCount > 0 ? [Frame(value: root)] : []
        var path: [Int] = []

        while let top = frames.indices.last {
            let index = frames[top].next
            let container = frames[top].value
            guard index < container.childCount else {
                frames.removeLast()
                if !path.isEmpty { path.removeLast() }
                continue
            }
            frames[top].next += 1

            visited += 1
            if visited & 0xFFF == 0 { try Task.checkCancellation() }

            let child: JSONValue
            let key: String?
            switch container {
            case .object(let members):
                child = members[index].value
                key = members[index].key
            case .array(let elements):
                child = elements[index]
                key = nil
            default:
                continue
            }

            path.append(index)
            guard check(child, key: key, path: path) else {
                return JSONSearchResult(matches: matches, isTruncated: true)
            }
            if child.childCount > 0 {
                frames.append(Frame(value: child))
            } else {
                path.removeLast()
            }
        }
        return JSONSearchResult(matches: matches, isTruncated: false)
    }
}
