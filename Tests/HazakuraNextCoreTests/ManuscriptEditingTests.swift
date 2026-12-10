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
        #expect(text.substring(with: next) == "甲")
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

extension ManuscriptEditingTests {
    @Test func tidyingAnInlineCodeHeadingUsesPrecedingContextAndWholeIntersectingLines() throws {
        let source = "# 章\r\n### `API  V2`  概要\r\n#### 詳細\r\n    \r\n\t\r\n次"
        let chosen = (source as NSString).range(of: "API  V2`  概要\r\n#### 詳")
        let outline = try #require(ManuscriptOutline(source))
        let selection = try #require(outline.tidy(selection: chosen))
        #expect(selection.replacement == "## `API  V2` 概要\r\n### 詳細\r\n")
        let all = try #require(outline.tidy(selection: NSRange(location: 3, length: 0)))
        #expect(all.replacement == "# 章\r\n## `API  V2` 概要\r\n### 詳細\r\n\r\n次")
        #expect(all.selectionInReplacement == NSRange(location: 3, length: 0))
    }

    @Test func nestedListRubyAndNumberedProseKeepMarkdownSyntax() throws {
        let source = "- 親\n    - `｜例《れい》` ｜桜《さくら》\n2026年\n1. 項\n___"
        let outline = try #require(ManuscriptOutline(source))
        let caret = NSRange(location: 0, length: 0)
        let ruby = try #require(outline.format(.ruby, selection: caret))
        #expect(ruby.replacement.contains("    - `｜例《れい》` <ruby>桜<rt>さくら</rt></ruby>"))
        let indent = try #require(outline.format(.indent, selection: caret))
        #expect(indent.replacement.hasSuffix("\n　2026年\n1. 項\n___"))
        #expect(indent.selectionInReplacement == caret)
    }

    @Test func tableTabAndAlignmentPreserveIndentCodeAndOuterPadding() throws {
        let source = "  | A | `B` |  \r\n  | --- | --- | \r\n  | `a|b` |     |"
        let text = source as NSString
        let table = try #require(MarkdownTableEditing(source: source, selection: text.range(of: "`B`")))
        guard case let .select(cell) = table.tab(backward: false) else { Issue.record("Missing cell"); return }
        #expect(text.substring(with: cell) == "`a|b`")
        let body = try #require(MarkdownTableEditing(source: source, selection: cell))
        guard case let .select(blank) = body.tab(backward: false) else { Issue.record("Missing blank"); return }
        #expect(blank == NSRange(location: text.length - 4, length: 0))
        #expect(try #require(body.align()).replacement.hasPrefix("  | A     | `B` |  \r\n"))
    }

    @Test func multilineRegexAndCaretRemainUsableAfterWholeDraftReplacement() throws {
        let source = "甲\r\n乙\n丙"
        let caret = NSRange(location: 3, length: 0)
        let plan = try ManuscriptReplacement.plan(source: source, scope: NSRange(source.startIndex..., in: source),
            query: "^", replacement: "# ", regex: true, selection: caret)
        #expect(plan.edit.replacement == "# 甲\r\n# 乙\n# 丙")
        #expect(plan.edit.selectionInReplacement == caret)
        #expect(plan.count == 3)
        let selected = (source as NSString).range(of: "乙")
        let changed = try ManuscriptReplacement.plan(source: source, scope: NSRange(source.startIndex..., in: source),
            query: "[甲乙]", replacement: "春桜", regex: true, selection: selected)
        #expect(changed.edit.selectionInReplacement == NSRange(location: 4, length: 2))
    }

    @Test func laterBalancedFencesDoNotSuppressANewOpener() throws {
        for opening in ["```swift", "```"] {
            let source = "```swift\n\n本文\n" + opening + "\na\n```"
            let caret = try #require(source.firstIndex(of: "\n"))
            #expect(MarkdownWritingAssist.planNewline(in: source, at: caret)?.replacement == "\n\n```")
        }
        let closed = "```swift\nbody\n```\n```js\nx\n```"
        #expect(MarkdownWritingAssist.planNewline(in: closed, at: try #require(closed.firstIndex(of: "\n"))) == nil)
        let url = "https://old.example"
        #expect(MarkdownWritingAssist.linkPaste(url: "https://new.example", in: url, selection: NSRange(url.startIndex..., in: url)) == nil)
    }

    @Test func linkCheckIgnoresCodeExamplesAndRecognizesCanonicalFilenames() throws {
        let source = "[`README.md`](missing.md) `[x](example.md)` ![図](がぞう.png) [章](FILE.md)"
        let outline = try #require(ManuscriptOutline(source))
        let paths = Set(["がぞう.png".decomposedStringWithCanonicalMapping, "file.md"])
        #expect(ManuscriptChecks.unlistedLinks(in: outline, relativeParent: [], files: paths, caseSensitive: false) ==
                [(source as NSString).range(of: "missing.md")])
    }
}
