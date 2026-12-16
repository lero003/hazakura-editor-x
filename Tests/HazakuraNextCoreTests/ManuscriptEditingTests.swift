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

extension ManuscriptEditingTests {
    @Test(arguments: ["|ID|名前|\r\n|---|---|\r\n|1|桜《さくら》|", "ID|名前\n:--|--:\n1|桜《さくら》",
                      "ID|名前\n--|--\n1\n2|桜《さくら》", "> ID|名前\n> --|--\n> 2|桜《さくら》"])
    func rubyKeepsColumnSeparatorsEvenForPartialSelections(_ table: String) throws {
        let outline = try #require(ManuscriptOutline(table))
        let whole = try #require(outline.format(.ruby, selection: NSRange(location: 0, length: 0)))
        #expect(whole.replacement.utf8.elementsEqual(table.utf8))
        let edit = try #require(outline.format(.ruby, selection: (table as NSString).range(of: "桜")))
        #expect((table as NSString).substring(with: edit.range) == edit.replacement)
    }

    @Test func rubyOnlyUsesExplicitFullWidthMarkersInTables() throws {
        let source = "|ID|桜《さくら》|\n|---|---|\n|1|｜花《はな》|\n\n|春《はる》 \\|空《そら》"
        let outline = try #require(ManuscriptOutline(source))
        let edit = try #require(outline.format(.ruby, selection: NSRange(location: 0, length: 0)))
        #expect(edit.replacement == "|ID|桜《さくら》|\n|---|---|\n|1|<ruby>花<rt>はな</rt></ruby>|\n\n<ruby>春<rt>はる</rt></ruby> \\|空《そら》")
    }

    @Test func formattingProtectsDestinationsAndTitlesWithoutSkippingAdjacentProse() throws {
        let link = #"![表紙](<chapter  1)  ｜春《はる》.png> "図  一") [参照](a(b)c "a)  b")"#
        let reference = #"[id]: <chapter  1.png> "名  前""#
        let source = "前  後 \(link) 🌸  ｜桜《さくら》\r\n\(reference)"
        let outline = try #require(ManuscriptOutline(source))
        let tidy = try #require(outline.tidy(selection: NSRange(location: 0, length: 0)))
        #expect(tidy.replacement.utf8.elementsEqual("前 後 \(link) 🌸 ｜桜《さくら》\r\n\(reference)".utf8))
        let ruby = try #require(outline.format(.ruby, selection: NSRange(location: 0, length: 0)))
        #expect(ruby.replacement == "前  後 \(link) 🌸  <ruby>桜<rt>さくら</rt></ruby>\r\n\(reference)")
    }

    @Test func quotedAnglesInInlineImagesDoNotExposePathsToFormatting() throws {
        let tag = #"<img title="a > b" src='chapter  ｜春《はる》.png' alt="x  y">"#
        let source = "前  後 \(tag) ｜桜《さくら》  花"
        let outline = try #require(ManuscriptOutline(source))
        let caret = NSRange(location: 0, length: 0)
        let tidy = try #require(outline.tidy(selection: caret))
        #expect(tidy.replacement.utf8.elementsEqual("前 後 \(tag) ｜桜《さくら》 花".utf8))
        let ruby = try #require(outline.format(.ruby, selection: caret))
        #expect(ruby.replacement.utf8.elementsEqual("前  後 \(tag) <ruby>桜<rt>さくら</rt></ruby>  花".utf8))
    }
}

extension ManuscriptEditingTests {
    @Test func formattingKeepsReferenceDefinitionsAndIdentifiersEvenOutsideTheSelection() throws {
        let id = #"｜桜《さくら》  案\]内"#
        let definition = "  > [\(id)]: <chapter  1.md> \"｜春《はる》  の章\"   "
        let links = "[｜花《はな》][\(id)] ![\(id)][] [\(id)]"
        let source = links + "\r\n\r\n" + definition
        let outline = try #require(ManuscriptOutline(source))
        let all = NSRange(location: 0, length: 0)
        let tidy = try #require(outline.tidy(selection: all))
        #expect(tidy.replacement.utf8.elementsEqual(source.utf8))
        let expected = "[<ruby>花<rt>はな</rt></ruby>][\(id)] ![\(id)][] [\(id)]"
        let ruby = try #require(outline.format(.ruby, selection: all))
        #expect(ruby.replacement.utf8.elementsEqual((expected + "\r\n\r\n" + definition).utf8))
        let first = try #require(outline.format(.ruby, selection: (source as NSString).range(of: "花")))
        #expect(first.replacement == expected + "\r\n")
    }

    @Test func referencesDoNotMaskOrdinaryBracketsOrVisibleLinkText() throws {
        let source = "[｜桜《さくら》](a) [補足]: ｜花《はな》\n[｜桜《さくら》]\n~~~\n[｜桜《さくら》]: a\n~~~"
        let outline = try #require(ManuscriptOutline(source))
        let ruby = try #require(outline.format(.ruby, selection: NSRange(location: 0, length: 0)))
        let label = "[<ruby>桜<rt>さくら</rt></ruby>]"
        #expect(ruby.replacement == "\(label)(a) [補足]: <ruby>花<rt>はな</rt></ruby>\n\(label)\n~~~\n[｜桜《さくら》]: a\n~~~")
    }

