import Foundation

/// Backtick runs pair only with the next run of exactly the same length.
struct ManuscriptInlineCode {
    let ranges: [NSRange]

    init(_ line: String) {
        guard line.utf8.contains(96) else { ranges = []; return }
        let text = line as NSString
        var runs: [(range: NSRange, escaped: Bool)] = []
        var offset = 0
        var escaped = false
        while offset < text.length {
            let unit = text.character(at: offset)
            if unit == 96 {
                let start = offset
                repeat { offset += 1 } while offset < text.length && text.character(at: offset) == 96
                runs.append((NSRange(location: start, length: offset - start), escaped))
            } else { offset += 1 }
            escaped = unit == 92 && !escaped
        }
        var next = Array<Int?>(repeating: nil, count: runs.count)
        var last: [Int: Int] = [:]
        for i in runs.indices.reversed() {
            next[i] = last.updateValue(i, forKey: runs[i].range.length)
        }
        var spans: [NSRange] = []
        var i = 0
        while i < runs.count {
            if !runs[i].escaped, let end = next[i] {
                spans.append(NSUnionRange(runs[i].range, runs[end].range))
                i = end + 1
            } else { i += 1 }
        }
        ranges = spans
    }

    func transform(_ line: String, prose: (String) -> String, code: (String) -> String = { $0 }) -> String {
        guard !ranges.isEmpty else { return prose(line) }
        let text = line as NSString
        var result = "", offset = 0
        for range in ranges {
            result += prose(text.substring(with: NSRange(location: offset, length: range.location - offset)))
            result += code(text.substring(with: range))
            offset = range.upperBound
        }
        return result + prose(text.substring(from: offset))
    }

    func masked(_ line: String) -> String {
        transform(line, prose: { $0 }, code: { String(repeating: " ", count: $0.utf16.count) })
    }

    private static func isEscaped(in text: NSString, at position: Int) -> Bool {
        var i = position
        while i > 0 && text.character(at: i - 1) == 92 { i -= 1 }
        return !(position - i).isMultiple(of: 2)
    }

    private static func labelEnd(in text: NSString, at start: Int) -> Int? {
        var i = start + 1
        while i < text.length {
            switch text.character(at: i) {
            case 91: return nil // No nested unescaped brackets in an identifier.
            case 93: return i > start + 1 ? i + 1 : nil
            case 92: i += 2
            default: i += 1
            }
        }
        return nil
    }

    static func normalizedLabel(_ label: String) -> String {
        label.split(whereSeparator: \.isWhitespace).joined(separator: " ").folding(options: .caseInsensitive, locale: nil)
    }

    private static func isIdentifier(in text: NSString, from start: Int, to end: Int, references: Set<String>) -> Bool {
        if start > 0, text.character(at: start - 1) == 93, !isEscaped(in: text, at: start - 1) { return true } // [text][id]
        if end < text.length {
            switch text.character(at: end) {
            case 40: return false // [text](url)
            case 91: return end + 1 < text.length && text.character(at: end + 1) == 93 // [id][]
            default: break
            }
        }
        guard !references.isEmpty else { return false }
        let label = text.substring(with: NSRange(location: start + 1, length: end - start - 2))
        return references.contains(normalizedLabel(label))
    }

    /// Formatting may change a link's visible label, never its identifier, destination or title.
    /// Advance past each protected interval once, including unfinished destinations.
    static func transformProse(_ line: String, references: Set<String>, _ edit: (String) -> String) -> String {
        let code = ManuscriptInlineCode(line)
        let checkLabels = line.contains("][") || (!references.isEmpty && line.utf8.contains(91))
        guard checkLabels || line.contains("](") || line.contains("<") else {
            return code.transform(line, prose: edit)
        }
        let text = line as NSString
        let lastAngle = text.range(of: ">", options: .backwards).location
        var result = ""
        var start = 0, i = 0, span = 0
        while i < text.length {
            while span < code.ranges.count && code.ranges[span].upperBound <= i { span += 1 }
            let c = text.character(at: i)
            let end: Int
            if span < code.ranges.count, code.ranges[span].location <= i {
                end = code.ranges[span].upperBound
            } else if c == 93, i + 1 < text.length, text.character(at: i + 1) == 40, !isEscaped(in: text, at: i) { // ](
                var destination = Destination()
                end = destination.consume(text, after: i + 2) ?? text.length
            } else if checkLabels, c == 91, !isEscaped(in: text, at: i), let close = labelEnd(in: text, at: i),
                      isIdentifier(in: text, from: i, to: close, references: references) {
                end = close
            } else if c == 60, lastAngle != NSNotFound, i < lastAngle, !isEscaped(in: text, at: i),
                      let close = markupEnd(in: text, after: i + 1) {
                end = close
            } else {
                i += 1
                continue
            }
            if start < i { result += edit(text.substring(with: NSRange(location: start, length: i - start))) }
            result += text.substring(with: NSRange(location: i, length: end - i))
            i = end
            start = i
        }
        return result + edit(text.substring(from: start))
    }

