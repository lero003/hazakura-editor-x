import AppKit
import HazakuraNextCore
import SwiftUI
import Testing
@testable import HazakuraNext

@MainActor
struct PreviewTextSelectionTests {
    @Test(arguments: [false, true])
    func copiesRenderedTextAcrossParagraphsInEitherDirection(reverse: Bool) async throws {
        let result = try await MarkdownPreview.renderForWorkspacePreview(
            "# 前🌸章\n\n**太字**と[リンク](https://example.org/)\n\nか\u{3099}きく", includesLinkDestinations: true)
        let selection = PreviewTextSelection(result)
        let first = PreviewTextSelection.Position(block: 0, offset: 1)
        let last = PreviewTextSelection.Position(block: 2, offset: 2)
        selection.begin(at: reverse ? last : first)
        selection.extend(to: reverse ? first : last)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        selection.write(to: pasteboard)
        #expect(pasteboard.string(forType: .string) == "🌸章\n\n太字とリンク\n\nか\u{3099}")
        selection.extend(to: reverse ? last : first)
        #expect(selection.selectedText().isEmpty)
        #expect(!selection.hasSelection)
        selection.selectAll()
        #expect(selection.selectedText() == "前🌸章\n\n太字とリンク\n\nか\u{3099}きく")
    }

    @Test func selectionStopsAtIndependentContent() async throws {
        let result = try await MarkdownPreview.renderForWorkspacePreview("本文\n\n```\ncode\n```\n\n末尾")
        let selection = PreviewTextSelection(result)
        selection.begin(at: .init(block: 0, offset: 0))
        selection.extend(to: .init(block: 2, offset: 2))
        #expect(selection.selectedText() == "本文")
        selection.begin(at: .init(block: 2, offset: 2))
        selection.extend(to: .init(block: 0, offset: 0))
        #expect(selection.selectedText() == "末尾")
    }

    @Test(arguments: ["```\nprint(1)\n```", "| A | B |\n|---|---|\n| 春 | 夏 |"])
    func selectAllStaysWithinTheCurrentProseSection(separator: String) async throws {
        let result = try await MarkdownPreview.renderForWorkspacePreview("# 前章\n\n春\n\n" + separator + "\n\n# 後章\n\n秋")
        let selection = PreviewTextSelection(result)
        selection.begin(at: .init(block: 1, offset: 1))
        selection.selectAll()
        #expect(selection.selectAllIsLimited)
        #expect(selection.selectedText() == "前章\n\n春")
        selection.begin(at: .init(block: 3, offset: 0))
        selection.selectAll()
        #expect(selection.selectedText() == "後章\n\n秋")
    }

    @Test func hiddenCommentsOutsideTheVisibleProseDoNotLimitSelectAll() async throws {
        let result = try await MarkdownPreview.renderForWorkspacePreview("<!-- 先頭 -->\n\n本文\n\n<!-- 末尾 -->")
        guard case .rendered(let blocks) = result else { throw CocoaError(.fileReadCorruptFile) }
        let first = blocks.firstIndex { $0.isSelectableProse }
        let index = try #require(first)
        let selection = PreviewTextSelection(result)
        selection.begin(at: .init(block: index, offset: 0))
        selection.selectAll()
        #expect(selection.selectedText() == "本文")
        #expect(!selection.selectAllIsLimited)
    }

    @Test func searchDoesNotSeedMultilineOrOversizedSelections() async throws {
        for source in ["春\n夏", String(repeating: "あ", count: SourceSearch.inputByteLimit / 3 + 1)] {
            let result = try await MarkdownPreview.renderForWorkspacePreview(source, preservesSoftBreaks: true)
            let selection = PreviewTextSelection(result)
            selection.begin(at: .init(block: 0, offset: 0))
            selection.selectAll()
            #expect(selection.selectedText() == source)
            #expect(selection.searchSeed == nil)
        }
    }

