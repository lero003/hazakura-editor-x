import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import SwiftUI
import Testing

struct MarkdownReaderSearchTests {
    @Test func occurrenceNavigationIncludesRepeatedWordsAndStyledRuns() async throws {
        let blocks = try await render("栞と**栞**\n\n栞\n\n栞\n\n| A | B |\n|---|---|\n|e\u{301}|É|")
        guard case .matches(let hits) = try await MarkdownReaderSearch.occurrences(" 栞 ", in: blocks) else {
            Issue.record("Expected occurrences")
            return
        }
        #expect(hits.map(\.block) == [0, 0, 1, 2])
        #expect(hits.map(\.range.location) == [0, 2, 0, 0])
        guard case .matches(let styled) = try await MarkdownReaderSearch.occurrences("と栞", in: blocks),
              case .matches(let cells) = try await MarkdownReaderSearch.occurrences("é", in: blocks) else {
            Issue.record("Expected inline and table matches")
            return
        }
        #expect(styled.first?.range == NSRange(location: 1, length: 2))
        #expect(cells.map(\.cell) == [2, 3])
        #expect(cells.map(\.range.length) == [2, 1])
        let anchor = MarkdownReaderPagePane.searchAnchor(for: try #require(cells.last), in: blocks[3])
        #expect(anchor.x == 0.5)
        #expect(anchor.y == 0.75)
        #expect(try await MarkdownReaderSearch.occurrences("éé", in: blocks) == .matches([]))
    }

    @Test(arguments: [0, 1]) @MainActor
    func readerRevealsBothEndsOfWideTable(start: Int) async throws {
        _ = NSApplication.shared
        let header = (1...16).map { "列\($0)" }.joined(separator: "|")
        let cells = ["MATCH"] + Array(repeating: "本文", count: 14) + ["MATCH"]
        let source = "|\(header)|\n|" + String(repeating: "---|", count: 16) + "\n|" + cells.joined(separator: "|") + "|"
        let blocks = try await render(source)
        guard case .matches(let hits) = try await MarkdownReaderSearch.occurrences("MATCH", in: blocks) else {
            Issue.record("Expected table matches")
            return
        }
        try #require(hits.map(\.cell) == [16, 31])
        func row(_ hit: MarkdownReaderSearch.Occurrence) -> some View {
            MarkdownReaderBlockRow(block: blocks[0], isSearchResult: true, reveal: nil,
                                   match: hit, availableWidth: 300)
                .frame(width: 300, height: 200)
        }
        let host = NSHostingView(rootView: row(hits[start]))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 300, height: 200),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        func findScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap(findScroll).first
        }
        let scroll = try #require(findScroll(host))
        let document = try #require(scroll.documentView)
        try #require(document.bounds.width > scroll.documentVisibleRect.width)
        for (step, index) in [start, 1 - start, start].enumerated() {
            if step > 0 { host.rootView = row(hits[index]) }
            func atEdge() -> Bool {
                let visible = scroll.documentVisibleRect
                return index == 0 ? visible.minX <= 1 : visible.maxX >= document.bounds.maxX - 1
            }
            let deadline = ContinuousClock.now + .seconds(1)
            while !atEdge(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            #expect(atEdge(), "match \(index), visible \(scroll.documentVisibleRect), content \(document.bounds)")
        }
    }

