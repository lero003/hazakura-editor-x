import Foundation

/// Plans lightweight, opt-in Markdown editing assistance without modifying source semantics or interfering with IME.
package enum MarkdownWritingAssist {
    package struct Edit: Sendable, Equatable {
        package let range: NSRange
        package let replacement: String
        package let selectionInReplacement: NSRange

        package init(range: NSRange, replacement: String, selectionInReplacement: NSRange) {
            self.range = range
            self.replacement = replacement
            self.selectionInReplacement = selectionInReplacement
        }
    }

    private static let wrapPairs: [Character: (open: String, close: String)] = [
        "`": ("`", "`"),
        "*": ("*", "*"),
        "_": ("_", "_"),
        "~": ("~", "~"),
        "\"": ("\"", "\""),
        "(": ("(", ")"),
        "[": ("[", "]"),
        "「": ("「", "」"),
        "『": ("『", "』"),
        "（": ("（", "）"),
    ]

    /// Continues or terminates Markdown lists and simple blockquotes at line end.
    package static func planNewline(in source: String, at caret: String.Index) -> Edit? {
        // Validate this boundary directly. Walking source.indices to find the
        // caret would scan all preceding paragraphs on every non-EOF Return.
        guard caret <= source.endIndex, let caret = String.Index(caret, within: source) else { return nil }
        let bytes = source.utf8
        guard caret == bytes.endIndex || bytes[caret] == 0x0A || bytes[caret] == 0x0D else { return nil }
        let linePrefix = boundedLinePrefix(in: source, endingAt: caret)
        if let line = linePrefix {
            let prefix = source[line]
            var scanner = LineScanner(prefix.utf8)
            if let fence = scanner.parseFenceDelimiter(),
               !isInsideFencedCodeBlock(in: source, at: line.lowerBound, beforeTargetLine: true),
               (caret == source.endIndex || source.utf8.count <= ManuscriptOutline.byteLimit),
               !hasClosingFence(after: caret, in: source, char: fence.char, count: fence.count) {
                let newline = resolvedLineEnding(in: source, lineStart: line.lowerBound, caret: caret)
                let indent = String(prefix.prefix { $0 == " " })
                let lead = newline + indent
                let close = String(repeating: fence.char == 96 ? "`" : "~", count: fence.count)
                return Edit(range: NSRange(caret..<caret, in: source), replacement: lead + lead + close,
                            selectionInReplacement: NSRange(location: lead.utf16.count, length: 0))
            }
        }
        // Only an actual continuation or deletion needs the document's fence state.
        if let insertion = MarkdownListContinuation.insertion(in: source, at: caret) {
            guard !isInsideFencedCodeBlock(in: source, at: caret) else { return nil }
            let location = source.utf16.distance(from: source.startIndex, to: caret)
            return Edit(
                range: NSRange(location: location, length: 0),
                replacement: insertion,
                selectionInReplacement: NSRange(location: insertion.utf16.count, length: 0)
            )
        }

        guard let linePrefixRange = linePrefix else { return nil }
        let prefix = source[linePrefixRange]
        if isEmptyListPrefix(prefix) {
            guard !isInsideFencedCodeBlock(in: source, at: caret) else { return nil }
            return Edit(
                range: NSRange(linePrefixRange, in: source),
                replacement: "",
                selectionInReplacement: NSRange(location: 0, length: 0)
            )
        }

        if let quote = parseQuotePrefix(prefix) {
            guard !isInsideFencedCodeBlock(in: source, at: caret) else { return nil }
            if quote.hasBody {
                let newline = resolvedLineEnding(in: source, lineStart: linePrefixRange.lowerBound, caret: caret)
                let insertion = newline + quote.indent + "> "
                let location = source.utf16.distance(from: source.startIndex, to: caret)
                return Edit(
                    range: NSRange(location: location, length: 0),
                    replacement: insertion,
                    selectionInReplacement: NSRange(location: insertion.utf16.count, length: 0)
                )
            } else {
                return Edit(
                    range: NSRange(linePrefixRange, in: source),
                    replacement: "",
                    selectionInReplacement: NSRange(location: 0, length: 0)
                )
            }
        }

        return nil
    }

    /// Indents or outdents a valid Markdown list line by two spaces.
    package static func planTab(in source: String, at caret: String.Index, shift: Bool) -> Edit? {
        guard !isInsideFencedCodeBlock(in: source, at: caret) else { return nil }
        let direction: MarkdownListIndentation = shift ? .decrease : .increase
        guard let edit = direction.plan(in: source, at: caret) else { return nil }
        return Edit(range: edit.range, replacement: edit.replacement, selectionInReplacement: edit.selectionInReplacement)
    }

    /// Wraps a non-empty single-line selection when typing a matching delimiter.
    package static func planSelectionWrap(in source: String, range: NSRange, typed: String) -> Edit? {
        guard range.location != NSNotFound, range.length > 0,
              typed.count == 1, let key = typed.first,
              let pair = wrapPairs[key],
              let swiftRange = strictCharacterRange(range, in: source) else { return nil }
        guard !isInsideFencedCodeBlock(in: source, at: swiftRange.lowerBound) else { return nil }
        let selected = source[swiftRange]
        guard !selected.unicodeScalars.contains(where: { isLineBreak($0) }) else { return nil }
        let replacement = pair.open + selected + pair.close
        return Edit(
            range: range,
            replacement: replacement,
            selectionInReplacement: NSRange(location: pair.open.utf16.count, length: selected.utf16.count)
        )
    }

    private static func hasClosingFence(after caret: String.Index, in source: String, char: UInt8, count: Int) -> Bool {
        // Pair bare fences in the suffix independently. A complete later block already
        // owns its closing line. An unpaired compatible delimiter can close this opener.
        var pending: (char: UInt8, count: Int)?
        var start = caret
        while start < source.endIndex {
            if source[start].isNewline { start = source.index(after: start); continue }
            let end = source[start...].firstIndex(where: { $0.isNewline }) ?? source.endIndex
            var scanner = LineScanner(source[start..<end].utf8)
            start = end
            guard let fence = scanner.parseFenceDelimiter() else { continue }
            if let open = pending {
                if fence.char == open.char && fence.count >= open.count {
                    if !fence.isClosingCandidate && open.char == char && open.count >= count { return true }
                    if fence.isClosingCandidate { pending = nil }
                }
            } else {
                if fence.char == char && !fence.isClosingCandidate { return false }
                pending = (fence.char, fence.count)
            }
        }
        return pending.map { $0.char == char && $0.count >= count } ?? false
    }

    struct BlockState {
        struct Content {
            let offset: Int
            let startsContainer: Bool
            let indented: Bool
            let blank: Bool
            let headingLevel: Int
            let separatesParagraphs: Bool
        }

        private var containers: [BlockContainer] = []
        private var open: OpenFence?

        /// Measure indentation after consuming the quote and list markers.
        /// nil means a fenced code or raw HTML block, including its delimiters.
        mutating func consume(_ line: String, continuingParagraph: Bool) -> Content? {
            let bytes = line[...].utf8
            let previous = containers
            // At the nesting cap the previous line may have opened another
            // container that couldn't be recorded. Keep pending inline syntax
            // across its next marker. Blank lines and fences still end it.
            let atLimit = containers.count == containerLimit
            guard let (prefix, startsContainer) = advanceBlockState(
                for: bytes, containers: &containers, openFence: &open, isTargetLine: false,
                continuingParagraph: continuingParagraph
            ) else { return nil }
            // All characters consumed by the block scanner are ASCII.
            var scanner = prefix
            let offset = bytes.distance(from: bytes.startIndex, to: scanner.index)
            let indented = scanner.consumeIndent(upTo: 4) == 4
            let blank = scanner.isBlankRemainder
            let heading = indented ? 0 : scanner.headingLevel
            let separates = heading > 0 || (!indented && scanner.isRuleOrHeadingUnderline)
            // A lazy continuation may omit quote markers or list indentation
            // on just one line. Subsequent lines can resume the same markers.
            if continuingParagraph, !blank, !separates, !startsContainer, containers.count < previous.count {
                containers = previous
            }
            return Content(offset: offset, startsContainer: startsContainer && !atLimit,
                           indented: indented, blank: blank, headingLevel: offset == 0 ? heading : 0,
                           separatesParagraphs: separates)
        }
    }

    package static func linkPaste(url: String, in source: String, selection: NSRange) -> Edit? {
        guard !url.isEmpty, url.utf8.count <= 8192, !url.contains(where: { $0.isWhitespace }),
              !url.contains("<"), !url.contains(">"), !url.contains("\\"),
              let components = URLComponents(string: url), let scheme = components.scheme?.lowercased(),
              ["https", "http"].contains(scheme), components.host?.isEmpty == false,
              let range = strictCharacterRange(selection, in: source), !range.isEmpty else { return nil }
        let text = source[range]
        guard !text.contains(where: { $0.isNewline }), !isInsideFencedCodeBlock(in: source, at: range.lowerBound) else { return nil }
        if !text.contains(where: { $0.isWhitespace }), let selected = URLComponents(string: String(text)),
           ["http", "https"].contains(selected.scheme?.lowercased() ?? ""), selected.host?.isEmpty == false { return nil }
        let label = text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        let destination = url.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
        let replacement = "[" + label + "](" + destination + ")"
        return Edit(range: selection, replacement: replacement, selectionInReplacement: NSRange(location: 1, length: label.utf16.count))
    }

    private static func strictCharacterRange(_ range: NSRange, in source: String) -> Range<String.Index>? {
        let utf16 = source.utf16
        let count = utf16.count
        guard range.location >= 0, range.location <= count, range.length <= count - range.location else { return nil }
        let start = utf16.index(utf16.startIndex, offsetBy: range.location)
        let end = utf16.index(start, offsetBy: range.length)
        guard let lower = String.Index(start, within: source),
              let upper = String.Index(end, within: source) else { return nil }
        return lower..<upper
    }

    private static func boundedLinePrefix(in source: String, endingAt caret: String.Index) -> Range<String.Index>? {
        let scalars = source.unicodeScalars
        guard let caretScalar = caret.samePosition(in: scalars) else { return nil }
        var start = caretScalar
        var remaining = EditorSourceAdmission.maximumParagraphBytes
        while start != scalars.startIndex {
            let previous = scalars.index(before: start)
            let scalar = scalars[previous]
            if isLineBreak(scalar) { break }
            remaining -= scalar.utf8.count
            guard remaining >= 0 else { return nil }
            start = previous
        }
        guard let lower = String.Index(start, within: source) else { return nil }
        return lower..<caret
    }

    private static func isEmptyListPrefix(_ prefix: Substring) -> Bool {
        var bytes = prefix.utf8[...]
        var indent = 0
        while bytes.first == 0x20 {
            guard indent < 3 else { return false }
            indent += 1
            bytes = bytes.dropFirst()
        }
        if let first = bytes.first, first == 0x2D || first == 0x2B || first == 0x2A {
            bytes = bytes.dropFirst()
        } else {
            var digits = 0
            while let byte = bytes.first, (0x30...0x39).contains(byte) {
                guard digits < 9 else { return false }
                digits += 1
                bytes = bytes.dropFirst()
            }
            guard digits > 0, let delim = bytes.first, delim == 0x2E || delim == 0x29 else { return false }
            bytes = bytes.dropFirst()
        }
        guard bytes.first == 0x20 else { return false }
        bytes = bytes.dropFirst()
        if bytes.starts(with: "[ ]".utf8) || bytes.starts(with: "[x]".utf8) || bytes.starts(with: "[X]".utf8) {
            bytes = bytes.dropFirst(3)
            if bytes.first == 0x20 { bytes = bytes.dropFirst() }
            else if !bytes.isEmpty { return false }
        }
        return bytes.allSatisfy { $0 == 0x20 || $0 == 0x09 }
    }

    private static func parseQuotePrefix(_ prefix: Substring) -> (indent: String, hasBody: Bool)? {
        var bytes = prefix.utf8[...]
        var indentCount = 0
        while bytes.first == 0x20 {
            guard indentCount < 3 else { return nil }
            indentCount += 1
            bytes = bytes.dropFirst()
        }
        guard bytes.first == 0x3E else { return nil } // '>'
        bytes = bytes.dropFirst()
        if bytes.first == 0x20 { bytes = bytes.dropFirst() }
        // Do not intercept nested blockquotes (`> > ...`) with custom handling.
        if bytes.first == 0x3E { return nil }
        let indent = String(repeating: " ", count: indentCount)
        let hasBody = bytes.contains { $0 != 0x20 && $0 != 0x09 }
        return (indent, hasBody)
    }

    private static func resolvedLineEnding(in source: String, lineStart: String.Index, caret: String.Index) -> String {
        let bytes = source.utf8
        if caret != bytes.endIndex {
            switch bytes[caret] {
            case 0x0A: return "\n"
            case 0x0D:
                let next = bytes.index(after: caret)
                return next != bytes.endIndex && bytes[next] == 0x0A ? "\r\n" : "\r"
            default: break
            }
        }
        if lineStart != bytes.startIndex {
            let prev = bytes.index(before: lineStart)
            if bytes[prev] == 0x0D { return "\r" }
            if bytes[prev] == 0x0A {
                if prev != bytes.startIndex, bytes[bytes.index(before: prev)] == 0x0D { return "\r\n" }
                return "\n"
            }
        }
        return "\n"
    }

    private static let containerLimit = 32

    private enum BlockContainer {
        case quote
        case list(minIndent: Int)
    }

    private enum OpenFence {
        case code(char: UInt8, count: Int)
        case html(end: String)
    }

    private struct LineScanner {
        let line: Substring.UTF8View
        var index: Substring.UTF8View.Index
        var physicalColumn: Int = 0
        var pendingSpaces: Int = 0

        init(_ line: Substring.UTF8View) {
            self.line = line
            self.index = line.startIndex
        }

        var isAtEnd: Bool {
            pendingSpaces == 0 && index == line.endIndex
        }

        var headingLevel: Int {
            var cursor = index, count = 0
            while cursor < line.endIndex, line[cursor] == 35 {
                count += 1
                if count > 6 { return 0 }
                cursor = line.index(after: cursor)
            }
            return cursor == line.endIndex || line[cursor] == 32 || line[cursor] == 9 ? count : 0
        }

        var isRuleOrHeadingUnderline: Bool {
            guard index < line.endIndex else { return false }
            let marker = line[index]
            if marker == 42 || marker == 45 || marker == 95,
               isThematicBreak(startingAt: index, marker: marker) { return true }
            guard marker == 45 || marker == 61 else { return false }
            return line[index...].drop(while: { $0 == marker }).allSatisfy { $0 == 32 || $0 == 9 }
        }

        var isBlankRemainder: Bool {
            var scan = index
            while scan < line.endIndex {
                let b = line[scan]
                if b != 0x20 && b != 0x09 { return false }
                scan = line.index(after: scan)
            }
            return true
        }

        mutating func consumeIndent(upTo maxColumns: Int) -> Int {
            var consumed = 0
            while consumed < maxColumns {
                if pendingSpaces > 0 {
                    let take = min(pendingSpaces, maxColumns - consumed)
                    pendingSpaces -= take
                    physicalColumn += take
                    consumed += take
                    continue
                }
                guard index < line.endIndex else { break }
                let b = line[index]
                if b == 0x20 {
                    index = line.index(after: index)
                    physicalColumn += 1
                    consumed += 1
                } else if b == 0x09 {
                    let tabWidth = 4 - (physicalColumn % 4)
                    index = line.index(after: index)
                    let take = min(tabWidth, maxColumns - consumed)
                    physicalColumn += take
                    consumed += take
                    pendingSpaces = tabWidth - take
                } else {
                    break
                }
            }
            return consumed
        }

        mutating func consumeQuoteMarkerIfPresent() -> Bool {
            let saved = self
            let spaces = consumeIndent(upTo: 4)
            guard spaces <= 3, pendingSpaces == 0, index < line.endIndex, line[index] == 0x3E else {
                self = saved
                return false
            }
            index = line.index(after: index)
            physicalColumn += 1
            // CommonMark: optional single space (or 1 column of a tab) after '>'.
            _ = consumeIndent(upTo: 1)
            return true
        }

        // Explicitly terminated HTML blocks end the paragraph even when
        // they close on the same line. Inline markup never enters this state.
        var htmlBlockEnd: String? {
            var scan = self
            guard scan.consumeIndent(upTo: 4) < 4, scan.index < line.endIndex, line[scan.index] == 60 else { return nil }
            let start = String(decoding: line[scan.index...].prefix(12), as: UTF8.self)
            if start.hasPrefix("<!--") { return "-->" }
            if start.hasPrefix("<?") { return "?>" }
            if start.hasPrefix("<![CDATA[") { return "]]>" }
            if start.hasPrefix("<!"), let c = start.dropFirst(2).first, c.isASCII && c.isLetter { return ">" }
            let name = start.dropFirst().prefix { $0.isASCII && $0.isLetter }.lowercased()
            guard ["pre", "script", "style", "textarea"].contains(name) else { return nil }
            if let next = start.dropFirst(name.count + 1).first, !" \t>".contains(next) { return nil }
            return "</" + name + ">"
        }

        func containsHTMLTerminator(_ end: String) -> Bool {
            String(decoding: line[index...], as: UTF8.self).range(of: end, options: .caseInsensitive) != nil
        }

        /// Consumes a CommonMark list item marker and returns the relative minimum
        /// content indent required for continuation lines of that item.
        mutating func consumeListMarkerIfPresent(interruptingParagraph: Bool) -> Int? {
            let saved = self
            let leadingSpaces = consumeIndent(upTo: 4)
            guard leadingSpaces <= 3, pendingSpaces == 0, index < line.endIndex else {
                self = saved
                return nil
            }
            let first = line[index]
            if (first == 0x2D || first == 0x2A), isThematicBreak(startingAt: index, marker: first) {
                self = saved
                return nil
            }
            var markerWidth = 0
            if first == 0x2D || first == 0x2A || first == 0x2B { // '-', '*', '+'
                index = line.index(after: index)
                physicalColumn += 1
                markerWidth = 1
            } else if (0x30...0x39).contains(first) {
                var digits = 0
                var number = 0
                while index < line.endIndex, (0x30...0x39).contains(line[index]), digits < 9 {
                    number = number * 10 + Int(line[index] - 48)
                    index = line.index(after: index)
                    physicalColumn += 1
                    digits += 1
                }
                guard digits > 0, index < line.endIndex, !interruptingParagraph || number == 1 else {
                    self = saved
                    return nil
                }
                let delim = line[index]
                guard delim == 0x2E || delim == 0x29 else { // '.' or ')'
                    self = saved
                    return nil
                }
                index = line.index(after: index)
                physicalColumn += 1
                markerWidth = digits + 1
            } else {
                self = saved
                return nil
            }

            // A list marker must be followed by whitespace/tab or end of line.
            if interruptingParagraph && isBlankRemainder {
                self = saved
                return nil
            }
            if index == line.endIndex {
                return leadingSpaces + markerWidth + 1
            }
            let afterMarker = line[index]
            guard afterMarker == 0x20 || afterMarker == 0x09 else {
                self = saved
                return nil
            }

            let afterMarkerState = self
            if isBlankRemainder {
                // Empty list item: CommonMark sets content indent to marker + 1 space.
                _ = consumeIndent(upTo: 1)
                return leadingSpaces + markerWidth + 1
            }
            let spacesAfterMarker = consumeIndent(upTo: 5)
            if spacesAfterMarker >= 5 {
                // Indented code starts inside the list item: only 1 column belongs to the marker.
                self = afterMarkerState
                _ = consumeIndent(upTo: 1)
                return leadingSpaces + markerWidth + 1
            }
            return leadingSpaces + markerWidth + spacesAfterMarker
        }

        mutating func parseFenceDelimiter() -> (char: UInt8, count: Int, isClosingCandidate: Bool)? {
            let saved = self
            let leadingSpaces = consumeIndent(upTo: 4)
            guard leadingSpaces <= 3, pendingSpaces == 0, index < line.endIndex else {
                self = saved
                return nil
            }
            let ch = line[index]
            guard ch == 0x60 || ch == 0x7E else { // '`' or '~'
                self = saved
                return nil
            }
            var count = 0
            while index < line.endIndex, line[index] == ch {
                count += 1
                index = line.index(after: index)
            }
            guard count >= 3 else {
                self = saved
                return nil
            }
            var hasNonSpace = false
            var hasBacktick = false
            var scan = index
            while scan < line.endIndex {
                let c = line[scan]
                if c == 0x60 { hasBacktick = true }
                if c != 0x20 && c != 0x09 { hasNonSpace = true }
                scan = line.index(after: scan)
            }
            if ch == 0x60 && hasBacktick {
                self = saved
                return nil
            }
            return (ch, count, !hasNonSpace)
        }

        private func isThematicBreak(startingAt start: Substring.UTF8View.Index, marker: UInt8) -> Bool {
            var count = 0
            var scan = start
            while scan < line.endIndex {
                let c = line[scan]
                if c == marker {
                    count += 1
                } else if c != 0x20 && c != 0x09 {
                    return false
                }
                scan = line.index(after: scan)
            }
            return count >= 3
        }
    }

    static func isInsideFencedCodeBlock(in source: String, at index: String.Index, beforeTargetLine: Bool = false) -> Bool {
        let bytes = source.utf8
        let limit = min(index, bytes.endIndex)
        var cursor = bytes.startIndex
        var containers: [BlockContainer] = []
        var openFence: OpenFence?

        while cursor <= limit {
            let lineStart = cursor
            var lineEnd = cursor
            while lineEnd < bytes.endIndex, bytes[lineEnd] != 0x0A, bytes[lineEnd] != 0x0D {
                lineEnd = bytes.index(after: lineEnd)
            }
            let isTargetLine = limit <= lineEnd
            if isTargetLine && beforeTargetLine { return openFence != nil }
            let line = bytes[lineStart..<lineEnd]
            let content = advanceBlockState(for: line, containers: &containers, openFence: &openFence, isTargetLine: isTargetLine)
            if isTargetLine { return content == nil }
            if bytes[lineEnd] == 0x0D {
                let next = bytes.index(after: lineEnd)
                if next < bytes.endIndex, bytes[next] == 0x0A {
                    cursor = bytes.index(after: next)
                } else {
                    cursor = next
                }
            } else {
                cursor = bytes.index(after: lineEnd)
            }
        }
        return openFence != nil
    }

    private static func advanceBlockState(
        for line: Substring.UTF8View,
        containers: inout [BlockContainer],
        openFence: inout OpenFence?,
        isTargetLine: Bool,
        continuingParagraph: Bool? = nil
    ) -> (LineScanner, Bool)? {
        var scanner = LineScanner(line)
        var matchedCount = 0

        containerLoop: for container in containers {
            switch container {
            case .quote:
                guard scanner.consumeQuoteMarkerIfPresent() else { break containerLoop }
                matchedCount += 1
            case .list(let minIndent):
                if scanner.isBlankRemainder {
                    matchedCount += 1
                } else {
                    let saved = scanner
                    guard scanner.consumeIndent(upTo: minIndent) == minIndent else {
                        scanner = saved
                        break containerLoop
                    }
                    matchedCount += 1
                }
            }
        }

        var interrupts = continuingParagraph == true
        if matchedCount < containers.count {
            // An existing list can advance to item 2. A new ordered list
            // can interrupt paragraph text only when it starts at 1.
            if case .list = containers[matchedCount] { interrupts = false }
            containers.removeLast(containers.count - matchedCount)
            openFence = nil
        }

        if let fence = openFence {
            if isTargetLine {
                return nil
            }
            switch fence {
            case .html(let end):
                if scanner.containsHTMLTerminator(end) { openFence = nil }
            case .code(let char, let count):
                if let delimiter = scanner.parseFenceDelimiter(), delimiter.char == char,
                   delimiter.count >= count, delimiter.isClosingCandidate { openFence = nil }
            }
            return nil
        }

        // Open any new nested containers (blockquotes / list items) and/or a fenced code block.
        while containers.count < containerLimit {
            if scanner.consumeQuoteMarkerIfPresent() {
                containers.append(.quote)
                continue
            }
            let interrupting = interrupts && containers.count == matchedCount
            if let listIndent = scanner.consumeListMarkerIfPresent(interruptingParagraph: interrupting) {
                containers.append(.list(minIndent: listIndent))
                continue
            }
            if let delimiter = scanner.parseFenceDelimiter() {
                openFence = .code(char: delimiter.char, count: delimiter.count)
                return nil
            }
            if continuingParagraph != nil, let end = scanner.htmlBlockEnd {
                if !scanner.containsHTMLTerminator(end) { openFence = .html(end: end) }
                return nil
            }
            break
        }
        return (scanner, containers.count > matchedCount)
    }

    private static func isLineBreak(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0A, 0x0D, 0x0085, 0x2028, 0x2029: true
        default: false
        }
    }
}

extension MarkdownWritingAssist.Edit {
    static func formatted(range: NSRange, replacement: String, originalSelection: NSRange) -> Self {
        let text = replacement as NSString
        let selection: NSRange
        if originalSelection.length == 0 {
            var position = min(max(0, originalSelection.location - range.location), text.length)
            if position < text.length { position = text.rangeOfComposedCharacterSequence(at: position).location }
            selection = NSRange(location: position, length: 0)
        } else {
            selection = NSRange(location: 0, length: text.length)
        }
        return .init(range: range, replacement: replacement, selectionInReplacement: selection)
    }
}
