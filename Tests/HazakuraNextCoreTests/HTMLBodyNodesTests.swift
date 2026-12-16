import Foundation
@testable import HazakuraNextCore
import Testing

struct HTMLBodyNodesTests {
    @Test(arguments: [
        "<!doctype html><title>題</title><article><p>第1章</p></article><p>おわり</p>",
        "<!doctype html><title>題</title><embed src='x.pdf'><article><p>第1章</p></article><p>おわり</p>",
        "<p>前</p><embed src=\"x.pdf\"><p>後</p>"
    ])
    func implicitBodyAndEmbedPreserveBothParagraphs(_ input: String) async throws {
        let expected = input.contains("<article>") ? ["第1章", "おわり"] : ["前", "後"]
        for purpose in [MarkdownPreview.HTMLTextPurpose.standard, .reader, .export] {
            guard case let .rendered(blocks) = try await MarkdownPreview.renderHTMLText(input, for: purpose) else {
                Issue.record("Expected both paragraphs")
                return
            }
            #expect(blocks.map { $0.runs.map(\.text).joined() } == expected)
        }
        let fragment = try #require(HTMLPreviewFragment(input))
        let markup = input.contains("<article>")
            ? "<article><p>第1章</p></article><p>おわり</p>" : "<p>前</p><p>後</p>"
        #expect(fragment.parts == [.markup(markup)])
    }

    @Test func explicitBodyStillExportsBothParagraphs() async throws {
        let html = "<!doctype html><title>題</title><body><article><p>第1章</p></article><p>おわり</p></body>"
        let blocks = try await MarkdownHTMLExport.projectedHTMLDocument(html)
        #expect(blocks.map { $0.runs.map(\.text).joined() } == ["第1章", "おわり"])
    }

    @Test func initialSectionCanSupplyTheEntireBody() async throws {
        let input = "<!doctype html><title>題</title><main><article><p>本文</p></article></main>"
        let fragment = try #require(HTMLPreviewFragment(input))
        #expect(fragment.parts == [.markup("<main><article><p>本文</p></article></main>")])
        let blocks = try await MarkdownHTMLExport.projectedHTMLDocument(input)
        #expect(blocks.map { $0.runs.map(\.text).joined() } == ["本文"])
    }

    @Test func optionalBreakKeepsFollowingTextInPaneAndExport() async throws {
        let input = "<p>一<wbr>二</p><p>三</p>"
        let fragment = try #require(HTMLPreviewFragment(input))
        #expect(fragment.parts == [.markup("<p>一<wbr>二</p><p>三</p>")])
        let blocks = try await MarkdownHTMLExport.projectedHTMLDocument(input)
        #expect(blocks.map { $0.runs.map(\.text).joined() } == ["一二", "三"])
    }

    @Test func omittedRubyEndTagsKeepTheReading() async throws {
        let input = "<p>前<ruby>桜<rp>(<rt>さくら<rp>)</ruby>後</p>"
        let explicit = "<p>前<ruby>桜<rp>(</rp><rt>さくら</rt><rp>)</rp></ruby>後</p>"
        let fragment = try #require(HTMLPreviewFragment(input))
        #expect(fragment.parts == [.markup(explicit)])
        let blocks = try await MarkdownHTMLExport.projectedHTMLDocument(input)
        #expect(blocks.flatMap(\.runs).map(\.text).joined() == "前桜（さくら）後")
    }

    @Test func omittedRubyEndTagsKeepSeparateReadingsAndResumeTheParent() async throws {
        let html = "<p>一<ruby><rb>空<rt>そら<rb>山<rt><b>やま</b></ruby>二<wbr>三</p><p>四</p>"
        let fragment = try #require(HTMLPreviewFragment(html))
        let expected = "<p>一<ruby><rb>空</rb><rt>そら</rt><rb>山</rb><rt><b>やま</b></rt></ruby>二<wbr>三</p><p>四</p>"
        #expect(fragment.parts == [.markup(expected)])
        let blocks = try await MarkdownHTMLExport.projectedHTMLDocument(html)
        #expect(blocks.map { $0.runs.map(\.text).joined() } == ["一空（そら）山（やま）二三", "四"])
    }

    @Test func bodyRecoveryCannotImportMetadataOrOpenAnExcludedSubtree() async throws {
        let input = """
        <!doctype html><title>題</title><style>hidden</style><script>hidden</script>\
        <article><p>冒頭</p></article><p>中</p><embed src="ignored.pdf">\
        <template><p>hidden</p><img src="hidden.png"></template><p>末尾</p>
        """
        let fragment = try #require(HTMLPreviewFragment(input))
        #expect(fragment.parts == [.markup("<article><p>冒頭</p></article><p>中</p><p>末尾</p>")])
        let blocks = try await MarkdownHTMLExport.projectedHTMLDocument(input)
        #expect(blocks.map { $0.runs.map(\.text).joined() } == ["冒頭", "中", "末尾"])
        #expect(HTMLPreviewFragment(input, nodeLimit: 5) == nil)
    }
}
