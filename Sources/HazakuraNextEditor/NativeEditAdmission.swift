import Foundation
import HazakuraNextCore

/// Checks AppKit's proposed edit before it can enter the text storage or Undo.
enum NativeEditAdmission {
    enum Decision {
        case allowed
        case invalidRanges
        case overLimit(EditorSourceAdmission.Rejection)
    }

    private static let lineBreaks = CharacterSet(charactersIn: "\r\n\u{0085}\u{2028}\u{2029}")

    /// A UTF-16 unit contributes at most three UTF-8 bytes and one line break.
    /// A conservative proof avoids bridging a large AppKit buffer to Swift on
    /// first input. If it cannot prove both budgets, use the exact validator.
    static func lineUpperBound(in source: NSString) -> Int? {
        let length = source.length
        let maxUnits = EditorSourceAdmission.maximumParagraphBytes / 3
        if length < EditorSourceAdmission.maximumLineCount, length <= maxUnits { return length + 1 }
        let bound = withUnsafeTemporaryAllocation(of: unichar.self, capacity: 4096) { buffer -> Int? in
            var lines = 1
            var paragraph = 0
            var start = 0
            while start < length {
                let count = min(buffer.count, length - start)
                source.getCharacters(buffer.baseAddress!, range: NSRange(location: start, length: count))
                for unit in buffer.prefix(count) {
                    switch unit {
                    case 0x0A, 0x0D, 0x2029:
                        // Counting CRLF twice only overestimates the number of lines.
                        guard paragraph <= maxUnits else { return nil }
                        lines += 1
                        paragraph = 0
                    case 0x85, 0x2028:
                        lines += 1
                        paragraph += 1
                    default: paragraph += 1
                    }
                }
                guard lines <= EditorSourceAdmission.maximumLineCount, paragraph <= maxUnits else { return nil }
                start += count
            }
            return lines
        }
        return bound ?? EditorSourceAdmission.admittedLineCount(in: source as String)
    }

    static func check(_ source: NSString, ranges: [NSRange], replacements: [String],
                      sourceIsAdmitted: Bool, lineCountUpperBound: Int? = nil,
                      sourceByteUpperBound: Int? = nil) -> Decision {
        guard !ranges.isEmpty, ranges.count == replacements.count else { return .invalidRanges }
        let edits = zip(ranges, replacements).sorted { $0.0.location < $1.0.location }
        var lowerBound = 0
        var lastLocation: Int?
        for (range, _) in edits {
            guard range.location >= lowerBound, range.location <= source.length,
                  range.length >= 0, range.length <= source.length - range.location,
                  range.location != lastLocation,
                  isScalarBoundary(range.location, in: source),
                  isScalarBoundary(NSMaxRange(range), in: source) else { return .invalidRanges }
            lowerBound = NSMaxRange(range)
            lastLocation = range.location
        }
        if replacements.contains(where: { SelectedTextFile.firstUnsupportedControl(in: $0) != nil }) {
            return .overLimit(.unsupportedControl)
        }
        if edits.count == 1, let (range, replacement) = edits.first {
            let retained = source.length - range.length
            let safeUnits = min(EditorSourceAdmission.maximumParagraphBytes / 3,
                                EditorSourceAdmission.maximumLineCount - 1)
            if retained <= safeUnits, replacement.utf16.count <= safeUnits - retained {
                return .allowed
            }
        }
        // Local paragraph and line checks cannot prove that the entire revision
        // will fit in recovery. Use exact byte counts only near that boundary.
        let inserted = replacements.reduce(0) { $0 + $1.utf8.count }
        let bound = min(sourceByteUpperBound ?? Int.max, source.length * 3)
        if inserted > 0, bound > EditorSourceAdmission.maximumEditBytes - inserted {
            let bytes = utf8ByteCount(of: NSRange(location: 0, length: source.length), in: source)
            let removed = ranges.reduce(0) { $0 + utf8ByteCount(of: $1, in: source) }
            guard EditorSourceAdmission.permitsEdit(from: bytes, to: bytes - removed + inserted) else {
                return .overLimit(.recoveryCapacityExceeded)
            }
        }
        if sourceIsAdmitted, edits.count == 1, let (range, replacement) = edits.first {
            // A hard break inserted at a scalar boundary cannot enlarge a paragraph.
            // Allow an extra line for a possible split of an existing CRLF.
            if range.length == 0, let lineCountUpperBound,
               lineCountUpperBound <= EditorSourceAdmission.maximumLineCount - 2,
               replacement == "\n" || replacement == "\r" || replacement == "\r\n" {
                return .allowed
            }
            if let result = checkLocalEdit(source, range: range, replacement: replacement) {
                return result
            }
            // Backspace across a break (or deleting a selection spanning many
            // paragraphs) joins only the two surviving ends. Removing units
            // cannot increase the line count, even at a CRLF boundary.
            if replacement.isEmpty, range.length > 0 {
                var start = 0
                var end = 0
                source.getParagraphStart(&start, end: nil, contentsEnd: nil,
                                         for: NSRange(location: range.location, length: 0))
                source.getParagraphStart(nil, end: nil, contentsEnd: &end,
                                         for: NSRange(location: range.upperBound, length: 0))
                if start <= range.location, end >= range.upperBound,
                   end - start - range.length <= EditorSourceAdmission.maximumParagraphBytes / 3 {
                    return .allowed
                }
            }
        }
        // Structural edits can change the line count or join paragraphs. Scan the
        // proposed source as slices, not as a newly allocated document.
        let buffer = source as String
        let utf16 = buffer.utf16
        let scalars = buffer.unicodeScalars
        var parts: [String.UnicodeScalarView.SubSequence] = []
        var end = scalars.startIndex
        var utf16Offset = 0
        for (range, replacement) in edits {
            let first = utf16.index(end, offsetBy: range.location - utf16Offset)
            let last = utf16.index(first, offsetBy: range.length)
            guard let start = first.samePosition(in: scalars), let nextEnd = last.samePosition(in: scalars) else {
                return .invalidRanges
            }
            parts.append(scalars[end..<start])
            parts.append(replacement.unicodeScalars[...])
            end = nextEnd
            utf16Offset = NSMaxRange(range)
        }
        parts.append(scalars[end...])
        return result(for: EditorSourceAdmission.rejection(inParts: parts))
    }