    // Require a tag name or a complete autolink. A comparison like
    // x<10 or x<yで must not consume prose up to an unrelated '>'.
    private static func markupEnd(in text: NSString, after start: Int) -> Int? {
        let range = NSRange(location: start, length: text.length - start)
        let options: NSString.CompareOptions = [.regularExpression, .anchored]
        let autolink = #"(?:[a-zA-Z][a-zA-Z0-9+.\-]{1,31}:[^\s<>]*|[^\s<>@]+@[a-zA-Z0-9.-]+)>"#
        let link = text.range(of: autolink, options: options, range: range)
        if link.location != NSNotFound { return link.upperBound }
        let tag = #"[!?]|/?[a-zA-Z][a-zA-Z0-9-]*(?=/?>|[ \t]+(?:/?>|[a-zA-Z_:]))"#
        let name = text.range(of: tag, options: options, range: range)
        guard name.location != NSNotFound else { return nil }

        // An ASCII operand immediately before '<' makes a run of bare
        // words like "x<y and z>0" ambiguous. Keep ordinary <em> delimiters
        // and attributes with values, including quoted '>' characters.
        let previous = start >= 2 ? text.character(at: start - 2) : 0
        let afterOperand = (48...57).contains(previous) || (65...90).contains(previous)
            || (97...122).contains(previous) || previous == 41 || previous == 93
        let declaration = text.character(at: start) == 33 || text.character(at: start) == 63
        var bareWords = false, hasValue = false
        var quote: unichar?
        var afterEquals = false
        for i in name.upperBound..<text.length {
            let c = text.character(at: i)
            if let delimiter = quote {
                if c == delimiter { quote = nil }
            } else if c == 60 && !declaration {
                return nil // A later, real tag starts here.
            } else if c == 62 {
                if afterOperand && bareWords && !hasValue && !declaration { return nil }
                return i + 1
            } else if c != 32 && c != 9 {
                if afterEquals && (c == 34 || c == 39) { quote = c }
                afterEquals = c == 61
                if afterEquals { hasValue = true }
                if c != 47 { bareWords = true }
            }
        }
        return text.length
    }

    // Carry only delimiter state across physical lines, never a joined copy
    // of the paragraph. A title may contain a literal closing parenthesis.
    struct Destination {
        private var depth = 1
        private var closing: unichar?

        mutating func consume(_ text: NSString, after start: Int) -> Int? {
            var i = start
            while i < text.length {
                let c = text.character(at: i)
                i += 1
                if c == 92 { i = min(text.length, i + 1); continue }
                if let delimiter = closing {
                    if delimiter == c { closing = nil }
                } else if c == 60 {
                    closing = 62
                } else if (c == 34 || c == 39), i == 1 || (i > start + 1 && [9, 32].contains(text.character(at: i - 2))) {
                    closing = c
                } else if c == 40 {
                    depth += 1
                } else if c == 41 {
                    depth -= 1
                    if depth == 0 { return i }
                }
            }
            return nil
        }
    }

    static func unfinishedDestination(in line: String, from offset: Int) -> (start: Int, destination: Destination)? {
        guard line.contains("](") else { return nil }
        let text = line as NSString
        let code = ManuscriptInlineCode(line).ranges
        var i = offset, span = 0
        while i + 1 < text.length {
            while span < code.count && code[span].upperBound <= i { span += 1 }
            if span < code.count, code[span].location <= i {
                i = code[span].upperBound
            } else if text.character(at: i) == 93, text.character(at: i + 1) == 40, !isEscaped(in: text, at: i) {
                var destination = Destination()
                guard let end = destination.consume(text, after: i + 2) else { return (i, destination) }
                i = end
            } else { i += 1 }
        }
        return nil
    }
}
