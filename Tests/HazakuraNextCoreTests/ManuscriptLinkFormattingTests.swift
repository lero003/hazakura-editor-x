import Foundation
import HazakuraNextCore
import Testing

struct ManuscriptLinkFormattingTests {
    private let caret = NSRange(location: 0, length: 0)

    @Test(arguments: ["\n", "\r\n", "\r"])
    func comparisonInParenthesizedTitlePreservesTheImageURL(_ newline: String) async throws {
        let source = "![図](" + newline + "  <images/春  夏.png> (気温 < 10℃))"
        let text = source as NSString
        let outline = try #require(ManuscriptOutline(source))
        for selection in [caret, text.range(of: "春")] {
            let edit = try #require(outline.tidy(selection: selection))
            let result = text.replacingCharacters(in: edit.range, with: edit.replacement)
            #expect(result.utf8.elementsEqual(source.utf8))
            guard case let .rendered(blocks) = try await MarkdownPreview.renderForWorkspacePreview(result) else {
                Issue.record("Expected the image in the workspace preview")
                return
            }
            let url = try #require(blocks.flatMap(\.runs).compactMap(\.imageDestination).first)
            #expect(url.relativeString.removingPercentEncoding == "images/春  夏.png")
        }
    }

    @Test(arguments: [
        "chapter/｜桜《さくら》.md (x < y)",
        #"a(b(c))d/｜桜《さくら》.md (x < y \) '"  z)"#,
        #"<a)  b/｜桜《さくら》.md> (x <  'y')"#,
        "chapter/｜桜《さくら》.md\n  (気温 < 10℃\n  ｜冬《ふゆ》  の日)",
        #"a\(b\)/｜桜《さくら》.md "x < y )  z""#
    ])
    func onlyVisibleTextAroundTheLinkIsFormatted(_ target: String) throws {
        let link = "](\n  " + target + ")"
        let source = "[｜前《まえ》" + link + "  ｜後《あと》  文"
        let text = source as NSString
        let outline = try #require(ManuscriptOutline(source))
        let tidy = try #require(outline.tidy(selection: caret))
        #expect(tidy.replacement.utf8.elementsEqual(("[｜前《まえ》" + link + " ｜後《あと》 文").utf8))
        let ruby = try #require(outline.format(.ruby, selection: caret))
        #expect(ruby.replacement == "[<ruby>前<rt>まえ</rt></ruby>" + link + "  <ruby>後<rt>あと</rt></ruby>  文")
        let one = try #require(outline.format(.ruby, selection: text.range(of: "桜")))
        #expect(text.replacingCharacters(in: one.range, with: one.replacement).contains(link))
    }

