import Foundation

/// Cross-line context for explicit formatting commands. Look outside the
/// selection for both shortcut definitions and the start of a continued URL.
struct ManuscriptLinks {
    private(set) var lines = IndexSet()
    private var labels = Set<String>()
    private var displayDepths: [Int: Int] = [:]
    private var prefixLengths: [Int: Int] = [:]
    private var suffixStarts: [Int: Int] = [:]

    func startsInDestination(_ row: Int) -> Bool { prefixLengths[row] != nil }

    func transformProse(_ body: String, at row: Int, _ edit: (String) -> String) -> String {
        ManuscriptInlineCode.transformProse(body, references: labels, initialDepth: displayDepths[row] ?? 0, edit)
    }

    /// A paragraph can have prose between the end of one continued link
    /// and the beginning of another.
    func split(_ body: String, at row: Int) -> (prefix: String, prose: String, suffix: String) {
        guard prefixLengths[row] != nil || suffixStarts[row] != nil else { return ("", body, "") }
        let text = body as NSString
        let start = prefixLengths[row] ?? 0
        let end = max(start, suffixStarts[row] ?? text.length)
        return (text.substring(to: start), text.substring(with: NSRange(location: start, length: end - start)),
                text.substring(from: end))
    }

    init(rows: [ManuscriptOutline.Row], source: String) {
        if source.contains("]:") {
            for i in rows.indices where !rows[i].protected && !lines.contains(i) && rows[i].body.utf8.contains(91) {
                var cursor = Reference(rows: rows, index: i)
                guard let label = cursor.readLabel() else { continue }
                labels.insert(label)
                let end = cursor.readDestinationAndTitle()
                lines.insert(integersIn: i...end)
            }
        }
        if !labels.isEmpty {
            var depth = 0
            for i in rows.indices {
                let body = rows[i].body
                guard !rows[i].protected, !lines.contains(i), !body.allSatisfy(\.isWhitespace) else {
                    depth = 0
                    continue
                }
                guard body.utf8.contains(91) || (depth > 0 && body.utf8.contains(93)) else { continue }
                // The visible [text] can itself span lines. A closing bracket
                // on this row may introduce [id] even for a one-line selection.
                if depth > 0 { displayDepths[i] = depth }
                let scan = ManuscriptInlineCode.Labels(body as NSString, from: prefixLengths[i] ?? 0,
                                                       references: labels, initialDepth: depth)
                depth = scan.depth
                guard let opening = scan.continued else { continue }
                var cursor = Reference(rows: rows, index: i)
                guard let key = cursor.readLabel(startingAt: opening), cursor.index > i, labels.contains(key) else { continue }
                depth = 0
                // Leave the delimiter in the scanned portion so the visible
                // label preceding it isn't mistaken for a shortcut reference.
                suffixStarts[i] = opening.offset + 1
                lines.insert(integersIn: (i + 1)..<cursor.index)
                prefixLengths[cursor.index] = cursor.offset
            }
        }
        guard source.contains("](") else { return }
        var pending: (start: Int, destination: ManuscriptInlineCode.Destination)?
        var first = 0
        var quoteDepth = 0
        for i in rows.indices {
            let body = rows[i].body
            // A repeated blockquote marker belongs to the container, not the
            // URL. Leave all prefix bytes in the actual protection range.
            let content = pending != nil && quoteDepth > 0
                ? Self.continuation(body, depth: quoteDepth) ?? body[...] : body[...]
            if lines.contains(i) || content.allSatisfy(\.isWhitespace) {
                pending = nil
                continue
            }
            var offset = prefixLengths[i] ?? 0
            if let start = pending?.start {
                let next = content.startIndex.utf16Offset(in: body)
                guard let end = pending?.destination.consume(body as NSString, after: next) else { continue }
                suffixStarts[first] = start + 2 // keep ]( visible to the label scanner
                lines.insert(integersIn: (first + 1)..<i)
                prefixLengths[i] = end
                offset = end
            }
            pending = rows[i].protected ? nil : ManuscriptInlineCode.unfinishedDestination(in: body, from: offset)
            if pending != nil { quoteDepth = Self.blockStart(body).depth }
            first = i
        }
    }

    private static func space(_ c: Character) -> Bool { c == " " || c == "\t" }

