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

    static func normalizedLabel(_ label: String) -> String {
        label.split(whereSeparator: \.isWhitespace).joined(separator: " ").folding(options: .caseInsensitive, locale: nil)
    }

    // Resolve bracket pairs in order. Once [text][id] has consumed an
    // identifier, the next '[' belongs to a new link, even without a space.
    struct Labels {
        struct Opening {
            let offset: Int
            let explicit: Bool
        }

        private(set) var identifiers: [Int: Int] = [:]
        private(set) var continued: Opening?
        private(set) var depth: Int

        init(_ text: NSString, from offset: Int = 0, references: Set<String>, initialDepth: Int) {
            var textEnd: Int?
            depth = initialDepth
            var skipUntil = offset
            for i in offset..<text.length {
                if i < skipUntil { continue }
                let c = text.character(at: i)
                guard (c == 91 || c == 93), !isEscaped(in: text, at: i) else { continue }
                if c == 91 {
                    // An identifier cannot contain an unescaped opening bracket.
                    depth += 1
                    continued = Opening(offset: i, explicit: textEnd == i)
                    continue
                }
                guard depth > 0 else { continue }
                depth -= 1
                textEnd = i + 1
                guard let opening = continued else { continue }
                continued = nil
                let start = opening.offset
                let length = i - start - 1
                let next = i + 1 < text.length ? text.character(at: i + 1) : 0
                let collapsed = next == 91 && i + 2 < text.length && text.character(at: i + 2) == 93
                let defined = !references.isEmpty && references.contains(normalizedLabel(
                    text.substring(with: NSRange(location: start + 1, length: length))
                ))
                let standalone = next != 40 && next != 91
                if opening.explicit && (defined || standalone) {
                    textEnd = nil
                    identifiers[start] = i + 1
                } else if defined && collapsed {
                    textEnd = nil
                    skipUntil = i + 3
                    identifiers[start] = skipUntil
                } else if defined && next == 40 {
                    // A failed inline destination can leave a valid shortcut
                    // followed by parenthesized prose, e.g. [id](x y).
                    var destination = Destination()
                    skipUntil = destination.consume(text, after: i + 2) ?? text.length
                    if destination.malformed { identifiers[start] = i + 1 }
                } else if collapsed || (standalone && defined) {
                    identifiers[start] = i + 1
                }
            }
        }
    }

    /// Formatting may change a link's visible label, never its identifier, destination or title.
    /// Advance past each protected interval once, including unfinished destinations.
    static func transformProse(_ line: String, references: Set<String>, initialDepth: Int, _ edit: (String) -> String) -> String {
        let code = ManuscriptInlineCode(line)
        let checkLabels = line.contains("][") || (!references.isEmpty && line.utf8.contains(91))
        guard checkLabels || line.contains("](") || line.contains("<") else {
            return code.transform(line, prose: edit)
        }
        let text = line as NSString
        let labels = checkLabels ? Labels(text, references: references, initialDepth: initialDepth) : nil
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
            } else if c == 91, let close = labels?.identifiers[i] {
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

    // A newline can separate the URL from its title. Only a bare URL has
    // balanced parentheses. In a title, '<' and quotes are just text unless
    // the character closes that specific title.
    struct Destination {
        private enum Part {
            case leading, bareURL, angleURL, afterURL, title(unichar), afterTitle
        }
        private var part = Part.leading
        private var depth = 0
        private(set) var malformed = false

        mutating func consume(_ text: NSString, after start: Int) -> Int? {
            var i = start
            while i < text.length {
                let c = text.character(at: i)
                i += 1
                if c == 92 {
                    if case .leading = part { part = .bareURL }
                    i = min(text.length, i + 1)
                    continue
                }
                switch part {
                case .leading:
                    if c == 32 || c == 9 { continue }
                    if c == 60 { part = .angleURL; continue }
                    part = .bareURL
                    fallthrough
                case .bareURL:
                    if c == 40 { depth += 1 }
                    if c == 41 {
                        if depth == 0 { return i }
                        depth -= 1
                    }
                    if depth == 0 && (c == 32 || c == 9) { part = .afterURL }
                case .angleURL:
                    if c == 62 { part = .afterURL }
                case .afterURL:
                    if c == 41 { return i }
                    if c == 40 { part = .title(41) }
                    else if c == 34 || c == 39 { part = .title(c) }
                    else if c != 32 && c != 9 { malformed = true }
                case .title(let close):
                    if c == close { part = .afterTitle }
                case .afterTitle:
                    if c == 41 { return i }
                    if c != 32 && c != 9 { malformed = true }
                }
            }
            if case .bareURL = part, depth == 0 { part = .afterURL }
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