    @Test(arguments: [64, 65]) @MainActor
    func readerRevealsUnevenMiddleColumn(rowCount: Int) async throws {
        _ = NSApplication.shared
        let header = Array(repeating: String(repeating: "W", count: 40), count: 16)
            + Array(repeating: "x", count: 16)
        var rows = [header, Array(repeating: "---", count: 32)]
        for row in 1..<rowCount {
            var cells = Array(repeating: "x", count: 32)
            if row == 32 { cells[15] = "MATCH" }
            if row == 33 { cells[0] = "MATCH" }
            rows.append(cells)
        }
        let source = rows.map { "|" + $0.joined(separator: "|") + "|" }.joined(separator: "\n")
        guard case .rendered(let blocks) = try await MarkdownPreview.renderForReader(source),
              case .matches(let hits) = try await MarkdownReaderSearch.occurrences("MATCH", in: blocks) else {
            Issue.record("Expected a searchable table")
            return
        }
        try #require(hits.map(\.cell) == [32 * 32 + 15, 33 * 32])
        try #require(blocks.first?.table?.rows.count == rowCount)
        func page(_ match: MarkdownReaderSearch.Occurrence?) -> some View {
            MarkdownReaderPagePane(blocks: blocks, readingBlock: 0, jumpID: UUID(),
                                   activeSearchBlock: match?.block, activeMatch: match,
                                   isCurrent: { true }, jump: { _ in }, reveal: nil, prefersSpread: .constant(false))
                .frame(width: 920, height: 600)
        }
        let host = NSHostingView(rootView: page(nil))
        let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 920, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func horizontalScroll(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView, let document = scroll.documentView,
               document.bounds.width > scroll.documentVisibleRect.width + 1 { return scroll }
            return view.subviews.lazy.compactMap(horizontalScroll).first
        }

        let deadline = ContinuousClock.now + .seconds(3)
        while horizontalScroll(host) == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let initial = try #require(horizontalScroll(host))
        // Standard text caps each wide column at 144 pt, with a 1 pt leading
        // separator. Check actual scroll bounds independently of the target ID.
        let inset: CGFloat = rowCount == 65 ? MarkdownReaderPagePane.LayoutKey.padding : 0
        let middle = inset + 1 + 15 * (144 + 1)
        try #require(initial.documentVisibleRect.maxX < middle)
        for (hit, left) in [(hits[0], middle), (hits[1], inset + 1), (hits[0], middle)] {
            host.rootView = page(hit)
            func containsColumn() -> Bool {
                guard let scroll = horizontalScroll(host), let document = scroll.documentView else { return false }
                let rect = scroll.documentVisibleRect
                // The two hits are in the middle rows. For 64 rows the inner
                // scroller's documentVisibleRect alone ignores page clipping.
                let middleRows = NSRect(x: left, y: document.bounds.midY - 64, width: 144, height: 128)
                return rect.minX <= left && rect.maxX >= left + 144 &&
                    host.bounds.contains(document.convert(middleRows, to: host))
            }
            let jumpDeadline = ContinuousClock.now + .seconds(3)
            while !containsColumn(), ContinuousClock.now < jumpDeadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            let visible = try #require(horizontalScroll(host)?.documentVisibleRect)
            #expect(containsColumn(), "Column starting at \(left) pt, visible bounds \(visible)")
        }
    }

    @Test func lastMatchInTallTableTargetsItsBottomRow() async throws {
        let body = String(repeating: "| 本文 | 注 |\n", count: 78)
        let blocks = try await render("| A | B |\n|---|---|\n" + body + "| 栞 | 注 |")
        guard case .matches(let hits) = try await MarkdownReaderSearch.occurrences("栞", in: blocks) else {
            Issue.record("Expected a table match")
            return
        }
        let hit = try #require(hits.first)
        let anchor = MarkdownReaderPagePane.searchAnchor(for: hit, in: blocks[hit.block])
        #expect(anchor.x == 0.5)
        #expect(anchor.y == 79.5 / 80)
    }

    @Test func concatenatesInlineRunsButDoesNotCrossBlocks() async throws {
        let blocks = try await render("青い**桜**が *咲く*\n\n青い\n\n桜が 咲く")
        let paragraph = try #require(blocks.first)
        try #require(paragraph.runs.count > 1)

        #expect(try await MarkdownReaderSearch.search("青い桜が 咲く", in: blocks) == .matches([0]))
        #expect(try await MarkdownReaderSearch.search("青い\n\n桜", in: blocks) == .matches([]))
    }

    @Test(arguments: ["élan", "CAFÉ", "か\u{3099}", "👩‍💻", "ＡｂＣ"])
    func matchesUnicodeCaseAndCanonicalEquivalence(query: String) async throws {
        let blocks = try await render("**E**\u{301}lan Cafe\u{301} が 👩‍💻 ＡＢＣ")

        #expect(try await MarkdownReaderSearch.search(query, in: blocks) == .matches([0]))
    }

