import AppKit
import Foundation
import HazakuraNextCore
import HazakuraNextEditor

extension WorkspaceSession {
    struct MarkdownPreviewRevision: Hashable {
        let presentationID: UUID
        let documentID: UUID
        let revision: UInt64
    }

    struct PaneJump: Identifiable {
        let id = UUID()
        let documentID: UUID
        let revision: UInt64
        let offset: Int
    }

    var selectedDocumentIsHTML: Bool {
        guard let tab = tabs.selectedTab else { return false }
        return Self.isHTMLDocument(tab)
    }

    static func isHTMLDocument(_ tab: ScratchTabs.Tab) -> Bool {
        guard let name = tab.originalSaveBaseline?.name ?? tab.selectedFile?.name ?? tab.copyOrigin?.name else { return false }
        return MarkdownPreview.isHTMLDocument(named: name)
    }

    var canSearchPreview: Bool {
        guard let revision = markdownPreviewRevision, revision != unavailablePaneRevision,
              let source = tabs.selectedTab?.document.source, !source.isEmpty else { return false }
        let limit = selectedDocumentIsHTML ? MarkdownPreview.htmlDocumentInputByteLimit : MarkdownPreview.standardInputByteLimit
        return source.utf8.count <= limit
    }

    func recordPaneAvailability(_ available: Bool, for revision: MarkdownPreviewRevision) {
        guard revision == markdownPreviewRevision else { return }
        unavailablePaneRevision = available ? nil : revision
        if !available {
            paneReadingPosition = nil
            previewFindID = nil
            paneJump = nil
        }
    }

    private var writingPosition: PaneJump? {
        guard let window, !isPreviewOnly, !selectedDocumentIsHTML, let tab = tabs.selectedTab,
              let offset = TextKitEditor.captureSelectionStart(in: window, documentID: tab.id,
                                                              source: tab.document.source) else { return nil }
        return PaneJump(documentID: tab.id, revision: tab.document.revision, offset: offset)
    }

    var canShowWritingPosition: Bool {
        canPreviewMarkdown && !isPreviewOnly && !selectedDocumentIsHTML && canSearchPreview && paneComparisonReport == nil
    }

    func requestWritingPosition() {
        guard canShowWritingPosition else { return }
        previewFindID = nil
        paneJump = writingPosition
    }

    func preparePreviewTransition(to mode: WorkspaceDisplayMode) {
        let readingInPane = workspaceDisplayMode == .split && previewWasLastActive
        guard mode != .editorOnly, !isPreviewOnly, !readingInPane, paneComparisonReport == nil else {
            paneJump = nil
            return
        }
        paneJump = writingPosition
    }

    func pendingPaneJump(for revision: MarkdownPreviewRevision) -> PaneJump? {
        guard let jump = paneJump, markdownPreviewRevision == revision,
              jump.documentID == revision.documentID, jump.revision == revision.revision else { return nil }
        return jump
    }

    struct MarkdownPaneReadingPosition: Equatable {
        let revision: MarkdownPreviewRevision
        let blockIndex: Int
    }

    struct MarkdownPreviewSnapshot: Identifiable {
        let id = UUID()
        let documentID: UUID
        let revision: UInt64
        let title: String
        let source: String
        var readingResume: MarkdownReadingResume
        let language: WorkspaceMenuLanguage
        var isHTMLDocument = false
        var workspaceImageTargetID: UUID? = nil
        var includesWorkspaceImage: Bool { workspaceImageTargetID != nil }
    }
    var canPreviewMarkdown: Bool { canStartPresentationAction && tabs.selectedTab != nil }

    func canOpenPreviewLink(from documentID: UUID, previewID: UUID? = nil) -> Bool {
        guard window?.attachedSheet == nil, !tabs.isComposing, !hasNativeMarkedText else { return false }
        if let previewID {
            guard let current = markdownPreview, current.id == previewID, current.documentID == documentID else {
                return false
            }
            return pendingDiscard == nil && !hasExclusiveOperation(excluding: .markdownPreview)
        }
        return canStartPresentationAction && tabs.selectedID == documentID
    }

    func openPreviewLink(_ url: URL, from documentID: UUID, previewID: UUID? = nil) {
        _ = openPreviewLinkTask(url, from: documentID, previewID: previewID)
    }

