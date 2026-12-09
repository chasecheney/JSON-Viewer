import AppKit
import SwiftUI

/// Read-only monospaced text view. Optionally selects and scrolls to a line/column
/// (1-based, column counted in Unicode scalars, matching `JSONParseError`).
struct RawTextView: NSViewRepresentable {
    let text: String
    var wraps = true
    /// Give the text view keyboard focus when shown, so Find (⌘F) opens its find bar.
    var focusOnAppear = false
    var highlight: (line: Int, column: Int)?
    /// Hands the text view to its owner (used to route Find commands to it).
    var onCreate: ((NSTextView) -> Void)?

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let textView = scroll.documentView as? NSTextView else { return scroll }
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.layoutManager?.allowsNonContiguousLayout = true
        textView.string = text
        Self.apply(wraps: wraps, to: textView, in: scroll)
        onCreate?(textView)

        if let highlight {
            let range = Self.range(line: highlight.line, column: highlight.column, in: text)
            DispatchQueue.main.async {
                textView.setSelectedRange(range)
                textView.scrollRangeToVisible(range)
                textView.showFindIndicator(for: range)
                textView.window?.makeFirstResponder(textView)
            }
        } else if focusOnAppear {
            DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? NSTextView else { return }
        if textView.string != text { textView.string = text }
        if textView.isHorizontallyResizable == wraps {
            Self.apply(wraps: wraps, to: textView, in: scroll)
        }
    }

    /// Switches between wrapping at the window edge and one long line per source line.
    private static func apply(wraps: Bool, to textView: NSTextView, in scroll: NSScrollView) {
        let huge = CGFloat.greatestFiniteMagnitude
        scroll.hasHorizontalScroller = !wraps
        textView.isHorizontallyResizable = !wraps
        textView.maxSize = NSSize(width: huge, height: huge)
        textView.autoresizingMask = [.width]
        guard let container = textView.textContainer else { return }
        container.widthTracksTextView = wraps
        if wraps {
            container.containerSize = NSSize(width: scroll.contentSize.width, height: huge)
            textView.frame.size.width = scroll.contentSize.width
        } else {
            container.containerSize = NSSize(width: huge, height: huge)
        }
        textView.sizeToFit()
    }

    /// NSRange of the character at line/column, or an empty range at the end of the text.
    static func range(line: Int, column: Int, in text: String) -> NSRange {
        let scalars = text.unicodeScalars
        var index = scalars.startIndex
        var currentLine = 1
        while currentLine < line, let newline = scalars[index...].firstIndex(of: "\n") {
            index = scalars.index(after: newline)
            currentLine += 1
        }
        let start = scalars.index(index, offsetBy: max(column - 1, 0), limitedBy: scalars.endIndex) ?? scalars.endIndex
        let end = start < scalars.endIndex ? scalars.index(after: start) : start
        return NSRange(start..<end, in: text)
    }
}
