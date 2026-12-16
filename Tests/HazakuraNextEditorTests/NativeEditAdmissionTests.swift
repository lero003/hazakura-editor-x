import Foundation
import HazakuraNextCore
import Testing
@testable import HazakuraNextEditor

struct NativeEditAdmissionTests {
    @Test func nativeBoundsAreConservativeAcrossBufferAndParagraphBoundaries() throws {
        let limit = EditorSourceAdmission.maximumParagraphBytes
        let manyLines = EditorSourceAdmission.maximumLineCount
        for source in [
            "短文か\u{3099}🌸\r\n",
            String(repeating: String(repeating: "あ", count: 4095) + "\r\n", count: 70),
            String(repeating: "あ", count: limit / 3) + "x",
            String(repeating: "あ", count: limit / 3) + "\u{2028}\n次",
            String(repeating: "x", count: limit) + "\u{0085}\n末尾",
            String(repeating: "\r\n", count: manyLines - 1),
            String(repeating: "\u{2029}", count: manyLines),
            String(repeating: "a", count: limit + 1) + "\n"
        ] {
            let bound = NativeEditAdmission.lineUpperBound(in: NSMutableString(string: source))
            if let exact = EditorSourceAdmission.admittedLineCount(in: source) {
                let count = try #require(bound)
                #expect(count >= exact && count <= manyLines)
            } else {
                #expect(bound == nil)
            }
        }
    }

    @Test func smallEditProofPreservesLimitsAtTheLastPermittedLine() throws {
        let source = String(repeating: "\n", count: EditorSourceAdmission.maximumLineCount - 2)
        let input = try admittedSource(source)
        let end = NSRange(location: input.length, length: 0)
        expectEdit(in: input, range: end, replacement: "\u{2028}")
        expectEdit(in: input, range: end, replacement: "\u{0085}\u{2029}", rejection: .tooManyLines)
    }

    @Test func joiningParagraphsAtTheExactByteLimitAgreesWithAFullScan() throws {
        let half = String(repeating: "日", count: EditorSourceAdmission.maximumParagraphBytes / 6)
        let left = half + "🙂"
        let seam = "\r\n中\u{2029}"
        let offset = left.utf16.count
        for extra in ["", "x"] {
            let source = left + seam + extra + half
            let input = try admittedSource(source)
            let join = NSRange(location: offset, length: seam.utf16.count)
            expectEdit(in: input, range: join, replacement: "",
                       rejection: extra.isEmpty ? nil : .paragraphTooLong)
            // Leave the CR behind, or keep PS. Both still separate the two ends.
            expectEdit(in: input, range: NSRange(location: offset + 1, length: join.length - 1), replacement: "")
            expectEdit(in: input, range: NSRange(location: offset, length: join.length - 1), replacement: "")
        }
    }

    @Test func deletingAcrossParagraphsKeepsSoftBreaksInTheByteBudget() throws {
        let part = String(repeating: "あ", count: 175_000)
        let source = part + "\u{2028}\r\n中\n\u{0085}" + part
        let input = try admittedSource(source)
        expectEdit(in: input, range: NSRange(location: 175_001, length: 4),
                   replacement: "", rejection: .paragraphTooLong)
        expectEdit(in: input, range: NSRange(location: 175_002, length: 3), replacement: "")
    }

    @Test(arguments: ["\r", "\n", "\r\n", "\u{0085}", "\u{2028}", "\u{2029}"])
    func ordinaryInsertionRespectsSoftAndHardBreaks(_ separator: String) {
        let prefix = String(repeating: "a", count: EditorSourceAdmission.maximumParagraphBytes - separator.utf8.count)
        let source = prefix + separator
        let location = source.utf16.count
        let expected = EditorSourceAdmission.rejection(for: source + "日")
        let decision = NativeEditAdmission.check(source as NSString,
            ranges: [NSRange(location: location, length: 0)], replacements: ["日"], sourceIsAdmitted: true)
        switch decision {
        case .allowed: #expect(expected == nil)
        case .overLimit(let reason): #expect(expected == reason)
        case .invalidRanges: Issue.record("A valid insertion point was refused as an invalid range.")
        }
    }

