import AppKit
import Foundation
import HazakuraNextCore
import HazakuraNextEditor

extension WorkspaceSession {
    struct BookPreviewRequest: Identifiable {
        struct Choice: Identifiable {
            let id: UUID
            let number: Int
            let title: String
        }
        let id = UUID()
        let choices: [Choice]
        let language: WorkspaceMenuLanguage
    }

    struct WorkspaceBookChoice: Identifiable {
        enum ID: Hashable {
            case folder(Data)
            case workspace(UUID)
        }

        let id: ID
        let name: String
        let parentPath: String
    }

    struct WorkspaceBookRequest: Identifiable {
        let id = UUID()
        let folderName: String
        let language: WorkspaceMenuLanguage
        let entries: [SelectedFolderCatalog.Entry]
        let reportID: UUID
        let presentationID: UUID
    }
    enum WorkspaceBookSelectionState {
        case folder(WorkspaceBookSelection)
        case workspace(Set<UUID>)
    }
    var workspaceBookWideIsPartial: Bool { workspaceBookWideCatalog?.isPartial == true }

    var canPreviewBook: Bool { canStartPresentationAction && tabs.tabs.count >= 2 }

    func requestBookPreview() {
        guard canPreviewBook else { return }
        sourceReveal = nil
        confirmedBookInput = nil
        let language = savedMenuLanguage
        let choices = tabs.tabs.map { tab in
            BookPreviewRequest.Choice(id: tab.id, number: tab.number, title: Self.title(for: tab, language: language))
        }
        present(.book(BookPreviewRequest(choices: choices, language: language)))
    }

    var canPreviewWorkspaceBook: Bool {
        canStartPresentationAction && window != nil && sidebarRootAccess != nil && !hasUnconfirmedReviewedEdit &&
            workspaceDocumentsPresentationID.map(isCurrentDocumentsPresentation) == true &&
            sidebarFolderCatalog.map { !sidebar.needsRefresh.contains($0.id) } == true &&
            sidebarFolderTrail.first.map {
                $0.catalog.entries.count >= WorkspaceBookSelection.chapterCount.lowerBound || !$0.catalog.subfolders.isEmpty
            } == true
    }

    func requestWorkspaceBook() {
        guard canPreviewWorkspaceBook, let presentationID = workspaceDocumentsPresentationID,
              let report = sidebarFolderCatalog else { return }
        sourceReveal = nil
        let language = savedMenuLanguage
        present(.workspaceBook(WorkspaceBookRequest(folderName: language.folderLabel(for: report.catalog.folderName),
                                                     language: language, entries: report.catalog.entries,
                                                     reportID: report.id, presentationID: presentationID)))
    }

    private func workspaceBookAccess(for request: WorkspaceBookRequest) -> SelectedOpenAccess? {
        guard workspaceBookRequest?.id == request.id, window != nil, folderInputIsCommitted,
              sidebarFolderCatalog?.id == request.reportID, !sidebar.needsRefresh.contains(request.reportID),
              isCurrentDocumentsPresentation(request.presentationID) else { return nil }
        return sidebarRootAccess
    }

    func scanWorkspaceBookCandidates(_ id: UUID) async throws {
        try Task.checkCancellation()
        guard !isLoadingWorkspaceBook, workspaceBookSelection == nil,
              let request = workspaceBookRequest, request.id == id,
              let root = sidebarFolderTrail.first, let owner = window,
              let access = workspaceBookAccess(for: request) else { throw CancellationError() }
        if workspaceBookWideCatalog != nil { return }
        isLoadingWorkspaceBook = true
        defer { isLoadingWorkspaceBook = false; withExtendedLifetime(access) {} }
        do {
            let catalog = try await WorkspaceQuickOpen.scan(root: root.catalog, at: access.url)
            try Task.checkCancellation()
            guard window === owner, workspaceBookAccess(for: request) === access else { throw CancellationError() }
            workspaceBookWideCatalog = catalog
            workspaceBookWideChoices = catalog.bookHits.map {
                WorkspaceBookChoice(id: .workspace($0.id), name: $0.name, parentPath: $0.parentPath)
            }
        } catch {
            try Task.checkCancellation()
            guard window === owner, workspaceBookAccess(for: request) === access else { throw CancellationError() }
            throw error
        }
    }

