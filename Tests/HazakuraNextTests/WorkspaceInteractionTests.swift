import AppKit
import Darwin
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
@testable import HazakuraNextEditor
import SwiftUI
import Testing

@MainActor
struct WorkspaceInteractionTests {
    private final class Host: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isVisible: Bool { true }
    }

    private func makeHost() -> Host {
        _ = NSApplication.shared
        let host = Host(contentRect: NSRect(x: 0, y: 0, width: 900, height: 540),
                        styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        return host
    }

    func withOriginal(
        bom: Bool = false, legacy: SelectedTextFile.LegacyJapaneseEncoding? = nil,
        _ test: @MainActor (WorkspaceSession, URL, UUID) async throws -> Void
    ) async throws {
        let temporary = FileManager.default.temporaryDirectory
        let resolved = try #require(realpath(temporary.path, nil))
        defer { free(resolved) }
        let dir = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
            .appending(path: "hazakura-review-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let root = dir.appending(path: "workspace", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let file = root.appending(path: "draft.md")
        let data: Data
        if let legacy {
            data = Data(legacy == .shiftJIS ? [0x93, 0xFA, 0x0A] : [0xC6, 0xFC, 0x0A]) // 日＋LF
        } else {
            data = Data(((bom ? "\u{FEFF}" : "") + "旧稿\n").utf8)
        }
        try data.write(to: file, options: .withoutOverwriting)
        let queue = RecoveryCheckpointQueue(store: DraftRecoveryStore(directory: dir.appending(path: "recovery")))
        let history = SavedVersionHistoryStore(directory: dir.appending(path: "versions"))
        let session = WorkspaceSession(source: "", recovery: queue, savedVersionHistoryStore: history)
        let host = makeHost()
        session.window = host
        defer {
            session.window = nil
            host.close()
        }
        let fileSnapshot = try await SelectedTextFile.readForEditing(from: file, legacyEncoding: legacy)
        let access = SelectedOpenAccess(url: file, needsStop: false)
        let opened = session.openEditableOriginal(fileSnapshot, access: access, language: .japanese)
        let id = try #require(opened)
        do {
            try await test(session, file, id)
            await queue.waitForCurrentWorker()
        } catch {
            await queue.waitForCurrentWorker()
            throw error
        }
    }

    // Mount the same SwiftUI/AppKit bridge as the window. Calling the session's
    // completion by hand would bypass the inactive-editor check being tested.
    private func mountEditors(_ session: WorkspaceSession, in host: NSWindow) {
        let view = NSHostingView(rootView: WorkspaceEditors(session: session, editorTextSize: 14))
        view.frame = host.contentView?.bounds ?? .zero
        host.contentView = view
        view.layoutSubtreeIfNeeded()
    }

    private func verifyPendingEdit(_ session: WorkspaceSession, in host: NSWindow, original: String,
                                   expected: String) async throws {
        try #require(!session.isPreviewOnly)
        for _ in 0..<100 {
            guard session.readySourceReplacementID != nil || session.readySavedHistoryRestoreID != nil else { break }
            host.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(session.readySourceReplacementID == nil && session.readySavedHistoryRestoreID == nil)
        // A completed move intentionally reopens the outline at the new position.
        if let jump = session.headingJumpRequest {
            _ = await session.loadSourceHeadings(jump.id)
            #expect(session.initialSourceHeadingID(jump.id) == 0)
            session.dismissHeadingJump(jump.id)
        }
        try #require(!session.isBusyForApplicationQuit)
        let editor = try #require(host.firstResponder as? NSTextView)
        #expect(editor.string.utf8.elementsEqual(expected.utf8))
        #expect(session.tabs.selectedTab?.document.source == expected)
        let undo = try #require(editor.undoManager)
        try #require(undo.canUndo)
        undo.undo()
        #expect(editor.string.utf8.elementsEqual(original.utf8))
        #expect(session.tabs.selectedTab?.document.source == original)
        #expect(session.canToggleSidePane)
        #expect(session.canSaveCopy)
    }

    @Test func findMustHaveAVisibleBarDuringPaneComparison() async throws {
        try await withOriginal { session, _, id in
            session.applyCommittedSource("手元の原稿\n", to: id)
            session.setWorkspaceDisplayMode(.previewOnly)
            try #require(session.isPreviewOnly)
            session.workspacePreviewLayoutChanged(width: 900)
            let revision = try #require(session.markdownPreviewRevision)
            session.requestOriginalComparison(fromPane: revision)
            let request = try #require(session.comparisonRequestID)
            await session.readOriginalComparison(request) { _ in
                Issue.record("An explicitly opened original already has a read grant.")
                return nil
            }
            let pane = try #require(session.paneComparisonReport)
            try #require(!session.isBusy)
            #expect(!session.canRequestSourceSearch)
            session.requestSourceSearch()
            let hidden = session.sourceSearchRequest != nil && session.workspacePaneLayout(width: 900).editorWidth == 0
            #expect(!hidden, "A hidden search cannot receive Escape or show a close button.")
            if let search = session.sourceSearchRequest { session.cancelSourceSearch(search.id) }
            session.dismissPaneComparison(pane.id)
            session.requestSourceSearch()
            #expect(session.previewFindID != nil)
            #expect(session.sourceSearchRequest == nil)
            session.previewFindID = nil
            #expect(session.canSaveOriginal)
            #expect(!session.isBusyForApplicationQuit)
            #expect(session.tabs.selectedTab?.document.source == "手元の原稿\n")
        }
    }

    @Test(arguments: [WorkspaceSession.WorkspaceDisplayMode.previewOnly, .split])
    func restoringHistoryMustNotWaitForAnInactiveEditor(_ mode: WorkspaceSession.WorkspaceDisplayMode) async throws {
        try await withOriginal { session, file, id in
            session.requestSavedHistory()
            let first = try #require(session.savedHistoryPanel?.id)
            let record = try await session.recordSavedHistory(first)
            let entry = try #require(record)
            session.dismissSavedHistory(first)
            session.applyCommittedSource("推敲中\n", to: id)
            session.setWorkspaceDisplayMode(mode)
            try #require(session.workspaceDisplayMode == mode)
            let host = try #require(session.window)
            mountEditors(session, in: host)
            defer { host.contentView = nil }
            try #require(session.canRequestSavedHistory)
            session.requestSavedHistory()
            let panel = try #require(session.savedHistoryPanel?.id)
            let diff = try await session.compareSavedHistory(entry.id, earlierFiles: false, for: panel)
            guard case .rows? = diff else {
                Issue.record("Expected two different versions.")
                return
            }
            try #require(session.prepareSavedHistoryRestore(entry.id, for: panel))
            #expect(session.savedHistoryPanel == nil)
            #expect(session.readySavedHistoryRestoreID == panel)
            #expect(session.workspaceDisplayMode == (mode == .split ? .split : .editorOnly))
            try await verifyPendingEdit(session, in: host, original: "推敲中\n", expected: "旧稿\n")
            #expect(session.canSaveOriginal)
            #expect(try Data(contentsOf: file) == Data("旧稿\n".utf8))
        }
    }

    @Test(arguments: [WorkspaceSession.WorkspaceDisplayMode.previewOnly, .split])
    func movingAChapterMustNotWaitForAnInactiveEditor(_ mode: WorkspaceSession.WorkspaceDisplayMode) async throws {
        let session = WorkspaceSession(source: "# A\n本文\n# B\n章末")
        session.setWorkspaceDisplayMode(mode)
        try #require(session.workspaceDisplayMode == mode)
        let host = makeHost()
        session.window = host
        defer {
            host.contentView = nil
            session.window = nil
            host.close()
        }
        mountEditors(session, in: host)
        try #require(session.canRequestHeadingJump)
        session.requestHeadingJump()
        let request = try #require(session.headingJumpRequest)
        guard case .available(let items)? = await session.loadSourceHeadings(request.id) else {
            Issue.record("Expected two headings.")
            return
        }
        try #require(items.count == 2)
        try #require(items[1].canMoveUp)
        try #require(session.moveHeadingSection(request.id, headingID: items[1].id, up: true))
        #expect(session.headingJumpRequest == nil)
        #expect(session.readySourceReplacementID == request.id)
        #expect(session.workspaceDisplayMode == (mode == .split ? .split : .editorOnly))
        try await verifyPendingEdit(session, in: host, original: "# A\n本文\n# B\n章末", expected: "# B\n章末\n# A\n本文")
    }

    @Test(arguments: [true, false])
    func finderReopenWarnsWhenUTF8MarkerAndBodyChange(_ bom: Bool) async throws {
        try await withOriginal(bom: bom) { session, file, id in
            let tab = try #require(session.tabs.selectedTab)
            let baseline = try #require(tab.originalSaveBaseline)
            session.applyCommittedSource("未保存の手元の原稿\n", to: id)
            let next = Data(((bom ? "" : "\u{FEFF}") + "新稿\n").utf8)
            let handle = try FileHandle(forWritingTo: file)
            do {
                defer { try? handle.close() }
                try handle.truncate(atOffset: 0)
                try handle.seek(toOffset: 0)
                try handle.write(contentsOf: next)
            }
            let changed = try await SelectedTextFile.readForEditing(from: file)
            try #require(baseline.workspaceTabFingerprint == changed.workspaceTabFingerprint)
            try #require(baseline.format.encoding != changed.format.encoding)
            var selection = SystemDocumentSelection()
            selection.append([file])
            try #require(session.requestSystemDocumentOpen(selection))
            let request = try #require(session.systemDocumentRequestID)
            await session.readSystemDocuments(request)
            #expect(session.tabs.selectedID == id)
            #expect(session.tabs.selectedTab?.document.source == "未保存の手元の原稿\n")
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == baseline.originalBytes)
            #expect(try Data(contentsOf: file) == next)
            #expect(session.reopenedDiskChange?.disk.originalBytes == next)
        }
    }

    @Test(arguments: [false, true])
    func workspaceHitShowsTheSourceWhenPreviewWasTheOnlyPane(alreadyOpen: Bool) async throws {
        try await withOriginal { session, file, _ in
            let root = file.deletingLastPathComponent()
            let other = root.appending(path: "other.md")
            let source = "# 本文\n[資料](unique-reference.md)"
            try Data(source.utf8).write(to: other, options: .withoutOverwriting)
            if alreadyOpen {
                let current = try #require(session.tabs.selectedID)
                let disk = try await SelectedTextFile.readForEditing(from: other)
                let opened = session.openEditableOriginal(disk, access: SelectedOpenAccess(url: other, needsStop: false),
                                                          language: .japanese)
                try #require(opened != nil)
                try #require(session.activateTab(current))
            }
            session.setWorkspaceDisplayMode(.previewOnly)
            try #require(session.isPreviewOnly)
            session.workspaceDocumentsLayoutChanged(width: 950)
            session.requestFolderCatalog(in: .sidebar)
            let folder = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(folder, chooseSidebarRoot: { SelectedOpenAccess(droppedURL: root) }) { nil }
            session.requestWorkspaceSourceSearch()
            let request = try #require(session.quickOpenRequest)
            let query = "unique-reference.md"
            let report = try #require(await session.searchWorkspaceSource(request.id, query: query))
            let hit = try #require(report.result.hits.first)
            try #require(session.chooseWorkspaceSourceHit(request.id, reportID: report.id, hitID: hit.id, matchID: nil))
            session.quickOpenSheetDidClose()
            let open = try #require(session.readyQuickOpenSelectionID)
            await session.openQuickOpenSelection(open)
            let tab = try #require(session.tabs.selectedTab)
            try #require(tab.document.source == source)
            #expect(!session.isPreviewOnly)
            #expect(session.workspacePaneLayout(width: 950).editorWidth > 0)
            let reveal = try #require(session.readySourceRevealID)
            let selected = session.takeSourceReveal(reveal, documentID: tab.id, editorSource: source)
            #expect(selected == (source as NSString).range(of: query))
        }
    }

    @Test func savingAnEditableCopyReleasesOnlyItsFormerSourcePath() async throws {
        try await withOriginal { session, file, _ in
            let root = file.deletingLastPathComponent()
            let a = root.appending(path: "read.md")
            let b = root.appending(path: "edit.md")
            try Data("本文".utf8).write(to: a, options: .withoutOverwriting)
            let snapshot = try await SelectedTextFile.read(from: a)
            let read = try #require(session.appendReadOnlyTab(snapshot))
            let copy = try #require(session.appendEditableCopyOfSelection())
            try #require(session.activateTab(read))
            try #require(session.requestCloseActiveTab() == .closed)
            try #require(session.activateTab(copy))
            let request = try #require(session.requestFirstSave())
            await session.writeRequestedFirstSave(request, to: SelectedOpenAccess(url: b, needsStop: false))
            try #require(session.tabs.selectedTab?.originalSaveBaseline?.name == "edit.md")
            session.workspaceDocumentsLayoutChanged(width: 950)
            session.requestFolderCatalog(in: .sidebar)
            let folder = try #require(session.folderCatalogRequest)
            await session.readFolderCatalog(folder, chooseSidebarRoot: { SelectedOpenAccess(droppedURL: root) }) { nil }
            let report = try #require(session.sidebarFolderCatalog)
            let presentation = try #require(session.workspaceDocumentsPresentationID)
            let original = try #require(report.catalog.entries.first { $0.name == "read.md" })
            let saved = try #require(report.catalog.entries.first { $0.name == "edit.md" })
            #expect(!session.requestSidebarTrash(reportID: report.id, presentationID: presentation, entryID: saved.id))
            #expect(session.requestSidebarRename(reportID: report.id, presentationID: presentation,
                                                 entryID: original.id, name: "old.md"))
            if let pending = session.folderCatalogRequest { session.cancelFolderCatalog(pending) }
        }
    }

    @Test func copyMustNotReuseAnotherOpenTabsMovedPath() async throws {
        try await withOriginal { session, file, original in
            let moved = file.deletingLastPathComponent().appending(path: "moved.md")
            try FileManager.default.moveItem(at: file, to: moved)
            session.newTab()
            let other = try #require(session.tabs.selectedID)
            try #require(other != original)
            session.applyCommittedSource("別の本文", to: other)
            session.requestSaveCopy()
            let request = try #require(session.saveCopyRequest)
            await session.writeRequestedCopy(request.id, to: file)
            #expect(!FileManager.default.fileExists(atPath: file.path))
            #expect(try Data(contentsOf: moved) == Data("旧稿\n".utf8))
            #expect(session.tabs.selectedTab?.document.source == "別の本文")
            #expect(!session.isBusy)
            let alternative = file.deletingLastPathComponent().appending(path: "backup.md")
            session.requestSaveCopy()
            let retry = try #require(session.saveCopyRequest)
            await session.writeRequestedCopy(retry.id, to: alternative)
            #expect(try Data(contentsOf: alternative) == Data("別の本文".utf8))
        }
    }

    func withEditor(
        _ source: String, selection: NSRange,
        _ test: @MainActor (WorkspaceSession, NSTextView) async throws -> Void
    ) async throws {
        let host = makeHost()
        let session = WorkspaceSession(source: source)
        let id = try #require(session.tabs.selectedID)
        let coordinator = TextKitEditor.Coordinator(canEdit: { session.canEditSource }) { result in
            session.applyCommittedSource(result, to: id)
        }
        let scroll = TextKitEditor.makeScrollView(initialText: source, documentID: id, coordinator: coordinator)
        let editor = try #require(scroll.documentView as? NSTextView)
        host.contentView = scroll
        session.window = host
        defer {
            session.window = nil
            host.contentView = nil
            host.close()
            withExtendedLifetime(coordinator) {}
        }
        try #require(host.makeFirstResponder(editor))
        editor.setSelectedRange(selection)
        try await test(session, editor)
    }

    @Test(arguments: ["", " と はは"])
    func replaceOneHonorsOverlappingSeed(_ tail: String) async throws {
        let source = "ははは" + tail
        let seed = NSRange(location: 1, length: 2)
        try await withEditor(source, selection: seed) { session, editor in
            session.requestSourceSearch()
            let request = try #require(session.sourceSearchRequest)
            try #require(request.origin == seed && request.initialQuery == "はは")
            let report = try #require(await session.searchSource(request.id, query: request.initialQuery))
            // SourceSearchView と同じ初期候補の選び方。UI 側を変更したらその関数に追従する。
            let hits = report.results.highlights
            let index = try #require(hits.initialIndex(from: seed.location))
            let hit = hits[index]
            #expect(hit == seed)
            session.previewSourceSearchMatch(request.id, range: hit)
            let accepted = session.requestSourceReplacement(request.id, reportID: report.id,
                                                            matchID: hit.location, text: "母")
            try #require(accepted)
            let pending = try #require(session.readySourceReplacementID)
            session.performSourceReplacement(pending, documentID: request.documentID, in: editor)
            #expect(editor.string == "は母" + tail)
            #expect(session.tabs.selectedTab?.document.source == "は母" + tail)
            let undo = try #require(editor.undoManager)
            try #require(undo.canUndo)
            undo.undo()
            #expect(editor.string.utf8.elementsEqual(source.utf8))
        }
    }

    @Test func clearingFindPreservesAManualSelection() async throws {
        try await withEditor("桜と花", selection: NSRange(location: 0, length: 0)) { session, editor in
            session.requestSourceSearch()
            let request = try #require(session.sourceSearchRequest)
            let report = try #require(await session.searchSource(request.id, query: "花"))
            session.previewSourceSearchMatch(request.id, range: report.results.highlights[0])
            let manual = NSRange(location: 0, length: 1)
            editor.setSelectedRange(manual)
            session.resetSourceSearch(request.id)
            session.cancelSourceSearch(request.id)
            #expect(editor.selectedRange() == manual)
        }
    }

    @Test func confirmedReplacementPreservesMultilineLiteralsAndRejectsPartialClusters() throws {
        let source = "か\u{3099}\r\nか\u{3099}\r\n"
        let scope = NSRange(source.startIndex..., in: source)
        let plan = try ManuscriptReplacement.plan(source: source, scope: scope, query: "か\u{3099}\r\n",
                                                  replacement: "$1", regex: false)
        #expect(plan.count == 2)
        #expect(plan.edit.replacement == "$1$1")
        for regex in [false, true] {
            #expect(throws: ManuscriptReplacement.Failure.noMatches) {
                try ManuscriptReplacement.plan(source: source, scope: scope, query: "か", replacement: "X", regex: regex)
            }
        }
    }

    @Test func cannotSaveExistingControlsAndCanRepairThemIndividually() async throws {
        try await withOriginal { session, file, id in
            let source = "🌸\r\n甲\u{0C}乙\u{7F}"
            session.applyCommittedSource(source, to: id)
            session.setWorkspaceDisplayMode(.previewOnly)
            let save = try #require(session.requestOriginalSave())
            await save.value
            #expect(session.fileNotice?.contains("U+000C") == true)
            #expect(!session.isPreviewOnly)
            let reveal = try #require(session.readySourceRevealID)
            let target = session.takeSourceReveal(reveal, documentID: id, editorSource: source)
            #expect(target == (source as NSString).range(of: "\u{0C}"))
            #expect(try Data(contentsOf: file) == Data("旧稿\n".utf8))
            let copy = file.deletingLastPathComponent().appending(path: "copy.md")
            let revised = "🌸\r\n甲乙\u{7F}"
            session.applyCommittedSource(revised, to: id)
            session.requestSaveCopy()
            let request = try #require(session.saveCopyRequest)
            await session.writeRequestedCopy(request.id, to: copy)
            #expect(session.fileNotice?.contains("U+007F") == true)
            #expect(!FileManager.default.fileExists(atPath: copy.path))
            let asID = try #require(session.requestSaveAs())
            await session.writeRequestedFirstSave(asID, to: SelectedOpenAccess(url: copy, needsStop: false))
            #expect(session.fileNotice?.contains("U+007F") == true)
            #expect(session.tabs.selectedTab?.document.source == revised)
            #expect(!FileManager.default.fileExists(atPath: copy.path))
            let valid = "🌸\r\n甲乙"
            session.applyCommittedSource(valid, to: id)
            session.requestSaveCopy()
            let retry = try #require(session.saveCopyRequest)
            await session.writeRequestedCopy(retry.id, to: copy)
            #expect(try Data(contentsOf: copy) == Data(valid.utf8))
        }
    }

    @Test func zeroResultsMustNotLeaveThePreviousMatchSelected() async throws {
        let source = "本日の花は桜"
        try await withEditor(source, selection: NSRange(location: 0, length: 0)) { session, editor in
            session.requestSourceSearch()
            let request = try #require(session.sourceSearchRequest)
            let first = try #require(await session.searchSource(request.id, query: "花"))
            let match = try #require(first.results.matches.first)
            session.previewSourceSearchMatch(request.id, range: match.range)
            try #require(editor.selectedRange() == match.range)
            session.resetSourceSearch(request.id)
            let empty = try #require(await session.searchSource(request.id, query: "花瓶"))
            try #require(empty.results.highlights.isEmpty)
            session.cancelSourceSearch(request.id)
            #expect(editor.selectedRange().length == 0)
            #expect(editor.string == source)
        }
    }

    @Test(arguments: ["👩‍💻💻💻", "👩‍💻💻💻 蛍 💻💻", "\u{0600}aaa"])
    func literalReplacementFindsTheSameWholeCharactersAsFind(_ source: String) throws {
        let query = source.hasSuffix("aa") ? "aa" : "💻💻"
        let search = try #require(SourceSearch.search(query, in: source))
        let selected = try #require(search.matches.first?.range)
        let expected = NSMutableString(string: source)
        for hit in search.matches.reversed() { expected.replaceCharacters(in: hit.range, with: "X") }
        let plan = try ManuscriptReplacement.plan(source: source, scope: NSRange(source.startIndex..., in: source),
                                                  query: query, replacement: "X", regex: false, selection: selected)
        #expect(plan.count == search.matches.count)
        #expect(plan.edit.replacement.utf8.elementsEqual((expected as String).utf8))
    }

    @Test(arguments: ["かX", "A\rX\nB"])
    func selectionAfterReplacementMustBeValidInTheEntireDraft(_ source: String) async throws {
        let scope = (source as NSString).range(of: "X")
        let text = source.hasPrefix("か") ? "\u{3099}" : ""
        let plan = try ManuscriptReplacement.plan(source: source, scope: scope, query: "X",
                                                  replacement: text, regex: true, selection: scope)
        let edit = plan.edit
        let result = (source as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        let selected = NSRange(location: edit.range.location + edit.selectionInReplacement.location,
                               length: edit.selectionInReplacement.length)
        let expected = source.hasPrefix("か") ? "か\u{3099}" : "A\r\nB"
        #expect(result.utf8.elementsEqual(expected.utf8))
        #expect(TextKitEditor.characterRange(selected, in: result) != nil)
        try await withEditor(source, selection: scope) { session, editor in
            let window = try #require(session.window)
            let tab = try #require(session.tabs.selectedTab)
            let target = try #require(TextKitEditor.captureExplicitEdit(in: window, documentID: tab.id))
            session.applyManuscriptEdit(edit, to: target, in: window, tab: tab, confirmedReplacement: true)
            #expect(editor.string.utf8.elementsEqual(expected.utf8))
            let undo = try #require(editor.undoManager)
            try #require(undo.canUndo)
            undo.undo()
            #expect(editor.string.utf8.elementsEqual(source.utf8))
        }
    }

    @Test(arguments: ["\u{000C}", "\u{007F}"])
    func previewedReplacementMustNotProduceAnUnsaveableDraft(_ control: String) throws {
        let source = "甲X乙"
        let text = "春" + control + "夏"
        try #require(!SourceSearch.canUseReplacement(text))
        for regex in [false, true] {
            #expect(throws: ManuscriptReplacement.Failure.invalid) {
                try ManuscriptReplacement.plan(source: source, scope: NSRange(source.startIndex..., in: source),
                                               query: "X", replacement: text, regex: regex)
            }
        }
    }

    // 実行環境により正常完走、制限超過、エンジンエラーのいずれもあり得る。
    // 中途までの一致だけで置換を提案することは許容しない。
    @Test func interruptedRegexMustNeverPublishAPartialPlan() throws {
        let source = "ab\n" + String(repeating: "ab", count: 440_000) + "\nab"
        do {
            let plan = try ManuscriptReplacement.plan(source: source, scope: NSRange(source.startIndex..., in: source),
                                                      query: "(a|b)+", replacement: "X", regex: true)
            #expect(plan.count == 3)
            #expect(plan.edit.replacement == "X\nX\nX")
        } catch ManuscriptReplacement.Failure.noMatches {
            Issue.record("The first and last lines both match.")
        } catch is ManuscriptReplacement.Failure {
            // タイムアウトや内部エラーなど、プラン全体を取り消した場合。
        }
    }

    @Test(arguments: ["<!DOCTYPE html>", "<!DOCTYPE\nhtml>"])
    func declarationEndsBeforeAnIndentedCodeBlock(_ declaration: String) throws {
        let source = declaration + "\n    let s = \"春  夏｜花《はな》\""
        let outline = try #require(ManuscriptOutline(source))
        let original = source as NSString
        for selection in [NSRange(location: 0, length: 0), original.range(of: "春")] {
            let tidy = try #require(outline.tidy(selection: selection))
            let ruby = try #require(outline.format(.ruby, selection: selection))
            for edit in [tidy, ruby] {
                let output = original.replacingCharacters(in: edit.range, with: edit.replacement)
                #expect(output.utf8.elementsEqual(source.utf8))
            }
        }
    }

    @Test(arguments: ["draft(a)", #"draft\("#, "<draft(>"])
    func validReferenceDoesConsumeItsIdentifier(_ url: String) throws {
        let source = "[参考][章][｜春《はる》](note)\n\n[章]: " + url
        let outline = try #require(ManuscriptOutline(source))
        let edit = try #require(outline.format(.ruby, selection: NSRange(location: 0, length: 0)))
        #expect(edit.replacement == "[参考][章][<ruby>春<rt>はる</rt></ruby>](note)\n\n[章]: " + url)
    }

    @Test func unfinishedURLMustNotStealTheNextReferenceLabel() throws {
        let source = "[参考][章][｜春《はる》][次](note)\n\n[章]: draft(\n\n[｜春《はる》]: spring.md"
        let outline = try #require(ManuscriptOutline(source))
        let edit = try #require(outline.format(.ruby, selection: NSRange(location: 0, length: 0)))
        let result = (source as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
        #expect(result.utf8.elementsEqual(source.utf8))
        func links(_ input: String) throws -> [String] {
            let parsed = try AttributedString(markdown: input, options: .init(
                allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .throwError,
                appliesSourcePositionAttributes: true
            ))
            return parsed.runs.compactMap { $0.link?.relativeString }
        }
        let before = try links(source)
        let after = try links(result)
        // Foundation accepts an unmatched "(" on some macOS versions.
        // Check ordered destinations in either parser and pin the unambiguous control.
        #expect(before == ["draft(", "note"] || before == ["spring.md", "note"])
        let control = source.replacingOccurrences(of: "[章]: draft(", with: "")
        #expect(try links(control) == ["spring.md", "note"])
        #expect(before == after)
    }
}
