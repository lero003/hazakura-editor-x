import Foundation

/// A bounded line index for explicit source commands. Offsets refer to the exact captured draft.
package struct ManuscriptOutline {
    package struct Row {
        package let line: ManuscriptLine
        package let body: String
        package let ending: String
        package fileprivate(set) var protected: Bool
        // Underlined headings delimit sections but don't have a # prefix to rewrite.
        fileprivate var underlineLevel = 0
        package var sectionLevel: Int { max(level, underlineLevel) }
        package let level: Int
        let contentOffset: Int
        let startsParagraph: Bool

        // An ASCII marker or space can share a grapheme with a following
        // combining mark. Keep the scanner's UTF-16 offsets exact.
        var content: String {
            contentOffset == 0 ? body : (body as NSString).substring(from: contentOffset)
        }
    }

    package let rows: [Row]
    private let source: String
    package static let byteLimit = 2 * 1024 * 1024

    package init?(_ source: String) {
        guard source.utf8.count <= Self.byteLimit else { return nil }
        let text = source as NSString
        var blocks = MarkdownWritingAssist.BlockState()
        var rows: [Row] = []
        let metadataEnd: Int = {
            guard source.hasPrefix("---") else { return 0 }
            let first = ManuscriptLine(text, at: 0)
            guard first.contentEnd == 3 else { return 0 }
            var offset = first.end
            while offset < text.length {
                if Task.isCancelled { return 0 }
                let line = ManuscriptLine(text, at: offset)
                if line.contentEnd - offset == 3 {
                    let marker = text.substring(with: NSRange(location: offset, length: 3))
                    if marker == "---" || marker == "..." { return line.end }
                }
                offset = line.end
            }
            return 0
        }()
        var paragraphOpen = false
        var paragraphStart = 0
        var lastCodeLine: Int?
        var start = 0
        repeat {
            guard !Task.isCancelled, rows.count < EditorSourceAdmission.maximumLineCount else { return nil }
            let line = ManuscriptLine(text, at: start)
            let body = text.substring(with: NSRange(location: start, length: line.contentEnd - start))
            let content = start < metadataEnd ? nil : blocks.consume(body, continuingParagraph: paragraphOpen)
            let blank = content?.blank ?? true
            let boundary = content?.separatesParagraphs == true
            let starts = !paragraphOpen || content?.startsContainer == true || blank || boundary
            // An indented code block cannot interrupt a paragraph. A list
            // item's own indentation has already been consumed above.
            let code = starts && !blank && content?.indented == true
            let protected = content == nil || code
            if code {
                if let lastCodeLine {
                    // Only interior blank lines belong to the indented block.
                    for i in (lastCodeLine + 1)..<rows.count { rows[i].protected = true }
                }
                lastCodeLine = rows.count
            } else if !blank || content == nil {
                lastCodeLine = nil
            }
            if paragraphOpen, boundary, content?.offset == 0, content?.startsContainer == false {
                let marker = body.utf8.drop(while: { $0 == 32 })
                if let first = marker.first, first == 45 || first == 61,
                   marker.drop(while: { $0 == first }).allSatisfy({ $0 == 32 || $0 == 9 }) {
                    rows[paragraphStart].underlineLevel = first == 61 ? 1 : 2
                }
            }
            if starts { paragraphStart = rows.count }
            paragraphOpen = !protected && !blank && !boundary
            rows.append(Row(line: line, body: body, ending: line.ending(in: text), protected: protected,
                            level: content?.headingLevel ?? 0, contentOffset: content?.offset ?? 0, startsParagraph: starts))
            start = line.end
        } while start < text.length
        self.rows = rows
        self.source = source
    }

    package func section(at location: Int) -> Range<Int>? {
        guard let start = rows.lastIndex(where: { $0.line.start <= location && $0.sectionLevel > 0 }) else { return nil }
        let end = rows[(start + 1)...].firstIndex { $0.sectionLevel > 0 && $0.sectionLevel <= rows[start].sectionLevel } ?? rows.count
        return start..<end
    }

    // Both the outline buttons and the editor commands use these exact
    // boundaries. Walking backwards keeps the next peer and its end available.
    package var sectionSwaps: [(first: Int, second: Int, end: Int)] {
        var stack: [(row: Int, end: Int)] = []
        var result: [(Int, Int, Int)] = []
        for i in rows.indices.reversed() where rows[i].sectionLevel > 0 {
            let level = rows[i].sectionLevel
            while let next = stack.last, rows[next.row].sectionLevel > level { stack.removeLast() }
            let next = stack.last
            if let next, rows[next.row].sectionLevel == level { stack.removeLast() }
            stack.append((i, next?.row ?? rows.count))
            guard rows[i].level > 0, let next, rows[next.row].level == level else { continue }
            // A plain paragraph moved immediately before a Setext heading
            // would become part of its title. Refuse that ambiguous join.
            if next.end < rows.count, rows[next.end].underlineLevel > 0 {
                let last = rows[next.row - 1]
                guard last.level > 0 || last.body.utf8.allSatisfy({ $0 == 32 || $0 == 9 }) else { continue }
            }
            result.append((i, next.row, next.end))
        }
        return result
    }

    package func moveSection(up: Bool, selection: NSRange) -> MarkdownWritingAssist.Edit? {
        guard let current = section(at: selection.location), selection.upperBound <= rows[current.upperBound - 1].line.end,
              let swap = sectionSwaps.first(where: { (up ? $0.second : $0.first) == current.lowerBound }) else { return nil }
        let first = swap.first..<swap.second
        let second = swap.second..<swap.end
        let neighbor = up ? first : second
        func content(_ group: Range<Int>) -> String {
            rows[group].dropLast().map { $0.body + $0.ending }.joined() + rows[group.upperBound - 1].body
        }
        let prefix = content(second) + rows[first.upperBound - 1].ending
        let replacement = prefix + content(first) + rows[second.upperBound - 1].ending
        let start = rows[first.lowerBound].line.start
        let offset = (up ? 0 : prefix.utf16.count) + selection.location - rows[current.lowerBound].line.start
        // Separators stay at their positions. A selection through the final break
        // now owns the destination's terminator (possibly CRLF or no break at EOF).
        let last = rows[current.upperBound - 1].line
        let destinationEnding = rows[neighbor.upperBound - 1].ending
        let length = selection.upperBound > last.contentEnd
            ? last.contentEnd - selection.location + destinationEnding.utf16.count : selection.length
        return .init(range: NSRange(location: start, length: rows[second.upperBound - 1].line.end - start),
                     replacement: replacement, selectionInReplacement: NSRange(location: offset, length: length))
    }

    private func selectedRows(_ selection: NSRange) -> Range<Int>? {
        if selection.length == 0 { return rows.indices }
        guard let first = rows.firstIndex(where: { $0.line.end > selection.location }),
              let last = rows.lastIndex(where: { $0.line.start < selection.upperBound }), first <= last else { return nil }
        return first..<(last + 1)
    }

    package func tidy(selection: NSRange) -> MarkdownWritingAssist.Edit? {
        guard Range(selection, in: source) != nil, let chosen = selectedRows(selection) else { return nil }
        let first = rows[chosen.lowerBound], last = rows[chosen.upperBound - 1]
        let range = NSRange(location: first.line.start, length: last.line.end - first.line.start)
        var previousLevel = rows[..<chosen.lowerBound].last(where: { $0.level > 0 })?.level ?? 0
        var previousBlank = chosen.lowerBound > 0 && rows[chosen.lowerBound - 1].body.allSatisfy { $0.isWhitespace }
        let references = ManuscriptLinks(rows: rows, source: source)
        var output = ""
        for i in chosen {
            let row = rows[i]
            let ending = row.ending
            if row.protected || references.lines.contains(i) {
                output += row.body + ending
                previousBlank = false
                continue
            }
            // U+3000 is content in a code span, link title or HTML attribute.
            let blank = !references.startsInProtectedSpan(i) && row.body.allSatisfy { $0 == " " || $0 == "\t" || $0 == "　" }
            if !blank {
                var body = references.transformProse(row, at: i, tidy: true) {
                    $0.replacingOccurrences(of: "[ 　]{2,}", with: " ", options: .regularExpression)
                }
                if row.level > 0 {
                    let level = min(row.level, previousLevel + 1)
                    let indent = body.prefix { $0 == " " }
                    body = indent + String(repeating: "#", count: level) + body.dropFirst(indent.count + row.level)
                    previousLevel = level
                }
                output += body + ending
            } else if !previousBlank {
                output += ending
            }
            previousBlank = blank
        }
        return .formatted(range: range, replacement: output, originalSelection: selection)
    }
}

