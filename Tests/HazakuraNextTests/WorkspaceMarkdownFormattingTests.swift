import AppKit
import Darwin
import Foundation
import HazakuraNextCore
import HazakuraNextEditor
import Testing
@testable import HazakuraNext

@MainActor
struct WorkspaceMarkdownFormattingTests {
    enum Style: CaseIterable, Sendable {
        case bold, italic, code

        var decoration: MarkdownSelectionDecoration {
            switch self { case .bold: .bold; case .italic: .italic; case .code: .inlineCode }
        }
        var delimiter: String {
            switch self { case .bold: "**"; case .italic: "*"; case .code: "``" }
        }
    }

    @Test(arguments: Style.allCases)
    func decorationKeepsTheExactSelectionAndOneUndoBeforeExplicitSave(_ style: Style) async throws {
        let parent = try #require(Self.canonicalPath(FileManager.default.temporaryDirectory))
        let fixture = URL(filePath: parent, directoryHint: .isDirectory)
            .appending(path: "hazakura-bold-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { if Self.canonicalPath(fixture) == fixture.path { try? FileManager.default.removeItem(at: fixture) } }
        let file = fixture.appending(path: "原稿.md")
        let store = DraftRecoveryStore(directory: fixture.appending(path: "recovery", directoryHint: .isDirectory))
        let queue = RecoveryCheckpointQueue(store: store)
        let before = "前🌸\r\n"
        let chosen = style == .code ? "か\u{3099} `e\u{301}` 🧑🏽‍💻" : "か\u{3099} e\u{301} 🧑🏽‍💻"
        let after = "\r\n後"
        let source = before + chosen + after
        let formatted = before + style.delimiter + chosen + style.delimiter + after
        try Data(source.utf8).write(to: file, options: .withoutOverwriting)
        let session = WorkspaceSession(source: "", recovery: queue)
        let window = Self.makeWindow()
        session.window = window
        session.requestOpenForEditing()
        let request = try #require(session.openRequest)
        await session.openSelectedFileForEditing(request, choose: { _ in SelectedOpenAccess(url: file, needsStop: false) })
        let tab = try #require(session.tabs.selectedTab)
        try #require(tab.originalSaveBaseline != nil)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        let selection = NSRange(location: before.utf16.count, length: chosen.utf16.count)
        editor.view.setSelectedRange(selection)
        try #require(session.canDecorateSelectedMarkdown)
        session.decorateSelectedMarkdown(style.decoration)
        #expect(editor.view.selectedRange() == NSRange(location: selection.location + style.delimiter.utf16.count,
                                                       length: selection.length))
        try await expectState(editor, text: formatted, queue: queue, store: store)
        #expect(try Data(contentsOf: file) == Data(source.utf8))
        try #require(editor.undo.canUndo)
        editor.undo.undo()
        try await expectState(editor, text: source, queue: queue, store: store)
        #expect(!editor.undo.canUndo)
        try #require(editor.undo.canRedo)
        editor.undo.redo()
        try await expectState(editor, text: formatted, queue: queue, store: store)
        #expect(try Data(contentsOf: file) == Data(source.utf8))
        let save = try #require(session.requestOriginalSave())
        await save.value
        #expect(try Data(contentsOf: file) == Data(formatted.utf8))
        #expect(try await store.drafts().isEmpty)
    }

    @Test func dictationReturnsFocusToTheDraftAndDispatchesOnlyTheAvailableSystemItem() throws {
        let session = WorkspaceSession(source: "前後")
        let window = Self.makeWindow()
        session.window = window
        let tab = try #require(session.tabs.selectedTab)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        let caret = NSRange(location: 1, length: 0)
        editor.view.setSelectedRange(caret)
        let menuBar = NSMenu()
        let edit = NSMenu()
        let editItem = NSMenuItem()
        editItem.submenu = edit
        menuBar.addItem(editItem)
        edit.addItem(withTitle: "貼り付け", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        let target = DictationReceiver()
        let item = edit.addItem(withTitle: "Dictée", action: #selector(DictationReceiver.start(_:)), keyEquivalent: "")
        item.identifier = .init("startDictation:")
        item.target = target
        try #require(window.makeFirstResponder(nil))
        session.startManuscriptDictation(in: menuBar)
        #expect(window.firstResponder === editor.view && editor.view.selectedRange() == caret)
        #expect(target.invocations == 1 && !editor.undo.canUndo)
        editor.view.setMarkedText("さく", selectedRange: NSRange(location: 2, length: 0),
                                  replacementRange: NSRange(location: NSNotFound, length: 0))
        session.startManuscriptDictation(in: menuBar)
        #expect(target.invocations == 1 && editor.view.hasMarkedText())
        editor.view.unmarkText()
        item.identifier = .init("localizedItem")
        item.action = #selector(DictationReceiver.startDictation(_:))
        session.startManuscriptDictation(in: menuBar)
        #expect(target.invocations == 2)
        edit.autoenablesItems = false
        item.isEnabled = false
        session.startManuscriptDictation(in: menuBar)
        #expect(target.invocations == 2 && session.fileNotice?.contains("Esc") == true)
        edit.removeItem(item)
        session.startManuscriptDictation(in: menuBar)
        #expect(session.fileNotice != nil && target.invocations == 2)
        session.setWorkspaceDisplayMode(.previewOnly)
        #expect(!session.canOfferDictation)
    }

    private final class DictationReceiver: NSObject {
        var invocations = 0
        @objc func start(_ sender: NSMenuItem) { invocations += 1 }
        @objc func startDictation(_ sender: NSMenuItem) { invocations += 1 }
    }

    @Test func japaneseReviewPublishesOnlyForTheCurrentSelectionAndCanBeDismissed() async throws {
        let source = "行なう。行う。\r\nです。です。です。"
        let session = WorkspaceSession(source: source)
        let window = Self.makeWindow()
        session.window = window
        let tab = try #require(session.tabs.selectedTab)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        let start = NSRange(location: 0, length: 0)
        editor.view.setSelectedRange(start)

        session.runManuscriptCommand(.checkJapanese)
        let escaped = try #require(session.manuscriptCheck?.task)
        editor.view.cancelOperation(nil)
        await escaped.value
        #expect(escaped.isCancelled && !session.hasManuscriptNotice)

        session.runManuscriptCommand(.checkJapanese)
        let moved = try #require(session.manuscriptCheck?.task)
        editor.view.setSelectedRange(NSRange(location: 2, length: 0))
        editor.view.setSelectedRange(start)
        await moved.value
        #expect(moved.isCancelled && !session.hasManuscriptNotice)

        session.runManuscriptCommand(.checkJapanese)
        let replaced = try #require(session.manuscriptCheck?.task)
        session.runManuscriptCommand(.checkJapanese)
        let current = try #require(session.manuscriptCheck?.task)
        await replaced.value
        await current.value
        #expect(replaced.isCancelled)
        #expect(session.hasManuscriptNotice && session.fileNotice?.contains("3") == true)
        #expect(editor.view.selectedRange() == start)
        #expect(session.manuscriptReview?.markers.offsets.count == 3)
        #expect(session.canRepeatSourceSearch(.next))
        session.repeatSourceSearch(.next)
        #expect(session.fileNotice?.contains("1 / 3") == true)
        #expect(session.fileNotice?.contains("表記ゆれ") == true)
        #expect(editor.view.selectedRange() == NSRange(location: 0, length: 3))
        session.repeatSourceSearch(.previous)
        #expect(session.fileNotice?.contains("文末") == true)
        #expect(session.manuscriptReview?.markers.active == source.utf16.count - 3)
        #expect(editor.view.selectedRange().upperBound == source.utf16.count)
        session.stepReview(backward: false)
        #expect(session.manuscriptReview?.index == 0)
        editor.view.cancelOperation(nil)
        #expect(session.manuscriptReview == nil)
        #expect(!session.hasManuscriptNotice)
        #expect(editor.view.string.utf8.elementsEqual(source.utf8))
        #expect(!editor.undo.canUndo)
        #expect(session.tabs.selectedTab?.document.revision == tab.document.revision)

        session.runManuscriptCommand(.checkJapanese)
        let edited = try #require(session.manuscriptCheck?.task)
        editor.view.insertText("追記", replacementRange: start)
        await edited.value
        #expect(edited.isCancelled && !session.hasManuscriptNotice)
        #expect(editor.view.string == "追記" + source)
    }

    @Test func replacingTheReviewNoticeRetiresMarksWithoutClearingTheNewNotice() async throws {
        let source = "行なう。行う。"
        let session = WorkspaceSession(source: source)
        let window = Self.makeWindow()
        session.window = window
        let tab = try #require(session.tabs.selectedTab)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        editor.view.setSelectedRange(NSRange(location: 0, length: 0))
        session.runManuscriptCommand(.checkJapanese)
        let pending = try #require(session.manuscriptCheck?.task)
        await pending.value
        try #require(session.canStepReview)
        session.fileNotice = "原本に保存しました。"
        #expect(session.manuscriptReview == nil)
        #expect(!session.canStepReview)
        session.stepReview(backward: false)
        #expect(editor.view.selectedRange().length == 0)
        #expect(session.fileNotice == "原本に保存しました。")
        #expect(editor.view.string.utf8.elementsEqual(source.utf8))
        #expect(!editor.undo.canUndo)
    }

    @Test func findReplacesReviewNavigationAndRetainsTheSelectedWord() async throws {
        let session = WorkspaceSession(source: "行なう。行う。")
        let window = Self.makeWindow()
        session.window = window
        let tab = try #require(session.tabs.selectedTab)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        session.runManuscriptCommand(.checkJapanese)
        let pending = try #require(session.manuscriptCheck?.task)
        await pending.value
        session.repeatSourceSearch(.next)
        session.requestSourceSearch()
        #expect(session.manuscriptReview == nil)
        #expect(!session.canStepReview)
        #expect(session.sourceSearchRequest != nil)
        #expect(editor.view.selectedRange() == NSRange(location: 0, length: 3))
        #expect(!editor.undo.canUndo)
    }

    @Test(arguments: [ManuscriptCommand.tidy, .ruby])
    func linkFormattingKeepsTheSameBytesInTheEditorRecoveryAndUndo(_ command: ManuscriptCommand) throws {
        let link = "![図](\r\n  <img/か\u{3099}  夏｜花《はな》.png> (気温 < 10℃))"
        let reference = "[A][｜春《はる》\\[\r\n季節][B](b)\r\n\r\n[｜春《はる》\\[ 季節]: a.md"
        let source = link + "  ｜月《つき》  夜\r\n" + reference
        let prose = command == .tidy ? " ｜月《つき》 夜" : "  <ruby>月<rt>つき</rt></ruby>  夜"
        let expected = link + prose + "\r\n" + reference
        let session = WorkspaceSession(source: source)
        let window = Self.makeWindow()
        session.window = window
        let tab = try #require(session.tabs.selectedTab)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        editor.view.setSelectedRange(command == .tidy ? (source as NSString).range(of: "夏") : .init(location: 0, length: 0))
        try #require(session.canRunManuscriptCommand(command))
        session.runManuscriptCommand(command)
        #expect(editor.view.string.utf8.elementsEqual(expected.utf8))
        #expect(session.tabs.recoveryDraft(for: tab.id)?.source.utf8.elementsEqual(expected.utf8) == true)
        try #require(editor.undo.canUndo)
        editor.undo.undo()
        #expect(editor.view.string.utf8.elementsEqual(source.utf8))
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(source.utf8) == true)
        #expect(!editor.undo.canUndo)
    }

    @Test(arguments: [
        "- リスト\r\n    ![図](\r\n  <images/春  夏.png>)",
        "![図\r\n2. 絵](<images/春  夏.png>)",
        "[補足][記号 `]`](<images/春  夏.png>)"
    ], ["", "  夜"])
    func tidySelectedImagePathPreservesRecoveryAndOnlyRecordsRealEdits(_ link: String, _ prose: String) async throws {
        let parent = try #require(Self.canonicalPath(FileManager.default.temporaryDirectory))
        let fixture = URL(filePath: parent, directoryHint: .isDirectory)
            .appending(path: "hazakura-path-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { if Self.canonicalPath(fixture) == fixture.path { try? FileManager.default.removeItem(at: fixture) } }
        let store = DraftRecoveryStore(directory: fixture.appending(path: "recovery", directoryHint: .isDirectory))
        let queue = RecoveryCheckpointQueue(store: store)
        let source = link + prose
        let session = WorkspaceSession(source: source, recovery: queue)
        let window = Self.makeWindow()
        session.window = window
        let tab = try #require(session.tabs.selectedTab)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        editor.view.setSelectedRange((source as NSString).range(of: "春"))
        try #require(session.canRunManuscriptCommand(.tidy))
        session.runManuscriptCommand(.tidy)
        if prose.isEmpty {
            #expect(editor.view.string.utf8.elementsEqual(source.utf8))
            #expect(session.tabs.selectedTab?.document.revision == tab.document.revision)
            #expect(!editor.undo.canUndo)
            return
        }
        try await expectState(editor, text: link + " 夜", queue: queue, store: store)
        try #require(editor.undo.canUndo)
        editor.undo.undo()
        try await expectState(editor, text: source, queue: queue, store: store)
        #expect(!editor.undo.canUndo)
    }

    @Test func movingASectionTwiceKeepsTheSelectionAndOneUndoPerMove() throws {
        let source = "# A\n# B\r\n# C"
        let session = WorkspaceSession(source: source)
        let window = Self.makeWindow()
        session.window = window
        let tab = try #require(session.tabs.selectedTab)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        let selected = (source as NSString).range(of: "# B\r\n")
        editor.view.setSelectedRange(selected)
        session.runManuscriptCommand(.sectionUp)
        #expect(editor.view.string == "# B\n# A\r\n# C")
        #expect(editor.view.selectedRange() == NSRange(location: 0, length: 4))
        session.runManuscriptCommand(.sectionDown)
        #expect(editor.view.string == source)
        #expect(editor.view.selectedRange() == selected)
        editor.undo.undo()
        #expect(editor.view.string == "# B\n# A\r\n# C")
        editor.undo.undo()
        #expect(editor.view.string == source)
        #expect(!editor.undo.canUndo)
    }

    @Test func manuscriptCommandsKeepUndoAndReviewMarksSeparateFromSource() throws {
        let session = WorkspaceSession(source: "甲\r\n乙")
        let window = Self.makeWindow()
        session.window = window
        let tab = try #require(session.tabs.selectedTab)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        editor.view.setSelectedRange(NSRange(location: 0, length: 1))
        session.runManuscriptCommand(.down)
        #expect(editor.view.string == "乙\r\n甲")
        #expect(session.tabs.selectedTab?.document.source == editor.view.string)
        session.runManuscriptCommand(.sameText)
        #expect(session.manuscriptReview != nil)
        #expect(!session.canStepReview)
        session.dismissManuscriptNotice()
        #expect(session.manuscriptReview == nil)
        #expect(session.tabs.selectedTab?.document.source == "乙\r\n甲")
        editor.undo.undo()
        #expect(editor.view.string == tab.document.source)
        #expect(!editor.undo.canUndo)
        editor.view.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0),
                                  replacementRange: NSRange(location: NSNotFound, length: 0))
        let marked = editor.view.string
        session.runManuscriptCommand(.duplicate)
        #expect(editor.view.hasMarkedText() && editor.view.string == marked)
    }

    @Test func outlineReordersTheChosenSectionAfterReturningToTheNativeEditor() async throws {
        let source = "# A\r\n本文\r\n# B\r\n章末"
        let session = WorkspaceSession(source: source)
        let window = Self.makeWindow()
        session.window = window
        let tab = try #require(session.tabs.selectedTab)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        session.requestHeadingJump()
        let request = try #require(session.headingJumpRequest)
        guard case let .available(headings) = await session.loadSourceHeadings(request.id) else {
            Issue.record("Expected headings"); return
        }
        let last = try #require(headings.last)
        try #require(session.moveHeadingSection(request.id, headingID: last.id, up: true))
        #expect(editor.view.string == source)
        session.performSourceReplacement(request.id, documentID: tab.id, in: editor.view)
        #expect(editor.view.string == "# B\r\n章末\r\n# A\r\n本文")
        #expect(editor.view.selectedRange() == NSRange(location: 0, length: 0))
        let reopened = try #require(session.headingJumpRequest)
        guard case let .available(ordered) = await session.loadSourceHeadings(reopened.id) else {
            Issue.record("Expected the moved outline"); return
        }
        #expect(ordered.first?.canMoveUp == false && ordered.first?.canMoveDown == true)
        #expect(session.initialSourceHeadingID(reopened.id) == ordered.first?.id)
        session.dismissHeadingJump(reopened.id)
        editor.undo.undo()
        #expect(editor.view.string == source && !editor.undo.canUndo)
    }

    enum Disallowed: CaseIterable, Sendable { case empty, spaces, multiline, existingMarker, composing, noFocus }

    @Test(arguments: Disallowed.allCases)
    func unavailableFormattingDoesNotMutateOrRegisterUndo(_ scenario: Disallowed) throws {
        let source = "一 行\r\n**既存**"
        let session = WorkspaceSession(source: source)
        let window = Self.makeWindow()
        session.window = window
        let tab = try #require(session.tabs.selectedTab)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        let selection: NSRange = switch scenario {
        case .empty: NSRange(location: 1, length: 0)
        case .spaces: NSRange(location: 1, length: 2)
        case .multiline: NSRange(location: 0, length: source.utf16.count)
        case .existingMarker: (source as NSString).range(of: "既存")
        case .composing, .noFocus: NSRange(location: 0, length: 1)
        }
        editor.view.setSelectedRange(selection)
        if scenario == .composing { session.setEditorComposition(true, in: tab.id) }
        if scenario == .noFocus { _ = window.makeFirstResponder(nil) }
        if scenario == .empty || scenario == .composing || scenario == .noFocus { #expect(!session.canDecorateSelectedMarkdown) }
        session.decorateSelectedMarkdown(.bold)
        #expect(Data(editor.view.string.utf8) == Data(source.utf8))
        #expect(session.tabs.selectedTab?.document.revision == tab.document.revision)
        #expect(!editor.undo.canUndo)
    }

    @Test(arguments: [("- [x]", "- [ ] "), ("9) [X]", "10) [ ] ")])
    func continueTaskListInsertsAtFixedCaretWithoutWritingOriginal(marker: String, nextMarker: String) async throws {
        let parent = try #require(Self.canonicalPath(FileManager.default.temporaryDirectory))
        let fixture = URL(filePath: parent, directoryHint: .isDirectory)
            .appending(path: "hazakura-list-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { if Self.canonicalPath(fixture) == fixture.path { try? FileManager.default.removeItem(at: fixture) } }
        let file = fixture.appending(path: "原稿.md")
        let store = DraftRecoveryStore(directory: fixture.appending(path: "recovery", directoryHint: .isDirectory))
        let queue = RecoveryCheckpointQueue(store: store)
        let before = "前\r\n\(marker) か\u{3099} 🧑🏽‍💻"
        let after = "\r\n後"
        let inserted = "\r\n" + nextMarker
        let source = before + after
        let updated = before + inserted + after
        try Data(source.utf8).write(to: file, options: .withoutOverwriting)
        let session = WorkspaceSession(source: "", recovery: queue)
        let window = Self.makeWindow()
        session.window = window
        session.requestOpenForEditing()
        let request = try #require(session.openRequest)
        await session.openSelectedFileForEditing(request, choose: { _ in SelectedOpenAccess(url: file, needsStop: false) })
        let tab = try #require(session.tabs.selectedTab)
        try #require(tab.originalSaveBaseline != nil)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        editor.view.setSelectedRange(NSRange(location: before.utf16.count, length: 0))
        try #require(session.canContinueMarkdownList)
        session.continueMarkdownList()
        #expect(editor.view.selectedRange() == NSRange(location: (before + inserted).utf16.count, length: 0))
        try await expectState(editor, text: updated, queue: queue, store: store)
        #expect(try Data(contentsOf: file) == Data(source.utf8))
        try #require(editor.undo.canUndo)
        editor.undo.undo()
        try await expectState(editor, text: source, queue: queue, store: store)
        #expect(!editor.undo.canUndo)
        #expect(try Data(contentsOf: file) == Data(source.utf8))
    }

    enum ListRefusal: CaseIterable, Sendable { case selection, nativeComposition, noFocus, middleOfItem }

    @Test(arguments: ListRefusal.allCases)
    func continueListNeverEditsUnverifiedCaret(_ refusal: ListRefusal) throws {
        let source = "- 一 花"
        let session = WorkspaceSession(source: source)
        let window = Self.makeWindow()
        session.window = window
        let tab = try #require(session.tabs.selectedTab)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        switch refusal {
        case .selection:
            editor.view.setSelectedRange(NSRange(location: 2, length: 1))
        case .nativeComposition:
            editor.view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
            editor.view.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0),
                                      replacementRange: NSRange(location: NSNotFound, length: 0))
            try #require(editor.view.hasMarkedText())
        case .noFocus:
            editor.view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
            try #require(window.makeFirstResponder(nil))
        case .middleOfItem:
            editor.view.setSelectedRange(NSRange(location: 3, length: 0))
        }
        #expect(session.canContinueMarkdownList == (refusal == .middleOfItem))
        let before = editor.view.string
        let hadUndo = editor.undo.canUndo
        session.continueMarkdownList()
        #expect(Data(editor.view.string.utf8) == Data(before.utf8))
        #expect(session.tabs.selectedTab?.document.revision == tab.document.revision)
        #expect(editor.undo.canUndo == hadUndo)
        if refusal == .nativeComposition { #expect(editor.view.hasMarkedText()) }
    }

    @Test(arguments: [false, true])
    func indentOnlyTheCaretLineAsOneUndo(_ decrease: Bool) async throws {
        let parent = try #require(Self.canonicalPath(FileManager.default.temporaryDirectory))
        let fixture = URL(filePath: parent, directoryHint: .isDirectory)
            .appending(path: "hazakura-list-indent-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { if Self.canonicalPath(fixture) == fixture.path { try? FileManager.default.removeItem(at: fixture) } }
        let store = DraftRecoveryStore(directory: fixture.appending(path: "recovery", directoryHint: .isDirectory))
        let queue = RecoveryCheckpointQueue(store: store)
        let leading = "- 前\r\n"
        let logicalCaret = "2. か\u{3099} 🧑🏽‍💻"
        let remaining = "本文\r\n- 後"
        let unindented = leading + logicalCaret + remaining
        let indented = leading + "  " + logicalCaret + remaining
        let source = decrease ? indented : unindented
        let updated = decrease ? unindented : indented
        let original = fixture.appending(path: "原稿.md")
        try Data(source.utf8).write(to: original, options: .withoutOverwriting)
        let session = WorkspaceSession(source: "", recovery: queue)
        let window = Self.makeWindow()
        session.window = window
        session.requestOpenForEditing()
        let request = try #require(session.openRequest)
        await session.openSelectedFileForEditing(request, choose: { _ in SelectedOpenAccess(url: original, needsStop: false) })
        let tab = try #require(session.tabs.selectedTab)
        try #require(tab.originalSaveBaseline != nil)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        let logicalOffset = (leading + logicalCaret).utf16.count
        editor.view.setSelectedRange(NSRange(location: logicalOffset + (decrease ? 2 : 0), length: 0))
        try #require(session.canContinueMarkdownList)
        session.adjustMarkdownListIndentation(decrease ? .decrease : .increase)
        #expect(editor.view.selectedRange() == NSRange(location: logicalOffset + (decrease ? 0 : 2), length: 0))
        try await expectState(editor, text: updated, queue: queue, store: store)
        #expect(try Data(contentsOf: original) == Data(source.utf8))
        try #require(editor.undo.canUndo)
        editor.undo.undo()
        try await expectState(editor, text: source, queue: queue, store: store)
        #expect(editor.undo.canUndo == false)
        #expect(try Data(contentsOf: original) == Data(source.utf8))
    }

    @Test func indentationRefusesSelectionAndNativeComposition() throws {
        let source = "- 一 花"
        let session = WorkspaceSession(source: source)
        let window = Self.makeWindow()
        session.window = window
        let tab = try #require(session.tabs.selectedTab)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        editor.view.setSelectedRange(NSRange(location: 2, length: 1))
        session.adjustMarkdownListIndentation(.increase)
        #expect(editor.view.string.utf8.elementsEqual(source.utf8))
        #expect(editor.undo.canUndo == false)
        editor.view.setSelectedRange(NSRange(location: source.utf16.count, length: 0))
        editor.view.setMarkedText("かな", selectedRange: NSRange(location: 2, length: 0),
                                  replacementRange: NSRange(location: NSNotFound, length: 0))
        try #require(editor.view.hasMarkedText())
        let marked = editor.view.string
        let hadUndo = editor.undo.canUndo
        session.adjustMarkdownListIndentation(.increase)
        #expect(editor.view.hasMarkedText() && editor.view.string.utf8.elementsEqual(marked.utf8))
        #expect(editor.undo.canUndo == hadUndo)
        #expect(session.tabs.selectedTab?.document.revision == tab.document.revision)
    }

    @Test func expandedEditCannotRetargetAMovedCaretOrAnUnrelatedLine() throws {
        let source = "- 一 花\r\n- 二 空"
        let session = WorkspaceSession(source: source)
        let window = Self.makeWindow()
        session.window = window
        let tab = try #require(session.tabs.selectedTab)
        let editor = try Editor(session: session, window: window, tab: tab)
        defer { editor.detach() }
        editor.view.setSelectedRange(NSRange(location: 2, length: 0))
        let target = try #require(TextKitEditor.captureExplicitEdit(in: window, documentID: tab.id))
        let unrelated = (source as NSString).range(of: "- 二 空")
        #expect(TextKitEditor.applyExplicitEdit(target, in: window, documentID: tab.id, replacement: "  - 二 空",
                                                replacementRange: unrelated, stillCurrent: { true }) == false)
        let originalLine = (source as NSString).range(of: "- 一 花")
        let applied = TextKitEditor.applyExplicitEdit(target, in: window, documentID: tab.id, replacement: "  - 一 花",
                                                       replacementRange: originalLine, stillCurrent: {
            editor.view.setSelectedRange(NSRange(location: 3, length: 0))
            return true
        })
        #expect(applied == false)
        #expect(editor.view.string.utf8.elementsEqual(source.utf8))
        #expect(editor.undo.canUndo == false)
        #expect(session.tabs.selectedTab?.document.revision == tab.document.revision)
    }

    private func expectState(_ editor: Editor, text: String, queue: RecoveryCheckpointQueue,
                             store: DraftRecoveryStore) async throws {
        let tab = try #require(editor.session.tabs.selectedTab)
        let draft = try #require(editor.session.tabs.recoveryDraft(for: tab.id))
        await queue.waitForCurrentWorker()
        #expect(Data(editor.view.string.utf8) == Data(text.utf8))
        #expect(Data(tab.document.source.utf8) == Data(text.utf8))
        #expect(try await store.drafts() == [draft])
    }

    private static func canonicalPath(_ url: URL) -> String? {
        guard let path = Darwin.realpath(url.path, nil) else { return nil }
        defer { free(path) }
        return String(cString: path)
    }

    private static func makeWindow() -> KeyWindow {
        _ = NSApplication.shared
        return KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.titled],
                         backing: .buffered, defer: true)
    }

    private final class KeyWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isVisible: Bool { true }
    }

    @MainActor
    private struct Editor {
        let session: WorkspaceSession
        let window: KeyWindow
        let view: NSTextView
        let undo: UndoManager
        let coordinator: TextKitEditor.Coordinator

        init(session: WorkspaceSession, window: KeyWindow, tab: ScratchTabs.Tab) throws {
            self.session = session
            self.window = window
            let id = tab.id
            let source = tab.document.source
            coordinator = TextKitEditor(initialText: source, documentID: id,
                                        canEdit: { session.canEditSource },
                                        onCompositionChange: { session.setEditorComposition($0, in: id) }) { text in
                session.applyCommittedSource(text, to: id)
            }.makeCoordinator()
            let scroll = TextKitEditor.makeScrollView(initialText: source, documentID: id, coordinator: coordinator)
            view = try #require(scroll.documentView as? NSTextView)
            undo = try #require(view.undoManager)
            window.contentView = scroll
            try #require(window.makeFirstResponder(view) && window.firstResponder === view)
        }

        func detach() {
            window.contentView = nil
            withExtendedLifetime(coordinator) {}
        }
    }
}
