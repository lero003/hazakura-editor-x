import AppKit
@testable import HazakuraNext
import HazakuraNextCore
@testable import HazakuraNextEditor
import Testing

@MainActor
struct WritingNavigationTests {
    @Test func startsAtOrAfterCursorAndWrapsOnlyAtTheEnd() throws {
        let source = String(repeating: "🌸花\r\n", count: 1_100)
        let hits = try #require(SourceSearch.search("花", in: source, collectingHighlights: true)?.highlights)
        #expect(hits.initialIndex(from: 0) == 0)
        #expect(hits.initialIndex(from: 2) == 0)
        #expect(hits.initialIndex(from: 3) == 1)
        #expect(hits.initialIndex(from: 5_122) == 1_024)
        #expect(hits.initialIndex(from: source.utf16.count) == 0)
        #expect(SourceSearch.search("月", in: source)?.highlights.initialIndex(from: 0) == nil)
    }

    @Test func denseMarkersAreBoundedByDisplayHeight() {
        let dense = SearchMarkers(offsets: Array(UInt32(0)..<100_000), length: 100_000, active: 50_000)
        #expect(dense.rows(height: 333) == Array(0..<333))
        #expect(dense.row(for: dense.active, height: 333) == 166)
        #expect(dense.rows(height: 0).isEmpty)
        let sparse = SearchMarkers(offsets: [0, 1, 54, 99], length: 100)
        #expect(sparse.rows(height: 10) == [0, 5, 9])
        #expect(SearchMarkers().rows(height: 100).isEmpty)
    }

    @Test func countsGraphemesInUTF16Selections() async throws {
        let selected = "🌸か\u{3099}\r\n👩‍💻"
        let source = "甲" + selected + "乙"
        let range = NSRange(location: 1, length: selected.utf16.count)
        #expect(try await WorkspaceStatusBar.selectionCount(range, in: source) == 4)
        #expect(try await WorkspaceStatusBar.selectionCount(NSRange(location: 1, length: 0), in: source) == nil)
        #expect(try await WorkspaceStatusBar.selectionCount(NSRange(location: 2, length: 1), in: source) == nil)
    }

    @Test func previewAndReaderUseTheSamePhysicalParagraph() async throws {
        let prefix = "# 🌸\r\n\r\n同じ段落\r\n\r\n"
        let source = prefix + "同じ段落\r\n続き\r\n\r\n末尾"
        let offset = prefix.utf16.count + "同じ段落\r\n続".utf16.count
        let fixture = try Fixture(source: source)
        defer { fixture.window.close() }
        let session = fixture.session
        fixture.editor.setSelectedRange(NSRange(location: offset, length: 0))
        session.setWorkspaceDisplayMode(.previewOnly)
        session.workspacePreviewLayoutChanged(width: 1000)
        let revision = try #require(session.markdownPreviewRevision)
        let jump = try #require(session.pendingPaneJump(for: revision))
        #expect(jump.offset == offset)
        guard case .rendered(let pane) = try await MarkdownPreview.renderForWorkspacePreview(source, includesSourceOffsets: true),
              case .rendered(let reader) = try await MarkdownPreview.renderForReader(source, includesSourceOffsets: true) else {
            Issue.record("Expected rendered source positions")
            return
        }
        #expect(MarkdownReadingResume.block(at: offset, in: pane) == 2)
        #expect(MarkdownReadingResume.block(at: 0, in: pane) == 0)
        #expect(MarkdownReadingResume.block(at: source.utf16.count, in: pane) == 3)
        session.setWorkspaceDisplayMode(.split)
        session.requestWritingPosition()
        let second = try #require(session.pendingPaneJump(for: revision))
        #expect(second.offset == offset && second.id != jump.id)
        session.requestMarkdownPreview()
        let snapshot = try #require(session.markdownPreview)
        #expect(snapshot.readingResume.resolve(in: reader) == .block(2))
        session.dismissMarkdownPreview(snapshot.id)
        session.applyCommittedSource("更新", to: revision.documentID)
        #expect(session.pendingPaneJump(for: revision) == nil)
    }

