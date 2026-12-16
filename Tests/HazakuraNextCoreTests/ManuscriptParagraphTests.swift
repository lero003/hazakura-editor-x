import Foundation
import HazakuraNextCore
import Testing

struct ManuscriptParagraphTests {
    private let caret = NSRange(location: 0, length: 0)

    @Test(arguments: [
        "- リスト\n    ![図](\n  <images/春  夏.png>)",
        "> ![絵\n記号 `]`](\n> <images/春  夏.png>\n> )",
        "![図][img]\n\n> [img]:\n  <images/春  夏.png>",
        "![図](\n  <images/春  夏.png> \"説明\n[用語]: 補足\")",
        "本文 <img\n  src=\"images/春  夏.png\" alt=\"図\"> の例"
    ], ["\n", "\r\n", "\r"])
    func tidyPreservesImageNames(_ fixture: String, _ newline: String) throws {
        let input = fixture.replacingOccurrences(of: "\n", with: newline)
        let text = input as NSString
        let outline = try #require(ManuscriptOutline(input))
        for selection in [caret, text.range(of: "春")] {
            let edit = try #require(outline.tidy(selection: selection))
            let result = text.replacingCharacters(in: edit.range, with: edit.replacement)
            #expect(result.utf8.elementsEqual(input.utf8))
            // リスト内の画像は単独表示用の imageDestination がない場合もある。
            // 生の img タグを除き、Foundation が解釈した参照先も直接確認する。
            if !input.contains("<img") {
                for draft in [input, result] {
                    let parsed = try AttributedString(markdown: draft, options: .init(
                        allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .throwError,
                        appliesSourcePositionAttributes: true
                    ))
                    let url = try #require(parsed.runs.compactMap { $0.imageURL }.first)
                    #expect(url.relativeString.removingPercentEncoding == "images/春  夏.png")
                }
            }
        }
    }

    @Test(arguments: [
        "[記号 `]`][｜春《はる》][B](b)\n\n[｜春《はる》]: a.md",
        "[記号 `]`][｜春《はる》][B](b)\n\n[｜春《はる》]: a.md\n[<ruby>春<rt>はる</rt></ruby>]: c.md",
        "> [A][｜春《はる》\n季節]\n\n[｜春《はる》 季節]: a.md",
        "> [A][｜春《はる》\n甲\n> 乙][B](b)\n\n[｜春《はる》 甲 乙]: a.md\n[<ruby>春<rt>はる</rt></ruby> 甲 乙]: c.md",
        "> [A][甲\n｜春《はる》\n> 乙][B](b)\n\n> [甲\n｜春《はる》\n> 乙]: a.md",
        "[｜春《はる》](x\ny)\n\n[｜春《はる》]: a.md"
    ])
    func rubyPreservesReferenceBytes(_ input: String) throws {
        let text = input as NSString
        let outline = try #require(ManuscriptOutline(input))
        for selection in [caret, text.range(of: "春")] {
            let edit = try #require(outline.format(.ruby, selection: selection))
            let result = text.replacingCharacters(in: edit.range, with: edit.replacement)
            #expect(result.utf8.elementsEqual(input.utf8))
        }
    }

    @Test(arguments: ["`]`", "``](\n[]``"], ["", "\n[<ruby>春<rt>はる</rt></ruby>]: c.md"])
    func bracketInCodeDoesNotBreakTheFollowingReference(_ code: String, _ collision: String) async throws {
        let input = "[記号 \(code)][｜春《はる》][B](b)  ｜花《はな》\n\n[｜春《はる》]: a.md" + collision
        let outline = try #require(ManuscriptOutline(input))
        let edit = try #require(outline.format(.ruby, selection: caret))
        let expected = input.replacingOccurrences(of: "｜花《はな》", with: "<ruby>花<rt>はな</rt></ruby>")
        #expect(edit.replacement.utf8.elementsEqual(expected.utf8))
        for draft in [input, edit.replacement] {
            guard case let .rendered(blocks) = try await MarkdownPreview.renderForWorkspacePreview(
                draft, includesLinkDestinations: true
            ) else {
                Issue.record("参照先の比較に必要なプレビューを生成できませんでした")
                return
            }
            let links = blocks.flatMap(\.runs).compactMap(\.linkDestination).map(\.relativeString)
            // コードの前後で同じリンクが複数の Run に分かれる可能性がある。
            let destinations = links.reduce(into: [String]()) { if $0.last != $1 { $0.append($1) } }
            #expect(destinations == ["a.md", "b"])
        }
    }

    @Test func formattingPreservesMultilineCodeButEditsSurroundingProse() throws {
        let span = "`let  a\n=  ｜春《はる》`"
        let input = "例 " + span + "  ｜花《はな》"
        let text = input as NSString
        let outline = try #require(ManuscriptOutline(input))
        for selection in [caret, text.range(of: "春")] {
            let tidy = try #require(outline.tidy(selection: selection))
            let a = text.replacingCharacters(in: tidy.range, with: tidy.replacement)
            #expect(a == "例 " + span + " ｜花《はな》")
            let ruby = try #require(outline.format(.ruby, selection: selection))
            let b = text.replacingCharacters(in: ruby.range, with: ruby.replacement)
            #expect(b == "例 " + span + "  <ruby>花<rt>はな</rt></ruby>")
        }
    }