    @Test(arguments: ["", #"\["#, #"\[\]"#, #"\\\["#])
    func splitIdentifierBeforeAnotherLinkRemainsAReference(_ escaped: String) async throws {
        let first = "｜春《はる》" + escaped
        let id = "[\(first)\n季節]"
        let definition = "\n\n[\(first) 季節]: a.md"
        let source = "[｜花《はな》]" + id + "[｜月《つき》](b)" + definition
        let text = source as NSString
        let outline = try #require(ManuscriptOutline(source))
        let edit = try #require(outline.format(.ruby, selection: caret))
        #expect(edit.replacement == "[<ruby>花<rt>はな</rt></ruby>]" + id + "[<ruby>月<rt>つき</rt></ruby>](b)" + definition)
        let one = try #require(outline.format(.ruby, selection: text.range(of: "春")))
        #expect(text.replacingCharacters(in: one.range, with: one.replacement).contains(id))
        for draft in [source, edit.replacement] {
            guard case let .rendered(blocks) = try await MarkdownPreview.renderForWorkspacePreview(
                draft, includesLinkDestinations: true
            ) else {
                Issue.record("Expected both links")
                return
            }
            let links = blocks.flatMap(\.runs).compactMap(\.linkDestination).map(\.relativeString)
            #expect(links.contains("a.md"))
            #expect(links.contains("b"))
        }
    }

    @Test(arguments: [1, 2, 3, 4])
    func escapedAndUnescapedMultilineOpeningsAreDistinct(_ count: Int) throws {
        let prefix = String(repeating: "\\", count: count)
        let tail = "\n季節]\n\n[｜春《はる》 季節]: a.md"
        let source = prefix + "[｜春《はる》" + tail
        let outline = try #require(ManuscriptOutline(source))
        let edit = try #require(outline.format(.ruby, selection: caret))
        let expected = count.isMultiple(of: 2) ? source : prefix + "[<ruby>春<rt>はる</rt></ruby>" + tail
        #expect(edit.replacement == expected)
    }

    @Test(arguments: ["> ", "> > ", ">>"], [
        "<img/a)  b｜桜《さくら》.png>", "img/a(b(c))d/｜桜《さくら》.png"
    ])
    func quoteMarkersDoNotStartTheURL(_ quote: String, _ url: String) throws {
        let link = quote + "- ![図](\n" + quote + "  " + url + " (気温 < 10℃))"
        let source = link + "  ｜後《あと》"
        let outline = try #require(ManuscriptOutline(source))
        let selection = (source as NSString).range(of: "桜")
        let edit = try #require(outline.tidy(selection: selection))
        #expect((source as NSString).replacingCharacters(in: edit.range, with: edit.replacement) == link + " ｜後《あと》")
        let ruby = try #require(outline.format(.ruby, selection: caret))
        #expect(ruby.replacement == link + "  <ruby>後<rt>あと</rt></ruby>")
    }

    @Test(arguments: ["[参照][id]", "[参照][id][別][id]", "[参照][二\n行]"], ["", "\n  "])
    func adjacentLinksKeepTheirOwnLabelsAndDestinations(_ first: String, _ space: String) throws {
        let tail = "(" + space + "<img/春  夏｜花《はな》.png> (気温 < 10℃))"
            + "\n\n[id]: a.md\n[二 行]: b.md\n[｜月《つき》]: c.md"
        let source = first + "[｜月《つき》]" + tail
        let outline = try #require(ManuscriptOutline(source))
        let ruby = try #require(outline.format(.ruby, selection: caret))
        #expect(ruby.replacement == first + "[<ruby>月<rt>つき</rt></ruby>]" + tail)
        let tidy = try #require(outline.tidy(selection: caret))
        #expect(tidy.replacement.utf8.elementsEqual(source.utf8))
    }

    @Test(arguments: ["", "\n  "])
    func aLinkLabelOnTwoLinesCanFollowACompleteReference(_ space: String) throws {
        let tail = "](" + space + "｜桜《さくら》.md)\n\n[id]: a.md\n[｜月《つき》 光]: b.md"
        let source = "[A][id][｜月《つき》\n光" + tail
        let outline = try #require(ManuscriptOutline(source))
        let ruby = try #require(outline.format(.ruby, selection: caret))
        #expect(ruby.replacement == "[A][id][<ruby>月<rt>つき</rt></ruby>\n光" + tail)
    }

    @Test(arguments: ["", "\n季節"])
    func escapedBracketsCannotTurnAnAdjacentLabelIntoAnIdentifier(_ continuation: String) throws {
        let suffix = continuation + "](｜梅《うめ》.md)\n\n[｜春《はる》" + continuation + "]: a.md"
        let source = "\\[例][｜春《はる》" + suffix
        let outline = try #require(ManuscriptOutline(source))
        let ruby = try #require(outline.format(.ruby, selection: caret))
        #expect(ruby.replacement == "\\[例][<ruby>春<rt>はる</rt></ruby>" + suffix)
    }

    @Test(arguments: ["", "\n季節"])
    func shortcutBeforeParenthesizedProseKeepsItsDefinition(_ continuation: String) throws {
        let label = "[｜春《はる》" + continuation + "]"
        let source = label + "(x  y)\n\n" + label + ": chapter.md"
        let outline = try #require(ManuscriptOutline(source))
        let ruby = try #require(outline.format(.ruby, selection: caret))
        #expect(ruby.replacement == source)
    }

    @Test(arguments: ["", "\n季節"])
    func displayTextAndIdentifierCanBothContinueAcrossLines(_ continuation: String) throws {
        let tail = "\n章][｜春《はる》" + continuation + "][B](b)\n\n[｜春《はる》" + continuation + "]: a.md"
        let source = "[｜一《いち》" + tail
        let outline = try #require(ManuscriptOutline(source))
        let ruby = try #require(outline.format(.ruby, selection: caret))
        #expect(ruby.replacement == "[<ruby>一<rt>いち</rt></ruby>" + tail)
        let one = try #require(outline.format(.ruby, selection: (source as NSString).range(of: "春")))
        #expect((source as NSString).replacingCharacters(in: one.range, with: one.replacement) == source)
    }

    @Test func repeatedListMarkersAndQuotesPreserveContinuationOffsets() throws {
        let markers = String(repeating: "- + * 1. 123456789) ", count: 1_024)
        let link = markers + "> [図](\n>   <img/a)  b.png> (x < y))"
        let outline = try #require(ManuscriptOutline(link + "  後"))
        let tidy = try #require(outline.tidy(selection: caret))
        #expect(tidy.replacement.utf8.elementsEqual((link + " 後").utf8))
    }
}
