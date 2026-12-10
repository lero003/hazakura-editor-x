import Foundation

package enum ManuscriptReplacement {
    package enum Failure: Error { case invalid, tooLarge, timedOut, noMatches }
    package struct Plan {
        package let edit: MarkdownWritingAssist.Edit
        package let count: Int
        package let examples: [String]
    }

    package static func plan(source: String, scope: NSRange, query: String, replacement: String, regex: Bool) throws -> Plan {
        guard !query.isEmpty, query.utf8.count <= 2048, replacement.utf8.count <= 4096,
              let range = Range(scope, in: source) else { throw Failure.invalid }
        let slice = String(source[range])
        guard slice.utf8.count <= ManuscriptOutline.byteLimit else { throw Failure.tooLarge }
        guard let expression = try? NSRegularExpression(pattern: regex ? query : NSRegularExpression.escapedPattern(for: query)) else { throw Failure.invalid }
        let text = slice as NSString
        var output = "", count = 0, copied = 0, bytes = 0
        var examples: [String] = []
        var failure: Failure?
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(600))
        expression.enumerateMatches(in: slice, options: [.reportProgress], range: NSRange(location: 0, length: text.length)) { match, _, stop in
            if ContinuousClock.now >= deadline { failure = .timedOut; stop.pointee = true; return }
            guard let match, Range(match.range, in: slice) != nil else { return }
            guard count < 4096 else { failure = .tooLarge; stop.pointee = true; return }
            // Bound capture expansion before Foundation materializes a repeated capture template.
            if regex && replacement.contains("$") {
                let captureCount = replacement.utf8.filter { $0 == 36 }.count
                let longest = (0..<match.numberOfRanges).map { match.range(at: $0).length }.max() ?? 0
                guard longest * captureCount <= ManuscriptOutline.byteLimit else { failure = .tooLarge; stop.pointee = true; return }
            }
            let value = regex ? expression.replacementString(for: match, in: slice, offset: 0, template: replacement) : replacement
            let unchanged = text.substring(with: NSRange(location: copied, length: match.range.location - copied))
            bytes += unchanged.utf8.count + value.utf8.count
            guard bytes <= ManuscriptOutline.byteLimit else { failure = .tooLarge; stop.pointee = true; return }
            output += unchanged + value
            if examples.count < 40 {
                examples.append(String(text.substring(with: match.range).prefix(80)) + " → " + value.prefix(80))
            }
            copied = match.range.upperBound
            count += 1
        }
        if let failure { throw failure }
        guard count > 0 else { throw Failure.noMatches }
        output += text.substring(from: copied)
        guard output.utf8.count <= ManuscriptOutline.byteLimit else { throw Failure.tooLarge }
        return Plan(edit: .init(range: scope, replacement: output, selectionInReplacement: NSRange(location: 0, length: output.utf16.count)),
                    count: count, examples: examples)
    }
}