    private static func blockStart(_ body: String) -> (content: Substring, depth: Int) {
        var rest = body.drop(while: space)
        var depth = 0
        while !rest.isEmpty {
            if rest.first == ">" {
                depth += 1
                rest = rest.dropFirst().drop(while: space)
            } else if let content = afterListMarker(rest) {
                rest = content
            } else { break }
        }
        return (rest, depth)
    }

    // Inspect only the marker. Running a regex on the entire remaining line
    // for every level makes deeply nested lists quadratic.
    private static func afterListMarker(_ input: Substring) -> Substring? {
        var rest = input
        var digits = 0
        while let c = rest.first, c.isASCII && c.isNumber {
            guard digits < 9 else { return nil }
            digits += 1
            rest = rest.dropFirst()
        }
        guard let marker = rest.first, (digits == 0 ? "-+*" : ".)").contains(marker) else { return nil }
        rest = rest.dropFirst()
        guard let first = rest.first, space(first) else { return nil }
        return rest.drop(while: space)
    }

    private static func continuation(_ body: String, depth: Int) -> Substring? {
        var next = body.drop(while: space)
        for _ in 0..<depth {
            guard next.first == ">" else { return nil }
            next = next.dropFirst().drop(while: space)
        }
        return next
    }

    /// A reference label, destination and optional title have separate
    /// line-break rules. Advance over the original rows without rewriting them.
    private struct Reference {
        let rows: [ManuscriptOutline.Row]
        var index: Int
        private var quoteDepth = 0
        private var rest: Substring
        var offset: Int { rows[index].body.utf16.count - rest.utf16.count }

        init(rows: [ManuscriptOutline.Row], index: Int) {
            self.rows = rows
            self.index = index
            (rest, quoteDepth) = blockStart(rows[index].body)
        }

        private mutating func advance() -> Bool {
            guard index + 1 < rows.count, let next = continuation(rows[index + 1].body, depth: quoteDepth),
                  !next.isEmpty, next.first != ">" else { return false }
            index += 1
            rest = next
            return true
        }

        mutating func readLabel(startingAt opening: ManuscriptInlineCode.Labels.Opening? = nil) -> String? {
            if let opening {
                let body = rows[index].body
                rest = body[String.Index(utf16Offset: opening.offset, in: body)...]
            }
            guard rest.first == "[" else { return nil }
            rest = rest.dropFirst()
            var label = ""
            while true {
                if let end = delimiter("]", rejecting: "[") {
                    guard rest[end] == "]" else { return nil }
                    label += rest[..<end]
                    rest = rest[end...].dropFirst()
                    if opening == nil {
                        guard rest.first == ":" else { return nil }
                        rest = rest.dropFirst().drop(while: space)
                    } else if opening?.explicit == false {
                        // Only a shortcut can be the display text of a link
                        // starting here. In [text][id][next](url), id is final.
                        if rest.first == "[" && !rest.hasPrefix("[]") { return nil }
                        if rest.first == "(" {
                            var destination = ManuscriptInlineCode.Destination()
                            _ = destination.consume(rows[index].body as NSString, after: offset + 1)
                            guard destination.malformed else { return nil }
                        }
                    }
                    let key = ManuscriptInlineCode.normalizedLabel(label)
                    return key.isEmpty ? nil : key
                }
                label += rest + " "
                guard advance() else { return nil }
            }
        }

        mutating func readDestinationAndTitle() -> Int {
            let labelLine = index
            if rest.isEmpty, !advance() { return labelLine }
            if rest.first == "<" {
                guard let end = delimiter(">") else { return labelLine }
                rest = rest[end...].dropFirst()
            } else {
                rest = rest.drop(while: { !space($0) })
            }
            rest = rest.drop(while: space)
            let destinationLine = index
            if rest.isEmpty, !advance() { return destinationLine }
            let close: Character
            switch rest.first {
            case "\"": close = "\""
            case "'": close = "'"
            case "(": close = ")"
            default: return index == destinationLine ? labelLine : destinationLine
            }
            rest = rest.dropFirst()
            while true {
                if let end = delimiter(close, rejecting: close == ")" ? "(" : nil) {
                    guard rest[end] == close, rest[end...].dropFirst().allSatisfy(space) else { return destinationLine }
                    return index
                }
                guard advance() else { return destinationLine }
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
