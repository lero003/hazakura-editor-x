import Foundation
import HazakuraNextCore
import Testing

struct ManuscriptEditingTests {
    @Test func tabSkipsTheSeparatorAndAppendsOneRowUsingCRLF() throws {
        let source = "| A | B |\r\n| --- | --- |\r\n| 甲 | 乙 |"
        let text = source as NSString
        let table = try #require(MarkdownTableEditing(source: source, selection: text.range(of: "乙")))
        guard case let .insert(edit) = table.tab(backward: false) else { Issue.record("Expected a row"); return }
        #expect(edit.replacement == "\r\n|   |   |")
        let header = try #require(MarkdownTableEditing(source: source, selection: text.range(of: "B")))
        guard case let .select(next) = header.tab(backward: false) else { Issue.record("Expected a cell"); return }
        #expect(text.substring(with: next) == " 甲 ")
    }

    @Test func alignsMixedWidthJapaneseAndASCIICells() throws {
        let source = "| 名前 | note |\n| --- | --- |\n| A | 桜 |"
        let table = try #require(MarkdownTableEditing(source: source, selection: NSRange(location: 2, length: 0)))
        let edit = try #require(table.align())
        #expect(edit.replacement == "| 名前 | note |\n| ---- | ---- |\n| A    | 桜   |")
    }

    @Test func regexPreviewIsRestrictedToTheSelectionAndExpandsCaptures() throws {
        let source = "章1\r\n章2\r\n章3"
        let scope = (source as NSString).range(of: "章2\r\n章3")
        let plan = try ManuscriptReplacement.plan(source: source, scope: scope, query: #"章(\d)"#, replacement: "第$1章", regex: true)
        #expect(plan.count == 2)
        #expect((source as NSString).replacingCharacters(in: plan.edit.range, with: plan.edit.replacement) == "章1\r\n第2章\r\n第3章")
    }

    @Test func formatsOnlyProseAndExpandsToNestedBrackets() throws {
        let source = "# 見出し\n｜桜《さくら》\n```\n｜例《れい》\n```"
        let outline = try #require(ManuscriptOutline(source))
        let edit = try #require(outline.format(.ruby, selection: NSRange(location: 0, length: 0)))
        #expect(edit.replacement == "# 見出し\n<ruby>桜<rt>さくら</rt></ruby>\n```\n｜例《れい》\n```")
        let sentence = "今日は「赤い桜」を見た。次の文。"
        let word = (sentence as NSString).range(of: "桜")
        #expect(ManuscriptSelection.expand(in: sentence, selection: word, word: word) == (sentence as NSString).range(of: "赤い桜"))
    }
}
