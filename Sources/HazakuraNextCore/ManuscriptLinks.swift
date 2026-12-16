import Foundation

/// Resolve inline syntax in paragraph order before applying a line selection.
/// The scan buffer is never used for output. All ranges address original UTF-16.
struct ManuscriptLinks {
    typealias Row = ManuscriptOutline.Row
    private(set) var lines = IndexSet()
    private var spans: [Int: [NSRange]] = [:]
    private var continuations = IndexSet()

    func startsInProtectedSpan(_ row: Int) -> Bool { continuations.contains(row) }

    init(rows: [Row], source: String) {
        guard source.utf8.contains(where: { $0 == 91 || $0 == 93 || $0 == 60 || $0 == 96 }) else { return }
        var labels = Set<String>()
        var candidates = Set<String>()
        if source.contains("]:") {
            var start = 0
            while start < rows.count {
                let group = Self.paragraph(rows, from: start)
                start = group.upperBound
                guard !rows[group.lowerBound].protected,
                      rows[group].contains(where: { $0.body.contains("]:") }) else { continue }
                // Leading definitions are blocks. Backticks in their labels,
                // destinations and titles cannot pair across definitions.
                var first = group.lowerBound
                while first < group.upperBound,
                      let next = registerDefinition(rows, at: first, labels: &labels) {
                    first = next
                }
                guard first + 1 < group.upperBound else { continue }
                // A definition-looking line inside code, an HTML attribute or
                // a link title is not a definition. Check its enclosing range
                // before registering a name, even for a selection elsewhere.
                let occupied = Self.ranges(rows, first..<group.upperBound, labels: [])
                var span = 0
                for i in (first + 1)..<group.upperBound where !lines.contains(i) && rows[i].body.utf8.contains(91) {
                    let offset = rows[i].line.start - rows[first].line.start
                    while span < occupied.count && occupied[span].upperBound <= offset { span += 1 }
                    if span < occupied.count && occupied[span].location < offset { continue }
                    // An apparent definition cannot interrupt ordinary prose.
                    // Preserve the draft and possible shortcut spelling, but
                    // don't let it consume a following inline link's label.
                    _ = registerDefinition(rows, at: i, labels: &candidates)
                }
            }
        }

        var first = 0
        while first < rows.count {
            if lines.contains(first) || rows[first].protected { first += 1; continue }
            let group = Self.paragraph(rows, from: first, excluding: lines)
            let ranges = Self.ranges(rows, group, labels: labels, candidates: candidates)
            if !ranges.isEmpty {
                let base = rows[first].line.start
                var index = first
                for span in ranges {
                    let start = base + span.location, end = base + span.upperBound
                    while index < group.upperBound && rows[index].line.end <= start { index += 1 }
                    while index < group.upperBound {
                        let line = rows[index].line
                        if line.start >= end { break }
                        let lo = max(start, line.start), hi = min(end, line.contentEnd)
                        if start < line.start { continuations.insert(index) }
                        if lo < hi {
                            spans[index, default: []].append(NSRange(location: lo - line.start, length: hi - lo))
                        }
                        if end <= line.end { break }
                        index += 1
                    }
                }
            }
            first = group.upperBound
        }
    }

    private mutating func registerDefinition(_ rows: [Row], at index: Int, labels: inout Set<String>) -> Int? {
        var reference = Reference(rows: rows, index: index)
        guard let key = reference.readLabel() else { return nil }
        let labelLine = reference.index
        guard let last = reference.readDestinationAndTitle() else {
            lines.insert(integersIn: index...labelLine)
            return nil
        }
        labels.insert(key)
        lines.insert(integersIn: index...last)
        return last + 1
    }

    private static func paragraph(_ rows: [Row], from first: Int, excluding lines: IndexSet = []) -> Range<Int> {
        var end = first + 1
        while end < rows.count, !rows[end].startsParagraph, !lines.contains(end) { end += 1 }
        return first..<end
    }

    private static func ranges(_ rows: [Row], _ group: Range<Int>, labels: Set<String>,
                               candidates: Set<String> = []) -> [NSRange] {
        guard rows[group].contains(where: { $0.body.utf8.contains(where: { $0 == 91 || $0 == 60 || $0 == 96 || $0 == 93 }) }) else {
            return []
        }
        var paragraph = ""
        for i in group {
            let row = rows[i]
            if i != group.lowerBound {
                // Keep line breaks distinct from spaces inside a URL. Mask
                // only the container prefix, without shifting UTF-16 offsets.
                paragraph += rows[i - 1].ending
                paragraph += String(repeating: " ", count: row.contentOffset)
                paragraph += row.content
            } else {
                paragraph = row.body
            }
        }
        return ManuscriptInlineCode.protectedRanges(in: paragraph, references: labels, candidates: candidates)
    }