    @Test func newDraftRejectsCompositionStalePreviewAndFullWorkspace() throws {
        let session = WorkspaceSession(source: "原稿")
        session.setWorkspaceDisplayMode(.previewOnly)
        session.workspacePreviewLayoutChanged(width: 1100)
        let revision = try #require(session.markdownPreviewRevision)
        try #require(session.canCreatePreviewDraft(for: revision))
        session.setEditorComposition(true, in: revision.documentID)
        session.createPreviewDraft("変換中", for: revision)
        session.setEditorComposition(false, in: revision.documentID)
        session.applyCommittedSource("更新した原稿", to: revision.documentID)
        session.createPreviewDraft("古い版", for: revision)
        #expect(session.tabs.tabs.count == 1)
        #expect(session.tabs.selectedTab?.document.source == "更新した原稿")
        for _ in 1..<ScratchTabs.limit { session.newTab() }
        session.setWorkspaceDisplayMode(.previewOnly)
        let latest = try #require(session.markdownPreviewRevision)
        #expect(session.tabs.tabs.count == ScratchTabs.limit)
        #expect(!session.canCreatePreviewDraft(for: latest))
        session.createPreviewDraft("上限", for: latest)
        #expect(session.tabs.selectedID == latest.documentID)
    }

    @Test func manyParagraphsAroundATallTableLoadLazilyAndCanJumpToTheLastParagraph() async throws {
        _ = NSApplication.shared
        let source = String(repeating: "春の雨。\n\n", count: 300) + "| 朝 | 夜 |\n|---|---|\n"
            + String(repeating: "| 春 | 花 |\n", count: 100) + "\n末尾の段落"
        let session = WorkspaceSession(source: source)
        let frame = NSRect(x: -10000, y: -10000, width: 720, height: 480)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        session.window = window
        session.setWorkspaceDisplayMode(.previewOnly)
        session.workspacePreviewLayoutChanged(width: 1100)
        let revision = try #require(session.markdownPreviewRevision)
        let snapshot = try #require(session.captureManualMarkdownPanePreview(for: revision))
        let pane = WorkspaceMarkdownPaneBody(snapshot: snapshot, revision: revision, session: session,
                                             language: .japanese, textSize: 16, preservesSoftBreaks: false)
        let host = NSHostingView(rootView: pane.frame(width: 720, height: 480))
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func rows(_ view: NSView) -> [PreviewProseView] {
            if let row = view as? PreviewProseView { return [row] }
            return view.subviews.flatMap(rows)
        }
        func waitForRow(_ text: String) async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            repeat {
                host.layoutSubtreeIfNeeded()
                if rows(host).contains(where: { $0.string == text && $0.visibleRect.intersects($0.bounds) }) { return }
                try await Task.sleep(for: .milliseconds(15))
            } while ContinuousClock.now < deadline
            Issue.record("Expected visible paragraph: \(text)")
        }
        try await waitForRow("春の雨。")
        #expect(rows(host).count < 300)
        session.paneJump = .init(documentID: revision.documentID, revision: revision.revision, offset: source.utf16.count - 1)
        try await waitForRow("末尾の段落")
    }

    @Test func renderedUnicodeSurvivesCopyAndNewDraftByteForByte() async throws {
        let text = String(repeating: "春🌸👩🏽‍💻葛\u{E0100}か\u{3099}", count: 2_500)
        let session = WorkspaceSession(source: text)
        session.setWorkspaceDisplayMode(.previewOnly)
        session.workspacePreviewLayoutChanged(width: 1100)
        let revision = try #require(session.markdownPreviewRevision)
        let selection = PreviewTextSelection(try await MarkdownPreview.renderForWorkspacePreview(text))
        selection.begin(at: .init(block: 0, offset: 0))
        selection.selectAll()
        #expect(!selection.selectAllIsLimited)
        let clipboard = NSPasteboard.withUniqueName()
        defer { clipboard.releaseGlobally() }
        selection.write(to: clipboard)
        let copied = try #require(clipboard.string(forType: .string))
        #expect(copied.utf8.elementsEqual(text.utf8))
        session.createPreviewDraft(selection.selectedText(), for: revision)
        let draft = try #require(session.tabs.selectedTab)
        #expect(draft.id != revision.documentID)
        #expect(draft.document.source.utf8.elementsEqual(text.utf8))
        #expect(draft.document.source.count == 12_500)
    }

    @Test func dragPastRightMarginAndThroughGapKeepsAnchorAndCanReverse() async throws {
        try await Self.exerciseSelection(dispatchEvents: false)
    }

    @Test func appKitDeliversDragLinkAndDoubleClickToThePreview() async {
        // Pumping NSApplication's process-wide queue interferes with the Swift
        // Testing runner. Only the completed probe returns the sentinel code.
        await #expect(processExitsWith: .exitCode(42)) {
            try await Self.exerciseSelection(dispatchEvents: true)
            exit(42)
        }
    }

    private static func exerciseSelection(dispatchEvents: Bool) async throws {
        _ = NSApplication.shared
        let result = try await MarkdownPreview.renderForWorkspacePreview(
            "[最初の行](https://example.org/)\n\n次の段落", includesLinkDestinations: true)
        let session = WorkspaceSession(source: "最初の行\n\n次の段落")
        session.setWorkspaceDisplayMode(.previewOnly)
        session.workspacePreviewLayoutChanged(width: 1100)
        let revision = try #require(session.markdownPreviewRevision)
        var opened: [URL] = []
        var edited: [Int] = []
        guard case .rendered(let blocks) = result else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let selection = PreviewTextSelection(result)
        let host = NSHostingView(rootView: VStack(spacing: 14) {
            ForEach(blocks.indices, id: \.self) { index in
                MarkdownPreviewBlockView(block: blocks[index], panePoints: 16, paneWidth: 300,
                                         onOpenLink: { opened.append($0) }, language: .japanese, blockIndex: index)
            }
        }.frame(width: 300, height: 140).environment(\.previewTextSelection, selection)
            .overlay { PreviewSelectionSurface(selection: selection, session: session, revision: revision, language: .japanese, edit: { edited.append($0) }) })
        let frame = NSRect(x: -10000, y: -10000, width: 300, height: 140)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        session.window = window
        host.sizingOptions = []
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        let children = descendants(host)
        let surface = try #require(children.compactMap { $0 as? PreviewSelectionView }.first)
        let views = children.compactMap { $0 as? PreviewProseView }.sorted { $0.index < $1.index }
        try #require(views.count == 2)
        let first = views[0], last = views[1]
        #expect(!first.isEditable && !last.isEditable)
        func event(_ type: NSEvent.EventType, _ point: NSPoint, count: Int = 1, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags, timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                            clickCount: count, pressure: 1))
        }
        let layout = try #require(first.layoutManager)
        func highlightedOffsets() -> [Int] {
            (0..<first.string.utf16.count).filter {
                layout.temporaryAttribute(.backgroundColor, atCharacterIndex: $0, effectiveRange: nil) != nil
            }
        }
        selection.begin(at: .init(block: 0, offset: 2))
        for (end, expected) in [(4, [2, 3]), (3, [2]), (1, [1]), (0, [0, 1]), (1, [1]), (2, [])] {
            selection.extend(to: .init(block: 0, offset: end))
            #expect(highlightedOffsets() == expected)
        }
        let top = first.convert(first.bounds, to: nil)
        let bottom = last.convert(last.bounds, to: nil)
        let start = NSPoint(x: top.minX + 1, y: top.midY)
        let gap = NSPoint(x: top.maxX + 10, y: (top.minY + bottom.maxY) / 2)
        let finish = NSPoint(x: bottom.maxX - 1, y: bottom.midY)
        // Dequeue through AppKit so hit testing sees the real currentEvent.
        // The window routes subsequent drag events to the initial responder.
        func press(_ point: NSPoint, count: Int = 1) throws {
            NSApp.postEvent(try event(.leftMouseDown, point, count: count), atStart: true)
            let down = try #require(NSApp.nextEvent(matching: .leftMouseDown, until: Date(timeIntervalSinceNow: 1),
                                                   inMode: .default, dequeue: true))
            try #require(down.window === window)
            let parent = try #require(host.superview)
            let hit = host.hitTest(parent.convert(point, from: nil))
            try #require(hit === surface)
            NSApp.sendEvent(down)
            try #require(window.firstResponder === surface)
        }
        if dispatchEvents {
            try press(start)
            NSApp.sendEvent(try event(.leftMouseDragged, gap))
            try #require(selection.selectedText() == "最初の行")
            NSApp.sendEvent(try event(.leftMouseDragged, finish))
            NSApp.sendEvent(try event(.leftMouseUp, finish))
            try #require(opened.isEmpty && edited.isEmpty)
            try #require(selection.selectedText() == "最初の行\n\n次の段落")
            try #require(session.previewSelectionCount?.count == selection.selectedText().count)
            try press(start)
            NSApp.sendEvent(try event(.leftMouseUp, start))
            try #require(opened.map(\.absoluteString) == ["https://example.org/"])
            try press(finish, count: 2)
            NSApp.sendEvent(try event(.leftMouseUp, finish, count: 2))
            try #require(edited == [1])
            return
        }
        surface.mouseDown(with: try event(.leftMouseDown, start))
        surface.mouseDragged(with: try event(.leftMouseDragged, gap))
        #expect(selection.selectedText() == "最初の行")
        surface.mouseDragged(with: try event(.leftMouseDragged, finish))
        #expect(selection.selectedText() == "最初の行\n\n次の段落")
        surface.mouseDragged(with: try event(.leftMouseDragged, gap))
        #expect(selection.selectedText() == "最初の行")
        surface.mouseUp(with: try event(.leftMouseUp, finish))
        #expect(selection.selectedText() == "最初の行\n\n次の段落")
        #expect(window.firstResponder === surface)
        #expect(session.previewSelectionCount?.count == "最初の行\n\n次の段落".count)
        let firstEnd = NSPoint(x: top.maxX - 1, y: top.midY)
        surface.mouseDown(with: try event(.leftMouseDown, firstEnd, flags: .shift))
        surface.mouseUp(with: try event(.leftMouseUp, firstEnd, flags: .shift))
        #expect(selection.selectedText() == "最初の行")
        session.requestSourceSearch()
        #expect(session.previewFindSeed?.query == "最初の行")
        session.previewFindID = nil
        surface.mouseDown(with: try event(.leftMouseDown, finish, flags: .shift))
        surface.mouseUp(with: try event(.leftMouseUp, finish, flags: .shift))
        #expect(selection.selectedText() == "最初の行\n\n次の段落")
        #expect(selection.searchSeed == nil)
        let item = NSMenuItem(title: "コピー", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        #expect(surface.validateMenuItem(item))
        #expect(opened.isEmpty && edited.isEmpty)
        surface.mouseDown(with: try event(.leftMouseDown, NSPoint(x: top.maxX - 1, y: top.midY)))
        surface.mouseDragged(with: try event(.leftMouseDragged, finish))
        surface.mouseUp(with: try event(.leftMouseUp, finish))
        #expect(surface.validateMenuItem(item))
        #expect(selection.selectedText() == "次の段落")

        surface.mouseDown(with: try event(.leftMouseDown, start))
        surface.mouseUp(with: try event(.leftMouseUp, start))
        #expect(opened.map(\.absoluteString) == ["https://example.org/"])
        surface.mouseDown(with: try event(.leftMouseDown, finish, count: 2))
        surface.mouseUp(with: try event(.leftMouseUp, finish, count: 2))
        #expect(edited == [1])
        surface.selectAll(nil)
        #expect(surface.validateMenuItem(item))
        window.makeFirstResponder(nil)
        #expect(!surface.validateMenuItem(item))
        #expect(selection.selectedText().isEmpty)
        #expect(session.previewSelectionCount == nil)

        surface.mouseDown(with: try event(.leftMouseDown, start))
        surface.selectAll(nil)
        let menu = try #require(surface.menu(for: event(.rightMouseDown, start)))
        let draft = try #require(menu.item(withTitle: "選択範囲から新規原稿を作成"))
        try #require(surface.validateMenuItem(draft))
        let action = try #require(draft.action)
        _ = surface.perform(action, with: draft)
        #expect(session.tabs.tabs.count == 2)
        let tab = try #require(session.tabs.selectedTab)
        #expect(tab.isDirty && tab.workspaceFilename == nil)
        #expect(tab.document.source == "最初の行\n\n次の段落")
        #expect(session.tabs.recoveryDraft(for: tab.id)?.source == tab.document.source)
        #expect(session.workspaceDisplayMode == .editorOnly)
        #expect(!surface.validateMenuItem(draft))
        _ = surface.perform(action, with: draft)
        #expect(session.tabs.tabs.count == 2)
    }
}
