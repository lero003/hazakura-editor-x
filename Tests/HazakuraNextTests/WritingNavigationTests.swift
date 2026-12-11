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