    @Test
    func checksDisjointReplacementsTogetherAndInSourceOrder() {
        let source = String(repeating: "a", count: EditorSourceAdmission.maximumParagraphBytes - 1) as NSString
        let ranges = [NSRange(location: 10, length: 0), NSRange(location: 1, length: 0)]
        let decision = NativeEditAdmission.check(source, ranges: ranges, replacements: ["b", "c"],
                                                 sourceIsAdmitted: true)
        guard case .overLimit(.paragraphTooLong) = decision else {
            Issue.record("Two individually admissible insertions exceed the limit together.")
            return
        }
    }

    @Test
    func splitsAndJoinsShortParagraphsInTenMiBSource() throws {
        let paragraph = String(repeating: "界", count: 41) + "🙂\n"
        let source = String(repeating: paragraph, count: 81_920)
        let byteCount = source.utf8.count
        try #require(byteCount == 10 * 1024 * 1024)
        let admitted = try admittedSource(source)
        let paragraphLength = paragraph.utf16.count
        let midpoint = paragraphLength * 40_960
        expectEdit(in: admitted, range: NSRange(location: midpoint + 12, length: 0), replacement: "\n")
        expectEdit(in: admitted, range: NSRange(location: midpoint + paragraphLength - 1, length: 1), replacement: "")
    }

    @Test(arguments: ["\n", "\r", "\r\n"])
    func hardBreakFastPathAgreesWithFullScanAtCRLFSeams(_ insertion: String) throws {
        let source = "一\r\n🌸\u{2028}二\u{0085}\u{2029}三"
        let bound = try #require(EditorSourceAdmission.admittedLineCount(in: source))
        #expect(bound == 5)
        for position in 0...source.utf16.count {
            let point = NSRange(location: position, length: 0)
            let check = NativeEditAdmission.check(source as NSString, ranges: [point], replacements: [insertion],
                                                  sourceIsAdmitted: true, lineCountUpperBound: bound)
            if position == 4 {
                guard case .invalidRanges = check else { Issue.record("Split a surrogate pair"); return }
            } else {
                guard case .allowed = check else { Issue.record("Rejected valid break"); return }
                let proposed = (source as NSString).replacingCharacters(in: point, with: insertion)
                #expect(EditorSourceAdmission.rejection(for: proposed) == nil)
            }
        }
    }

    @Test
    func refusesToSplitCRLFAtTheLineLimit() throws {
        let prefix = String(repeating: "行\n", count: EditorSourceAdmission.maximumLineCount - 2) + "前\r"
        let source = try admittedSource(prefix + "\n後")
        expectEdit(in: source, range: NSRange(location: prefix.utf16.count, length: 0), replacement: "間",
                   rejection: .tooManyLines)
    }

    @Test(arguments: ["", "\n\r"])
    func allowsFormingCRLFAcrossEditSeamsAtTheLineLimit(_ replacement: String) throws {
        let prefix = String(repeating: "行\n", count: EditorSourceAdmission.maximumLineCount - 3) + "前\r"
        let source = try admittedSource(prefix + "間\n後")
        // Deleting 間 joins the two original breaks; replacing it with LF+CR forms one CRLF at each seam.
        expectEdit(in: source, range: NSRange(location: prefix.utf16.count, length: 1), replacement: replacement)
    }

    @Test
    func countsTheFinalEmptyLineAtTheLimit() throws {
        let belowLimit = String(repeating: "行\n", count: EditorSourceAdmission.maximumLineCount - 2)
        let before = try admittedSource(belowLimit)
        expectEdit(in: before, range: NSRange(location: before.length, length: 0), replacement: "\n")

        let atLimit = try admittedSource(belowLimit + "\n")
        expectEdit(in: atLimit, range: NSRange(location: atLimit.length, length: 0), replacement: "\n",
                   rejection: .tooManyLines)
    }

    @Test(arguments: [0, 1])
    func deletingNewlineRespectsTheJoinedParagraphByteLimit(_ extraBytes: Int) throws {
        let repetitions = EditorSourceAdmission.maximumParagraphBytes / 8
        let left = String(repeating: "界a", count: repetitions)
        let right = String(repeating: "🙂", count: repetitions) + String(repeating: "b", count: extraBytes)
        let source = try admittedSource(left + "\n" + right)
        expectEdit(in: source, range: NSRange(location: left.utf16.count, length: 1), replacement: "",
                   rejection: extraBytes == 0 ? nil : .paragraphTooLong)
    }

