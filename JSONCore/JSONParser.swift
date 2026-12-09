import Foundation

/// A parse failure with a human-readable message and its position in the source.
/// `line` and `column` are 1-based; `column` counts Unicode scalars from the start of the line.
public struct JSONParseError: Error, LocalizedError, Sendable, Equatable {
    public let message: String
    public let line: Int
    public let column: Int

    public init(message: String, line: Int, column: Int) {
        self.message = message
        self.line = line
        self.column = column
    }

    public var errorDescription: String? {
        "\(message) (line \(line), column \(column))"
    }
}

/// Strict RFC 8259 JSON parser that keeps key order, duplicate keys and number text.
public enum JSONParser {
    /// Maximum nesting depth. Guards against stack overflow on hostile input.
    public static let maxDepth = 512

    public static func parse(_ data: Data) throws -> JSONValue {
        try parse(JSONText.decode(data))
    }

    public static func parse(_ text: String) throws -> JSONValue {
        // The parser is recursive. Secondary threads (Swift concurrency, XPC, Quick Look)
        // can have stacks as small as 512 KB, so parse on a thread with a known large stack.
        try onLargeStack {
            var text = text
            return try text.withUTF8 { buffer in
                var parser = Parser(buf: buffer)
                return try parser.parseDocument()
            }
        }
    }

    /// Parses JSON Lines / NDJSON: one JSON value per line, returned as an array in file order.
    /// Blank lines are skipped. Errors report the line in the file, not within the value.
    public static func parseLines(_ text: String) throws -> JSONValue {
        try onLargeStack {
            var text = text
            return try text.withUTF8 { buffer in
                var values: [JSONValue] = []
                var lineNumber = 1
                var start = 0
                while start <= buffer.count {
                    var end = start
                    while end < buffer.count, buffer[end] != Byte.newline { end += 1 }
                    let line = UnsafeBufferPointer(rebasing: buffer[start..<end])
                    if line.contains(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }) {
                        var parser = Parser(buf: line)
                        do {
                            values.append(try parser.parseDocument())
                        } catch let error as JSONParseError {
                            throw JSONParseError(message: error.message, line: lineNumber, column: error.column)
                        }
                    }
                    lineNumber += 1
                    start = end + 1
                }
                return .array(values)
            }
        }
    }

    private static func onLargeStack<T: Sendable>(_ body: @escaping @Sendable () throws -> T) throws -> T {
        let box = ResultBox<T>()
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.result = Result { try body() }
            done.signal()
        }
        thread.stackSize = 64 << 20
        thread.qualityOfService = Thread.current.qualityOfService
        thread.start()
        done.wait()
        return try box.result!.get()
    }
}

private final class ResultBox<T>: @unchecked Sendable {
    var result: Result<T, any Error>?
}

/// Turns raw file bytes into text the same way the parser sees it.
public enum JSONText {
    public static func decode(_ data: Data) -> String {
        if data.starts(with: [0xFF, 0xFE]) {
            return String(data: data.dropFirst(2), encoding: .utf16LittleEndian) ?? ""
        }
        if data.starts(with: [0xFE, 0xFF]) {
            return String(data: data.dropFirst(2), encoding: .utf16BigEndian) ?? ""
        }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return String(decoding: data.dropFirst(3), as: UTF8.self)
        }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Implementation

private enum Byte {
    static let quote = UInt8(ascii: "\"")
    static let backslash = UInt8(ascii: "\\")
    static let slash = UInt8(ascii: "/")
    static let openBrace = UInt8(ascii: "{")
    static let closeBrace = UInt8(ascii: "}")
    static let openBracket = UInt8(ascii: "[")
    static let closeBracket = UInt8(ascii: "]")
    static let colon = UInt8(ascii: ":")
    static let comma = UInt8(ascii: ",")
    static let minus = UInt8(ascii: "-")
    static let plus = UInt8(ascii: "+")
    static let dot = UInt8(ascii: ".")
    static let zero = UInt8(ascii: "0")
    static let nine = UInt8(ascii: "9")
    static let newline: UInt8 = 0x0A
}

private struct Parser {
    let buf: UnsafeBufferPointer<UInt8>
    var i = 0
    var depth = 0

    init(buf: UnsafeBufferPointer<UInt8>) {
        self.buf = buf
    }

    private var atEnd: Bool { i >= buf.count }

    mutating func parseDocument() throws -> JSONValue {
        skipWhitespace()
        if atEnd { throw error("The document is empty") }
        let value = try parseValue()
        skipWhitespace()
        if !atEnd { throw error("Unexpected \(describe(at: i)) after the end of the JSON value") }
        return value
    }

    private mutating func skipWhitespace() {
        while i < buf.count {
            switch buf[i] {
            case 0x20, 0x09, 0x0A, 0x0D: i += 1
            default: return
            }
        }
    }