    @Test func comparisonsLeaveProseEditableAndProtectOnlyActualTagsAndAutolinks() throws {
        let markup = #"<a title='名  前'>文</a> <https://example.org/｜春《はる》> <9.one@example.org>"#
        for comparison in ["x<10で、", "x<yで、", "x<y のとき", "x<3.5、", "<https://example.org/?q='>"] {
            let source = "\(comparison)｜桜《さくら》  y>5  \(markup)"
            let outline = try #require(ManuscriptOutline(source))
            let caret = NSRange(location: 0, length: 0)
            let ruby = try #require(outline.format(.ruby, selection: caret))
            #expect(ruby.replacement == "\(comparison)<ruby>桜<rt>さくら</rt></ruby>  y>5  \(markup)")
            let tidy = try #require(outline.tidy(selection: caret))
            #expect(tidy.replacement == "\(comparison)｜桜《さくら》 y>5 \(markup)")
        }
    }

    @Test func escapedBracketsAreProseEvenWhenTheSameLabelHasADefinition() throws {
        let prefix = String(repeating: #"\["#, count: 8_192)
        let source = prefix + "｜春《はる》] [｜春《はる》]\n[｜春《はる》]: /spring"
        let outline = try #require(ManuscriptOutline(source))
        let ruby = try #require(outline.format(.ruby, selection: NSRange(location: 0, length: 0)))
        #expect(ruby.replacement == prefix + "<ruby>春<rt>はる</rt></ruby>] [｜春《はる》]\n[｜春《はる》]: /spring")
    }

    @Test func headingBeforeDelimiterCannotStartATable() throws {
        let source = "# |桜《さくら》\n|---|\n|春《はる》"
        let outline = try #require(ManuscriptOutline(source))
        let ruby = try #require(outline.format(.ruby, selection: NSRange(location: 0, length: 0)))
        #expect(ruby.replacement == "# <ruby>桜<rt>さくら</rt></ruby>\n|---|\n<ruby>春<rt>はる</rt></ruby>")
    }
}

extension ManuscriptEditingTests {
    @Test(arguments: ["\n", "\r\n", "\r"], ["", "> ", "  > > "])
    func multilineReferenceDestinationsAndTitlesSurviveFormatting(_ newline: String, _ prefix: String) throws {
        let destination = prefix + "  <images/春  夏｜花《はな》.png>   "
        let title = prefix + #"  "挿絵  の \"名前\""# + newline + prefix + #"  ｜春《はる》  の庭" "#
        let definition = prefix + "[fig]:" + newline + destination + newline + title
        let before = "![挿絵][fig]" + newline + newline + definition + newline
        let outline = try #require(ManuscriptOutline(before + "次の  ｜章《しょう》"))
        let caret = NSRange(location: 0, length: 0)
        let tidy = try #require(outline.tidy(selection: caret))
        #expect(tidy.replacement.utf8.elementsEqual((before + "次の ｜章《しょう》").utf8))
        let ruby = try #require(outline.format(.ruby, selection: caret))
        #expect(ruby.replacement.utf8.elementsEqual((before + "次の  <ruby>章<rt>しょう</rt></ruby>").utf8))
        let pathOnly = (before as NSString).range(of: "春  夏")
        let one = try #require(outline.tidy(selection: pathOnly))
        #expect(one.replacement.utf8.elementsEqual((destination + newline).utf8))
        let converted = try #require(outline.format(.ruby, selection: pathOnly))
        #expect(converted.replacement.utf8.elementsEqual((destination + newline).utf8))
    }

    @Test func referenceContinuationStopsBeforeBlankLinesAndOrdinaryProse() throws {
        let definitions = "[a]: <a  b> '｜題《だい》  先頭\n末尾  文'\n[b]:\nimage.png\n(名前  その二)"
        let source = definitions + "\n本文  その一\n\n[c]:\n\n本文  その二"
        let outline = try #require(ManuscriptOutline(source))
        let caret = NSRange(location: 0, length: 0)
        let tidy = try #require(outline.tidy(selection: caret))
        #expect(tidy.replacement == definitions + "\n本文 その一\n\n[c]:\n\n本文 その二")
        let ruby = try #require(outline.format(.ruby, selection: caret))
        #expect(ruby.replacement == source)
        let indent = try #require(outline.format(.indent, selection: (source as NSString).range(of: "image.png")))
        #expect(indent.replacement == "image.png\n")
    }