    private func admittedSource(_ source: String, sourceLocation: SourceLocation = #_sourceLocation) throws -> NSString {
        let rejection = EditorSourceAdmission.rejection(for: source)
        try #require(rejection == nil, sourceLocation: sourceLocation)
        return source as NSString
    }

    private func expectEdit(in source: NSString, range: NSRange, replacement: String,
                            rejection: EditorSourceAdmission.Rejection? = nil,
                            sourceLocation: SourceLocation = #_sourceLocation) {
        let proposed = source.replacingCharacters(in: range, with: replacement)
        let canonical = EditorSourceAdmission.rejection(for: proposed)
        #expect(canonical == rejection, sourceLocation: sourceLocation)
        let decision = NativeEditAdmission.check(source, ranges: [range], replacements: [replacement],
                                                 sourceIsAdmitted: true)
        switch decision {
        case .allowed: #expect(canonical == nil, sourceLocation: sourceLocation)
        case .overLimit(let reason): #expect(canonical == reason, sourceLocation: sourceLocation)
        case .invalidRanges: Issue.record("A valid scalar-aligned edit was refused.", sourceLocation: sourceLocation)
        }
    }

    @Test
    func refusesARangeInsideASurrogatePair() {
        let source = "前🙂後" as NSString
        let decision = NativeEditAdmission.check(source,
            ranges: [NSRange(location: 2, length: 1)], replacements: [""], sourceIsAdmitted: true)
        guard case .invalidRanges = decision else {
            Issue.record("An edit must not split a Unicode scalar.")
            return
        }
    }

    @Test(arguments: [unichar(0xD800), unichar(0xDC00)])
    func countsUnpairedSurrogatesAsThreeUTF8BytesInLocalFallback(_ unpaired: unichar) {
        let prefix = String(repeating: "a", count: EditorSourceAdmission.maximumParagraphBytes - 4)
        let mutable = NSMutableString(string: prefix)
        var codeUnit = unpaired
        mutable.append(NSString(characters: &codeUnit, length: 1) as String)
        // prefix (limit - 4) + unpaired surrogate (3 bytes U+FFFD) = limit - 1 bytes.
        let end = NSRange(location: mutable.length, length: 0)
        guard case .allowed = NativeEditAdmission.check(mutable, ranges: [end], replacements: ["b"], sourceIsAdmitted: true) else {
            Issue.record("Expected 1-byte ASCII insertion to fit at limit.")
            return
        }
        guard case .overLimit(.paragraphTooLong) = NativeEditAdmission.check(mutable, ranges: [end], replacements: ["bc"], sourceIsAdmitted: true) else {
            Issue.record("Expected 2-byte insertion to exceed limit by 1 byte.")
            return
        }
    }
}

extension NativeEditAdmissionTests {
    @Test func localAndDisjointEditsCannotCrossRecoveryBudget() throws {
        let line = String(repeating: "a", count: 1023) + "\n"
        let budget = EditorSourceAdmission.maximumEditBytes
        let source = String(repeating: line, count: budget / 1024)
        let full = source as NSString
        let start = NSRange(location: 0, length: 0)
        let end = NSRange(location: full.length, length: 0)
        for (ranges, replacements) in [([end], ["日"]), ([end], ["\r"]), ([start, end], ["a", "b"])] {
            guard case .overLimit(.recoveryCapacityExceeded) = NativeEditAdmission.check(
                full, ranges: ranges, replacements: replacements, sourceIsAdmitted: true,
                lineCountUpperBound: budget / 1024 + 1, sourceByteUpperBound: budget
            ) else { Issue.record("Edit would leave the latest draft without recovery"); continue }
        }
        guard case .allowed = NativeEditAdmission.check(full, ranges: [.init(location: 0, length: 3)],
                                                        replacements: ["日"], sourceIsAdmitted: true) else {
            Issue.record("An exact fit should be accepted")
            return
        }
        let larger = source + "超過"
        #expect(EditorSourceAdmission.rejection(for: larger) == nil)
        #expect(EditorSourceAdmission.rejection(for: larger, editing: budget) == .recoveryCapacityExceeded)
        #expect(EditorSourceAdmission.rejection(for: source + "超", editing: larger.utf8.count) == nil)
    }
}
