import AppKit
import Foundation
import HazakuraNextCore
import HazakuraNextEditor

extension WorkspaceSession {
    struct QuickOpenRequest: Identifiable {
        let id = UUID()
        let rootReportID: UUID
        let presentationID: UUID
        let folderName: String
        let language: WorkspaceMenuLanguage
        let searchesContents: Bool
    }
    struct WorkspaceSourceReport {
        let id: UUID
        let result: WorkspaceSourceSearch.Report
    }
    struct QuickOpenSelection {
        let request: QuickOpenRequest
        let snapshot: WorkspaceQuickOpen
        let hitID: UUID
        var sourceMatch: (hit: WorkspaceSourceSearch.Hit, range: NSRange)?
        var sheetClosed = false
    }

    var hasQuickOpenOperation: Bool {
        quickOpenRequest != nil || quickOpenSelection != nil || activeQuickOpenID != nil || !runningWorkspaceSourceSearches.isEmpty
    }
    var canRequestQuickOpen: Bool {
        canRequestFolderCatalog && !hasUnconfirmedReviewedEdit && sidebarRootAccess != nil && !sidebarFolderTrail.isEmpty &&
            workspaceDocumentsPresentationID.map(isCurrentDocumentsPresentation) == true
    }
    var quickOpenHasMarkedText: Bool {
        (window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
    }

    func requestQuickOpen() { requestWorkspaceSearch(searchesContents: false) }
    func requestWorkspaceSourceSearch() { requestWorkspaceSearch(searchesContents: true) }

    private func requestWorkspaceSearch(searchesContents: Bool) {
        guard canRequestQuickOpen, let presentationID = workspaceDocumentsPresentationID,
              let root = sidebarFolderTrail.first else { return }
        let language = savedMenuLanguage
        quickOpenRequest = QuickOpenRequest(rootReportID: root.id, presentationID: presentationID,
                                            folderName: language.folderLabel(for: root.catalog.folderName), language: language,
                                            searchesContents: searchesContents)
        if searchesContents { sourceReveal = nil }
        quickOpenScanFailed = false
        fileNotice = nil
        exitNotice = nil
    }

    private func currentQuickOpenRoot(for request: QuickOpenRequest) -> (SelectedOpenAccess, SelectedFolderCatalog)? {
        guard let access = sidebarRootAccess, let root = sidebarFolderTrail.first,
              root.id == request.rootReportID, isCurrentDocumentsPresentation(request.presentationID),
              folderInputIsCommitted, !hasUnconfirmedReviewedEdit else { return nil }
        return (access, root.catalog)
    }

    func scanQuickOpen(_ id: UUID) async {
        guard activeQuickOpenID == nil, let request = quickOpenRequest, request.id == id, !request.searchesContents,
              quickOpenSnapshot == nil, let owner = window,
              let (access, catalog) = currentQuickOpenRoot(for: request) else { return }
        activeQuickOpenID = id
        defer { activeQuickOpenID = nil; withExtendedLifetime(access) {} }
        do {
            let snapshot = try await WorkspaceQuickOpen.scan(root: catalog, at: access.url)
            guard !Task.isCancelled, quickOpenRequest?.id == id, window === owner,
                  currentQuickOpenRoot(for: request)?.0 === access else { return }
            quickOpenSnapshot = snapshot
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, quickOpenRequest?.id == id, window === owner else { return }
            quickOpenScanFailed = true
        }
    }

    func resetWorkspaceSourceSearch(_ id: UUID) {
        guard let request = quickOpenRequest, request.id == id, request.searchesContents else { return }
        workspaceSourceRunID = nil
        workspaceSourceReport = nil
        quickOpenSnapshot = nil
    }

    func searchWorkspaceSource(_ id: UUID, query: String) async -> WorkspaceSourceReport? {
        guard !Task.isCancelled, SourceSearch.canSearch(query), !quickOpenHasMarkedText,
              let request = quickOpenRequest, request.id == id, request.searchesContents,
              let owner = window, let (access, catalog) = currentQuickOpenRoot(for: request) else { return nil }
        resetWorkspaceSourceSearch(id)
        let runID = UUID()
        workspaceSourceRunID = runID
        runningWorkspaceSourceSearches.insert(runID)
        defer { runningWorkspaceSourceSearches.remove(runID); withExtendedLifetime(access) {} }
        func stillCurrent() -> Bool {
            !Task.isCancelled && window === owner && quickOpenRequest?.id == id && workspaceSourceRunID == runID &&
                currentQuickOpenRoot(for: request)?.0 === access
        }
        do {
            let snapshot = try await WorkspaceQuickOpen.scan(root: catalog, at: access.url)
            guard stillCurrent() else { return nil }
            let result = try await WorkspaceSourceSearch.search(query, using: snapshot, at: access.url)
            guard stillCurrent() else { return nil }
            let report = WorkspaceSourceReport(id: runID, result: result)
            quickOpenSnapshot = snapshot
            workspaceSourceReport = report
            return report
        } catch {
            // The sheet owns the failure state, and only displays it for its current submission.
            return nil
        }
    }

    @discardableResult
    func chooseWorkspaceSourceHit(_ id: UUID, reportID: UUID, hitID: UUID, matchID: Int? = nil) -> Bool {
        guard let request = quickOpenRequest, request.id == id, request.searchesContents, !quickOpenHasMarkedText,
              currentQuickOpenRoot(for: request) != nil, let snapshot = quickOpenSnapshot,
              let report = workspaceSourceReport, report.id == reportID,
              let hit = report.result.hits.first(where: { $0.id == hitID }) else { return false }
        let match = if let matchID { hit.matches.first(where: { $0.id == matchID }) } else { hit.matches.first }
        guard let match else { return false }
        quickOpenSelection = QuickOpenSelection(request: request, snapshot: snapshot, hitID: hitID,
                                                sourceMatch: (hit, match.range))
        dismissQuickOpen(id)
        return true
    }

    @discardableResult
    func chooseQuickOpenHit(_ id: UUID, hitID: UUID, query: String = "") -> Bool {
        guard let request = quickOpenRequest, request.id == id, !request.searchesContents, !quickOpenHasMarkedText,
              currentQuickOpenRoot(for: request) != nil, let snapshot = quickOpenSnapshot,
              snapshot.matches(query).hits.contains(where: { $0.id == hitID }) else { return false }
        quickOpenSelection = QuickOpenSelection(request: request, snapshot: snapshot, hitID: hitID)
        dismissQuickOpen(id)
        return true
    }

    /// An explicit close is different from sheet teardown: leave Escape to the field editor during composition.
    func cancelQuickOpen(_ id: UUID) {
        guard !quickOpenHasMarkedText else { return }
        dismissQuickOpen(id)
    }

    func dismissQuickOpen(_ id: UUID) {
        guard quickOpenRequest?.id == id else { return }
        resetWorkspaceSourceSearch(id)
        quickOpenRequest = nil
        quickOpenSnapshot = nil
        quickOpenScanFailed = false
    }

    func quickOpenSheetDidClose() {
        guard quickOpenRequest == nil, let window, window.attachedSheet == nil else { return }
        quickOpenSelection?.sheetClosed = true
    }
    var readyQuickOpenSelectionID: UUID? {
        quickOpenSelection?.sheetClosed == true ? quickOpenSelection?.request.id : nil
    }
    var quickOpenSelectionLanguage: WorkspaceMenuLanguage? { quickOpenSelection?.request.language }
    func cancelQuickOpenSelection(_ id: UUID) {
        if quickOpenSelection?.request.id == id { quickOpenSelection = nil }
    }
    func invalidateQuickOpen() {
        if let id = quickOpenRequest?.id { dismissQuickOpen(id) }
        quickOpenSelection = nil
    }

    func openQuickOpenSelection(_ id: UUID) async {
        guard readyQuickOpenSelectionID == id, let selection = quickOpenSelection else { return }
        guard activeQuickOpenID == nil, let owner = window, owner.attachedSheet == nil,
              let (root, _) = currentQuickOpenRoot(for: selection.request) else {
            cancelQuickOpenSelection(id)
            return
        }
        activeQuickOpenID = id
        defer {
            activeQuickOpenID = nil
            cancelQuickOpenSelection(id)
            withExtendedLifetime(root) {}
        }
        func stillCurrent() -> Bool {
            !Task.isCancelled && window === owner && owner.attachedSheet == nil &&
                readyQuickOpenSelectionID == id && currentQuickOpenRoot(for: selection.request)?.0 === root
        }
        let language = selection.request.language
        do {
            let result = if let match = selection.sourceMatch {
                try await WorkspaceSourceSearch.reopen(match.hit, using: selection.snapshot, at: root.url)
            } else {
                try await selection.snapshot.read(selection.hitID, from: root.url)
            }
            guard stillCurrent() else { return }
            switch openTab(matching: result.file, at: result.url) {
            case .otherName:
                fileNotice = Self.otherOpenNameNotice(language)
                return
            case .exact(let existing):
                guard activateTab(existing.id) else { return }
                if let match = selection.sourceMatch {
                    revealWorkspaceSourceMatch(match.range, in: existing.id, against: result.file, at: result.url, language: language)
                } else if let change = reopenedDiskChange(for: existing, disk: result.file, language: language) {
                    currentFileNotice = .reopenedDiskChange(change)
                }
                return
            case .none: break
            }
            // Replacing a named file on disk must not create two editable tabs for its path.
            if selectedOriginalAccess.values.contains(where: { $0.url.pathComponents == result.url.pathComponents }) {
                fileNotice = language.title("同じ場所の原稿が開いています。開いているタブで原本の版を確認してください。",
                                            "A manuscript at this path is already open. Compare versions from that tab.",
                                            "おなじばしょのげんこうがひらいています。ひらいているたぶでもとのはんをかくにんしてください。")
                return
            }
            guard admitSourceToEditor(result.file.source, language: language) else { return }
            let opened: UUID?
            if supportsEditableOriginals {
                let parent = result.parent == root.url ? root : SelectedOpenAccess(validatedDescendant: result.parent, retaining: root)
                opened = openEditableOriginal(result.file, access: SelectedOpenAccess(validatedDescendant: result.url, retaining: parent),
                                              language: language)
            } else {
                opened = appendReadOnlyTab(result.file)
                if let opened { openedPaths[opened] = result.url.path(percentEncoded: false) }
                if opened == nil {
                    fileNotice = language.title("開けませんでした。別のタブを閉じてからお試しください。",
                                                "Close another tab before opening this file.",
                                                "ひらけませんでした。べつのたぶをとじてからおためしください。")
                }
            }
            if let opened, let match = selection.sourceMatch {
                revealWorkspaceSourceMatch(match.range, in: opened, against: result.file, at: result.url, language: language)
            }
        } catch is CancellationError {
            return
        } catch {
            guard stillCurrent() else { return }
            if error is SelectedFolderCatalog.ScanError || error is WorkspaceSourceSearch.SearchError {
                fileNotice = language.title("原稿かフォルダが変わりました。もう一度検索してください。",
                                            "The manuscript or folder changed. Search again.",
                                            "げんこうかふぉるだがかわりました。もういちどけんさくしてください。")
            } else {
                fileNotice = Self.readFailure(error, language: language)
            }
        }
    }

    enum OpenTabMatch {
        case exact(ScratchTabs.Tab), otherName, none
    }

    static func otherOpenNameNotice(_ language: WorkspaceMenuLanguage) -> String {
        language.title(
            "同じファイルを別の場所または名前で開いています。保存すると開いた方だけが更新されます。今回選んだ方を編集するには、先にそのタブを閉じてください。",
            "This file is open under a different path. Saving updates only the open path. Close that tab before editing the one you selected.",
            "おなじ ふぁいるを べつの ばしょか なまえで ひらいています。ほぞんすると ひらいた ほうだけ かわります。さきに その たぶを とじてください。")
    }

    /// Replacement saves update a directory entry. Physical identity prevents
    /// duplicate edits. Only the selected path permits activating that editor.
    func openTab(matching file: SelectedTextFile, at url: URL) -> OpenTabMatch {
        let fingerprint = file.workspaceTabFingerprint
        let path = url.path(percentEncoded: false)
        for tab in tabs.tabs {
            let samePath = fullPath(for: tab.id).map { SourceEquality.matches($0, path) }
            // Never reload an editable tab, especially one holding a draft.
            if let baseline = tab.originalSaveBaseline {
                guard baseline.workspaceTabFingerprint == fingerprint else { continue }
                return samePath == true ? .exact(tab) : .otherName
            }
            // Metadata can change without changing the text. Never reuse a comparison snapshot
            // or let a read-only tab stand in for an explicit open-for-editing operation.
            guard !supportsEditableOriginals, samePath != false, !tab.isComparisonSnapshot, let snapshot = tab.selectedFile,
                  SourceEquality.matches(snapshot.name, file.name) else { continue }
            if snapshot.workspaceTabFingerprint == fingerprint && snapshot.format.encoding == file.format.encoding &&
                snapshot.originalBytes == file.originalBytes { return .exact(tab) }
        }
        return .none
    }

    private func revealWorkspaceSourceMatch(_ range: NSRange, in documentID: UUID,
                                            against disk: SelectedTextFile, at url: URL, language: WorkspaceMenuLanguage) {
        guard let tab = tabs.selectedTab, tab.id == documentID else { return }
        // Matching text makes offsets usable even when the file's encoding
        // or bytes have changed since the last verified original save.
        let sameText = SourceEquality.matches(tab.document.source, disk.source)
        if let held = selectedOriginalAccess[documentID], SourceEquality.matches(held.url.path, url.path),
           tab.originalSaveBaseline?.workspaceTabFingerprint == disk.workspaceTabFingerprint,
           let change = reopenedDiskChange(for: tab, disk: disk, language: language, skippedSearchJump: !sameText) {
            currentFileNotice = .reopenedDiskChange(change)
            guard sameText else { return }
        } else if !sameText {
            fileNotice = language.title("開いている本文が保存版と異なるため、検索結果の位置には移動しませんでした。",
                                        "The open text differs from the saved version. The match was not selected.",
                                        "ひらいているほんぶんがほぞんしたはんとちがうため、けんさくしたいちにいどうしませんでした。")
            return
        }
        prepareSourceEditor()
        sourceReveal = SourceReveal(id: UUID(), documentID: documentID, revision: tab.document.revision,
                                    source: tab.document.source, range: range,
                                    changedNotice: language.title("原稿が変わったため、検索結果に移動しませんでした。",
                                                                  "The manuscript changed. The match was not selected.",
                                                                  "げんこうがかわったため、けんさくしたいちにいどうしませんでした。"),
                                    focusesEditor: true)
    }
}