    @Test(arguments: ["elan", "cafe", "か", "abc", "ｶﾅ"])
    func doesNotFoldDiacriticsOrWidth(query: String) async throws {
        let blocks = try await render("Élan Café が ＡＢＣ カナ")

        #expect(try await MarkdownReaderSearch.search(query, in: blocks) == .matches([]))
    }

    @Test func trimsWhitespaceAndNewlinesAroundTheQuery() async throws {
        let blocks = try await render("本文")

        #expect(try await MarkdownReaderSearch.search(" \t\n本文\u{00A0}\u{3000}\r\n", in: blocks) == .matches([0]))
    }

    @Test(arguments: ["", " \t\n\r\u{00A0}\u{3000}"])
    func emptyOrBlankQueryDoesNotMatch(query: String) async throws {
        #expect(try await MarkdownReaderSearch.search(query, in: []) == .emptyQuery)
    }

    @Test func appliesUTF8ByteLimitBeforeTrimming() async throws {
        let query = String(repeating: "é", count: 4_096)
        let blocks = try await render(query)

        #expect(MarkdownReaderSearch.queryByteLimit == 8_192)
        #expect(try await MarkdownReaderSearch.search(query, in: blocks) == .matches([0]))
        #expect(try await MarkdownReaderSearch.search(query + " ", in: blocks) == .queryTooLong)
        #expect(try await MarkdownReaderSearch.search(String(repeating: " ", count: 8_193), in: blocks) == .queryTooLong)
    }

    @Test func returnsEachMatchingBlockOnceInGlobalOrderAcrossChapters() async throws {
        let blocks = try await render("桜 桜\n\n# 日記\n\n桜\n\n## 次の日\n\n別の段落\n\n桜")

        let chapters = MarkdownReaderChapters(blocks: blocks, outline: MarkdownPreviewOutline(blocks: blocks))
        guard case .matches(let ids) = try await MarkdownReaderSearch.search("桜", in: blocks) else {
            Issue.record("Expected matching blocks")
            return
        }
        #expect(ids == [0, 2, 5])
        #expect(ids.map { chapters.chapterIndex(containing: $0) } == [0, 1, 2])
    }

    @Test func returnsAllMatchesAtThePreviewBlockLimit() async throws {
        let blocks = try await render(String(repeating: "項目\n\n", count: 2_000))

        #expect(try await MarkdownReaderSearch.search("項目", in: blocks) == .matches(Array(0..<2_000)))
    }

    @Test func searchesProjectedLabelsAndCodedLiteralsButNotHiddenAuthorReferences() async throws {
        let blocks = try await render("""
            # 見出し

            [リンク][private-ref] ![眺め](../private-image.png) <https://example.invalid/visible> `inlineLiteral`

            ```md
            [codeLabel](../coded-target.md)
            ```

            [private-ref]: ../private-link.md "private-title"
            """)

        #expect(try await MarkdownReaderSearch.search("見出し", in: blocks) == .matches([0]))
        #expect(try await MarkdownReaderSearch.search("眺め", in: blocks) == .matches([1]))
        #expect(try await MarkdownReaderSearch.search("リンク", in: blocks) == .matches([1]))
        #expect(try await MarkdownReaderSearch.search("https://example.invalid/visible", in: blocks) == .matches([1]))
        #expect(try await MarkdownReaderSearch.search("INLINELITERAL", in: blocks) == .matches([1]))
        #expect(try await MarkdownReaderSearch.search("[codelabel](../coded-target.md)", in: blocks) == .matches([2]))
        for hidden in ["private-ref", "../private-image.png", "../private-link.md", "private-title"] {
            #expect(try await MarkdownReaderSearch.search(hidden, in: blocks) == .matches([]))
        }
    }

