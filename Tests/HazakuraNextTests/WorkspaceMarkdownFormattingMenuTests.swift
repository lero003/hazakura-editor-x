import HazakuraNextCore
import AppKit
import Foundation
import HazakuraNextEditor
import Testing
@testable import HazakuraNext

@MainActor
struct WorkspaceMarkdownFormattingMenuTests {
    private enum Command: CaseIterable, Sendable {
        case bold, italic, code

        func title(_ language: WorkspaceMenuLanguage) -> String {
            switch self {
            case .bold:
                language.title("選択範囲を太字にする（Markdown）", "Bold Selection (Markdown)", "えらんだぶんをふとじにする（Markdown）")
            case .italic:
                language.title("選択範囲を斜体にする（Markdown）", "Italicize Selection (Markdown)", "えらんだぶんをしゃたいにする（Markdown）")
            case .code:
                language.title("選択範囲をインラインコードにする（Markdown）", "Make Selection Inline Code (Markdown)",
                               "えらんだぶんをいんらいんこーどにする（Markdown）")
            }
        }

        var expected: String {
            switch self { case .bold: "前 **さくら** 後"; case .italic: "前 *さくら* 後"; case .code: "前 `さくら` 後" }
        }
    }

    @Test(arguments: WorkspaceMenuLanguage.allCases)
    func editMenuNamesMarkdownDecorationsAndBindsBoldAndItalic(_ language: WorkspaceMenuLanguage) throws {
        let domain = "WorkspaceMarkdownFormattingMenuTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = try #require(AppearancePreferenceStore(suiteName: domain))
        store.saveMenuLanguage(language)
        let delegate = ScratchApplicationDelegate(source: "合成原稿", appearanceStore: store)
        let menu = try #require(delegate.makeMainMenu().item(withTitle: language.title("編集", "Edit", "へんしゅう"))?.submenu)
        for command in Command.allCases {
            let item = try #require(menu.item(withTitle: command.title(language)))
            #expect(item.target === delegate)
            #expect(item.action != nil)
            switch command {
            case .bold:
                #expect(item.keyEquivalent == "b")
                #expect(item.keyEquivalentModifierMask == .command)
            case .italic:
                #expect(item.keyEquivalent == "i")
                #expect(item.keyEquivalentModifierMask == .command)
            case .code:
                #expect(item.keyEquivalent.isEmpty)
            }
            #expect(delegate.validateMenuItem(item) == false)
        }
    }

    @Test(arguments: Command.allCases)
    private func decorationMenuEditsOnlyTheCurrentSelectionInTheKeyWorkspace(_ command: Command) throws {
        let source = "前 さくら 後"
        let delegate = ScratchApplicationDelegate(source: source)
        let window = MenuWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        _ = delegate.prepareWindow(makeWindow: { window })
        defer { window.close() }
        window.contentViewController = nil
        let session = try #require(delegate.session)
        let id = try #require(session.tabs.selectedID)
        let coordinator = TextKitEditor(initialText: source, documentID: id, canEdit: { session.canEditSource },
            onCompositionChange: { session.setEditorComposition($0, in: id) }) { text in
            session.applyCommittedSource(text, to: id)
        }.makeCoordinator()
        let scroll = TextKitEditor.makeScrollView(initialText: source, documentID: id, coordinator: coordinator)
        let editor = try #require(scroll.documentView as? NSTextView)
        defer {
            window.contentView = nil
            withExtendedLifetime(coordinator) {}
        }
        window.contentView = scroll
        try #require(window.makeFirstResponder(editor) && window.firstResponder === editor)
        let menu = try #require(delegate.makeMainMenu().item(withTitle: "編集")?.submenu)
        let item = try #require(menu.item(withTitle: command.title(.japanese)))
        let action = try #require(item.action)

        editor.setSelectedRange(NSRange(location: 2, length: 0))
        #expect(delegate.validateMenuItem(item) == false)
        _ = delegate.perform(action, with: item)
        #expect(editor.string == source)

        editor.setSelectedRange(NSRange(location: 2, length: 3))
        try #require(delegate.validateMenuItem(item))
        window.reportsKey = false
        #expect(delegate.validateMenuItem(item) == false)
        _ = delegate.perform(action, with: item)
        #expect(editor.string == source)
        #expect(session.tabs.selectedTab?.document.source == source)

        window.reportsKey = true
        _ = delegate.perform(action, with: item)
        #expect(editor.string == command.expected)
        #expect(session.tabs.selectedTab?.document.source == command.expected)
    }

    @Test func manuscriptMenuSmokeRestoresTheDraftThroughUndoAndKeepsChecksReadOnly() async throws {
        let source = "## 春\n\n\n桜　 花です。今日は春です。花見です。"
        let delegate = ScratchApplicationDelegate(source: source)
        let window = MenuWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        _ = delegate.prepareWindow(makeWindow: { window })
        defer { window.close() }
        let session = try #require(delegate.session)
        let id = try #require(session.tabs.selectedID)
        let coordinator = TextKitEditor(initialText: source, documentID: id, canEdit: { session.canEditSource }) { draft in
            session.applyCommittedSource(draft, to: id)
        }.makeCoordinator()
        let scroll = TextKitEditor.makeScrollView(initialText: source, documentID: id, coordinator: coordinator)
        window.contentViewController = nil
        window.contentView = scroll
        defer {
            window.contentView = nil
            withExtendedLifetime(coordinator) {}
        }
        let editor = try #require(scroll.documentView as? NSTextView)
        try #require(window.makeFirstResponder(editor))
        let edit = try #require(delegate.makeMainMenu().item(withTitle: "編集")?.submenu)
        let manuscript = try #require(edit.item(withTitle: "原稿の編集")?.submenu)
        func invoke(_ item: NSMenuItem?) throws {
            let command = try #require(item)
            try #require(delegate.validateMenuItem(command))
            let action = try #require(command.action)
            #expect(NSApp.sendAction(action, to: command.target, from: command))
        }
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        try invoke(manuscript.item(withTitle: "行を複製"))
        #expect(editor.string.hasPrefix("## 春\n## 春\n"))
        try invoke(edit.item(withTitle: "取り消す"))
        #expect(editor.string == source)
        try invoke(manuscript.item(withTitle: "Markdownメモを整形"))
        #expect(editor.string == "# 春\n\n桜 花です。今日は春です。花見です。")
        try invoke(manuscript.item(withTitle: "表記ゆれ・文末を点検"))
        let completed = try #require(session.manuscriptCheck?.task)
        await completed.value
        #expect(session.fileNotice?.contains("1件") == true)
        editor.cancelOperation(nil)
        #expect(session.fileNotice == nil)
        try invoke(manuscript.item(withTitle: "表記ゆれ・文末を点検"))
        let pending = try #require(session.manuscriptCheck?.task)
        try invoke(manuscript.item(withTitle: "点検の強調を消す"))
        await pending.value
        #expect(pending.isCancelled)
        #expect(session.fileNotice == nil)
        try invoke(edit.item(withTitle: "取り消す"))
        #expect(editor.string == source && session.tabs.selectedTab?.document.source == source)
        #expect(editor.undoManager?.canUndo == false)
        try invoke(manuscript.item(withTitle: "タイプライタースクロール"))
        #expect(session.typewriterScroll)
    }

    private final class MenuWindow: NSWindow {
        var reportsKey = true
        override var isKeyWindow: Bool { reportsKey }
        override var isVisible: Bool { true }
    }
}
