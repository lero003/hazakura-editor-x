import Foundation
import HazakuraNextCore
import Testing

struct ManuscriptOutlineTests {
    @Test func tidiesGapsAndHeadingsWithoutChangingCodeOrHardBreaks() throws {
        let source = "## A\r\n\r\n\r\n#### B\r\n一　 二  \r\n```\r\n###   code\r\n```"
        let outline = try #require(ManuscriptOutline(source))
        let edit = try #require(outline.tidy(selection: NSRange(location: 0, length: 0)))
        #expect(edit.replacement == "# A\r\n\r\n## B\r\n一 二  \r\n```\r\n###   code\r\n```")
    }

    @Test func protectsOnlyDelimitedFrontMatter() throws {
        let yaml = try #require(ManuscriptOutline("---\r\n# comment\r\n...\r\n# 章"))
        #expect(yaml.rows.map(\.level) == [0, 0, 0, 1])
        let rule = try #require(ManuscriptOutline("---\n# 第一章"))
        #expect(rule.rows.map(\.level) == [0, 1])
    }

    @Test func movesSiblingSectionsWithTheirChildrenAndPreservesEOF() throws {
        let source = "# A\r\n## sub\r\n本文\r\n# B\r\n終"
        let outline = try #require(ManuscriptOutline(source))
        let edit = try #require(outline.moveSection(up: true, selection: (source as NSString).range(of: "終")))
        #expect(edit.replacement == "# B\r\n終\r\n# A\r\n## sub\r\n本文")
    }

    @Test(arguments: ["\r\n", "\n", "\r"], ["\r\n", "\n", "\r", ""])
    func movesOnlyTheSelectedSectionWithItsNewTerminator(_ left: String, _ right: String) throws {
        let a = "# A\n本文" + left
        let b = "# B\nか\u{3099}🌸" + right
        let source = a + b
        let outline = try #require(ManuscriptOutline(source))
        for up in [true, false] {
            let original = (source as NSString).range(of: up ? b : a)
            let edit = try #require(outline.moveSection(up: up, selection: original))
            let expected = up ? "# B\nか\u{3099}🌸" + (right.isEmpty ? "" : left) : "# A\n本文" + right
            let selected = try #require(Range(edit.selectionInReplacement, in: edit.replacement))
            #expect(edit.replacement[selected].utf8.elementsEqual(expected.utf8))
            #expect(edit.replacement.utf8.elementsEqual(("# B\nか\u{3099}🌸" + left + "# A\n本文" + right).utf8))
        }
    }

    @Test func linksOnlyWebURLsAndEscapesTheLabel() throws {
        let edit = try #require(MarkdownWritingAssist.linkPaste(url: "https://example.org/(a)", in: "a[b]", selection: NSRange(location: 0, length: 4)))
        #expect(edit.replacement == "[a\\[b\\]](https://example.org/%28a%29)")
        #expect(MarkdownWritingAssist.linkPaste(url: "file:///tmp/x", in: "a", selection: NSRange(location: 0, length: 1)) == nil)
    }
}