    @Test func nativeChangesShiftBackPositionAndUndoRestoresIt() throws {
        let source = "序文\r\n🌸桜の章\r\n終わり"
        let fixture = try Fixture(source: source)
        defer { fixture.window.close() }
        let editor = fixture.editor
        let session = fixture.session
        let id = try #require(session.tabs.selectedID)
        let original = NSRange(location: 6, length: 1)
        editor.setSelectedRange(original)
        session.requestLineJump()
        let jump = try #require(session.lineJumpRequest)
        try #require(session.confirmLineJump(jump.id, line: 1))
        editor.setSelectedRange(try #require(session.takeSourceReveal(jump.id, documentID: id, editorSource: source)))
        editor.insertText("🌸追記", replacementRange: NSRange(location: 0, length: 0))
        #expect(session.navigationHistory[id]?.ranges.last == NSRange(location: 10, length: 1))
        #expect(session.canReturnToPosition)
        let undo = try #require(editor.undoManager)
        undo.undo()
        #expect(session.navigationHistory[id]?.ranges.last == original)
        #expect(editor.string.utf8.elementsEqual(source.utf8))
        undo.redo()
        session.returnToPosition()
        let reveal = try #require(session.readySourceRevealID)
        let range = try #require(session.takeSourceReveal(reveal, documentID: id, editorSource: editor.string))
        #expect((editor.string as NSString).substring(with: range) == "桜")
        #expect(!session.canReturnToPosition)
    }

    @Test func replacementsDropOnlyTheOverlappingTargets() {
        let edit = EditorTextChange(removed: NSRange(location: 5, length: 2), insertedLength: 1)
        #expect(edit.relocating(NSRange(location: 3, length: 2)) == NSRange(location: 3, length: 2))
        #expect(edit.relocating(NSRange(location: 4, length: 3)) == nil)
        #expect(edit.relocating(NSRange(location: 5, length: 0)) == nil)
        #expect(edit.relocating(NSRange(location: 7, length: 0)) == NSRange(location: 6, length: 0))
    }

    @Test func repeatAfterEscapeUsesAllOffsetsThenRebuildsOnNativeEdit() async throws {
        let source = String(repeating: "桜 ", count: 1_100)
        let fixture = try Fixture(source: source)
        defer { fixture.window.close() }
        let session = fixture.session
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        let report = try #require(await session.searchSource(request.id, query: "桜"))
        let hits = report.results.highlights
        try #require(hits.count == 1_100 && report.results.hasCompleteHighlights)
        session.previewSourceSearchMatch(request.id, range: hits[63])
        session.previewSourceSearchMatch(request.id, range: hits[64])
        session.cancelSourceSearch(request.id)
        for (direction, index) in [(SourceSearch.Direction.next, 65), (.previous, 64)] {
            try #require(session.canRepeatSourceSearch(direction))
            #expect(session.repeatSourceSearch(direction) == nil)
            let reveal = try #require(session.readySourceRevealID)
            #expect(session.takeSourceReveal(reveal, documentID: request.documentID, editorSource: source) == hits[index])
        }
        fixture.editor.insertText("花びら", replacementRange: hits[64])
        let work = try #require(session.repeatSourceSearch(.next))
        await work.value
        let reveal = try #require(session.readySourceRevealID)
        let range = session.takeSourceReveal(reveal, documentID: request.documentID, editorSource: fixture.editor.string)
        #expect(range == NSRange(location: hits[65].location + 2, length: 1))
        #expect(session.repeatSourceSearch(.previous) == nil)
        let back = try #require(session.readySourceRevealID)
        #expect(session.takeSourceReveal(back, documentID: request.documentID, editorSource: fixture.editor.string) == hits[63])
    }

    @Test func paneReadingPositionWinsWhenExpandingOrOpeningReaderFromMenu() throws {
        let fixture = try Fixture(source: "一\n\n二\n\n三")
        defer { fixture.window.close() }
        let session = fixture.session
        session.setWorkspaceDisplayMode(.split)
        session.workspacePreviewLayoutChanged(width: 1100)
        let revision = try #require(session.markdownPreviewRevision)
        session.previewWasLastActive = true
        session.paneReadingPosition = .init(revision: revision, blockIndex: 2)
        session.requestMarkdownPreview()
        let snapshot = try #require(session.markdownPreview)
        #expect(snapshot.readingResume == .sameRevision(2))
        session.rememberMarkdownReadingPosition(2, previewID: snapshot.id)
        session.dismissMarkdownPreview(snapshot.id)
        session.setWorkspaceDisplayMode(.previewOnly)
        #expect(session.paneJump == nil)
        session.paneReadingPosition = .init(revision: revision, blockIndex: 0)
        session.requestMarkdownPreview()
        let first = try #require(session.markdownPreview)
        #expect(first.readingResume == .sameRevision(0))
        session.dismissMarkdownPreview(first.id)
        session.workspacePreviewLayoutChanged(width: nil)
        session.workspacePreviewLayoutChanged(width: 1100)
        session.requestMarkdownPreview()
        #expect(session.markdownPreview?.readingResume == .sameRevision(2))
    }

    @Test func readerHeadingRecordsHistoryAndBackSkipsCurrentSelection() throws {
        let source = "甲乙丙\n\n# 見出し"
        let fixture = try Fixture(source: source)
        defer { fixture.window.close() }
        let session = fixture.session
        for offset in [1, 2] {
            fixture.editor.setSelectedRange(NSRange(location: offset, length: 0))
            session.requestMarkdownPreview()
            let preview = try #require(session.markdownPreview)
            try #require(session.requestMarkdownReveal(preview.id, offset: 5))
            session.dismissMarkdownPreview(preview.id)
            _ = try #require(session.takeSourceReveal(preview.id, documentID: preview.documentID, editorSource: source))
        }
        session.returnToPosition()
        let reveal = try #require(session.readySourceRevealID)
        let document = try #require(session.tabs.selectedID)
        #expect(session.takeSourceReveal(reveal, documentID: document, editorSource: source)?.location == 1)
        #expect(!session.canReturnToPosition)
    }

    @MainActor private struct Fixture {
        let session: WorkspaceSession
        let window: NSWindow
        let editor: NSTextView
        let coordinator: TextKitEditor.Coordinator

        init(source: String) throws {
            _ = NSApplication.shared
            let session = WorkspaceSession(source: source)
            self.session = session
            let id = try #require(session.tabs.selectedID)
            let view = TextKitEditor(initialText: source, documentID: id, canEdit: { session.canEditSource }) {
                session.applyCommittedSource($0, to: id)
            }.trackingCommittedChanges { session.prepareNavigationHistory(for: id, changes: $0, source: $1) }
            coordinator = view.makeCoordinator()
            let scroll = TextKitEditor.makeScrollView(initialText: source, documentID: id, coordinator: coordinator)
            editor = try #require(scroll.documentView as? NSTextView)
            window = NSWindow(contentRect: .init(x: 0, y: 0, width: 480, height: 240),
                              styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = scroll
            session.window = window
            try #require(window.makeFirstResponder(editor))
        }
    }
}