    @Test func englishComparisonsDoNotConsumeProseOrTheNextRealTag() throws {
        let tag = #"<span title="a > b  c" hidden>本文</span>"#
        for math in ["x<y and  z>0", "x<y and  ｜春《はる》  z>0", "x<y and  z", "x<y &&  z>0"] {
            let source = math + "  " + tag
            let outline = try #require(ManuscriptOutline(source))
            let caret = NSRange(location: 0, length: 0)
            let tidy = try #require(outline.tidy(selection: caret))
            #expect(tidy.replacement == math.replacingOccurrences(of: "  ", with: " ") + " " + tag)
            let ruby = try #require(outline.format(.ruby, selection: caret))
            #expect(ruby.replacement == source.replacingOccurrences(of: "｜春《はる》", with: "<ruby>春<rt>はる</rt></ruby>"))
        }
    }
}

extension ManuscriptEditingTests {
    @Test(arguments: [
        "[fig]:\n  <images/春  夏.png>",
        "- [fig]:\n  <images/春  夏.png>",
        "> 1. [fig]:\r\n>    <images/春  夏.png> \"姓  名\"",
        "[fig\n  one]:\n  <images/春  夏.png>",
        "![挿絵](\n  <images/春  夏.png>\n  \"題  一\"\n)",
        "[テキスト](\n  <images/春  夏.png> \"題  一\")",
        "![挿絵](a.png \"前  編\n後  編\")"
    ])
    func splitLinksPreserveAllAuthoredSpaces(_ link: String) throws {
        let source = "前  文\n\n" + link + "\n\n後  文"
        let outline = try #require(ManuscriptOutline(source))
        let edit = try #require(outline.tidy(selection: NSRange(location: 0, length: 0)))
        #expect(edit.replacement.utf8.elementsEqual(("前 文\n\n" + link + "\n\n後 文").utf8))
    }
}

extension ManuscriptEditingTests {
    @Test func onlyDestinationPortionsAreProtectedOnTheFirstAndLastLines() throws {
        let path = "(\n    <images/春  夏.png>\n  \"題  ) ｜秋《あき》\")"
        let source = "前  文 [｜桜《さくら》]" + path + "  ｜冬《ふゆ》  後"
        let outline = try #require(ManuscriptOutline(source))
        let caret = NSRange(location: 0, length: 0)
        let tidy = try #require(outline.tidy(selection: caret))
        #expect(tidy.replacement == "前 文 [｜桜《さくら》]" + path + " ｜冬《ふゆ》 後")
        let ruby = try #require(outline.format(.ruby, selection: caret))
        #expect(ruby.replacement == "前  文 [<ruby>桜<rt>さくら</rt></ruby>]" + path + "  <ruby>冬<rt>ふゆ</rt></ruby>  後")
    }

    @Test func brokenLinkOrCodeDoesNotHideOtherParagraphs() throws {
        let source = "[未完](\n\n後  文)\n\n\u{60}[例](\u{60}\n次  の行)\n\n[別]: 画像 (未完\n\n末  尾"
        let outline = try #require(ManuscriptOutline(source))
        let tidy = try #require(outline.tidy(selection: NSRange(location: 0, length: 0)))
        #expect(tidy.replacement == source.replacingOccurrences(of: "  ", with: " "))
    }
}

extension ManuscriptEditingTests {
    @Test func formattingKeepsTheExactImageURLInTheWorkspacePreview() async throws {
        let source = "![挿絵][fig]\n\n[fig]:\n  <images/春  夏.png>"
        let outline = try #require(ManuscriptOutline(source))
        let edit = try #require(outline.tidy(selection: NSRange(location: 0, length: 0)))
        for draft in [source, edit.replacement] {
            guard case let .rendered(blocks) = try await MarkdownPreview.renderForWorkspacePreview(draft) else {
                Issue.record("Expected a workspace image")
                return
            }
            let image = try #require(blocks.flatMap(\.runs).compactMap(\.imageDestination).first)
            #expect(image.relativeString.removingPercentEncoding == "images/春  夏.png")
        }
    }

    @Test(arguments: ["[表示]", ""])
    func splitIdentifiersStillResolveToTheirOriginalLink(_ visible: String) async throws {
        let link = visible + "[｜春《はる》\n   季節]"
        let definition = "\n\n[｜春《はる》 季節]: ./chapter.md"
        let source = "｜前《まえ》 " + link + " ｜後《あと》" + definition
        let outline = try #require(ManuscriptOutline(source))
        let ruby = try #require(outline.format(.ruby, selection: NSRange(location: 0, length: 0)))
        #expect(ruby.replacement == "<ruby>前<rt>まえ</rt></ruby> " + link + " <ruby>後<rt>あと</rt></ruby>" + definition)
        for draft in [source, ruby.replacement] {
            guard case let .rendered(blocks) = try await MarkdownPreview.renderForWorkspacePreview(draft, includesLinkDestinations: true) else {
                Issue.record("Expected a workspace link")
                return
            }
            let destinations = blocks.flatMap(\.runs).compactMap(\.linkDestination)
            #expect(destinations.first?.relativeString == "./chapter.md")
        }
    }
}
