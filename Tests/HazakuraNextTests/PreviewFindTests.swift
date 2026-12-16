import AppKit
@testable import HazakuraNext
import HazakuraNextCore
@testable import HazakuraNextEditor
import SwiftUI
import Testing

@MainActor
struct PreviewFindTests {
    private func render(_ source: String) async throws -> [MarkdownPreview.Block] {
        guard case .rendered(let blocks) = try await MarkdownPreview.renderForWorkspacePreview(source, includesSourceOffsets: true) else {
            throw PreviewFailure.unavailable
        }
        return blocks
    }
    private enum PreviewFailure: Error { case unavailable }

    @Test func previewSelectionStartsAtTheSelectedOccurrence() async throws {
        let blocks = try await render("花\n\n🌸花と**花**")
        let selection = PreviewTextSelection(.rendered(blocks))
        selection.begin(at: .init(block: 1, offset: 5))
        selection.extend(to: .init(block: 1, offset: 4))
        let seed = try #require(selection.searchSeed)
        var hits = try await PreviewFind.search(seed.query, in: blocks, seed: seed)
        #expect(hits.count == 3 && hits.index == 2)
        hits.step(1)
        #expect(hits.index == 0)
        #expect(try await PreviewFind.search("と", in: blocks, seed: seed).index == 0)
    }

    @Test(arguments: ["あああ", "ああああ", "あああ・ああ"])
    func overlappingSelectionKeepsTheMatchCoveringItsStart(text: String) async throws {
        let blocks = try await render("ああ\n\n" + text)
        let seed = PreviewFind.Seed(query: "ああ", block: 1, offset: 1)
        var hits = try await PreviewFind.search(seed.query, in: blocks, seed: seed)
        #expect(hits.active == .init(block: 1))
        #expect(hits.index == 1)
        hits.step(-1)
        #expect(hits.active == .init(block: 0))
    }

    @Test(arguments: [1, 65])
    func previewFindTargetsTheActiveColumnInWideTables(_ rows: Int) async throws {
        let header = "|" + String(repeating: " 見出し |", count: 16)
        let separator = "|" + String(repeating: " --- |", count: 16)
        let row = "| 先頭の桜 |" + String(repeating: " 本文 |", count: 14) + " 末尾の桜 |"
        let blocks = try await render(([header, separator] + Array(repeating: row, count: rows)).joined(separator: "\n"))
        var find = try await PreviewFind.search("桜", in: blocks)
        #expect(find.tableMatch(in: 0)?.cell == 16)
        #expect(find.tableMatch(in: 1) == nil)
        find.step(1)
        #expect(find.tableMatch(in: 0)?.cell == 31)
        #expect(find.tableMatch(in: 0)?.range == NSRange(location: 3, length: 1))
        find.step(-1)
        #expect(find.tableMatch(in: 0)?.cell == 16)
    }

    @Test func matchesStyledTextAndCountsOccurrencesWithinEachCell() async throws {
        let blocks = try await render("""
        🌸青い**桜**と[青い桜](https://example.org/hidden)

        | 花 | 色 |
        | --- | --- |
        | 青い桜 | 青い桜 |
        """)
        var hits = try await PreviewFind.search("青い桜", in: blocks)
        #expect(hits.count == 4)
        let group = try #require(hits.groups[.init(block: 0)])
        #expect(group.ranges.map(\.location) == [2, 6])
        let styled = hits.highlighted(AttributedString("🌸青い桜と青い桜"), block: 0)
        #expect(styled.runs.filter { $0.swiftUI.backgroundColor != nil }.count == 2)
        hits.step(-1)
        #expect(hits.active == .init(block: 1, cell: 3))
        hits.step(1)
        #expect(hits.index == 0)
        #expect(try await PreviewFind.search("hidden", in: blocks).count == 0)
        #expect(try await PreviewFind.search("花色", in: blocks).count == 0)
    }

    @Test func refocusPreservesTheBarAndSingleMatchScrollRequestsAreDistinct() async throws {
        let session = WorkspaceSession(source: "一つだけ")
        session.setWorkspaceDisplayMode(.previewOnly)
        session.workspacePreviewLayoutChanged(width: 1100)
        session.requestSourceSearch()
        let id = try #require(session.previewFindID)
        let focus = session.previewFindFocusID
        session.requestSourceSearch()
        #expect(session.previewFindID == id && session.previewFindFocusID != focus)
        var result = try await PreviewFind.search("一つ", in: render("一つだけ"))
        let first = try #require(result.scrollID)
        result.step(1)
        let second = try #require(result.scrollID)
        #expect(first != second && result.index == 0)
        result.step(-1)
        #expect(result.scrollID != second && result.index == 0)
    }

    @Test func noFindForEmptyOversizedOrFailedPreviewAndOldResultsCannotCloseNewFind() throws {
        let session = WorkspaceSession(source: "")
        session.setWorkspaceDisplayMode(.previewOnly)
        session.workspacePreviewLayoutChanged(width: 1100)
        let id = try #require(session.tabs.selectedID)
        for source in ["", String(repeating: "a", count: MarkdownPreview.standardInputByteLimit + 1)] {
            session.applyCommittedSource(source, to: id)
            session.requestSourceSearch()
            #expect(!session.canRequestSourceSearch && session.previewFindID == nil)
        }
        session.applyCommittedSource("非表示", to: id)
        let old = try #require(session.markdownPreviewRevision)
        session.requestSourceSearch()
        session.recordPaneAvailability(false, for: old)
        #expect(!session.canRequestSourceSearch && session.previewFindID == nil)
        session.applyCommittedSource("本文", to: id)
        session.requestSourceSearch()
        session.recordPaneAvailability(false, for: old)
        #expect(session.canRequestSourceSearch && session.previewFindID != nil)
    }

