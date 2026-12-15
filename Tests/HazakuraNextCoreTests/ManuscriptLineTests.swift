import Foundation
import HazakuraNextCore
import Testing

struct ManuscriptLineTests {
    @Test func movesAWholeSelectionWithoutAddingAFinalNewline() throws {
        let source = "前\r\n甲👩‍💻\r\n乙\r\n後"
        let text = source as NSString
        let selection = text.range(of: "甲👩‍💻\r\n乙")
        let edit = try #require(LineOperation.down.plan(source, selection: selection))
        #expect(text.replacingCharacters(in: edit.range, with: edit.replacement) == "前\r\n後\r\n甲👩‍💻\r\n乙")
        #expect((edit.replacement as NSString).substring(with: edit.selectionInReplacement) == "甲👩‍💻\r\n乙")
    }

    @Test func insertsBlankAboveAndDuplicatesFinalEmptyLine() throws {
        let source = "前\r\n後"
        let blank = try #require(LineOperation.blankAbove.plan(source, selection: NSRange(location: 4, length: 0)))
        #expect((source as NSString).replacingCharacters(in: blank.range, with: blank.replacement) == "前\r\n\r\n後")
        let duplicate = try #require(LineOperation.duplicate.plan("前\r\n", selection: NSRange(location: 3, length: 0)))
        #expect(duplicate.replacement == "\r\n")
    }

    @Test func completesANewFenceAtEOFWithTheLocalLineEnding() throws {
        let source = "原稿\r\n```swift"
        let edit = try #require(MarkdownWritingAssist.planNewline(in: source, at: source.endIndex))
        #expect(edit.replacement == "\r\n\r\n```")
        #expect(edit.selectionInReplacement.location == 2)
        let closed = "```swift\n本文\n```"
        #expect(MarkdownWritingAssist.planNewline(in: closed, at: closed.endIndex) == nil)
    }
}
