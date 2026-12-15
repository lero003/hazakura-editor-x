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
}
