import Foundation
@testable import HazakuraNextCore
import Testing

// 実際のリンク先は、アプリと同じ設定の Foundation による解析で確認する。
struct ManuscriptBoundaryTests {
    private let caret = NSRange(location: 0, length: 0)

    private func parsed(_ text: String) throws -> AttributedString {
        try AttributedString(markdown: text, options: .init(
            allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .throwError,
            appliesSourcePositionAttributes: true
        ))
    }

    private func destinations(_ source: String) throws -> [String] {
        let input = try parsed(source)
        return input.runs.compactMap { run -> String? in
            guard let url = run.imageURL ?? run.link else { return nil }
            return url.relativeString.removingPercentEncoding ?? url.relativeString
        }
    }

    @Test(arguments: [
        "![図\n2. 絵](<images/春  夏.png>)",
        "![図\n9) 絵](<images/春  夏.png>)",
        "[補足][記号 `]`](<images/春  夏.png>)",
        "[補足][章](<images/春  夏.png>)\n\n[章]:",
        "[補足][章](<images/春  夏.png>)\n\n[章]: incorrect)",
        "[補足][章](<images/春  夏.png>)\n\n[章]: <bad<url>",
        "[補足][章](<images/春  夏.png>)\n\n用語集\n[章]: 説明"
    ], ["\n", "\r\n", "\r"])
    func tidyProtectsActualDestinations(_ fixture: String, _ newline: String) throws {
        let input = fixture.replacingOccurrences(of: "\n", with: newline)
        let original = input as NSString
        let before = try destinations(input)
        try #require(before.contains("images/春  夏.png"))
        let outline = try #require(ManuscriptOutline(input))
        for range in [caret, original.range(of: "春")] {
            let edit = try #require(outline.tidy(selection: range))
            let output = original.replacingCharacters(in: edit.range, with: edit.replacement)
            #expect(output.utf8.elementsEqual(input.utf8))
            let after = try destinations(output)
            #expect(after == before)
        }
    }

    @Test func aNumberInsideALabelDoesNotTurnTheReferenceIntoProse() throws {
        let input = "[A][｜春《はる》\n2. 季節][B](b)\n\n[｜春《はる》 2. 季節]: a.md"
        let original = input as NSString
        let before = try destinations(input)
        try #require(before.contains("a.md") && before.contains("b"))
        let outline = try #require(ManuscriptOutline(input))
        for range in [caret, original.range(of: "春")] {
            let edit = try #require(outline.format(.ruby, selection: range))
            let output = original.replacingCharacters(in: edit.range, with: edit.replacement)
            #expect(output.utf8.elementsEqual(input.utf8))
            let after = try destinations(output)
            #expect(after == before)
        }
    }

    @Test func aBracketInCodeAfterOrdinaryBracketsDoesNotExposeTheURL() throws {
        let link = "[補足][記号 `]`](chapter/｜桜《さくら》.md)"
        let input = link + " ｜花《はな》"
        let outline = try #require(ManuscriptOutline(input))
        let edit = try #require(outline.format(.ruby, selection: caret))
        #expect(edit.replacement == link + " <ruby>花<rt>はな</rt></ruby>")
        let before = try destinations(input)
        try #require(before.contains("chapter/｜桜《さくら》.md"))
        let after = try destinations(edit.replacement)
        #expect(after == before)
    }

    @Test(arguments: [
        "<!-- サンプル -->", "<pre>例</pre>", "<!--\n例  文\n-->",
        "   <PRE class='code'>\n```\n春  夏\n</PRE>", "<script>\n// 例\n</script>"
    ])
    func codeAfterAnHTMLBlockIsNotParagraphText(_ html: String) throws {
        let code = "    let s = \"春  夏｜花《はな》\""
        let input = html + "\n" + code + "\n\n後  ｜月《つき》"
        let outline = try #require(ManuscriptOutline(input))
        let original = input as NSString
        for range in [caret, original.range(of: "春")] {
            let tidy = try #require(outline.tidy(selection: range))
            let a = original.replacingCharacters(in: tidy.range, with: tidy.replacement)
            let ruby = try #require(outline.format(.ruby, selection: range))
            let b = original.replacingCharacters(in: ruby.range, with: ruby.replacement)
            if range.length == 0 {
                #expect(a == html + "\n" + code + "\n\n後 ｜月《つき》")
                #expect(b == html + "\n" + code + "\n\n後  <ruby>月<rt>つき</rt></ruby>")
            } else {
                #expect(a == input)
                #expect(b == input)
            }
        }
    }