    func confirmWorkspaceBook(_ id: UUID, chapterIDs: [WorkspaceBookChoice.ID]) -> Bool {
        guard let request = workspaceBookRequest, request.id == id, !isLoadingWorkspaceBook,
              !workspaceBookHasMarkedText, workspaceBookSelection == nil, workspaceBookAccess(for: request) != nil,
              WorkspaceBookSelection.chapterCount.contains(chapterIDs.count) else { return false }
        let folderIDs = chapterIDs.compactMap { id -> Data? in
            if case .folder(let entryID) = id { entryID } else { nil }
        }
        if folderIDs.count == chapterIDs.count {
            guard let selection = WorkspaceBookSelection(catalogs: sidebarFolderTrail.map(\.catalog),
                                                         orderedEntryIDs: folderIDs) else { return false }
            workspaceBookSelection = .folder(selection)
        } else {
            guard folderIDs.isEmpty, let choices = workspaceBookWideChoices else { return false }
            let chosen = Set(chapterIDs)
            guard chosen.count == chapterIDs.count, chosen.isSubset(of: Set(choices.map(\.id))) else { return false }
            let ids = chosen.compactMap { id -> UUID? in
                if case .workspace(let hitID) = id { hitID } else { nil }
            }
            workspaceBookSelection = .workspace(Set(ids))
        }
        return true
    }

    func loadWorkspaceBookChapter(_ requestID: UUID, chapterID: WorkspaceBookChoice.ID) async throws -> WorkspaceBookChapter {
        try Task.checkCancellation()
        guard !isLoadingWorkspaceBook, let request = workspaceBookRequest, request.id == requestID,
              let selection = workspaceBookSelection, let owner = window,
              let access = workspaceBookAccess(for: request) else { throw CancellationError() }
        isLoadingWorkspaceBook = true
        defer { isLoadingWorkspaceBook = false; withExtendedLifetime(access) {} }
        do {
            let result: WorkspaceBookChapter
            switch (selection, chapterID) {
            case (.folder(let folder), .folder(let entryID)) where folder.orderedEntryIDs.contains(entryID):
                result = try await folder.renderChapter(entryID, fromRoot: access.url)
            case (.workspace(let ids), .workspace(let hitID)) where ids.contains(hitID):
                guard let catalog = workspaceBookWideCatalog else { throw CancellationError() }
                result = try await catalog.renderBookChapter(hitID, fromRoot: access.url)
            default:
                throw CancellationError()
            }
            try Task.checkCancellation()
            guard window === owner, workspaceBookAccess(for: request) === access else { throw CancellationError() }
            return result
        } catch {
            try Task.checkCancellation()
            guard window === owner, workspaceBookAccess(for: request) === access else { throw CancellationError() }
            throw error
        }
    }

    /// Drop only the confirmation. The sheet keeps its in-progress choices and can
    /// reconfirm against the same bounded candidate set and current folder access.
    func returnToWorkspaceBookSelection(_ id: UUID) -> Bool {
        guard !isLoadingWorkspaceBook, workspaceBookSelection != nil,
              let request = workspaceBookRequest, request.id == id,
              workspaceBookAccess(for: request) != nil else { return false }
        workspaceBookSelection = nil
        return true
    }

