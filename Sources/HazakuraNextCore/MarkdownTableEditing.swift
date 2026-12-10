import Foundation

package struct MarkdownTableEditing {
    package enum TabAction {
        case select(NSRange)
        case insert(MarkdownWritingAssist.Edit)
    }

    private struct Row {
        let line: ManuscriptLine
        let cells: [NSRange]
        let values: [String]
        let selections: [NSRange]
        let indent: String
        let trailing: String
        let ending: String
    }

    private let rows: [Row]
    private let current: Int
    private let column: Int
    private let newline: String

    package init?(source: String, selection: NSRange) {
        let text = source as NSString
        guard selection.location >= 0, selection.upperBound <= text.length else { return nil }
        func parse(_ line: ManuscriptLine) -> Row? {
            let length = line.contentEnd - line.start
            guard length >= 3, length < 16384 else { return nil }
            var left = line.start, right = line.contentEnd
            func padding(_ i: Int) -> Bool { text.character(at: i) == 32 || text.character(at: i) == 9 }
            while left < right && padding(left) { left += 1 }
            while right > left && padding(right - 1) { right -= 1 }
            guard right - left >= 3, text.character(at: left) == 124, text.character(at: right - 1) == 124 else { return nil }
            let body = text.substring(with: NSRange(location: left, length: right - left))
            let spans = ManuscriptInlineCode(body).ranges
            var span = 0
            var cells: [NSRange] = []
            var start = left + 1
            var escaped = false
            for i in start..<right {
                let c = text.character(at: i)
                while span < spans.count && spans[span].upperBound <= i - left { span += 1 }
                if escaped { escaped = false; continue }
                if c == 92 { escaped = true; continue }
                if span < spans.count && NSLocationInRange(i - left, spans[span]) { continue }
                if c == 124 {
                    guard cells.count < 64 else { return nil }
                    cells.append(NSRange(location: start, length: i - start))
                    start = i + 1
                }
            }
            guard start == right, !cells.isEmpty else { return nil }
            let selections = cells.map { cell in
                var lo = cell.location, hi = cell.upperBound
                while lo < hi && padding(lo) { lo += 1 }
                while hi > lo && padding(hi - 1) { hi -= 1 }
                if lo == cell.upperBound { lo = cell.location + cell.length / 2; hi = lo }
                return NSRange(location: lo, length: hi - lo)
            }
            return Row(line: line, cells: cells, values: selections.map(text.substring(with:)), selections: selections,
                       indent: text.substring(with: NSRange(location: line.start, length: left - line.start)),
                       trailing: text.substring(with: NSRange(location: right, length: line.contentEnd - right)), ending: line.ending(in: text))
        }
        let line = ManuscriptLine(text, at: selection.location)
        guard let active = parse(line), selection.upperBound <= line.contentEnd,
              let boundary = Range(NSRange(location: line.start, length: 0), in: source)?.lowerBound,
              !MarkdownWritingAssist.isInsideFencedCodeBlock(in: source, at: boundary) else { return nil }
        var before: [Row] = []
        var start = line.start
        while start > 0, let row = parse(ManuscriptLine(text, at: start - 1)) {
            guard before.count < 256 else { return nil }
            before.append(row)
            start = row.line.start
        }
        var rows = Array(before.reversed()) + [active]
        var end = line.end
        while end < text.length, let row = parse(ManuscriptLine(text, at: end)) {
            guard rows.count < 256 else { return nil }
            rows.append(row)
            end = row.line.end
        }
        guard rows.count >= 2, rows.allSatisfy({ $0.cells.count == active.cells.count }),
              rows[1].values.allSatisfy({ $0.range(of: #"^:?-{3,}:?$"#, options: .regularExpression) != nil }) else { return nil }
        self.rows = rows
        current = before.count
        column = active.cells.firstIndex { selection.location <= $0.upperBound } ?? active.cells.count - 1
        newline = line.preferredEnding(in: text)
    }

    package func tab(backward: Bool) -> TabAction? {
        let cols = rows[current].cells.count
        let index = current * cols + column + (backward ? -1 : 1)
        guard index >= 0 else { return nil }
        var row = index / cols
        var col = index % cols
        if row == 1 { row = backward ? 0 : 2; col = backward ? cols - 1 : 0 }
        if row < rows.count { return .select(rows[row].selections[col]) }
        guard let last = rows.last else { return nil }
        let blank = last.indent + "|" + String(repeating: "   |", count: cols)
        return .insert(.init(range: NSRange(location: last.line.contentEnd, length: 0), replacement: newline + blank,
                             selectionInReplacement: NSRange(location: newline.utf16.count + last.indent.utf16.count + 2, length: 0)))
    }

    private static let wideCharacter = try! NSRegularExpression(pattern: #"[\p{ea=W}\p{ea=F}\p{Emoji_Presentation}]"#)

    private static func columnWidth(_ value: String) -> Int {
        value.reduce(0) { width, character in
            if character.isASCII { return width + 1 }
            let grapheme = String(character)
            let range = NSRange(grapheme.startIndex..., in: grapheme)
            return width + (wideCharacter.firstMatch(in: grapheme, range: range) == nil ? 1 : 2)
        }
    }

    package func align() -> MarkdownWritingAssist.Edit? {
        let cellWidths = rows.map { $0.values.map(Self.columnWidth) }
        let widths = rows[0].cells.indices.map { c in cellWidths.reduce(3) { max($0, $1[c]) } }
        guard (widths.reduce(1, +) + widths.count * 3 + 2) * rows.count <= ManuscriptOutline.byteLimit else { return nil }
        var result = ""
        for (r, row) in rows.enumerated() {
            result += row.indent + "|"
            for (c, value) in row.values.enumerated() {
                let padding = widths[c] - cellWidths[r][c]
                let cell: String
                if r == 1 {
                    cell = (value.hasPrefix(":") ? ":" : "") + String(repeating: "-", count: value.filter { $0 == "-" }.count + padding) + (value.hasSuffix(":") ? ":" : "")
                } else { cell = value + String(repeating: " ", count: padding) }
                result += " " + cell + " |"
            }
            result += row.trailing + row.ending
        }
        let start = rows[0].line.start
        return .init(range: NSRange(location: start, length: rows[rows.count - 1].line.end - start),
                     replacement: result, selectionInReplacement: NSRange(location: 0, length: 0))
    }
}