    @Test func routesFindAndJumpsOnlyFromTheCurrentPreview() async throws {
        let prefix = "🌸 同じ**段落**\r\n\r\n"
        let source = prefix + "🌸 同じ**段落**"
        let session = WorkspaceSession(source: source)
        let block = try #require(try await render(source).last)
        session.setWorkspaceDisplayMode(.previewOnly)
        session.workspacePreviewLayoutChanged(width: 1100)
        let revision = try #require(session.markdownPreviewRevision)
        session.requestSourceSearch()
        #expect(session.previewFindID != nil && session.sourceSearchRequest == nil)
        #expect(session.workspaceDisplayMode == .previewOnly)
        session.editPreviewBlock(block, revision: revision)
        #expect(session.workspaceDisplayMode == .editorOnly && session.previewFindID == nil)
        let reveal = try #require(session.readySourceRevealID)
        #expect(session.takeSourceReveal(reveal, documentID: revision.documentID, editorSource: source)
                == NSRange(location: prefix.utf16.count, length: 0))
        session.setWorkspaceDisplayMode(.split)
        session.workspacePreviewLayoutChanged(width: 1100)
        session.previewWasLastActive = true
        session.requestSourceSearch()
        #expect(session.previewFindID != nil && session.sourceSearchRequest == nil)
        session.applyCommittedSource("別の文", to: revision.documentID)
        session.editPreviewBlock(block, revision: revision)
        #expect(session.readySourceRevealID == nil && session.previewFindID == nil)
        session.previewWasLastActive = false
        session.requestSourceSearch()
        #expect(session.sourceSearchRequest != nil && session.previewFindID == nil)
    }

    @Test func highlightsPastBothLimitsAndPreservesReplaceAllGuard() async throws {
        let source = String(repeating: "🌸桜\r\n", count: 1_025)
        let session = WorkspaceSession(source: source)
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        let report = try #require(await session.searchSource(request.id, query: "🌸桜"))
        let ranges = report.results.highlights
        #expect(ranges.count == 1_025)
        #expect(Array(ranges.intersecting(2..<6)) == [NSRange(location: 0, length: 3), NSRange(location: 5, length: 3)])
        #expect(ranges.intersecting(3..<5).isEmpty)
        #expect(!session.requestAllSourceReplacements(request.id, reportID: report.id, text: "花"))
        #expect(!session.requestSourceReplacement(request.id, reportID: report.id, matchID: 5121, text: "花"))
        #expect(session.selectSourceSearchMatch(request.id, reportID: report.id, matchID: 5120))
        #expect(session.takeSourceReveal(request.id, documentID: request.documentID, editorSource: source)
                == NSRange(location: 5120, length: 3))
    }

    @Test func singleReplacementUsesTheValidatedRangeBeyondTheBatchLimit() async throws {
        let prefix = String(repeating: "桜\r\n", count: 1_024)
        let source = prefix + "桜"
        let session = WorkspaceSession(source: source)
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        let report = try #require(await session.searchSource(request.id, query: "桜"))
        try #require(session.requestSourceReplacement(request.id, reportID: report.id,
                                                      matchID: prefix.utf16.count, text: "葉桜"))
        let pending = try #require(session.pendingSourceReplacement)
        #expect(pending.result.utf8.elementsEqual((prefix + "葉桜").utf8))
        #expect(session.tabs.selectedTab?.document.source == source)
    }

    @Test func selectedQueryAndBackRestoreTheOriginalRangeWithoutEditing() async throws {
        _ = NSApplication.shared
        let source = "🌸桜\r\n" + String(repeating: "桜", count: 80)
        let session = WorkspaceSession(source: source)
        let id = try #require(session.tabs.selectedID)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let view = TextKitEditor.makeScrollView(initialText: source, documentID: id, coordinator: nil)
        window.contentView = view
        session.window = window
        let editor = try #require(view.documentView as? NSTextView)
        let original = NSRange(location: 2, length: 1)
        editor.setSelectedRange(original)
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        #expect(request.initialQuery == "桜")
        let report = try #require(await session.searchSource(request.id, query: request.initialQuery))
        let last = try #require(report.results.highlights.last)
        session.previewSourceSearchMatch(request.id, range: last)
        #expect(editor.selectedRange() == last)
        session.cancelSourceSearch(request.id)
        try #require(session.canReturnToPosition)
        session.returnToPosition()
        let reveal = try #require(session.readySourceRevealID)
        #expect(session.takeSourceReveal(reveal, documentID: id, editorSource: source) == original)
        #expect(!session.canReturnToPosition)
        #expect(!editor.hasMarkedText() && editor.undoManager?.canUndo != true)
        #expect(editor.string.utf8.elementsEqual(source.utf8))
        #expect(session.tabs.selectedTab?.document.revision == request.revision)

        editor.setSelectedRange(original)
        session.requestLineJump()
        let jump = try #require(session.lineJumpRequest)
        try #require(session.confirmLineJump(jump.id, line: 2))
        #expect(session.takeSourceReveal(jump.id, documentID: id, editorSource: source)?.location == 5)
        #expect(session.canReturnToPosition)
        session.applyCommittedSource("新しい原稿", to: id)
        session.returnToPosition()
        #expect(!session.canReturnToPosition && session.readySourceRevealID == nil)
    }
}