    func transformProse(_ row: Row, at index: Int, tidy: Bool = false,
                        _ edit: (String) -> String) -> String {
        let ranges = spans[index] ?? []
        let body = row.body
        let text = body as NSString
        // Preserve list and quote indentation, Markdown hard breaks, and
        // trailing whitespace inside a span crossing the line end.
        let leading = tidy ? row.contentOffset + row.content.prefix(while: \.isWhitespace).utf16.count : 0
        let trailing = tidy && ranges.last?.upperBound != text.length
            ? min(text.length - leading, body.reversed().prefix { $0 == " " }.count) : 0
        let end = text.length - trailing
        var result = text.substring(to: leading)
        var offset = leading
        for range in ranges where range.upperBound > offset {
            let start = max(offset, range.location)
            if start > offset { result += edit(text.substring(with: NSRange(location: offset, length: start - offset))) }
            result += text.substring(with: NSRange(location: start, length: range.upperBound - start))
            offset = range.upperBound
        }
        if end > offset { result += edit(text.substring(with: NSRange(location: offset, length: end - offset))) }
        if trailing >= 2 { result += "  " }
        return result
    }

    private static func space(_ c: Character) -> Bool { c == " " || c == "\t" }

    private struct Reference {
        let rows: [Row]
        var index: Int
        private var rest: Substring

        init(rows: [Row], index: Int) {
            self.rows = rows
            self.index = index
            rest = Self.content(rows[index])
        }

        private static func content(_ row: Row) -> Substring {
            row.content.drop(while: space)
        }

        private mutating func advance() -> Bool {
            guard index + 1 < rows.count, !rows[index + 1].startsParagraph else { return false }
            index += 1
            rest = Self.content(rows[index])
            return !rest.isEmpty
        }

        mutating func readLabel() -> String? {
            guard rest.first == "[" else { return nil }
            rest = rest.dropFirst()
            var label = ""
            while true {
                if let end = delimiter("]", rejecting: "[") {
                    guard rest[end] == "]" else { return nil }
                    label += rest[..<end]
                    rest = rest[end...].dropFirst()
                    guard rest.first == ":" else { return nil }
                    rest = rest.dropFirst().drop(while: space)
                    let key = ManuscriptInlineCode.normalizedLabel(label)
                    return key.isEmpty ? nil : key
                }
                label += rest + " "
                guard advance() else { return nil }
            }
        }

        mutating func readDestinationAndTitle() -> Int? {
            if rest.isEmpty, !advance() { return nil }
            if rest.first == "<" {
                rest = rest.dropFirst()
                guard let end = delimiter(">", rejecting: "<"), rest[end] == ">" else { return nil }
                rest = rest[end...].dropFirst()
                if let next = rest.first, !space(next) { return nil }
            } else {
                let url = rest.prefix(while: { !space($0) })
                var depth = 0, escaped = false
                for c in url {
                    if !escaped && c == "(" { depth += 1 }
                    if !escaped && c == ")" {
                        guard depth > 0 else { return nil }
                        depth -= 1
                    }
                    escaped = !escaped && c == "\\"
                }
                guard depth == 0 else { return nil }
                rest = rest[url.endIndex...]
            }
            rest = rest.drop(while: space)
            let destinationLine = index
            if rest.isEmpty, !advance() { return destinationLine }
            // A malformed title on the next line can be ordinary prose.
            // On the destination line it invalidates the definition.
            let fallback: Int? = index == destinationLine ? nil : destinationLine
            let close: Character
            switch rest.first {
            case "\"": close = "\""
            case "'": close = "'"
            case "(": close = ")"
            default: return fallback
            }
            rest = rest.dropFirst()
            while true {
                if let end = delimiter(close, rejecting: close == ")" ? "(" : nil) {
                    guard rest[end] == close, rest[end...].dropFirst().allSatisfy(space) else { return fallback }
                    return index
                }
                guard advance() else { return fallback }
            }
        }

        private func delimiter(_ close: Character, rejecting open: Character? = nil) -> String.Index? {
            var escaped = false
            for i in rest.indices {
                let c = rest[i]
                if !escaped && (c == close || c == open) { return i }
                escaped = !escaped && c == "\\"
            }
            return nil
        }
    }
}