    @discardableResult
    func openPreviewLinkTask(
        _ url: URL, from documentID: UUID, previewID: UUID? = nil,
        scan: @escaping @MainActor (SelectedFolderCatalog, URL) async throws -> WorkspaceQuickOpen = {
            try await WorkspaceQuickOpen.scan(root: $0, at: $1)
        }
    ) -> Task<Void, Never>? {
        guard canOpenPreviewLink(from: documentID, previewID: previewID) else { return nil }
        previewLinkRequestID = nil
        let language = savedMenuLanguage
        if let scheme = url.scheme?.lowercased() {
            if ["http", "https", "mailto", "tel"].contains(scheme) {
                _ = openExternalPreviewURL(url)
            } else {
                fileNotice = language.title("このリンク形式は開けません。", "This link scheme cannot be opened.", "このりんくのかたちはひらけません。")
            }
            return nil
        }
        let rawPath = url.relativePath
        if rawPath.isEmpty { return nil }
        guard !rawPath.hasPrefix("/") else {
            fileNotice = language.title("ワークスペース外の絶対パスは開けません。", "Absolute paths outside the workspace cannot be opened.", "わーくすぺーすのそとのぱすはひらけません。")
            return nil
        }
        guard let rootAccess = sidebarRootAccess, let rootCatalog = sidebarFolderTrail.first?.catalog,
              let currentURL = mediaBase(for: documentID) else {
            fileNotice = language.title("相対リンクを開くには、原稿を含むワークスペースフォルダを開いてください。",
                                        "Open the workspace folder containing this manuscript to follow relative links.",
                                        "そうたいりんくをひらくには、げんこうのわーくすぺーすふぉるだをひらいてください。")
            return nil
        }
        let rootComponents = rootAccess.url.pathComponents
        let docParentComponents = currentURL.deletingLastPathComponent().pathComponents
        guard docParentComponents.starts(with: rootComponents) else {
            fileNotice = language.title("選択中のワークスペース外のファイルは開けません。",
                                        "Files outside the selected workspace cannot be opened.",
                                        "えらんだわーくすぺーすのそとのふぁいるはひらけません。")
            return nil
        }
        var resolved = Array(docParentComponents.dropFirst(rootComponents.count))
        for part in rawPath.split(separator: "/", omittingEmptySubsequences: false) {
            if part.isEmpty || part == "." { continue }
            if part == ".." {
                guard !resolved.isEmpty else {
                    fileNotice = language.title("選択中のワークスペース外のファイルは開けません。",
                                                "Files outside the selected workspace cannot be opened.",
                                                "えらんだわーくすぺーすのそとのふぁいるはひらけません。")
                    return nil
                }
                resolved.removeLast()
            } else {
                resolved.append(String(part))
            }
        }
        guard let targetName = resolved.last else { return nil }
        let targetParentPath = resolved.dropLast().joined(separator: "/")
        let owner = window
        let pane = workspacePreviewPresentationID
        let requestID = UUID()
        previewLinkRequestID = requestID
        return Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if self.previewLinkRequestID == requestID { self.previewLinkRequestID = nil } }
            @MainActor func isCurrent() -> Bool {
                !Task.isCancelled && self.previewLinkRequestID == requestID && self.window === owner
                    && self.sidebarRootAccess === rootAccess && (previewID != nil || self.workspacePreviewPresentationID == pane)
                    && self.canOpenPreviewLink(from: documentID, previewID: previewID)
            }
            guard isCurrent() else { return }
            do {
                let snapshot = try await scan(rootCatalog, rootAccess.url)
                guard isCurrent() else { return }
                guard let hit = snapshot.bookHits.first(where: { $0.parentPath == targetParentPath && $0.name == targetName }) else {
                    self.fileNotice = language.title("リンク先の対応ファイルがワークスペース内に見つかりません。",
                                                     "The linked supported file was not found in the workspace.",
                                                     "りんくさきのふぁいるがわーくすぺーすにみつかりません。")
                    return
                }
                let result = try await snapshot.read(hit.id, from: rootAccess.url)
                guard isCurrent() else { return }
                switch self.openTab(matching: result.file, at: result.url) {
                case .otherName:
                    self.fileNotice = Self.otherOpenNameNotice(language)
                    return
                case .exact(let existing):
                    guard self.activateTab(existing.id) else { return }
                    if let id = self.markdownPreview?.id { self.dismissPresentation(id) }
                    if let change = self.reopenedDiskChange(for: existing, disk: result.file, language: language) {
                        self.currentFileNotice = .reopenedDiskChange(change)
                    }
                    return
                case .none: break
                }
                if self.selectedOriginalAccess.values.contains(where: { $0.url.pathComponents == result.url.pathComponents }) {
                    self.fileNotice = language.title("同じ場所の原稿が開いています。開いているタブで原本の版を確認してください。",
                                                     "A manuscript at this path is already open. Compare versions from that tab.",
                                                     "おなじばしょのげんこうがひらいています。ひらいているたぶでもとのはんをかくにんしてください。")
                    return
                }
                guard self.admitSourceToEditor(result.file.source, language: language) else { return }
                if self.supportsEditableOriginals {
                    let parent = result.parent == rootAccess.url ? rootAccess
                        : SelectedOpenAccess(validatedDescendant: result.parent, retaining: rootAccess)
                    if self.openEditableOriginal(result.file,
                                                 access: SelectedOpenAccess(validatedDescendant: result.url, retaining: parent),
                                                 language: language) != nil {
                        if let id = self.markdownPreview?.id { self.dismissPresentation(id) }
                    }
                } else if let opened = self.appendReadOnlyTab(result.file) {
                    self.openedPaths[opened] = result.url.path(percentEncoded: false)
                    if let id = self.markdownPreview?.id { self.dismissPresentation(id) }
                } else {
                    self.fileNotice = language.title("開けませんでした。別のタブを閉じてからお試しください。",
                                                     "Close another tab before opening this file.",
                                                     "ひらけませんでした。べつのたぶをとじてからおためしください。")
                }
            } catch is CancellationError {
                return
            } catch {
                guard isCurrent() else { return }
                self.fileNotice = language.title("リンク先のファイルを開けませんでした。",
                                                 "Could not open the linked file.",
                                                 "りんくさきのふぁいるをひらけませんでした。")
            }
        }
    }

    var markdownPreviewRevision: MarkdownPreviewRevision? {
        guard showsSidePane(.preview) || isPreviewOnly, let presentationID = workspacePreviewPresentationID,
              let selected = tabs.selectedTab else { return nil }
        return MarkdownPreviewRevision(presentationID: presentationID, documentID: selected.id,
                                       revision: selected.document.revision)
    }

    // Resolve only the label at presentation time; a language change need not invalidate the parsed snapshot.
    func markdownPaneTitle(for revision: MarkdownPreviewRevision, language: WorkspaceMenuLanguage) -> String? {
        guard markdownPreviewRevision == revision, let selected = tabs.selectedTab else { return nil }
        return Self.title(for: selected, language: language)
    }

    // Shared observable conditions for controls or tasks tied to a particular right-pane revision.
    func canOfferMarkdownPaneAction(for revision: MarkdownPreviewRevision) -> Bool {
        canOfferTabBarActions && paneComparisonReport == nil && markdownPreviewRevision == revision
    }

    // Restrict handoff to the case where both projections can actually run.
    var liveMarkdownParse: MarkdownPreview.SharedParse? {
        guard writingOptions.livePreview, writingOptions.syntaxHighlighting, !isPreviewOnly,
              markdownPreviewRevision != nil, let tab = tabs.selectedTab,
              WorkspaceEditors.isMarkdownSyntaxFilename(tab.workspaceFilename) else { return nil }
        return sharedMarkdownParse
    }

    func canRenderLiveMarkdownPreview(for revision: MarkdownPreviewRevision) -> Bool {
        guard canScheduleLiveMarkdownPreview(for: revision) else { return false }
        // Find edits a separate field. Its marked text cannot enter the committed
        // snapshot, even if composition outlasts the pane's brief retry window.
        // A manuscript editor can have marked text before tabs.isComposing updates.
        guard let editor = window?.firstResponder as? NSTextView, editor.hasMarkedText() else { return true }
        return sourceSearchRequest != nil && editor.isFieldEditor
    }

    func canScheduleLiveMarkdownPreview(for revision: MarkdownPreviewRevision) -> Bool {
        // Find locks user actions but a recreated pane may still display
        // the same committed text. Keep all other reservations in force.
        guard !tabs.isComposing, pendingDiscard == nil,
              paneComparisonReport == nil, markdownPreviewRevision == revision else { return false }
        if let request = sourceSearchRequest {
            guard request.documentID == revision.documentID, request.revision == revision.revision else { return false }
        }
        return !hasExclusiveOperation(excluding: .sourceSearch)
    }

    func captureManualMarkdownPanePreview(for revision: MarkdownPreviewRevision) -> MarkdownPreviewSnapshot? {
        guard canOfferMarkdownPaneAction(for: revision) else { return nil }
        return captureMarkdownPreview()
    }

    func captureLiveMarkdownPreview(for revision: MarkdownPreviewRevision) -> MarkdownPreviewSnapshot? {
        guard canRenderLiveMarkdownPreview(for: revision) else { return nil }
        return captureSelectedMarkdownPreview(language: .japanese)
    }

    func captureMarkdownPreview(language: WorkspaceMenuLanguage = .japanese) -> MarkdownPreviewSnapshot? {
        guard canPreviewMarkdown else { return nil }
        return captureSelectedMarkdownPreview(language: language)
    }

    private func captureSelectedMarkdownPreview(language: WorkspaceMenuLanguage,
                                                startingAtPaneBlock: Int? = nil) -> MarkdownPreviewSnapshot? {
        guard let selected = tabs.selectedTab else { return nil }
        let revision = selected.document.revision
        let resume: MarkdownReadingResume
        if let startingAtPaneBlock {
            resume = .sameRevision(startingAtPaneBlock)
        } else if let position = markdownReadingPositions[selected.id] {
            resume = position.revision == revision ? .sameRevision(position.blockIndex) : .changedRevision(position.anchor)
        } else {
            resume = .start
        }
        return MarkdownPreviewSnapshot(
            documentID: selected.id, revision: revision, title: Self.title(for: selected, language: language),
            source: selected.document.source, readingResume: resume, language: language, isHTMLDocument: selectedDocumentIsHTML
        )
    }

    func isMarkdownPreviewCurrent(_ snapshot: MarkdownPreviewSnapshot) -> Bool {
        guard let selected = tabs.selectedTab else { return false }
        return selected.id == snapshot.documentID && selected.document.revision == snapshot.revision
    }

    /// Only the pane button can transfer the already decoded raster to Reader.
    func requestMarkdownPreview(fromPane revision: MarkdownPreviewRevision, position: MarkdownPaneReadingPosition? = nil) {
        guard canOfferMarkdownPaneAction(for: revision), canPreviewMarkdown else { return }
        let block = position.flatMap { hint in
            hint.revision == revision && (0..<2_000).contains(hint.blockIndex) ? hint.blockIndex : nil
        }
        guard var snapshot = captureSelectedMarkdownPreview(language: savedMenuLanguage,
                                                            startingAtPaneBlock: block) else { return }
        if let window, window.isVisible, window.isKeyWindow,
           let displayed = displayedWorkspaceImage, displayed.target.revision == revision,
           matchesWorkspaceImage(displayed.target) {
            snapshot.workspaceImageTargetID = displayed.target.id
        }
        sourceReveal = nil
        present(.markdown(snapshot))
    }

    func requestMarkdownPreview() {
        guard var snapshot = captureMarkdownPreview(language: savedMenuLanguage) else { return }
        if (isPreviewOnly || previewWasLastActive), paneComparisonReport == nil,
           let paneReadingPosition, paneReadingPosition.revision == markdownPreviewRevision,
           (0..<2_000).contains(paneReadingPosition.blockIndex) {
            snapshot.readingResume = .sameRevision(paneReadingPosition.blockIndex)
        } else if !previewWasLastActive, let position = writingPosition {
            snapshot.readingResume = .sourceOffset(position.offset)
        }
        sourceReveal = nil
        present(.markdown(snapshot))
    }

    func rememberMarkdownReadingPosition(_ blockIndex: Int, previewID: UUID, anchor: MarkdownReadingAnchor? = nil) {
        // The renderer currently emits at most 2,000 blocks. The reader checks its actual block count.
        guard (0..<2_000).contains(blockIndex), let preview = markdownPreview, preview.id == previewID,
              !tabs.isComposing, !hasNativeMarkedText, let selected = tabs.selectedTab, selected.id == preview.documentID,
              selected.document.revision == preview.revision else { return }
        markdownReadingPositions[selected.id] = (revision: preview.revision, blockIndex: blockIndex, anchor: anchor)
    }

    func dismissMarkdownPreview(_ id: UUID) {
        guard markdownPreview?.id == id else { return }
        dismissPresentation(id)
    }
}