    @Test(arguments: ["[図](a \"説明 `\")", "例 <img\n title='` >' src='春  夏.png'>", "[書きかけ]("])
    func earlierPunctuationCannotExposeCodeToFormatting(_ prefix: String) throws {
        let source = prefix + " `｜桜《さくら》  例`\n\n後  ｜花《はな》"
        let outline = try #require(ManuscriptOutline(source))
        let tidy = try #require(outline.tidy(selection: caret))
        #expect(tidy.replacement == source.replacingOccurrences(of: "後  ", with: "後 "))
        let ruby = try #require(outline.format(.ruby, selection: caret))
        #expect(ruby.replacement == source.replacingOccurrences(of: "｜花《はな》", with: "<ruby>花<rt>はな</rt></ruby>"))
    }

    @Test func deeplyNestedBrokenLinksLeaveTheAmbiguousSuffixAndResumeAfterABlankLine() throws {
        let nested = String(repeating: "[x](abc(", count: 4_096)
            + " ![図](<images/春  夏｜桜《さくら》.png>)" + String(repeating: "))", count: 4_096)
        let outline = try #require(ManuscriptOutline(nested + "\n\n後  ｜花《はな》"))
        let tidy = try #require(outline.tidy(selection: caret))
        #expect(tidy.replacement.utf8.elementsEqual((nested + "\n\n後 ｜花《はな》").utf8))
        let ruby = try #require(outline.format(.ruby, selection: caret))
        #expect(ruby.replacement.utf8.elementsEqual((nested + "\n\n後  <ruby>花<rt>はな</rt></ruby>").utf8))
    }

    @Test func aDefinitionInsideATitleDoesNotHideAnotherParagraph() throws {
        let image = "![図](\r\n  <images/春  夏.png> \"説明\r[｜花《はな》]: 補足\")"
        let source = image + "\n\n[｜花《はな》]"
        let outline = try #require(ManuscriptOutline(source))
        let ruby = try #require(outline.format(.ruby, selection: caret))
        #expect(ruby.replacement == image + "\n\n[<ruby>花<rt>はな</rt></ruby>]")
    }

    @Test(arguments: [
        ("[a]: a`.md", "[z]: z`.md"),
        ("[a]: a.md \"`\"", "[z]: z.md \"`\""),
        ("[a`]: a.md", "[z`]: z.md")
    ])
    func ticksInSeparateDefinitionsCannotHideTheMiddleLabel(_ first: String, _ last: String) throws {
        let source = "[A][｜春《はる》][B](b)\n\n" + first + "\n[｜春《はる》]: a.md\n" + last
            + "\n[<ruby>春<rt>はる</rt></ruby>]: c.md"
        let text = source as NSString
        let outline = try #require(ManuscriptOutline(source))
        for selection in [caret, text.range(of: "春")] {
            let ruby = try #require(outline.format(.ruby, selection: selection))
            let result = text.replacingCharacters(in: ruby.range, with: ruby.replacement)
            #expect(result.utf8.elementsEqual(source.utf8))
        }
    }

    @Test func indentedCodeAndUnmatchedTicksDoNotJoinOtherBlocks() throws {
        let source = "- リスト\n\n      例  ｜春《はる》\n\n例 `前\n\n後  ｜花《はな》`"
        let outline = try #require(ManuscriptOutline(source))
        let tidy = try #require(outline.tidy(selection: caret))
        #expect(tidy.replacement == source.replacingOccurrences(of: "後  ", with: "後 "))
        let ruby = try #require(outline.format(.ruby, selection: caret))
        #expect(ruby.replacement == source.replacingOccurrences(of: "｜花《はな》", with: "<ruby>花<rt>はな</rt></ruby>"))
    }

    @Test func combiningMarksFollowingAQuotePrefixDoNotShiftTheNextSpan() throws {
        let source = "> 前\n> \u{3099}👩🏽‍💻`例  ｜桜《さくら》`  ｜花《はな》"
        let outline = try #require(ManuscriptOutline(source))
        let ruby = try #require(outline.format(.ruby, selection: caret))
        let expected = source.replacingOccurrences(of: "｜花《はな》", with: "<ruby>花<rt>はな</rt></ruby>")
        #expect(ruby.replacement.utf8.elementsEqual(expected.utf8))
    }

    @Test func tidyKeepsTheListIndentationInsideAQuote() throws {
        let image = "> -   リスト\n>     ![図](\n>     <images/春  夏.png>)"
        let outline = try #require(ManuscriptOutline(image + "  夜"))
        let tidy = try #require(outline.tidy(selection: caret))
        #expect(tidy.replacement == image + " 夜")
    }

    @Test(arguments: ["[未完", "[abc[b]", "(abc( x ))", "(<img\n春  夏.png>)", #"(x\ y)"#, "(a (b (d))"])
    func aBrokenSuffixCannotRedirectAShortcut(_ suffix: String) throws {
        let source = "[｜春《はる》]" + suffix + "\n\n[｜春《はる》]: a.md\n[<ruby>春<rt>はる</rt></ruby>]: c.md\n[b]: b.md"
        let outline = try #require(ManuscriptOutline(source))
        let ruby = try #require(outline.format(.ruby, selection: caret))
        #expect(ruby.replacement.utf8.elementsEqual(source.utf8))
    }

    @Test(arguments: ["---", "___", "* * *", "===", "> # 章\n> 本文", "> ---\n> 本文"])
    func codeCannotPairAcrossAHeadingOrThematicBreak(_ boundary: String) throws {
        let prefix = boundary.hasPrefix(">") ? "> " : ""
        let source = prefix + "`前\n" + boundary + "\n[記号 `]`][｜春《はる》][B](b)\n\n[｜春《はる》]: a.md"
        let outline = try #require(ManuscriptOutline(source))
        let ruby = try #require(outline.format(.ruby, selection: caret))
        #expect(ruby.replacement == source)
    }
}