    @Test(arguments: [
        "![図](a.png \"前\n\u{3000}\n後\")", "例 `前\n\u{3000}\n後`",
        "例 ``前\r\n\u{3000}\r\n \u{3000}\t\r\n後``", "例 <img alt='前\r\u{3000}\r後' src='a.png'>"
    ])
    func ideographicSpaceInsideASpanSurvivesTidy(_ input: String) throws {
        let original = input as NSString
        let outline = try #require(ManuscriptOutline(input))
        for range in [caret, original.range(of: "\u{3000}")] {
            let edit = try #require(outline.tidy(selection: range))
            let output = original.replacingCharacters(in: edit.range, with: edit.replacement)
            #expect(output.utf8.elementsEqual(input.utf8))
            if input.hasPrefix("![") {
                let before = try destinations(input)
                try #require(before.contains("a.png"))
                let after = try destinations(output)
                #expect(after == before)
            }
        }
    }

    @Test func destinationProtectionDoesNotRequireAnOpeningBracket() throws {
        let tail = "絵](\r\n  <img/春  夏｜桜《さくら》.png> \"題  名\")"
        let input = tail + "  ｜花《はな》"
        let outline = try #require(ManuscriptOutline(input))
        let tidy = try #require(outline.tidy(selection: caret))
        #expect(tidy.replacement == tail + " ｜花《はな》")
        let ruby = try #require(outline.format(.ruby, selection: caret))
        #expect(ruby.replacement == tail + "  <ruby>花<rt>はな</rt></ruby>")
    }

    @Test(arguments: [#"\](文  字)"#, "](文  字)", "](未完  の文", "[例][章](文  字)"])
    func ordinaryProseRemainsEditable(_ text: String) throws {
        let source = text + "\n\n[章]: a.md"
        let tidy = try #require(ManuscriptOutline(source)?.tidy(selection: caret))
        #expect(tidy.replacement == source.replacingOccurrences(of: "  ", with: " "))
    }

    @Test func numberedItemsStillSeparateParagraphsAndCodeSpans() throws {
        let input = "1. `一\n2. 春  夏`\n\n文 `前\n1) 春  夏`"
        let tidy = try #require(ManuscriptOutline(input)?.tidy(selection: caret))
        #expect(tidy.replacement == input.replacingOccurrences(of: "春  夏", with: "春 夏"))
    }

    @Test(arguments: ["", "\n\n[｜春《はる》]:"])
    func unfinishedReferenceKeepsItsSpellingWithoutHidingInlineLinks(_ definition: String) throws {
        let draft = "[A][｜春《はる》] [補足][｜花《はな》 `]`](a.md)" + definition
        let ruby = try #require(ManuscriptOutline(draft)?.format(.ruby, selection: caret))
        #expect(ruby.replacement == "[A][｜春《はる》] [補足][<ruby>花<rt>はな</rt></ruby> `]`](a.md)" + definition)
    }

    @Test func inlineCommentDoesNotInterruptParagraphAndNormalBlankLinesStillCollapse() throws {
        let source = "前 <!-- 注 -->\n    本  文\n　\n　\n後  文"
        let tidy = try #require(ManuscriptOutline(source)?.tidy(selection: caret))
        #expect(tidy.replacement == "前 <!-- 注 -->\n    本 文\n\n後 文")
    }

    @Test(arguments: ["とう<wbr>きょう", "と<wbr>う<wbr>きょう", "とう<wbr><b>きょう</b><wbr>"])
    func aBreakInsideTheReadingDoesNotSwallowTheNextRubyBase(_ reading: String) async throws {
        let compact = "<ruby><rb>東京<rt>\(reading)<rb>駅<rt>えき</ruby>"
        let explicit = "<ruby><rb>東京</rb><rt>\(reading)</rt><rb>駅</rb><rt>えき</rt></ruby>"
        let expected = try #require(HTMLPreviewFragment(explicit))
        let actual = try #require(HTMLPreviewFragment(compact))
        #expect(actual.parts == expected.parts)
        for html in [compact, explicit] {
            let blocks = try await MarkdownHTMLExport.projectedHTMLDocument(html)
            #expect(blocks.flatMap(\.runs).map(\.text).joined() == "東京（とうきょう）駅（えき）")
        }
    }
}
