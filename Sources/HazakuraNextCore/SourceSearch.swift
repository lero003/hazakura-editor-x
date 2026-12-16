import Foundation

package enum SourceSearch {
    package struct Match: Identifiable, Sendable, Equatable {
        package let range: NSRange
        package let line: Int
        package var id: Int { range.location }
    }

    /// Sorted, non-overlapping UTF-16 offsets. The 16 MiB source budget fits in UInt32.
    /// Keep line metadata bounded even when every character matches.
    package struct Highlights: RandomAccessCollection, Sendable, Equatable {
        package fileprivate(set) var offsets: [UInt32] = []
        fileprivate let length: Int
        package var startIndex: Int { 0 }
        package var endIndex: Int { offsets.count }
        package subscript(index: Int) -> NSRange {
            NSRange(location: Int(offsets[index]), length: length)
        }

        package func lowerBound(_ location: Int) -> Int {
            var low = 0, high = endIndex
            while low < high {
                let mid = (low + high) / 2
                if Int(offsets[mid]) < location { low = mid + 1 } else { high = mid }
            }
            return low
        }

        package func initialIndex(from cursor: Int) -> Int? {
            guard !isEmpty else { return nil }
            let index = lowerBound(cursor)
            return index == endIndex ? startIndex : index
        }

        package func intersecting(_ viewport: Range<Int>) -> Slice<Self> {
            self[lowerBound(viewport.lowerBound - length + 1)..<lowerBound(viewport.upperBound)]
        }

        package func range(at location: Int) -> NSRange? {
            let index = lowerBound(location)
            return index < endIndex && self[index].location == location ? self[index] : nil
        }
    }

    package struct Results: Sendable, Equatable {
        package let highlights: Highlights
        package let hasCompleteHighlights: Bool
        package let matches: [Match]
        package let hasMore: Bool
        // Only collected on request for the displayed matches, never the extra replacement matches.
        let displayUTF8Ranges: [Range<Int>]
        // Nil means the full set was not collected; a prefix is never valid for Replace All.
        package let allMatches: [Match]?
    }

    package static let inputByteLimit = 8 * 1_024
    private static let matchLimit = 64
    package static let replacementLimit = 1_024
    // Accept decoded originals (including Japanese encodings) within the recovery budget.
    package static let sourceByteLimit = RecoveryDraft.sourceByteLimit
    private static let cancellationInterval = 4_096

    package static func canSearch(_ query: String) -> Bool {
        let bytes = query.utf8
        return !bytes.isEmpty && bytes.prefix(inputByteLimit + 1).count <= inputByteLimit && !bytes.contains { $0 == 0x0D || $0 == 0x0A }
    }

    /// Literal, single-line input. Empty text deliberately deletes the chosen match.
    package static func canUseReplacement(_ text: String) -> Bool {
        let bytes = text.utf8
        return bytes.prefix(inputByteLimit + 1).count <= inputByteLimit
            && SelectedTextFile.firstUnsupportedControl(in: text) == nil
            && !text.unicodeScalars.contains(where: CharacterSet.newlines.contains)
    }

    package enum Direction: Int, Sendable { case previous = -1, next = 1 }

    /// Searches a read-only snapshot. Returns nil for invalid input or cancellation.
    package static func search(_ query: String, in source: String, collectingForReplacement: Bool = false,
                               collectingDisplayRanges: Bool = false, collectingHighlights: Bool = false,
                               preferredMatch: NSRange? = nil) -> Results? {
        let limit = collectingForReplacement ? replacementLimit : matchLimit
        var highlights = Highlights(length: query.utf16.count)
        var overflow = false
        var matches: [Match] = []
        var displayUTF8Ranges: [Range<Int>] = []
        guard let exhausted = visitMatches(query, in: source, preferredMatch: preferredMatch, visit: { match, utf8Range in
            if collectingHighlights { highlights.offsets.append(UInt32(match.id)) }
            if matches.count == limit {
                overflow = true
                return collectingHighlights
            }
            if !collectingHighlights, matches.count < matchLimit { highlights.offsets.append(UInt32(match.id)) }
            if collectingDisplayRanges, matches.count < matchLimit { displayUTF8Ranges.append(utf8Range) }
            matches.append(match)
            return true
        }) else { return nil }
        let listed = matches.count > matchLimit ? Array(matches.prefix(matchLimit)) : matches
        let hasMore = !exhausted || overflow || matches.count > matchLimit
        return Results(highlights: highlights, hasCompleteHighlights: collectingHighlights || !hasMore,
                       matches: listed, hasMore: hasMore,
                       displayUTF8Ranges: displayUTF8Ranges, allMatches: exhausted && !overflow ? matches : nil)
    }

    /// Find a different match on the same snapshot, wrapping only at the actual end.
    /// Retain at most two matches regardless of how many the document contains.
    package static func adjacentMatch(_ query: String, in source: String, from location: Int,
                                      direction: Direction) -> Match? {
        var candidate: Match?
        var wrapped: Match?
        guard visitMatches(query, in: source, visit: { match, _ in
            switch direction {
            case .next:
                if wrapped == nil { wrapped = match }
                if match.id > location { candidate = match; return false }
            case .previous:
                if match.id < location { candidate = match }
                else if candidate != nil { return false }
                wrapped = match
            }
            return true
        }) != nil, let match = candidate ?? wrapped, match.id != location else { return nil }
        return match
    }

    /// Returns true at end of input, false when the visitor stops, and nil on rejection or cancellation.
    private static func visitMatches(_ query: String, in source: String, preferredMatch: NSRange? = nil,
                                     visit: (Match, Range<Int>) -> Bool) -> Bool? {
        guard !Task.isCancelled, canSearch(query), source.utf8.count <= sourceByteLimit else { return nil }

        return visitLiteralMatches(query, in: source, singleLine: true, preferredMatch: preferredMatch, visit: visit)
    }

    // Confirmed replacement also supports multiline literals. Its caller
    // validates the scope and query budgets and ignores line metadata.
    static func visitLiteralMatches(_ query: String, in source: String, singleLine: Bool = false,
                                    preferredMatch: NSRange? = nil, visit: (Match, Range<Int>) -> Bool) -> Bool? {
        guard !query.isEmpty else { return nil }
        // Reserve a byte-exact selection before accepting a hit that would
        // consume its start. Highlight and replace the same non-overlapping set.
        var anchor: Int?
        if let seed = preferredMatch, seed.length == query.utf16.count, seed.location >= 0,
           seed.location <= source.utf16.count - seed.length,
           let range = Range(seed, in: source), range.lowerBound.samePosition(in: source) != nil,
           range.upperBound.samePosition(in: source) != nil, source[range].utf8.elementsEqual(query.utf8) {
            anchor = seed.location
        }
        let pattern = Array(query.utf8)
        let fallback = prefixTable(for: pattern)
        let matchLength = query.utf16.count
        var storage = source
        storage.makeContiguousUTF8()
        let text = storage
        return storage.withUTF8 { bytes in
            var start = BoundaryCursor(index: text.startIndex)
            var end = start
            var prefixLength = 0
            var utf16Offset = 0
            var line = 1
            var lineStart = 0
            var previous: UInt8 = 0

            for (offset, byte) in bytes.enumerated() {
                if offset.isMultiple(of: cancellationInterval), Task.isCancelled { return nil }
                switch byte {
                case 0x0D:
                    line += 1
                    lineStart = offset + 1
                case 0x0A:
                    if previous != 0x0D { line += 1 }
                    lineStart = offset + 1
                default: break
                }
                previous = byte
                // Count UTF-16 units at each UTF-8 scalar's leading byte.
                if byte & 0xC0 != 0x80 { utf16Offset += byte >= 0xF0 ? 2 : 1 }

                while prefixLength > 0, pattern[prefixLength] != byte {
                    prefixLength = fallback[prefixLength - 1]
                }
                if pattern[prefixLength] == byte { prefixLength += 1 }
                guard prefixLength == pattern.count else { continue }

                let endOffset = offset + 1
                if let anchor, utf16Offset - matchLength < anchor, anchor < utf16Offset {
                    prefixLength = fallback[prefixLength - 1]
                    continue
                }
                if singleLine {
                    // Only skip complete lines for queries without CR or LF.
                    start.advanceToLineStart(lineStart, in: text)
                    end.advanceToLineStart(lineStart, in: text)
                }
                if start.contains(endOffset - pattern.count, in: text), end.contains(endOffset, in: text) {
                    let range = NSRange(location: utf16Offset - matchLength, length: matchLength)
                    guard visit(Match(range: range, line: line), (endOffset - pattern.count)..<endOffset) else {
                        return Task.isCancelled ? nil : false
                    }
                    prefixLength = 0
                } else {
                    // Invalid candidates must not hide an overlapping valid match.
                    prefixLength = fallback[prefixLength - 1]
                }
            }
            return Task.isCancelled ? nil : true
        }
    }

    // KMP fallback lengths keep the raw search linear, including overlapping invalid candidates.
    private static func prefixTable(for pattern: [UInt8]) -> [Int] {
        var table = Array(repeating: 0, count: pattern.count)
        var prefixLength = 0
        for index in 1..<pattern.count {
            while prefixLength > 0, pattern[prefixLength] != pattern[index] {
                prefixLength = table[prefixLength - 1]
            }
            if pattern[prefixLength] == pattern[index] { prefixLength += 1 }
            table[index] = prefixLength
        }
        return table
    }

    // Start/end candidates each advance monotonically. Walk the original String's
    // Character boundaries without rescanning any prefix or storing a document-wide map.
    private struct BoundaryCursor {
        var index: String.Index
        private var offset = 0

        init(index: String.Index) { self.index = index }

        mutating func advanceToLineStart(_ target: Int, in source: String) {
            guard target > offset else { return }
            // The scanner uses the same contiguous UTF-8 storage. Jump by code units,
            // not Characters, to avoid traversing the completed lines again.
            index = source.utf8.index(index, offsetBy: target - offset)
            offset = target
        }

        mutating func contains(_ target: Int, in source: String) -> Bool {
            var nextCheck = offset + SourceSearch.cancellationInterval
            while offset < target {
                if offset >= nextCheck {
                    if Task.isCancelled { return false }
                    nextCheck = offset + SourceSearch.cancellationInterval
                }
                let next = source.index(after: index)
                offset += source.utf8.distance(from: index, to: next)
                index = next
            }
            return offset == target
        }
    }
}