    private mutating func parseValue() throws -> JSONValue {
        guard !atEnd else { throw error("Unexpected end of input, expected a value") }
        switch buf[i] {
        case Byte.openBrace: return try parseObject()
        case Byte.openBracket: return try parseArray()
        case Byte.quote: return .string(try parseString())
        case UInt8(ascii: "t"): try expectLiteral("true"); return .bool(true)
        case UInt8(ascii: "f"): try expectLiteral("false"); return .bool(false)
        case UInt8(ascii: "n"): try expectLiteral("null"); return .null
        case Byte.minus, Byte.zero...Byte.nine: return .number(try parseNumber())
        default: throw error("Unexpected \(describe(at: i)), expected a value")
        }
    }

    private mutating func enterContainer() throws {
        depth += 1
        if depth > JSONParser.maxDepth {
            throw error("Nesting is deeper than \(JSONParser.maxDepth) levels")
        }
    }

    private mutating func parseObject() throws -> JSONValue {
        try enterContainer()
        defer { depth -= 1 }
        i += 1 // {
        var members: [JSONMember] = []
        skipWhitespace()
        if !atEnd, buf[i] == Byte.closeBrace {
            i += 1
            return .object(members)
        }
        while true {
            skipWhitespace()
            guard !atEnd else { throw error("Unterminated object, expected a key or '}'") }
            guard buf[i] == Byte.quote else {
                throw error("Expected a string key in double quotes, found \(describe(at: i))")
            }
            let key = try parseString()
            skipWhitespace()
            guard !atEnd, buf[i] == Byte.colon else {
                throw error("Expected ':' after the object key")
            }
            i += 1
            skipWhitespace()
            let value = try parseValue()
            members.append(JSONMember(key: key, value: value))
            skipWhitespace()
            guard !atEnd else { throw error("Unterminated object, expected ',' or '}'") }
            switch buf[i] {
            case Byte.comma:
                i += 1
                skipWhitespace()
                if !atEnd, buf[i] == Byte.closeBrace {
                    throw error("Trailing comma before '}' is not allowed")
                }
            case Byte.closeBrace:
                i += 1
                return .object(members)
            default:
                throw error("Expected ',' or '}' in object, found \(describe(at: i))")
            }
        }
    }

    private mutating func parseArray() throws -> JSONValue {
        try enterContainer()
        defer { depth -= 1 }
        i += 1 // [
        var elements: [JSONValue] = []
        skipWhitespace()
        if !atEnd, buf[i] == Byte.closeBracket {
            i += 1
            return .array(elements)
        }
        while true {
            skipWhitespace()
            elements.append(try parseValue())
            skipWhitespace()
            guard !atEnd else { throw error("Unterminated array, expected ',' or ']'") }
            switch buf[i] {
            case Byte.comma:
                i += 1
                skipWhitespace()
                if !atEnd, buf[i] == Byte.closeBracket {
                    throw error("Trailing comma before ']' is not allowed")
                }
            case Byte.closeBracket:
                i += 1
                return .array(elements)
            default:
                throw error("Expected ',' or ']' in array, found \(describe(at: i))")
            }
        }
    }

    private mutating func parseString() throws -> String {
        let openQuote = i
        i += 1
        // Fast path: no escapes.
        var j = i
        while j < buf.count {
            let c = buf[j]
            if c == Byte.quote {
                let s = String(decoding: UnsafeBufferPointer(rebasing: buf[i..<j]), as: UTF8.self)
                i = j + 1
                return s
            }
            if c == Byte.backslash { break }
            if c < 0x20 {
                i = j
                throw error("Control characters must be escaped inside strings")
            }
            j += 1
        }
        if j >= buf.count { throw error("Unterminated string", at: openQuote) }

        // Slow path: decode escapes.
        var out = [UInt8](UnsafeBufferPointer(rebasing: buf[i..<j]))
        i = j
        while i < buf.count {
            let c = buf[i]
            if c == Byte.quote {
                i += 1
                return String(decoding: out, as: UTF8.self)
            }
            if c < 0x20 { throw error("Control characters must be escaped inside strings") }
            if c != Byte.backslash {
                out.append(c)
                i += 1
                continue
            }
            let escapeStart = i
            i += 1
            guard !atEnd else { break }
            switch buf[i] {
            case Byte.quote, Byte.backslash, Byte.slash: out.append(buf[i]); i += 1
            case UInt8(ascii: "b"): out.append(0x08); i += 1
            case UInt8(ascii: "f"): out.append(0x0C); i += 1
            case UInt8(ascii: "n"): out.append(0x0A); i += 1
            case UInt8(ascii: "r"): out.append(0x0D); i += 1
            case UInt8(ascii: "t"): out.append(0x09); i += 1
            case UInt8(ascii: "u"):
                i += 1
                var code = try readHex4(escapeStart: escapeStart)
                if (0xD800...0xDBFF).contains(code) {
                    // High surrogate: combine with a following \uDC00-\uDFFF if present.
                    if i + 1 < buf.count, buf[i] == Byte.backslash, buf[i + 1] == UInt8(ascii: "u") {
                        let save = i
                        i += 2
                        let low = try readHex4(escapeStart: save)
                        if (0xDC00...0xDFFF).contains(low) {
                            code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                        } else {
                            i = save
                            code = 0xFFFD
                        }
                    } else {
                        code = 0xFFFD
                    }
                } else if (0xDC00...0xDFFF).contains(code) {
                    code = 0xFFFD
                }
                let scalar = Unicode.Scalar(code) ?? "\u{FFFD}"
                UTF8.encode(scalar) { out.append($0) }
            default:
                throw error("Invalid escape sequence \\\(describeRaw(buf[i]))", at: escapeStart)
            }
        }
        throw error("Unterminated string", at: openQuote)
    }