    private static func checkLocalEdit(_ source: NSString, range: NSRange, replacement: String) -> Decision? {
        guard replacement.rangeOfCharacter(from: lineBreaks) == nil,
              source.rangeOfCharacter(from: lineBreaks, range: range).location == NSNotFound else { return nil }
        // Inserting at this seam can turn one CRLF into two line breaks even
        // though the insertion does not itself contain a separator.
        if range.length == 0, range.location > 0, range.location < source.length,
           source.character(at: range.location - 1) == 0x0D, source.character(at: range.location) == 0x0A {
            return nil
        }
        var start = 0
        var end = 0
        // Foundation paragraph boundaries (CR, LF, CRLF, PS) match the budget;
        // its line boundaries would split NEL and LS into separate segments.
        source.getParagraphStart(&start, end: nil, contentsEnd: &end,
                                 for: NSRange(location: range.location, length: 0))
        guard start <= range.location, end >= NSMaxRange(range) else { return nil }
        let prefixRange = NSRange(location: start, length: range.location - start)
        let suffixRange = NSRange(location: NSMaxRange(range), length: end - NSMaxRange(range))
        let limit = EditorSourceAdmission.maximumParagraphBytes
        guard prefixRange.length + suffixRange.length <= limit else { return .overLimit(.paragraphTooLong) }
        if prefixRange.length + suffixRange.length <= limit / 3,
           replacement.utf8.count <= limit - 3 * (prefixRange.length + suffixRange.length) {
            return .allowed
        }
        let prefixBytes = utf8ByteCount(of: prefixRange, in: source)
        let suffixBytes = utf8ByteCount(of: suffixRange, in: source)
        let remaining = limit - prefixBytes - suffixBytes
        return remaining >= 0 && replacement.utf8.count <= remaining ? .allowed : .overLimit(.paragraphTooLong)
    }

    private static func utf8ByteCount(of range: NSRange, in source: NSString) -> Int {
        guard range.length > 0 else { return 0 }
        var usedByteCount: CFIndex = 0
        let converted = CFStringGetBytes(
            source as CFString,
            CFRange(location: range.location, length: range.length),
            CFStringBuiltInEncodings.UTF8.rawValue,
            0,
            false,
            nil,
            0,
            &usedByteCount
        )
        if converted == range.length {
            return usedByteCount
        }
        // Fallback for unpaired UTF-16 surrogates, which UTF-8 replaces with 3-byte U+FFFD.
        let chunkCapacity = 4_096
        var total = 0
        var prevWasHigh = false
        withUnsafeTemporaryAllocation(of: unichar.self, capacity: chunkCapacity) { buffer in
            var offset = range.location
            let end = NSMaxRange(range)
            while offset < end {
                let count = min(chunkCapacity, end - offset)
                source.getCharacters(buffer.baseAddress!, range: NSRange(location: offset, length: count))
                for i in 0..<count {
                    let u = buffer[i]
                    if prevWasHigh {
                        if (0xDC00...0xDFFF).contains(u) {
                            total += 4
                            prevWasHigh = false
                            continue
                        }
                        total += 3
                        prevWasHigh = false
                    }
                    if u < 0x80 {
                        total += 1
                    } else if u < 0x800 {
                        total += 2
                    } else if (0xD800...0xDBFF).contains(u) {
                        prevWasHigh = true
                    } else {
                        total += 3
                    }
                }
                offset += count
            }
        }
        if prevWasHigh { total += 3 }
        return total
    }

    private static func isScalarBoundary(_ index: Int, in source: NSString) -> Bool {
        guard index > 0, index < source.length else { return true }
        return !(0xD800...0xDBFF).contains(source.character(at: index - 1))
            || !(0xDC00...0xDFFF).contains(source.character(at: index))
    }

    private static func result(for rejection: EditorSourceAdmission.Rejection?) -> Decision {
        rejection.map(Decision.overLimit) ?? .allowed
    }
}