    @Test func doesNotSearchFallbacksWithoutTextualRuns() async throws {
        let overLimitColumns = MarkdownPreview.tableColumnLimit + 1
        let wideTable = ["| hidden-cell" + String(repeating: " | 値", count: overLimitColumns - 1) + " |",
                         String(repeating: "| --- ", count: overLimitColumns) + "|"].joined(separator: "\n")
        let blocks = try await render("<section>hidden-html</section>\n\n\(wideTable)\n\n---")
        try #require(blocks.map(\.kind) == [.unsupported(.html), .unsupported(.table), .thematicBreak])

        for hidden in ["hidden-html", "hidden-cell", "HTML", "表", "---"] {
            #expect(try await MarkdownReaderSearch.search(hidden, in: blocks) == .matches([]))
        }
    }

    @Test func searchesWithinEachTableCellAndReturnsTheTableOnlyOnce() async throws {
        let blocks = try await render("""
            ## 日記

            | 見出し | 記録 |
            | --- | --- |
            | 青い**桜** | [桜が咲く](./hidden-table-link.md) |

            本文
            """)
        #expect(try await MarkdownReaderSearch.search("青い桜", in: blocks) == .matches([1]))
        #expect(try await MarkdownReaderSearch.search("桜", in: blocks) == .matches([1]))
        #expect(try await MarkdownReaderSearch.search("記録", in: blocks) == .matches([1]))
        #expect(try await MarkdownReaderSearch.search("桜桜", in: blocks) == .matches([]))
        #expect(try await MarkdownReaderSearch.search("hidden-table-link", in: blocks) == .matches([]))
    }

    @Test func findsTheLateMatchInTheLongSearchAcceptanceSample() async throws {
        let nearMatch = String(repeating: "あ", count: 20_000)
        let query = String(repeating: "あ", count: 165) + "い"
        let blocks = try await render(nearMatch + "\n\n" + query)
        #expect(try await MarkdownReaderSearch.search(query, in: blocks) == .matches([1]))

        let matchID = UUID()
        let sections = try await MarkdownBookPreview.render([
            .init(id: UUID(), title: "先の原稿", text: nearMatch),
            .init(id: matchID, title: "後の原稿", text: query),
        ])
        #expect(try await MarkdownReaderSearch.searchBook(query, in: sections) == .matches([
            .init(sectionID: matchID, blockIndex: 0),
        ]))
    }

    @Test func onlyTheActiveRequestOfTheOpenReaderCanUseAResult() {
        let old = MarkdownReaderSearch.Request(query: "桜")
        let current = MarkdownReaderSearch.Request(query: "桜")
        #expect(!old.isActive(current, readerIsCurrent: { true }))
        #expect(!current.isActive(nil, readerIsCurrent: { true }))
        #expect(!current.isActive(current, readerIsCurrent: { false }))
        #expect(current.isActive(current, readerIsCurrent: { true }))
    }

    @Test func cancelledSearchDoesNotReturnSingleOrBookResults() async throws {
        let sections = try await MarkdownBookPreview.render([
            .init(id: UUID(), title: "試験用の原稿", text: "桜"),
            .init(id: UUID(), title: "別の原稿", text: "桜"),
        ])
        let blocks = try #require(sections.first?.blocks)
        let request = MarkdownReaderSearch.Request(query: "桜")
        await withDiscardingTaskGroup { group in
            group.cancelAll()
            group.addTask {
                #expect(!request.isActive(request, readerIsCurrent: { true }))
                // A cancelled search is not a valid match list (including an empty list).
                await #expect(throws: CancellationError.self) {
                    try await MarkdownReaderSearch.search("桜", in: blocks)
                }
                await #expect(throws: CancellationError.self) {
                    try await MarkdownReaderSearch.searchBook("桜", in: sections)
                }
            }
        }
    }

    private func render(_ source: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> [MarkdownPreview.Block] {
        let result = try await MarkdownPreview.render(source)
        guard case .rendered(let blocks) = result else {
            Issue.record("Expected rendered blocks, got \(result)", sourceLocation: sourceLocation)
            throw RenderUnavailable()
        }
        return blocks
    }

    private struct RenderUnavailable: Error {}
}
