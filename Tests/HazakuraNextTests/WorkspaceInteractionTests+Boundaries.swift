import AppKit
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import HazakuraNextEditor
import Testing

extension WorkspaceInteractionTests {
    private func rewriteInPlace(_ file: URL, _ data: Data) throws {
        let out = try FileHandle(forWritingTo: file)
        defer { try? out.close() }
        try out.truncate(atOffset: 0)
        try out.seek(toOffset: 0)
        try out.write(contentsOf: data)
    }

    private func openFolder(_ root: URL, in session: WorkspaceSession) async throws {
        session.workspaceDocumentsLayoutChanged(width: 950)
        session.requestFolderCatalog(in: .sidebar)
        let folder = try #require(session.folderCatalogRequest)
        await session.readFolderCatalog(folder, chooseSidebarRoot: { SelectedOpenAccess(droppedURL: root) }) { nil }
        try #require(session.sidebarFolderCatalog != nil)
    }

    @Test(arguments: ["\n", "\r\n", "\r"], ["", "\n"])
    func sectionCommandsRespectMultilineUnderlinedHeadings(_ newline: String, _ last: String) throws {
        let a = ["## A", "甲", "", ""].joined(separator: newline)
        let b = ["## B", "乙", "", ""].joined(separator: newline)
        for marker in ["===", "---", "   =  ", "--"] {
            let tail = ["C", "次の章", marker, "丙"].joined(separator: newline) + last
            let source = a + b + tail
            let outline = try #require(ManuscriptOutline(source))
            for up in [false, true] {
                let seed = NSRange(location: up ? a.utf16.count : 0, length: 0)
                let edit = try #require(outline.moveSection(up: up, selection: seed))
                let result = (source as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
                #expect(result.utf8.elementsEqual((b + a + tail).utf8))
            }
            let cursor = NSRange(location: (a + b).utf16.count, length: 0)
            #expect(outline.moveSection(up: true, selection: cursor) == nil)
        }
    }

    @Test func movingAParagraphIntoAnUnderlinedTitleIsNotOffered() async throws {
        let source = "# A\n甲\n# B\n乙\n\nC\n===\n丙"
        let outline = try #require(ManuscriptOutline(source))
        #expect(outline.moveSection(up: false, selection: NSRange(location: 0, length: 0)) == nil)
        let session = WorkspaceSession(source: source)
        session.requestHeadingJump()
        let request = try #require(session.headingJumpRequest)
        guard case .available(let items)? = await session.loadSourceHeadings(request.id) else {
            Issue.record("Expected three headings")
            return
        }
        try #require(items.count == 3)
        #expect(!items[0].canMoveDown && !items[1].canMoveUp)
    }

    @Test func selectedTextHighlightHonorsOverlappingSeed() async throws {
        try await withEditor("はははは", selection: NSRange(location: 1, length: 2)) { session, editor in
            session.runManuscriptCommand(.sameText)
            let window = try #require(session.window)
            let id = try #require(session.tabs.selectedID)
            #expect(TextKitEditor.revealReviewMark(0, in: editor, window: window, documentID: id) == "はは")
            #expect(editor.selectedRange() == NSRange(location: 1, length: 2))
            #expect(TextKitEditor.revealReviewMark(1, in: editor, window: window, documentID: id) == nil)
            #expect(editor.string == "はははは")
        }
    }

    @Test func regexRetryPreservesLookaroundAndDoesNotInventAnchors() throws {
        let source = "👩‍💻💻💻!\n👩‍💻💻💻!"
        let scope = NSRange(source.startIndex..., in: source)
        let plan = try ManuscriptReplacement.plan(source: source, scope: scope,
            query: #"(?<=💻)(💻{2})(?=!)|💻{2}"#, replacement: "<$1>", regex: true)
        #expect(plan.count == 2)
        #expect(plan.edit.replacement == "👩‍💻<💻💻>!\n👩‍💻<💻💻>!")
        let anchored = try ManuscriptReplacement.plan(source: source, scope: scope,
            query: #"^💻{2}|💻{2}(?!\!)|(?=!)"#, replacement: "X", regex: true)
        #expect(anchored.edit.replacement == "👩‍💻💻💻X!\n👩‍💻💻💻X!")
    }

    @Test(arguments: [true, false])
    func swappingChaptersMustLeaveAnUnselectedSiblingInPlace(_ setext: Bool) async throws {
        let tail = setext ? "C\n===\n丙" : "# C\n丙"
        let original = "# A\n甲\n\n# B\n乙\n\n" + tail
        let expected = "# B\n乙\n\n# A\n甲\n\n" + tail
        let seed = NSRange(location: (original as NSString).range(of: "# B").location, length: 0)
        let outline = try #require(ManuscriptOutline(original))
        if let edit = outline.moveSection(up: true, selection: seed) {
            let result = (original as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
            #expect(result.utf8.elementsEqual(expected.utf8))
        } else {
            #expect(setext, "通常の # 見出しは引き続き移動可能にする")
        }
        try await withEditor(original, selection: seed) { session, editor in
            session.requestHeadingJump()
            let request = try #require(session.headingJumpRequest)
            guard case .available(let items)? = await session.loadSourceHeadings(request.id) else {
                Issue.record("見出し一覧を取得できない")
                return
            }
            try #require(items.count == 3)
            let b = items[1]
            try #require(b.id == seed.location)
            guard b.canMoveUp && session.moveHeadingSection(request.id, headingID: b.id, up: true) else {
                #expect(setext)
                #expect(session.readySourceReplacementID == nil)
                #expect(editor.string.utf8.elementsEqual(original.utf8))
                session.dismissHeadingJump(request.id)
                return
            }
            let pending = try #require(session.readySourceReplacementID)
            session.performSourceReplacement(pending, documentID: request.documentID, in: editor)
            if let again = session.headingJumpRequest { session.dismissHeadingJump(again.id) }
            #expect(editor.string.utf8.elementsEqual(expected.utf8))
            #expect(session.tabs.selectedTab?.document.source == expected)
            let undo = try #require(editor.undoManager)
            try #require(undo.canUndo)
            undo.undo()
            #expect(editor.string.utf8.elementsEqual(original.utf8))
        }
    }

    @Test(arguments: [true, false])
    func cancellingEmptyFindRestoresAllOriginalSelections(_ multiple: Bool) async throws {
        let source = "本日の花は桜"
        let first = NSRange(location: 0, length: 1)
        let ranges = multiple ? [first, NSRange(location: 4, length: 1)] : [first]
        try await withEditor(source, selection: first) { session, editor in
            let original = ranges.map(NSValue.init(range:))
            editor.selectedRanges = original
            try #require(editor.selectedRanges == original)
            session.requestSourceSearch()
            let request = try #require(session.sourceSearchRequest)
            let found = try #require(await session.searchSource(request.id, query: "花"))
            let match = try #require(found.results.matches.first)
            session.previewSourceSearchMatch(request.id, range: match.range)
            session.resetSourceSearch(request.id)
            let empty = try #require(await session.searchSource(request.id, query: "花瓶"))
            try #require(empty.results.highlights.isEmpty)
            session.cancelSourceSearch(request.id)
            #expect(editor.selectedRanges == original)
            #expect(editor.string == source)
            #expect(session.sourceSearchRequest == nil)
        }
    }

    @Test(arguments: [SelectedTextFile.LegacyJapaneseEncoding.shiftJIS, .eucJP])
    func comparingAReopenedUnicodeSnapshotDoesNotRequireTheOldDecoder(
        _ legacy: SelectedTextFile.LegacyJapaneseEncoding
    ) async throws {
        try await withOriginal(legacy: legacy) { session, file, id in
            let baseline = try #require(session.tabs.selectedTab?.originalSaveBaseline)
            try #require(baseline.source == "日\n")
            session.applyCommittedSource("未保存\n", to: id)
            let next = Data("\u{FEFF}新稿\n".utf8)
            try rewriteInPlace(file, next)
            var selection = SystemDocumentSelection()
            selection.append([file])
            try #require(session.requestSystemDocumentOpen(selection))
            let request = try #require(session.systemDocumentRequestID)
            await session.readSystemDocuments(request)
            let change = try #require(session.reopenedDiskChange)
            try #require(change.disk.workspaceTabFingerprint == baseline.workspaceTabFingerprint)
            try #require(change.disk.originalBytes == next)
            try #require(change.disk.format.encoding == .utf8BOM)
            // 比較操作の直前にさらに更新しても、比較対象は通知時の版。
            let later = Data("\u{FEFF}さらに新しい稿\n".utf8)
            try rewriteInPlace(file, later)
            session.requestReopenedDiskComparison(change.id)
            let comparison = try #require(session.comparisonRequestID)
            await session.readOriginalComparison(comparison) { _ in
                Issue.record("確認済みのディスク版を比較するときに再選択を求めた")
                return nil
            }
            #expect(session.comparisonReport?.comparison.disk.originalBytes == next)
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == baseline.originalBytes)
            #expect(session.tabs.selectedTab?.document.source == "未保存\n")
            #expect(try Data(contentsOf: file) == later)
        }
    }

    @Test(arguments: [true, false])
    func folderHitCanJumpAndStillNotifyAnExternalByteChange(_ dirty: Bool) async throws {
        try await withOriginal { session, file, id in
            let baseline = try #require(session.tabs.selectedTab?.originalSaveBaseline)
            let body = dirty ? "新稿\n" : "旧稿\n"
            if dirty { session.applyCommittedSource(body, to: id) }
            let next = Data(("\u{FEFF}" + body).utf8)
            try rewriteInPlace(file, next)
            let disk = try await SelectedTextFile.readForEditing(from: file)
            try #require(disk.workspaceTabFingerprint == baseline.workspaceTabFingerprint)
            try #require(disk.source == body && disk.originalBytes != baseline.originalBytes)
            try await openFolder(file.deletingLastPathComponent(), in: session)
            session.requestWorkspaceSourceSearch()
            let request = try #require(session.quickOpenRequest)
            let query = dirty ? "新稿" : "旧稿"
            let report = try #require(await session.searchWorkspaceSource(request.id, query: query))
            let hit = try #require(report.result.hits.first)
            try #require(session.chooseWorkspaceSourceHit(request.id, reportID: report.id, hitID: hit.id, matchID: nil))
            session.quickOpenSheetDidClose()
            let open = try #require(session.readyQuickOpenSelectionID)
            await session.openQuickOpenSelection(open)
            #expect(session.tabs.selectedID == id)
            let reveal = try #require(session.readySourceRevealID)
            let selected = session.takeSourceReveal(reveal, documentID: id, editorSource: body)
            #expect(selected == (body as NSString).range(of: query))
            #expect(session.reopenedDiskChange?.disk.originalBytes == next)
            #expect(session.reopenedDiskChange?.skippedSearchJump == false)
            #expect(session.tabs.selectedTab?.originalSaveBaseline?.originalBytes == baseline.originalBytes)
            #expect(session.tabs.selectedTab?.document.source == body)
            #expect(try Data(contentsOf: file) == next)
        }
    }

    @Test(arguments: [true, false])
    func unsafeAutomaticVersionIsNotOfferedAsAnOrdinaryRestore(_ containsControl: Bool) async throws {
        try await withOriginal { session, file, _ in
            let store = try #require(session.savedVersionHistoryStore)
            let archive = store.automaticArchive
            let snapshot = containsControl ? "未保存の章\u{000C}続き" : "未保存の章\n続き"
            session.requestSavedHistory()
            let panel = try #require(session.savedHistoryPanel)
            let entry = try await archive.record(snapshot, for: panel.key, at: .now)
            let diff = try await session.compareSavedHistory(entry.id, earlierFiles: false, automatic: true, for: panel.id)
            guard case .rows? = diff else {
                Issue.record("旧記録の差分を確認できない")
                return
            }
            let offered = session.canRestoreSavedHistory(entry.id, for: panel.id)
            #expect(offered == !containsControl)
            if containsControl {
                #expect(!session.prepareSavedHistoryRestore(entry.id, for: panel.id))
                #expect(session.reviewedSavedHistoryRestore?.repairNotice?.contains("U+000C") == true)
                #expect(!session.openHistoryForRepair(UUID(), for: panel.id))
                try #require(session.openHistoryForRepair(entry.id, for: panel.id))
                let repaired = try #require(session.tabs.selectedTab)
                #expect(repaired.id != panel.documentID)
                #expect(repaired.isDirty && repaired.originalSaveBaseline == nil)
                #expect(session.tabs.tabs.first { $0.id == panel.documentID }?.document.source == "旧稿\n")
                #expect(repaired.document.source.utf8.elementsEqual(snapshot.utf8))
                let reveal = try #require(session.readySourceRevealID)
                #expect(session.takeSourceReveal(reveal, documentID: repaired.id, editorSource: snapshot)
                        == (snapshot as NSString).range(of: "\u{000C}"))
                #expect(!session.isBusyForApplicationQuit)
            } else {
                #expect(!session.openHistoryForRepair(entry.id, for: panel.id))
                session.dismissSavedHistory(panel.id)
            }
            let entries = try await archive.versions(for: panel.key)
            let retained = try #require(entries.first)
            #expect(retained.source.utf8.elementsEqual(snapshot.utf8))
            #expect(try Data(contentsOf: file) == Data("旧稿\n".utf8))
        }
    }

    @Test(arguments: ["<https://example.com/春　　夏>", "<https://example.com/｜春《はる》　春.pdf>"])
    func autoLinkIsByteStableDuringTidyAndRuby(_ url: String) throws {
        let source = "春  夏 " + url + " ｜花《はな》"
        let outline = try #require(ManuscriptOutline(source))
        let all = NSRange(location: 0, length: 0)
        let tidy = try #require(outline.tidy(selection: all))
        let ruby = try #require(outline.format(.ruby, selection: all))
        #expect(tidy.replacement.utf8.elementsEqual(("春 夏 " + url + " ｜花《はな》").utf8))
        let expected = "春  夏 " + url + " <ruby>花<rt>はな</rt></ruby>"
        #expect(ruby.replacement.utf8.elementsEqual(expected.utf8))
    }

    @Test(arguments: ["      ", "\n", "    \r\n     "])
    func blankRowsInsideIndentedCodeRemainExact(_ middle: String) throws {
        let source = "    let text = \"\"\"\n    一行目\n" + middle + "\n    二行目\n    \"\"\""
        let outline = try #require(ManuscriptOutline(source))
        let text = source as NSString
        for selection in [NSRange(location: 0, length: 0), text.range(of: "一行目\n" + middle + "\n    二行目")] {
            let edit = try #require(outline.tidy(selection: selection))
            let result = text.replacingCharacters(in: edit.range, with: edit.replacement)
            #expect(result.utf8.elementsEqual(source.utf8))
        }
    }

    @Test(arguments: [true, false])
    func regexMustNotConsumeTheNextWholeMatchWhenSkippingAPartialOne(_ emoji: Bool) throws {
        let source = emoji ? "👩‍💻💻💻 蛍 💻💻" : "A\r\n\n\nB\n\nC"
        let literal = emoji ? "💻💻" : "\n\n"
        let pattern = emoji ? "💻{2}" : #"\n{2}"#
        let expected = emoji ? "👩‍💻X 蛍 X" : "A\r\nXBXC"
        for regex in [false, true] {
            let plan = try ManuscriptReplacement.plan(source: source, scope: NSRange(source.startIndex..., in: source),
                                                      query: regex ? pattern : literal, replacement: "X", regex: regex)
            #expect(plan.count == 2)
            #expect(plan.edit.replacement.utf8.elementsEqual(expected.utf8))
        }
    }

    @Test func escapedBacktickBeforeAnOpenerDoesNotConsumeIt() throws {
        let source = "記号 \\``let x = \"春  夏｜花《はな》\"`"
        let outline = try #require(ManuscriptOutline(source))
        let all = NSRange(location: 0, length: 0)
        let tidy = try #require(outline.tidy(selection: all))
        let ruby = try #require(outline.format(.ruby, selection: all))
        #expect(tidy.replacement.utf8.elementsEqual(source.utf8))
        #expect(ruby.replacement.utf8.elementsEqual(source.utf8))
    }

    @Test func lineJumpInSplitTargetsTheSourceForTheNextFind() async throws {
        let source = "冒頭\n\n[資料](unique-reference.md)"
        try await withEditor(source, selection: NSRange(location: 0, length: 0)) { session, editor in
            session.setWorkspaceDisplayMode(.split)
            session.workspacePreviewLayoutChanged(width: 1280)
            try #require(session.canSearchPreview)
            session.previewWasLastActive = true
            session.requestLineJump()
            let jump = try #require(session.lineJumpRequest)
            try #require(session.confirmLineJump(jump.id, line: 3))
            let reveal = try #require(session.readySourceRevealID)
            try #require(session.sourceRevealNeedsFocus(reveal, documentID: jump.documentID))
            let pos = try #require(session.takeSourceReveal(reveal, documentID: jump.documentID, editorSource: source))
            editor.setSelectedRange(pos)
            session.requestSourceSearch()
            #expect(session.workspaceDisplayMode == .split)
            #expect(session.sourceSearchRequest != nil)
            #expect(session.previewFindID == nil)
            if let find = session.sourceSearchRequest { session.cancelSourceSearch(find.id) }
            session.previewFindID = nil
        }
    }

    @Test(arguments: [true, false])
    func sidebarCreationRespectsAPathStillHeldByTheEditor(_ held: Bool) async throws {
        try await withOriginal { session, file, _ in
            let root = file.deletingLastPathComponent()
            let moved = root.appending(path: "moved.md")
            try FileManager.default.moveItem(at: file, to: moved)
            try await openFolder(root, in: session)
            let reportID = try #require(session.sidebarFolderCatalog?.id)
            let presentationID = try #require(session.workspaceDocumentsPresentationID)
            let name = held ? file.lastPathComponent : "elsewhere.md"
            if session.requestSidebarMarkdownCreation(reportID: reportID, presentationID: presentationID, name: name) {
                let request = try #require(session.folderCatalogRequest)
                await session.createSidebarMarkdown(request) { useSelection in await useSelection(root) }
            }
            let created = FileManager.default.fileExists(atPath: root.appending(path: name).path)
            #expect(created == !held)
            #expect(try Data(contentsOf: moved) == Data("旧稿\n".utf8))
            #expect(session.tabs.selectedTab?.document.source == "旧稿\n")
            #expect(!session.isBusy)
        }
    }
}