    var workspaceBookHasMarkedText: Bool {
        (window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
    }

    /// Don't discard the in-progress chapter selection when Escape is for the filter's IME.
    func cancelWorkspaceBook(_ id: UUID) {
        guard !workspaceBookHasMarkedText else { return }
        dismissWorkspaceBook(id)
    }

    func dismissWorkspaceBook(_ id: UUID) {
        guard workspaceBookRequest?.id == id else { return }
        dismissPresentation(id)
        workspaceBookSelection = nil
        workspaceBookWideCatalog = nil
        workspaceBookWideChoices = nil
    }

    enum BookCompositionActionError: Error, Equatable {
        case unavailable, expired, invalidChapters
    }

    var supportsBookComposition: Bool { bookCompositionStore != nil }

    private func editableBookSelection(_ id: UUID) -> BookPreviewRequest? {
        guard let request = bookPreviewRequest, request.id == id, confirmedBookInput == nil,
              !tabs.isComposing, !hasNativeMarkedText else { return nil }
        return request
    }

    func inspectBookComposition(_ id: UUID) throws -> BookComposition? {
        guard let store = bookCompositionStore else { throw BookCompositionActionError.unavailable }
        guard editableBookSelection(id) != nil else { throw BookCompositionActionError.expired }
        return try store.load()
    }

    func loadBookCompositionOrder(_ id: UUID) throws -> BookComposition.Resolution? {
        guard let composition = try inspectBookComposition(id) else { return nil }
        let resolution = composition.resolve(in: tabs)
        if case .ready(let ids) = resolution,
           let request = bookPreviewRequest, !Set(ids).isSubset(of: Set(request.choices.map(\.id))) {
            throw BookCompositionActionError.expired
        }
        return resolution
    }

    func saveBookComposition(_ id: UUID, orderedTabIDs: [UUID], replacing expected: BookComposition?) throws {
        guard let store = bookCompositionStore else { throw BookCompositionActionError.unavailable }
        guard let request = editableBookSelection(id) else { throw BookCompositionActionError.expired }
        guard Set(orderedTabIDs).isSubset(of: Set(request.choices.map(\.id))),
              let composition = BookComposition.capture(orderedTabIDs, in: tabs) else {
            throw BookCompositionActionError.invalidChapters
        }
        try store.save(composition, replacing: expected)
    }

    func confirmBookPreview(_ id: UUID, orderedTabIDs: [UUID]) -> [MarkdownBookPreview.Source]? {
        guard let request = editableBookSelection(id),
              MarkdownBookPreview.chapterCount.contains(orderedTabIDs.count) else { return nil }
        let selected = Set(orderedTabIDs)
        guard selected.count == orderedTabIDs.count,
              selected.isSubset(of: Set(request.choices.map(\.id))) else { return nil }
        let chosen = orderedTabIDs.compactMap { id in tabs.tabs.first { $0.id == id } }
        guard chosen.count == orderedTabIDs.count else { return nil }
        let sources = chosen.map { tab in
            MarkdownBookPreview.Source(id: tab.id, title: Self.title(for: tab), text: tab.document.source,
                                       isHTMLDocument: Self.isHTMLDocument(tab))
        }
        confirmedBookInput = BookExportInput(sources: sources, revisions: Dictionary(uniqueKeysWithValues:
            chosen.map { ($0.id, $0.document.revision) }
        ))
        return sources
    }

    func canReturnToBookPreviewSelection(_ id: UUID) -> Bool {
        bookPreviewRequest?.id == id && confirmedBookInput != nil && exportRequest == nil && sourceReveal == nil &&
            !tabs.isComposing && !hasNativeMarkedText &&
            (window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() != true
    }

    /// Return from a failed render without closing the chapter picker or applying its snapshot.
    func returnToBookPreviewSelection(_ id: UUID) -> Bool {
        guard canReturnToBookPreviewSelection(id) else { return false }
        confirmedBookInput = nil
        return true
    }

    func dismissBookPreview(_ id: UUID) {
        guard bookPreviewRequest?.id == id else { return }
        dismissPresentation(id)
        confirmedBookInput = nil
    }

    /// Reserve the confirmed book; selecting a new destination is a separate action on the parent window.
    func prepareBookEPUB(_ id: UUID) -> Bool { prepareBookExport(id, format: .epub) }

    func prepareBookExport(_ id: UUID, format: ExportFormat) -> Bool {
        guard format == .pdf || format == .epub else { return false }
        guard bookPreviewRequest?.id == id, exportRequest == nil, let book = confirmedBookInput else { return false }
        let request = ExportRequest(format: format, language: savedMenuLanguage, input: .book(book),
                                    phase: format == .epub ? .waitingForBookMetadata : .waitingForDestination)
        guard validateExportSource(request) else { return false }
        fileNotice = nil
        exitNotice = nil
        exportRequest = request
        dismissBookPreview(id)
        return true
    }

    func bookVersionsMatch(_ book: BookExportInput) -> Bool {
        book.sources.allSatisfy { source in
            tabs.tabs.contains { $0.id == source.id && $0.document.revision == book.revisions[source.id]
                && Self.isHTMLDocument($0) == source.isHTMLDocument }
        }
    }
}
