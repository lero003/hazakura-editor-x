import Foundation

package enum ManuscriptChecks {
    package static let displayLimit = 256

    // Two spellings are reported only when they actually coexist outside fenced code.
    private static let spellings = [
        ("インターフェイス", "インターフェース"), ("行なう", "行う"), ("取り扱い", "取扱い")
    ]
    private static let destinations = try! NSRegularExpression(pattern: #"!?\[(?:\\.|[^\[\]\\])*\]\(\s*(?:<([^>]+)>|([^\s()<>]+))(?:\s+"[^"]*")?\s*\)"#)
    private static let terminals = CharacterSet(charactersIn: "。！？!?")

    package static func spellingPair(for word: String) -> (String, String)? {
        spellings.first { $0.0 == word || $0.1 == word }
    }

    package static func japanese(in outline: ManuscriptOutline) -> [NSRange] {
        var occurrences = Array(repeating: [NSRange](), count: spellings.count * 2)
        var repeated: [NSRange] = []
        var previous = "", consecutive = 0
        for row in outline.rows {
            if Task.isCancelled { return [] }
            if row.protected || row.level > 0 || row.body.isEmpty {
                previous = ""
                consecutive = 0
                continue
            }
            let text = ManuscriptInlineCode(row.body).masked(row.body) as NSString
            for (i, spelling) in spellings.enumerated() {
                for (j, word) in [spelling.0, spelling.1].enumerated() {
                    let slot = 2 * i + j
                    var cursor = 0
                    while cursor < text.length && occurrences[slot].count < displayLimit {
                        let match = text.range(of: word, options: .literal, range: NSRange(location: cursor, length: text.length - cursor))
                        guard match.location != NSNotFound else { break }
                        occurrences[slot].append(NSRange(location: row.line.start + match.location, length: match.length))
                        cursor = match.upperBound
                    }
                }
            }
            var start = 0
            while start < text.length && repeated.count < displayLimit {
                if Task.isCancelled { return [] }
                let mark = text.rangeOfCharacter(from: terminals, options: [],
                                                 range: NSRange(location: start, length: text.length - start))
                guard mark.location != NSNotFound else { break }
                let end = mark.upperBound
                let ending = ["です。", "ます。", "でした。", "ました。"].first { suffix in
                    let length = suffix.utf16.count
                    return end - start >= length && text.substring(with: NSRange(location: end - length, length: length)) == suffix
                } ?? ""
                start = end
                consecutive = !ending.isEmpty && ending == previous ? consecutive + 1 : 1
                previous = ending
                if consecutive >= 3, repeated.count < displayLimit {
                    let length = ending.utf16.count
                    repeated.append(NSRange(location: row.line.start + end - length, length: length))
                }
            }
        }
        for i in spellings.indices where !occurrences[2 * i].isEmpty && !occurrences[2 * i + 1].isEmpty {
            repeated += occurrences[2 * i] + occurrences[2 * i + 1]
        }
        return Array(repeated.sorted { $0.location < $1.location }.prefix(displayLimit))
    }

    package static func pathKey(_ path: String, caseSensitive: Bool) -> String {
        caseSensitive ? path : path.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// Resolve only simple Markdown destinations against names in the explicit folder snapshot.
    /// No URL produced by the manuscript is opened or used for filesystem access.
    package static func unlistedLinks(in outline: ManuscriptOutline, relativeParent: [String], files: Set<String>, caseSensitive: Bool = true) -> [NSRange] {
        var result: [NSRange] = []
        for row in outline.rows where !row.protected && row.body.contains("](") {
            if Task.isCancelled { return [] }
            let text = row.body as NSString
            let masked = ManuscriptInlineCode(row.body).masked(row.body)
            for match in destinations.matches(in: masked, range: NSRange(location: 0, length: text.length)) {
                let range = match.range(at: match.range(at: 1).location == NSNotFound ? 2 : 1)
                let raw = text.substring(with: range)
                guard let url = URLComponents(string: raw), url.scheme == nil, url.host == nil,
                      !url.percentEncodedPath.isEmpty, !url.percentEncodedPath.hasPrefix("/"),
                      !url.percentEncodedPath.hasSuffix("/") else { continue }
                var parts = relativeParent
                var eligible = true
                for encoded in url.percentEncodedPath.split(separator: "/") {
                    guard let part = String(encoded).removingPercentEncoding, !part.contains("/"), !part.contains("\0") else { eligible = false; break }
                    if part == "." { continue }
                    if part == ".." {
                        guard !parts.isEmpty else { eligible = false; break }
                        parts.removeLast()
                    } else if part.hasPrefix(".") { eligible = false; break }
                    else { parts.append(part) }
                }
                guard eligible, let leaf = parts.last, leaf.contains("."),
                      !files.contains(pathKey(parts.joined(separator: "/"), caseSensitive: caseSensitive)) else { continue }
                result.append(NSRange(location: row.line.start + range.location, length: range.length))
                if result.count == displayLimit { return result }
            }
        }
        return result
    }
}
