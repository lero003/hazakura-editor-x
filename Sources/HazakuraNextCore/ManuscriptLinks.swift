import Foundation

/// Cross-line context for explicit formatting commands. Look outside the
/// selection for both shortcut definitions and the start of a continued URL.
struct ManuscriptLinks {
    private(set) var lines = IndexSet()
    private(set) var labels = Set<String>()
    private var prefixLengths: [Int: Int] = [:]
    private var suffixStarts: [Int: Int] = [:]

    func startsInDestination(_ row: Int) -> Bool { prefixLengths[row] != nil }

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
            for i in rows.indices where !rows[i].protected && !lines.contains(i) {
                let body = rows[i].body
                guard let opening = body.lastIndex(of: "[") else { continue }
                var cursor = Reference(rows: rows, index: i)
                guard let key = cursor.readLabel(startingAt: opening), cursor.index > i, labels.contains(key) else { continue }
                suffixStarts[i] = body[..<opening].utf16.count
                lines.insert(integersIn: (i + 1)..<cursor.index)
                prefixLengths[cursor.index] = cursor.offset
            }
        }
        guard source.contains("](") else { return }
        var pending: (start: Int, destination: ManuscriptInlineCode.Destination)?
        var first = 0
        for i in rows.indices {
            let body = rows[i].body
            if lines.contains(i) || body.allSatisfy(\.isWhitespace) {
                pending = nil
                continue
            }
            var offset = prefixLengths[i] ?? 0
            if let start = pending?.start {
                guard let end = pending?.destination.consume(body as NSString, after: 0) else { continue }
                suffixStarts[first] = start
                lines.insert(integersIn: (first + 1)..<i)
                prefixLengths[i] = end
                offset = end
            }
            pending = rows[i].protected ? nil : ManuscriptInlineCode.unfinishedDestination(in: body, from: offset)
            first = i
        }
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
            rest = rows[index].body.drop(while: Self.space)
        }

        private static func space(_ c: Character) -> Bool { c == " " || c == "\t" }

        private mutating func advance() -> Bool {
            guard index + 1 < rows.count else { return false }
            var next = rows[index + 1].body.drop(while: Self.space)
            for _ in 0..<quoteDepth {
                guard next.first == ">" else { return false }
                next = next.dropFirst().drop(while: Self.space)
            }
            guard !next.isEmpty, next.first != ">" else { return false }
            index += 1
            rest = next
            return true
        }

        mutating func readLabel(startingAt opening: String.Index? = nil) -> String? {
            if let opening {
                let body = rows[index].body
                quoteDepth = body.prefix { $0.isWhitespace || $0 == ">" }.utf8.count(where: { $0 == 62 })
                rest = body[opening...]
            }
            while rest.first != "[" {
                if rest.first == ">" {
                    quoteDepth += 1
                    rest = rest.dropFirst().drop(while: Self.space)
                } else if let marker = rest.range(of: #"^(?:[-+*]|[0-9]{1,9}[.)])[ \t]+"#, options: .regularExpression) {
                    rest = rest[marker.upperBound...]
                } else { return nil }
            }
            rest = rest.dropFirst()
            var label = ""
            while true {
                if let end = delimiter("]", rejecting: "[") {
                    guard rest[end] == "]" else { return nil }
                    label += rest[..<end]
                    rest = rest[end...].dropFirst()
                    if opening == nil {
                        guard rest.first == ":" else { return nil }
                        rest = rest.dropFirst().drop(while: Self.space)
                    } else if rest.first == "(" || (rest.first == "[" && !rest.hasPrefix("[]")) {
                        return nil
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
                rest = rest.drop(while: { !Self.space($0) })
            }
            rest = rest.drop(while: Self.space)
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
                    guard rest[end] == close, rest[end...].dropFirst().allSatisfy(Self.space) else { return destinationLine }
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