extension ManuscriptOutline {
    package enum Format { case ruby, indent, promote, demote }

    // Look beyond the selection: a user can convert just one row of a table
    // whose header and delimiter are outside it. Outer pipes are optional.
    private var tableLines: IndexSet {
        var lines = IndexSet()
        var inTable = false
        for i in rows.indices {
            let row = rows[i]
            guard !row.protected, row.level == 0, !row.body.allSatisfy(\.isWhitespace) else {
                inTable = false
                continue
            }
            // Short rows can omit their trailing cells, including every pipe.
            // Keep the context until a blank line or a new block.
            guard row.body.utf8.contains(124) else { continue }
            if !inTable, i > 0, !rows[i - 1].protected, rows[i - 1].level == 0, rows[i - 1].body.utf8.contains(124),
               row.body.utf8.contains(45),
               row.body.utf8.allSatisfy({ [9, 32, 45, 58, 62, 124].contains($0) }) {
                lines.insert(i - 1)
                inTable = true
            }
            if inTable { lines.insert(i) }
        }
        return lines
    }

    /// Applies to complete physical lines intersecting the selection, or the draft at a caret.
    package func format(_ kind: Format, selection: NSRange) -> MarkdownWritingAssist.Edit? {
        guard let indices = selectedRows(selection) else { return nil }
        let chosen = rows[indices]
        guard let first = chosen.first, let last = chosen.last else { return nil }
        var result = ""
        let tables = kind == .ruby ? tableLines : IndexSet()
        let references = ManuscriptLinks(rows: rows, source: source)
        for index in indices {
            let row = rows[index]
            var body = row.body
            if !row.protected && !body.isEmpty && !references.lines.contains(index)
                && (kind == .ruby || !references.startsInProtectedSpan(index)) {
                switch kind {
                case .ruby:
                    let marker = tables.contains(index) ? #"(?<!\\)｜"# : #"(?<!\\)[｜|]"#
                    body = references.transformProse(row, at: index) {
                        $0.replacingOccurrences(of: marker + #"([^｜|《》<>\s&]+)《([^|《》<>\s&]+)》"#,
                            with: "<ruby>$1<rt>$2</rt></ruby>", options: .regularExpression)
                    }
                case .indent:
                    let marker = body.range(of: #"^(?:[0-9]{1,9}[.)](?:[ \t]|$)|_(?:[ \t]*_){2,}[ \t]*$)"#, options: .regularExpression)
                    if let c = body.first, !c.isWhitespace, !"#>-*+|[`~<!「『".contains(c), marker == nil {
                        body = "　" + body
                    }
                case .promote, .demote:
                    if (kind == .promote && row.level > 1) || (kind == .demote && (1...5).contains(row.level)),
                       let hash = body.firstIndex(of: "#") {
                        if kind == .promote { body.remove(at: hash) } else { body.insert("#", at: hash) }
                    }
                }
            }
            result += body + row.ending
        }
        let range = NSRange(location: first.line.start, length: last.line.end - first.line.start)
        return .formatted(range: range, replacement: result, originalSelection: selection)
    }
}
