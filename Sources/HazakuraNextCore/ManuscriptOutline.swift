import Foundation

/// A bounded line index for explicit source commands. Offsets refer to the exact captured draft.
package struct ManuscriptOutline {
    package struct Row {
        package let line: ManuscriptLine
        package let body: String
        package let ending: String
        package let protected: Bool
        package let level: Int
    }

    package let rows: [Row]
    private let source: String
    package static let byteLimit = 2 * 1024 * 1024

    package init?(_ source: String) {
        guard source.utf8.count <= Self.byteLimit else { return nil }
        let text = source as NSString
        var fences = MarkdownWritingAssist.FenceState()
        var rows: [Row] = []
        let metadataEnd: Int = {
            guard source.hasPrefix("---") else { return 0 }
            let first = ManuscriptLine(text, at: 0)
            guard first.contentEnd == 3 else { return 0 }
            var offset = first.end
            while offset < text.length {
                let line = ManuscriptLine(text, at: offset)
                if line.contentEnd - offset == 3 {
                    let marker = text.substring(with: NSRange(location: offset, length: 3))
                    if marker == "---" || marker == "..." { return line.end }
                }
                offset = line.end
            }
            return 0
        }()
        var start = 0
        repeat {
            guard rows.count < EditorSourceAdmission.maximumLineCount else { return nil }
            let line = ManuscriptLine(text, at: start)
            let body = text.substring(with: NSRange(location: start, length: line.contentEnd - start))
            let protected = start < metadataEnd || fences.consume(body) || body.hasPrefix("    ") || body.hasPrefix("\t")
            let trimmed = body.drop(while: { $0 == " " })
            let hashes = trimmed.prefix(while: { $0 == "#" }).count
            let rest = trimmed.dropFirst(hashes)
            let level = !protected && (1...6).contains(hashes) && (rest.isEmpty || rest.first == " " || rest.first == "\t") ? hashes : 0
            rows.append(Row(line: line, body: body, ending: line.ending(in: text), protected: protected, level: level))
            start = line.end
        } while start < text.length
        self.rows = rows
        self.source = source
    }

    package func section(at location: Int) -> Range<Int>? {
        guard let start = rows.lastIndex(where: { $0.line.start <= location && $0.level > 0 }) else { return nil }
        let end = rows[(start + 1)...].firstIndex { $0.level > 0 && $0.level <= rows[start].level } ?? rows.count
        return start..<end
    }

    package func moveSection(up: Bool, selection: NSRange) -> MarkdownWritingAssist.Edit? {
        guard let current = section(at: selection.location), selection.upperBound <= rows[current.upperBound - 1].line.end else { return nil }
        let level = rows[current.lowerBound].level
        let neighbor: Range<Int>
        if up {
            guard let prev = rows[..<current.lowerBound].lastIndex(where: { $0.level > 0 && $0.level <= level }),
                  rows[prev].level == level else { return nil }
            neighbor = prev..<current.lowerBound
        } else {
            guard current.upperBound < rows.count, rows[current.upperBound].level == level,
                  let next = section(at: rows[current.upperBound].line.start) else { return nil }
            neighbor = next
        }
        let first = up ? neighbor : current
        let second = up ? current : neighbor
        func content(_ group: Range<Int>) -> String {
            rows[group].dropLast().map { $0.body + $0.ending }.joined() + rows[group.upperBound - 1].body
        }
        let prefix = content(second) + rows[first.upperBound - 1].ending
        let replacement = prefix + content(first) + rows[second.upperBound - 1].ending
        let start = rows[first.lowerBound].line.start
        let offset = min(replacement.utf16.count, (up ? 0 : prefix.utf16.count) + selection.location - rows[current.lowerBound].line.start)
        return .init(range: NSRange(location: start, length: rows[second.upperBound - 1].line.end - start),
                     replacement: replacement, selectionInReplacement: NSRange(location: offset, length: min(selection.length, replacement.utf16.count - offset)))
    }

    package func tidy(selection: NSRange) -> MarkdownWritingAssist.Edit? {
        let text = source as NSString
        let range = selection.length == 0 ? NSRange(location: 0, length: text.length) : selection
        guard Range(range, in: source) != nil else { return nil }
        var previousLevel = 0
        var previousBlank = false
        var output = ""
        for row in rows {
            let overlap = NSIntersectionRange(range, NSRange(location: row.line.start, length: row.line.end - row.line.start))
            guard overlap.length > 0 else { continue }
            if overlap.location > row.line.start || overlap.upperBound < row.line.contentEnd {
                output += text.substring(with: overlap)
                previousBlank = false
                continue
            }
            let ending = overlap.upperBound == row.line.end ? row.ending : ""

            if row.protected || row.body.contains("`") {
                output += row.body + ending
                previousBlank = false
                continue
            }
            let blank = row.body.allSatisfy { $0 == " " || $0 == "\t" || $0 == "　" }
            if !blank {
                var body = row.body
                if row.level > 0 {
                    let level = min(row.level, previousLevel + 1)
                    let indent = body.prefix { $0 == " " }
                    body = indent + String(repeating: "#", count: level) + body.dropFirst(indent.count + row.level)
                    previousLevel = level
                }
                // Preserve Markdown hard breaks, indentation, and Japanese paragraph indents.
                let indent = body.prefix { $0.isWhitespace }
                let rest = body.dropFirst(indent.count)
                let trailing = rest.reversed().prefix { $0 == " " }.count
                body = indent + rest.dropLast(trailing).replacingOccurrences(of: "[ 　]{2,}", with: " ", options: .regularExpression)
                output += body + (trailing >= 2 ? "  " : "") + ending
            } else if !previousBlank {
                output += ending
            }
            previousBlank = blank
        }
        return .init(range: range, replacement: output, selectionInReplacement: NSRange(location: 0, length: output.utf16.count))
    }
}

extension ManuscriptOutline {
    package enum Format { case ruby, indent, promote, demote }

    /// Applies to complete physical lines intersecting the selection, or the draft at a caret.
    package func format(_ kind: Format, selection: NSRange) -> MarkdownWritingAssist.Edit? {
        let chosen = rows.filter {
            selection.length == 0 || ($0.line.end > selection.location && $0.line.start < selection.upperBound)
        }
        guard let first = chosen.first, let last = chosen.last else { return nil }
        var result = ""
        for row in chosen {
            var body = row.body
            if !row.protected && !body.isEmpty {
                switch kind {
                case .ruby:
                    if !body.contains("`") {
                        body = body.replacingOccurrences(of: #"[｜|]([^｜|《》<>\s&]+)《([^《》<>\s&]+)》"#,
                            with: "<ruby>$1<rt>$2</rt></ruby>", options: .regularExpression)
                    }
                case .indent:
                    if let c = body.first, !c.isWhitespace, !("#>-*+|[`~<!".contains(c) || c.isNumber || c == "「" || c == "『") {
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
        return .init(range: range, replacement: result, selectionInReplacement: NSRange(location: 0, length: result.utf16.count))
    }
}
