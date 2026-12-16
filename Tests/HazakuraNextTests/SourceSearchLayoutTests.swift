import AppKit
import Foundation
import SwiftUI
import HazakuraNextCore
@testable import HazakuraNext
import Testing

@MainActor
struct SourceSearchLayoutTests {
    private final class Host: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isVisible: Bool { true }
    }

    @Test func markedFindFieldDoesNotLeaveViewTreeWhenResizing() async throws {
        _ = NSApplication.shared
        let session = WorkspaceSession(source: "あいうえお")
        let owner = Host(contentRect: NSRect(x: 0, y: 0, width: 640, height: 140),
                         styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        session.window = owner
        session.requestSourceSearch()
        let request = try #require(session.sourceSearchRequest)
        let host = NSHostingView(rootView: SourceSearchView(session: session, request: request, showsReplacement: true))
        owner.contentView = host
        defer { owner.contentView = nil }
        host.layoutSubtreeIfNeeded()
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        @MainActor func fields(_ root: NSView) -> [NSTextField] {
            if let field = root as? NSTextField { return [field] }
            return root.subviews.flatMap { fields($0) }
        }
        let visible = fields(host)
        try #require(visible.count == 2)
        let replacement = try #require(visible.first { $0.placeholderString?.contains("置換後") == true })
        try #require(owner.makeFirstResponder(replacement))
        let editor = try #require(owner.firstResponder as? NSTextView)
        try #require(editor.isFieldEditor)
        editor.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(editor.hasMarkedText())
        for width in [480, 820, 640] {
            owner.setContentSize(NSSize(width: width, height: 120))
            host.rootView = SourceSearchView(session: session, request: request, showsReplacement: true)
            host.layoutSubtreeIfNeeded()
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            #expect(fields(host).contains { $0 === replacement })
            #expect(owner.firstResponder === editor && editor.hasMarkedText())
            #expect(editor.string == "かな")
            #expect(!session.canReplaceSourceSearchMatch)
            #expect(session.tabs.selectedTab?.document.source == "あいうえお")
        }
        editor.unmarkText()
        #expect(session.canReplaceSourceSearchMatch)
    }
}