    private mutating func readHex4(escapeStart: Int) throws -> UInt32 {
        guard i + 4 <= buf.count else { throw error("Incomplete \\u escape", at: escapeStart) }
        var value: UInt32 = 0
        for _ in 0..<4 {
            let c = buf[i]
            let digit: UInt32
            switch c {
            case Byte.zero...Byte.nine: digit = UInt32(c - Byte.zero)
            case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = UInt32(c - UInt8(ascii: "a") + 10)
            case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = UInt32(c - UInt8(ascii: "A") + 10)
            default: throw error("Invalid hex digit in \\u escape", at: escapeStart)
            }
            value = value << 4 | digit
            i += 1
        }
        return value
    }

    private func isDigit(_ index: Int) -> Bool {
        index < buf.count && buf[index] >= Byte.zero && buf[index] <= Byte.nine
    }

    private mutating func parseNumber() throws -> String {
        let start = i
        if buf[i] == Byte.minus { i += 1 }
        guard isDigit(i) else { throw error("Invalid number, expected a digit", at: start) }
        if buf[i] == Byte.zero {
            i += 1
            if isDigit(i) { throw error("Numbers cannot have leading zeros", at: start) }
        } else {
            while isDigit(i) { i += 1 }
        }
        if i < buf.count, buf[i] == Byte.dot {
            i += 1
            guard isDigit(i) else { throw error("Expected a digit after the decimal point") }
            while isDigit(i) { i += 1 }
        }
        if i < buf.count, buf[i] == UInt8(ascii: "e") || buf[i] == UInt8(ascii: "E") {
            i += 1
            if i < buf.count, buf[i] == Byte.plus || buf[i] == Byte.minus { i += 1 }
            guard isDigit(i) else { throw error("Expected a digit in the exponent") }
            while isDigit(i) { i += 1 }
        }
        return String(decoding: UnsafeBufferPointer(rebasing: buf[start..<i]), as: UTF8.self)
    }

    private mutating func expectLiteral(_ literal: StaticString) throws {
        let start = i
        let count = literal.utf8CodeUnitCount
        let matches = literal.withUTF8Buffer { lit in
            guard i + count <= buf.count else { return false }
            for k in 0..<count where buf[i + k] != lit[k] { return false }
            return true
        }
        guard matches else { throw error("Unexpected \(describe(at: start)), expected a value", at: start) }
        i += count
    }

    // MARK: Errors

    private func describe(at index: Int) -> String {
        guard index < buf.count else { return "end of input" }
        let c = buf[index]
        if c == Byte.newline { return "line break" }
        if c >= 0x80 {
            // Decode the whole character for a friendlier message.
            var end = index + 1
            while end < buf.count, buf[end] & 0xC0 == 0x80 { end += 1 }
            let s = String(decoding: UnsafeBufferPointer(rebasing: buf[index..<end]), as: UTF8.self)
            return "character '\(s)'"
        }
        return "character '\(describeRaw(c))'"
    }

    private func describeRaw(_ c: UInt8) -> String {
        switch c {
        case 0x21...0x7E: String(UnicodeScalar(c))
        case 0x09: "\\t"
        case 0x0D: "\\r"
        case 0x0A: "\\n"
        case 0x20: "space"
        default: String(format: "0x%02X", c)
        }
    }

    private func error(_ message: String, at offset: Int? = nil) -> JSONParseError {
        let offset = min(offset ?? i, buf.count)
        var line = 1
        var lineStart = 0
        for k in 0..<offset where buf[k] == Byte.newline {
            line += 1
            lineStart = k + 1
        }
        let prefix = String(decoding: UnsafeBufferPointer(rebasing: buf[lineStart..<offset]), as: UTF8.self)
        return JSONParseError(message: message, line: line, column: prefix.unicodeScalars.count + 1)
    }
}
