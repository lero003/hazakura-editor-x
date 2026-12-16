import Foundation

package enum ManuscriptReplacement {
    package enum Failure: Error { case invalid, tooLarge, timedOut, incomplete, noMatches }
    package struct Plan {
        package let edit: MarkdownWritingAssist.Edit
        package let count: Int
        package let examples: [String]
    }

    package static func plan(source: String, scope: NSRange, query: String, replacement: String, regex: Bool, selection: NSRange? = nil) throws -> Plan {
        guard !query.isEmpty, query.utf8.count <= 2048, replacement.utf8.count <= 4096,
              SelectedTextFile.firstUnsupportedControl(in: replacement) == nil,
              let range = Range(scope, in: source), range.lowerBound.samePosition(in: source) != nil,
              range.upperBound.samePosition(in: source) != nil else { throw Failure.invalid }
        let slice = String(source[range])
        guard slice.utf8.count <= ManuscriptOutline.byteLimit else { throw Failure.tooLarge }
        let text = slice as NSString
        var output = "", count = 0, copied = 0, bytes = 0
        let original = selection ?? scope
        // Track a partial selection through whole-draft replacements. A bare caret keeps its offset.
        let tracksSelection = original.length > 0 && original != scope && NSIntersectionRange(original, scope) == original
        var lower = original.location - scope.location
        var upper = original.upperBound - scope.location
        var utf16Delta = 0
        var examples: [String] = []
        var failure: Failure?
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(600))
        func append(_ range: NSRange, value: String) {
            guard count < 4096 else { failure = .tooLarge; return }
            guard SelectedTextFile.firstUnsupportedControl(in: value) == nil else { failure = .invalid; return }
            let unchanged = text.substring(with: NSRange(location: copied, length: range.location - copied))
            bytes += unchanged.utf8.count + value.utf8.count
            guard bytes <= ManuscriptOutline.byteLimit else { failure = .tooLarge; return }
            if tracksSelection {
                let difference = value.utf16.count - range.length
                func mapped(_ old: Int, current: Int, isEnd: Bool) -> Int {
                    if old >= range.upperBound { return current + difference }
                    if old > range.location { return range.location + utf16Delta + (isEnd ? value.utf16.count : 0) }
                    return current
                }
                lower = mapped(original.location - scope.location, current: lower, isEnd: false)
                upper = mapped(original.upperBound - scope.location, current: upper, isEnd: true)
                utf16Delta += difference
            }
            output += unchanged + value
            if examples.count < 40 {
                examples.append(String(text.substring(with: range).prefix(80)) + " → " + value.prefix(80))
            }
            copied = range.upperBound
            count += 1
        }

        if regex {
            guard let expression = try? NSRegularExpression(pattern: query, options: [.anchorsMatchLines]) else {
                throw Failure.invalid
            }
            let captures = replacement.utf8.filter { $0 == 36 }.count
            var start = 0
            var boundary = slice.startIndex
            while failure == nil {
                var completed = false
                var restart: Int?
                let options: NSRegularExpression.MatchingOptions = [
                    .reportProgress, .reportCompletion, .withTransparentBounds, .withoutAnchoringBounds
                ]
                expression.enumerateMatches(in: slice, options: options,
                                            range: NSRange(location: start, length: text.length - start)) { match, flags, stop in
                    if flags.contains(.internalError) || Task.isCancelled {
                        failure = .incomplete
                        stop.pointee = true
                        return
                    }
                    if ContinuousClock.now >= deadline {
                        failure = .timedOut
                        stop.pointee = true
                        return
                    }
                    if flags.contains(.completed) { completed = true }
                    guard let match else { return }
                    guard let span = Range(match.range, in: slice),
                          span.lowerBound.samePosition(in: slice) != nil,
                          span.upperBound.samePosition(in: slice) != nil else {
                        // ICU has consumed a partial character. Retry only when it
                        // skipped another possible start. Keep the original anchors,
                        // lookaround context and time budget across all passes.
                        guard match.range.length > 0 else { return }
                        let invalid = String.Index(utf16Offset: match.range.location, in: slice)
                        while boundary <= invalid, boundary < slice.endIndex {
                            slice.formIndex(after: &boundary)
                        }
                        let next = boundary.utf16Offset(in: slice)
                        if next < match.range.upperBound {
                            restart = next
                            stop.pointee = true
                        }
                        return
                    }
                    // Bound capture expansion before materializing a repeated capture template.
                    if captures > 0 {
                        let longest = (0..<match.numberOfRanges).map { match.range(at: $0).length }.max() ?? 0
                        guard longest * captures <= ManuscriptOutline.byteLimit else {
                            failure = .tooLarge
                            stop.pointee = true
                            return
                        }
                    }
                    append(match.range, value: expression.replacementString(for: match, in: slice, offset: 0, template: replacement))
                    if failure != nil { stop.pointee = true }
                }
                if let restart, restart > start {
                    start = restart
                } else {
                    if !completed && failure == nil { failure = .incomplete }
                    break
                }
            }
        } else {
            let seed = tracksSelection ? NSRange(location: lower, length: original.length) : nil
            let finished = SourceSearch.visitLiteralMatches(query, in: slice, preferredMatch: seed) { hit, _ in
                append(hit.range, value: replacement)
                return failure == nil
            }
            if finished != true && failure == nil { failure = .incomplete }
        }
        if let failure { throw failure }
        guard count > 0 else { throw Failure.noMatches }
        output += text.substring(from: copied)
        guard output.utf8.count <= ManuscriptOutline.byteLimit else { throw Failure.tooLarge }
        let proposed: NSRange
        if tracksSelection && upper > lower {
            proposed = NSRange(location: lower, length: upper - lower)
        } else {
            let position = tracksSelection ? NSRange(location: lower + scope.location, length: 0) : original
            proposed = MarkdownWritingAssist.Edit.formatted(range: scope, replacement: output,
                                                            originalSelection: position).selectionInReplacement
        }
        let edit = validatedEdit(source: source, scope: scope, range: range, output: output, selection: proposed)
        return Plan(edit: edit, count: count, examples: examples)
    }

    // At either join a combining mark, emoji or CRLF can erase a boundary.
    // Only expand the native edit when a selection must cross that join.
    private static func validatedEdit(source: String, scope: NSRange, range: Range<String.Index>,
                                      output: String, selection: NSRange) -> MarkdownWritingAssist.Edit {
        let result = source.replacingCharacters(in: range, with: output)
        let start = scope.location + selection.location
        let end = start + selection.length
        if String.Index(utf16Offset: start, in: result).samePosition(in: result) != nil,
           String.Index(utf16Offset: end, in: result).samePosition(in: result) != nil {
            return .init(range: scope, replacement: output, selectionInReplacement: selection)
        }
        var low = 0, high = 0
        for character in result {
            if high <= start { low = high }
            if high >= end { break }
            high += character.utf16.count
        }
        let adjusted = NSRange(location: selection.length == 0 ? high : low, length: selection.length == 0 ? 0 : high - low)
        return .init(range: NSRange(source.startIndex..., in: source), replacement: result, selectionInReplacement: adjusted)
    }
}
