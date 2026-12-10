import Foundation

/// UTF-16 offsets match NSTextView. A line owns its terminator, including both bytes of CRLF.
package struct ManuscriptLine {
    package let start: Int
    package let contentEnd: Int
    package let end: Int

    package init(_ source: NSString, at position: Int) {
        var start = 0, end = 0, contentEnd = 0
        source.getLineStart(&start, end: &end, contentsEnd: &contentEnd,
                            for: NSRange(location: position, length: 0))
        self.start = start
        self.contentEnd = contentEnd
        self.end = end
    }

    package func ending(in text: NSString) -> String {
        text.substring(with: NSRange(location: contentEnd, length: end - contentEnd))
    }

    package func preferredEnding(in text: NSString) -> String {
        if end > contentEnd { return ending(in: text) }
        if start > 0 { return Self(text, at: start - 1).ending(in: text) }
        return "\n"
    }
}

package enum LineOperation: CaseIterable, Sendable {
    case up, down, duplicate, delete, blankAbove, blankBelow

    package func plan(_ source: String, selection: NSRange) -> MarkdownWritingAssist.Edit? {
        guard Range(selection, in: source) != nil else { return nil }
        let text = source as NSString
        let first = ManuscriptLine(text, at: selection.location)
        let last = ManuscriptLine(text, at: max(selection.location, NSMaxRange(selection) - 1))
        func slice(_ a: Int, _ b: Int) -> String {
            text.substring(with: NSRange(location: a, length: b - a))
        }
        let body = slice(first.start, last.contentEnd)
        let ending = last.ending(in: text)
        let newline = last.preferredEnding(in: text)
        func edit(_ start: Int, _ end: Int, _ replacement: String, offset: Int, length: Int = 0) -> MarkdownWritingAssist.Edit {
            .init(range: NSRange(location: start, length: end - start), replacement: replacement,
                  selectionInReplacement: NSRange(location: offset, length: min(length, replacement.utf16.count - offset)))
        }
        let offset = selection.location - first.start
        func movedLength(ending newEnding: String) -> Int {
            selection.upperBound > last.contentEnd ? last.contentEnd - selection.location + newEnding.utf16.count : selection.length
        }
        switch self {
        case .blankAbove:
            return edit(first.start, last.end, newline + body + ending, offset: 0)
        case .blankBelow:
            return edit(first.start, last.end, body + newline + ending, offset: body.utf16.count + newline.utf16.count)
        case .delete:
            let start = ending.isEmpty && first.start > 0 ? ManuscriptLine(text, at: first.start - 1).contentEnd : first.start
            return edit(start, last.end, "", offset: 0)
        case .duplicate:
            let prefix = body + newline
            return edit(first.start, last.end, prefix + body + ending, offset: prefix.utf16.count + offset, length: selection.length)
        case .up:
            guard first.start > 0 else { return nil }
            let previous = ManuscriptLine(text, at: first.start - 1)
            let swapped = body + previous.ending(in: text) + slice(previous.start, previous.contentEnd) + ending
            return edit(previous.start, last.end, swapped, offset: offset, length: movedLength(ending: previous.ending(in: text)))
        case .down:
            guard !ending.isEmpty else { return nil }
            let next = ManuscriptLine(text, at: last.end)
            let prefix = slice(next.start, next.contentEnd) + ending
            return edit(first.start, next.end, prefix + body + next.ending(in: text), offset: prefix.utf16.count + offset, length: movedLength(ending: next.ending(in: text)))
        }
    }
}
