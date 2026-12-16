import Foundation

/// Backtick runs pair only with the next run of exactly the same length.
struct ManuscriptInlineCode {
    let ranges: [NSRange]

    init(_ line: String) {
        var spans: [NSRange] = []
        for range in Self.codeCandidates(in: line) where range.location >= (spans.last?.upperBound ?? 0) {
            spans.append(range)
        }
        ranges = spans
    }

    // Keep all possible openers until the scanner reaches them. A backtick
    // inside a URL, attribute or title cannot open a code span in later prose.
    private static func codeCandidates(in line: String) -> [NSRange] {
        guard line.utf8.contains(96) else { return [] }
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
        var nextEnd: [Int: Int] = [:]
        var candidates: [NSRange] = []
        for (run, escaped) in runs.reversed() {
            // A backslash quotes only the first opening tick. Inside code
            // the same run is a potential closer at its full width.
            let start = run.location + (escaped ? 1 : 0)
            if start < run.upperBound, let end = nextEnd[run.upperBound - start] {
                candidates.append(NSRange(location: start, length: end - start))
            }
            nextEnd[run.length] = run.upperBound
        }
        candidates.reverse()
        return candidates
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

    static func normalizedLabel(_ label: String) -> String {
        label.split(whereSeparator: \.isWhitespace).joined(separator: " ").folding(options: .caseInsensitive, locale: nil)
    }

    /// Offsets belong to the entire paragraph, including the line breaks
    /// and container prefixes (represented by the same number of spaces).
    /// Consume each construct before inspecting any punctuation inside it.
    static func protectedRanges(in paragraph: String, references: Set<String>, candidates: Set<String>) -> [NSRange] {
        guard paragraph.utf8.contains(91) || paragraph.utf8.contains(60) || paragraph.contains("](") else {
            return ManuscriptInlineCode(paragraph).ranges
        }
        let code = codeCandidates(in: paragraph)
        let text = paragraph as NSString
        let lastAngle = text.range(of: ">", options: .backwards).location
        var ranges: [NSRange] = []
        func protect(_ start: Int, to end: Int) {
            // A shortcut identifier can include a previously scanned code span.
            var lower = start
            while let last = ranges.last, last.upperBound >= lower {
                lower = min(lower, last.location)
                ranges.removeLast()
            }
            ranges.append(NSRange(location: lower, length: end - lower))
        }
        func defined(_ open: Int, _ close: Int, shortcut: Bool = false) -> Bool {
            guard !references.isEmpty || (shortcut && !candidates.isEmpty), close > open + 1 else { return false }
            let raw = text.substring(with: NSRange(location: open + 1, length: close - open - 1))
            let key = normalizedLabel(raw)
            return references.contains(key) || (shortcut && candidates.contains(key))
        }

        // A rejected link can contain another real link. Allow a second
        // pass over its UTF-16 units in aggregate, never one per nested opener.
        var destinationBudget = text.length * 2
        var i = 0, span = 0, depth = 0
        var opening: Int?
        var possibleIdentifier: Int?
        scan: while i < text.length {
            while span < code.count && code[span].location < i { span += 1 }
            if span < code.count, code[span].location == i {
                protect(i, to: code[span].upperBound)
                i = code[span].upperBound
                continue
            }
            let c = text.character(at: i)
            if c == 92 {
                i = min(i + 2, text.length)
                continue
            }
            if c == 60, lastAngle != NSNotFound, i < lastAngle,
               let end = markupEnd(in: text, after: i + 1) {
                protect(i, to: end)
                i = end
                continue
            }
            if c == 91 {
                depth += 1
                opening = i
                i += 1
                continue
            }
            guard c == 93 else { i += 1; continue }
            let hasLabel = depth > 0
            if hasLabel { depth -= 1 }
            var start = opening
            opening = nil
            i += 1
            if hasLabel, i < text.length, text.character(at: i) == 91 {
                // Only consume a resolved [text][id]. Otherwise scan the
                // second bracket as display text, including code and tags.
                guard let end = identifierEnd(in: text, after: i + 1) else {
                    if let start, defined(start, i - 1) { protect(start, to: i) }
                    continue
                }
                if end == i + 1, let start {
                    protect(start, to: end + 1)
                    guard defined(start, i - 1) else { continue }
                } else {
                    guard defined(i, end) else {
                        // Keep an unfinished reference intact if it really
                        // ends here. A subsequent inline URL takes priority.
                        possibleIdentifier = i
                        continue
                    }
                    protect(i, to: end + 1)
                }
                i = end + 1
                start = nil
            }

            // Check every complete ](destination) outside code, escapes and
            // markup, even if the opener was missed or the preceding label
            // looked like a reference. No second scan or separate budget.
            let close = i - 1
            if i < text.length, text.character(at: i) == 40 {
                switch Destination.read(text, after: i + 1, budget: &destinationBudget) {
                case .link(let end):
                    protect(close, to: end)
                    i = end
                    continue
                case .invalid:
                    break // Parenthesized prose can follow a shortcut.
                case .incomplete:
                    guard start != nil || destinationBudget == 0 else { continue }
                    // Leave the ambiguous block suffix alone.
                    protect(start ?? close, to: text.length)
                    break scan
                }
            }
            if let start, start == possibleIdentifier || defined(start, close, shortcut: true) {
                protect(start, to: i)
            }
        }
        return ranges
    }

    private static func identifierEnd(in text: NSString, after start: Int) -> Int? {
        var i = start
        while i < text.length {
            switch text.character(at: i) {
            case 91: return nil
            case 93: return i
            case 92: i += 2
            default: i += 1
            }
        }
        return nil
    }

    // Require a tag name or a complete autolink. A comparison like
    // x<10 or x<yで must not consume prose up to an unrelated '>'.
    private static func markupEnd(in text: NSString, after start: Int) -> Int? {
        let range = NSRange(location: start, length: text.length - start)
        let options: NSString.CompareOptions = [.regularExpression, .anchored]
        let autolink = #"(?:[a-zA-Z][a-zA-Z0-9+.\-]{1,31}:[^\x00-\x20\x7F<>]*|[^\s<>@]+@[a-zA-Z0-9.-]+)>"#
        let link = text.range(of: autolink, options: options, range: range)
        if link.location != NSNotFound { return link.upperBound }
        let tag = #"[!?]|/?[a-zA-Z][a-zA-Z0-9-]*(?=/?>|[ \t\r\n]+(?:/?>|[a-zA-Z_:]))"#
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
            } else if !isSpace(c) {
                if afterEquals && (c == 34 || c == 39) { quote = c }
                afterEquals = c == 61
                if afterEquals { hasValue = true }
                if c != 47 { bareWords = true }
            }
        }
        return text.length
    }

    private static func isSpace(_ unit: unichar) -> Bool {
        unit == 32 || unit == 9 || unit == 10 || unit == 13
    }

    // A newline can separate the URL from its title, but cannot occur in
    // the URL. Parentheses nest only within bare URLs.
    private enum Destination {
        case link(Int), invalid, incomplete

        private enum Part {
            case leading, bareURL, angleURL, afterAngle, afterURL, title(unichar), afterTitle
        }

        static func read(_ text: NSString, after start: Int, budget: inout Int) -> Self {
            var part = Part.leading
            var i = start, depth = 0
            while i < text.length && budget > 0 {
                budget -= 1
                let c = text.character(at: i)
                i += 1
                if c == 92, i < text.length, !isSpace(text.character(at: i)) {
                    switch part {
                    case .leading: part = .bareURL
                    case .afterAngle, .afterURL, .afterTitle: return .invalid
                    default: break
                    }
                    i += 1
                    continue
                }
                switch part {
                case .leading:
                    if isSpace(c) { continue }
                    if c == 60 { part = .angleURL; continue }
                    part = .bareURL
                    fallthrough
                case .bareURL:
                    if c == 40 { depth += 1 }
                    if c == 41 {
                        if depth == 0 { return .link(i) }
                        depth -= 1
                    }
                    if isSpace(c) {
                        guard depth == 0 else { return .invalid }
                        part = .afterURL
                    }
                case .angleURL:
                    if c == 10 || c == 13 || c == 60 { return .invalid }
                    if c == 62 { part = .afterAngle }
                case .afterAngle:
                    if c == 41 { return .link(i) }
                    guard isSpace(c) else { return .invalid }
                    part = .afterURL
                case .afterURL:
                    if c == 41 { return .link(i) }
                    if c == 40 { part = .title(41) }
                    else if c == 34 || c == 39 { part = .title(c) }
                    else if !isSpace(c) { return .invalid }
                case .title(let close):
                    if close == 41 && c == 40 { return .invalid }
                    if c == close { part = .afterTitle }
                case .afterTitle:
                    if c == 41 { return .link(i) }
                    if !isSpace(c) { return .invalid }
                }
            }
            return .incomplete
        }
    }
}
