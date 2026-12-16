import AppKit
import Foundation
import HazakuraNextCore
import HazakuraNextEditor
import Observation

/// File scope and URL trail live alongside the report trail. A report alone does not grant access.
@MainActor @Observable
final class WorkspaceSidebarState {
    fileprivate(set) var trail: [WorkspaceSession.FolderCatalogReport] = [] {
        didSet { needsRefresh.formIntersection(trail.map(\.id)) }
    }
    @ObservationIgnored fileprivate(set) var rootAccess: SelectedOpenAccess?
    @ObservationIgnored fileprivate var folderURLs: [URL] = []
    fileprivate(set) var needsRefresh: Set<UUID> = []
}

extension WorkspaceSession {
    enum FolderCatalogPresentation {
        case sheet, sidebar
        case sidebarRecent(RecentWorkspaceStore.Record)
        case sidebarChild(parent: FolderCatalogReport, child: SelectedFolderCatalog.Subfolder)
        case sidebarRootRefresh(FolderCatalogReport)
        case sidebarChildRefresh(parent: FolderCatalogReport, child: FolderCatalogReport)
        case sidebarCreate(folder: FolderCatalogReport, parent: FolderCatalogReport?, name: String, presentationID: UUID)
        case sidebarRename(folder: FolderCatalogReport, parent: FolderCatalogReport?, entry: SelectedFolderCatalog.Entry,
                           name: String, presentationID: UUID)
        case sidebarTrash(folder: FolderCatalogReport, parent: FolderCatalogReport?, entry: SelectedFolderCatalog.Entry,
                          presentationID: UUID)
    }

    enum WorkspaceOpenReason {
        case manual, launch, document(UUID)
    }

    struct FolderCatalogRequest {
        let id = UUID()
        let presentation: FolderCatalogPresentation
        let reason: WorkspaceOpenReason
        let language: WorkspaceMenuLanguage
    }

    struct FolderCatalogReport: Identifiable {
        let id: UUID
        let catalog: SelectedFolderCatalog
        let language: WorkspaceMenuLanguage
    }

    struct FolderEntryOpening: Identifiable {
        let id = UUID()
        let catalog: SelectedFolderCatalog
        let entry: SelectedFolderCatalog.Entry
        let sidebarPresentationID: UUID?
        let sidebarReportID: UUID?
        let language: WorkspaceMenuLanguage
        let forEditing: Bool
        var isFromSidebar: Bool { sidebarPresentationID != nil }
        fileprivate(set) var hasStarted = false
    }

    enum FolderEntryRead {
        case manuscript(SelectedTextFile, SelectedOpenAccess?)
        case image(LocalImagePreview)

        init(file: SelectedTextFile, folderAccess: SelectedOpenAccess? = nil) {
            self = .manuscript(file, folderAccess)
        }

        @MainActor static func read(_ opening: FolderEntryOpening, access: SelectedOpenAccess) async throws -> Self {
            defer { withExtendedLifetime(access) {} }
            if LocalImagePreview.supportsDocument(named: opening.entry.name) {
                return .image(try await opening.catalog.readImageDocument(opening.entry.id, from: access.url))
            }
            let file = try await opening.catalog.readEntry(opening.entry.id, from: access.url)
            return .manuscript(file, opening.isFromSidebar ? access : nil)
        }
    }

    private enum FolderOriginalRefusal: Error {
        case noOwner, missingSelectedFolderAccess
        case catalog(SelectedFolderCatalog.OriginalURLRefusal)

        /// Stable support codes for failed original-save association, not write failures.
        /// The notice must not include URLs, names, source text, or underlying errors.
        var code: String {
            switch self {
            case .noOwner: "F01"
            case .missingSelectedFolderAccess: "F02"
            case .catalog(.unknownEntry): "F03"
            case .catalog(.missingParentObservation): "F04"
            case .catalog(.parentChanged): "F05"
            case .catalog(.fileChanged): "F06"
            case .catalog(.nameMismatch): "F07"
            case .catalog(.invalidFolderURL): "F08"
            case .catalog(.invalidDestinationURL): "F09"
            }
        }
    }

    func sidebarPath(named name: String, reportID: UUID) -> String? {
        guard let report = sidebarFolderCatalog, report.id == reportID,
              sidebar.folderURLs.count == sidebar.trail.count,
              report.catalog.entries.contains(where: { SourceEquality.matches($0.name, name) }) ||
                  report.catalog.subfolders.contains(where: { SourceEquality.matches($0.name, name) }),
              let parent = sidebar.folderURLs.last else { return nil }
        return SelectedFolderCatalog.listedChildURL(name, in: parent)?.path(percentEncoded: false)
    }
    var sidebarFolderCatalog: FolderCatalogReport? { sidebar.trail.last }
    var canReturnToSidebarParent: Bool { sidebar.trail.count > 1 }
    var canReuseSidebarRootAccess: Bool {
        sidebar.trail.count == 1 && sidebar.rootAccess != nil && window != nil
    }
    var canReuseSidebarFolderAccess: Bool {
        window != nil && sidebar.rootAccess != nil && !sidebar.trail.isEmpty &&
            sidebar.folderURLs.count == sidebar.trail.count
    }
    private var retainedSidebarFolderURL: URL? {
        guard canReuseSidebarFolderAccess else { return nil }
        return sidebar.folderURLs.last
    }
    func retainedSidebarFolderAccess() -> SelectedOpenAccess? {
        guard let root = sidebar.rootAccess, let url = retainedSidebarFolderURL else { return nil }
        return sidebar.trail.count == 1 ? root
            : SelectedOpenAccess(validatedDescendant: url, retaining: root)
    }
    var canRequestOKF: Bool { canStartPresentationAction && canReuseSidebarFolderAccess }

    func requestOKF(_ action: OKFAction) {
        guard canRequestOKF, let root = sidebar.rootAccess, let parent = retainedSidebarFolderURL else { return }
        present(.okf(OKFRequest(action: action, catalogs: sidebar.trail.map(\.catalog),
                                root: root, parent: parent, language: savedMenuLanguage)))
    }

    func dismissOKF() {
        if let id = okfRequest?.id { dismissPresentation(id) }
    }

    var sidebarFolderDepthLimitReached: Bool { sidebar.trail.count > Self.sidebarFolderDepthLimit }
    var hasSidebarRenameRequest: Bool {
        if case .sidebarRename? = pendingFolderCatalog?.presentation { return true }
        return false
    }
    var hasSidebarTrashRequest: Bool {
        if case .sidebarTrash? = pendingFolderCatalog?.presentation { return true }
        return false
    }
    var hasSidebarMarkdownCreationRequest: Bool {
        if case .sidebarCreate? = pendingFolderCatalog?.presentation { return true }
        return false
    }
    var hasFolderCatalogOperation: Bool {
        folderCatalogRequest != nil || activeFolderReadID != nil || folderCatalogReport != nil || folderEntryOpening != nil
    }

    var folderInputIsCommitted: Bool { !tabs.isComposing && !hasNativeMarkedText }
    var canOpenFolderEntry: Bool { folderInputIsCommitted && tabs.canCreateTab }

    func canOfferSidebarFolderEntry(_ entry: SelectedFolderCatalog.Entry) -> Bool {
        LocalImagePreview.supportsDocument(named: entry.name) || tabs.canCreateTab || (supportsEditableOriginals && editableTab(forSidebarEntry: entry) != nil)
    }

    private func editableTab(forSidebarEntry entry: SelectedFolderCatalog.Entry) -> ScratchTabs.Tab? {
        tabs.tabs.first { tab in
            guard selectedOriginalAccess[tab.id] != nil, let baseline = tab.originalSaveBaseline else { return false }
            return entry.identifiesSameFile(as: baseline)
        }
    }

    private func canOpenFolderEntry(_ entry: SelectedFolderCatalog.Entry, fromSidebar: Bool) -> Bool {
        folderInputIsCommitted && (fromSidebar ? canOfferSidebarFolderEntry(entry) : tabs.canCreateTab)
    }

    var canRequestFolderCatalog: Bool { !isBusy && folderInputIsCommitted && window?.attachedSheet == nil }

    func requestFolderCatalog(in presentation: FolderCatalogPresentation = .sheet) {
        guard canRequestFolderCatalog else { return }
        switch presentation {
        case .sheet, .sidebar: enqueueFolderCatalog(presentation)
        case .sidebarRecent, .sidebarChild, .sidebarRootRefresh, .sidebarChildRefresh, .sidebarCreate, .sidebarRename, .sidebarTrash:
            break // Must originate in the current report.
        }
    }

    func canOfferSidebarRename(reportID: UUID, presentationID: UUID, entry: SelectedFolderCatalog.Entry) -> Bool {
        (canReturnToSidebarParent || canReuseSidebarRootAccess) && window != nil &&
            sidebarFolderCatalog?.id == reportID && !sidebar.needsRefresh.contains(reportID) &&
            isCurrentDocumentsPresentation(presentationID) && entry.supportsRename && !isBusy && !tabs.isComposing
    }

    @discardableResult
    func requestSidebarRename(reportID: UUID, presentationID: UUID, entryID: Data, name: String) -> Bool {
        guard canRequestFolderCatalog, let folder = sidebarFolderCatalog, folder.id == reportID,
              let entry = folder.catalog.entries.first(where: { $0.id == entryID }),
              canOfferSidebarRename(reportID: reportID, presentationID: presentationID, entry: entry),
              entry.acceptsRename(to: name), !entry.id.elementsEqual(name.utf8) else { return false }
        guard !mutationTouchesOpenFile(entry, destination: name) else {
            showSidebarRenameOpenFileNotice(savedMenuLanguage)
            return false
        }
        enqueueFolderCatalog(.sidebarRename(folder: folder, parent: sidebar.trail.dropLast().last,
                                            entry: entry, name: name, presentationID: presentationID))
        return true
    }

    func canOfferSidebarTrash(reportID: UUID, presentationID: UUID, entry: SelectedFolderCatalog.Entry) -> Bool {
        canOfferSidebarRename(reportID: reportID, presentationID: presentationID, entry: entry)
    }

    @discardableResult
    func requestSidebarTrash(reportID: UUID, presentationID: UUID, entryID: Data) -> Bool {
        guard canRequestFolderCatalog, let folder = sidebarFolderCatalog, folder.id == reportID,
              let entry = folder.catalog.entries.first(where: { $0.id == entryID }),
              canOfferSidebarTrash(reportID: reportID, presentationID: presentationID, entry: entry) else { return false }
        guard !mutationTouchesOpenFile(entry) else {
            showSidebarTrashOpenFileNotice(savedMenuLanguage)
            return false
        }
        enqueueFolderCatalog(.sidebarTrash(folder: folder, parent: sidebar.trail.dropLast().last,
                                           entry: entry, presentationID: presentationID))
        return true
    }

    private func mutationTouchesOpenFile(_ entry: SelectedFolderCatalog.Entry, destination: String? = nil) -> Bool {
        if tabs.tabs.contains(where: { tab in
            [tab.selectedFile, tab.originalSaveBaseline ?? tab.copyOrigin?.baseline].contains { snapshot in
                snapshot.map { entry.identifiesSameFile(as: $0) } == true
            }
        }) { return true }
        // An original may have been replaced externally without changing its path.
        // Conservatively refuse matching leaf names even across folders; don't resolve more URLs.
        return selectedOriginalAccess.values.contains { access in
            let leaf = access.url.lastPathComponent
            return leaf.compare(entry.name, options: .caseInsensitive) == .orderedSame ||
                destination.map { leaf.compare($0, options: .caseInsensitive) == .orderedSame } == true
        }
    }

    private func showSidebarRenameOpenFileNotice(_ language: WorkspaceMenuLanguage) {
        fileNotice = language.title("開いている原稿に関わる名前です。原稿を保存するかコピーを残し、タブを閉じてからお試しください。",
                                    "This name is associated with an open manuscript. Save it or keep a copy, then close its tab before renaming.",
                                    "ひらいているげんこうにかかわるなまえです。ほぞんするかこぴーをのこし、たぶをとじてからおためしください。")
    }

    @discardableResult
    func requestSidebarMarkdownCreation(reportID: UUID, presentationID: UUID, name: String) -> Bool {
        guard canRequestFolderCatalog, isCurrentDocumentsPresentation(presentationID),
              let folder = sidebarFolderCatalog, folder.id == reportID,
              SelectedFolderCatalog.isValidNewMarkdownName(name) else { return false }
        enqueueFolderCatalog(.sidebarCreate(folder: folder, parent: sidebar.trail.dropLast().last,
                                           name: name, presentationID: presentationID))
        return true
    }

    /// Only the visible directory of a foreground workspace is eligible for a quiet refresh.
    func refreshVisibleSidebarIfChanged(reportID: UUID, presentationID: UUID) async {
        func isCurrent() -> Bool {
            isCurrentDocumentsPresentation(presentationID) && sidebarFolderCatalog?.id == reportID &&
                window?.isKeyWindow == true && canRequestFolderCatalog &&
                (window?.firstResponder as? NSTextView)?.isFieldEditor != true
        }
        guard isCurrent(), let report = sidebarFolderCatalog, let access = retainedSidebarFolderAccess() else { return }
        defer { withExtendedLifetime(access) {} }
        guard let changed = try? await report.catalog.refreshIfDirectoryChanged(from: access.url),
              !Task.isCancelled, isCurrent() else { return }
        _ = installRefreshedSidebar(changed, replacing: report)
    }

    @discardableResult
    func requestSidebarRefresh(reportID: UUID) -> Bool {
        guard canRequestFolderCatalog, let report = sidebarFolderCatalog, report.id == reportID else { return false }
        if let parent = sidebar.trail.dropLast().last {
            enqueueFolderCatalog(.sidebarChildRefresh(parent: parent, child: report))
        } else {
            enqueueFolderCatalog(.sidebarRootRefresh(report))
        }
        return true
    }

    @discardableResult
    func requestSidebarSubfolder(reportID: UUID, childID: Data) -> Bool {
        guard canRequestFolderCatalog, !sidebarFolderDepthLimitReached,
              let parent = sidebarFolderCatalog, parent.id == reportID,
              let child = parent.catalog.subfolders.first(where: { $0.id == childID }) else { return false }
        enqueueFolderCatalog(.sidebarChild(parent: parent, child: child))
        return true
    }

    func enqueueFolderCatalog(_ presentation: FolderCatalogPresentation, reason: WorkspaceOpenReason = .manual) {
        fileNotice = nil
        exitNotice = nil
        pendingFolderCatalog = FolderCatalogRequest(presentation: presentation, reason: reason, language: savedMenuLanguage)
    }

    func folderCatalogLanguage(for id: UUID) -> WorkspaceMenuLanguage? {
        guard let request = pendingFolderCatalog, request.id == id else { return nil }
        return request.language
    }

    func folderCatalogPresentation(for id: UUID) -> FolderCatalogPresentation? {
        guard let request = pendingFolderCatalog, request.id == id else { return nil }
        if case let .document(tabID) = request.reason, tabs.selectedID != tabID { return nil }
        switch request.presentation {
        case let .sidebarChild(parent, _):
            guard sidebarFolderCatalog?.id == parent.id else { return nil }
        case let .sidebarRootRefresh(root):
            guard !canReturnToSidebarParent, sidebarFolderCatalog?.id == root.id else { return nil }
        case let .sidebarCreate(folder, parent, _, _), let .sidebarRename(folder, parent, _, _, _),
             let .sidebarTrash(folder, parent, _, _):
            guard sidebarFolderCatalog?.id == folder.id,
                  sidebar.trail.dropLast().last?.id == parent?.id else { return nil }
        case let .sidebarChildRefresh(parent, child):
            guard sidebarFolderCatalog?.id == child.id,
                  sidebar.trail.dropLast().last?.id == parent.id else { return nil }
        case .sheet, .sidebar, .sidebarRecent: break
        }
        return request.presentation
    }

    func cancelFolderCatalog(_ id: UUID) {
        guard folderCatalogRequest == id, !isCreatingSidebarMarkdown,
              !((hasSidebarRenameRequest || hasSidebarTrashRequest) && activeFolderReadID == id) else { return }
        pendingFolderCatalog = nil
    }

    func canReceiveSidebarTrashSelection(_ id: UUID) -> Bool {
        guard folderInputIsCommitted,
              case let .sidebarTrash(_, _, _, presentationID)? = folderCatalogPresentation(for: id) else { return false }
        return isCurrentDocumentsPresentation(presentationID)
    }

    private func showSidebarTrashOpenFileNotice(_ language: WorkspaceMenuLanguage) {
        fileNotice = language.title(
            "開いている原稿はゴミ箱に移せません。原稿を保存するかコピーを残し、タブを閉じてからお試しください。",
            "An open manuscript cannot be moved to the Trash. Save it or keep a copy, then close its tab and try again.",
            "ひらいているげんこうはごみばこにうつせません。ほぞんするかこぴーをのこし、たぶをとじてからおためしください。"
        )
    }

    func trashSidebarEntry(
        _ id: UUID, confirm: @MainActor () async -> Bool,
        chooseParent: @MainActor () async throws -> SelectedOpenAccess? = { nil },
        using trash: @MainActor (SelectedFolderCatalog, SelectedFolderCatalog?, Data, URL) async throws
            -> SelectedFolderCatalog.TrashOutcome = { folder, parent, entryID, url in
                if let parent {
                    try await parent.trashEntry(entryID, inListedChild: folder, from: url)
                } else {
                    try await folder.trashEntry(entryID, from: url)
                }
            }
    ) async {
        guard activeFolderReadID == nil, let language = folderCatalogLanguage(for: id),
              case let .sidebarTrash(folder, parent, entry, _)? = pendingFolderCatalog?.presentation else { return }
        activeFolderReadID = id
        defer {
            activeFolderReadID = nil
            cancelFolderCatalog(id)
        }
        guard let owner = window else { return }
        let retainedAccess = sidebar.trail.count <= 2 ? sidebar.rootAccess : nil
        func stillOwnsResult() -> Bool {
            window === owner && (retainedAccess == nil || sidebar.rootAccess === retainedAccess) &&
                folderCatalogPresentation(for: id) != nil
        }
        func canProceed() -> Bool {
            guard !Task.isCancelled, stillOwnsResult(), canReceiveSidebarTrashSelection(id),
                  owner.attachedSheet == nil else { return false }
            guard !mutationTouchesOpenFile(entry) else {
                showSidebarTrashOpenFileNotice(language)
                return false
            }
            return true
        }
        guard canProceed(), await confirm(), canProceed() else { return }
        let access: SelectedOpenAccess
        if let retainedAccess {
            access = retainedAccess
        } else {
            guard parent != nil, let picked = try? await chooseParent() else { return }
            access = picked
        }
        defer { withExtendedLifetime(access) {} }
        guard canProceed() else { return }
        let outcome: SelectedFolderCatalog.TrashOutcome
        do {
            outcome = try await trash(folder.catalog, parent?.catalog, entry.id, access.url)
        } catch is CancellationError {
            return // The core only throws cancellation before committing the move.
        } catch {
            guard stillOwnsResult() else { return }
            switch error {
            case SelectedFolderCatalog.ScanError.selectionChanged, SelectedFolderCatalog.ScanError.entryNotListed:
                sidebar.needsRefresh.insert(folder.id)
                fileNotice = language.title("一覧の内容が変わりました。更新してからお試しください。",
                                            "The list changed. Refresh it before trying again.",
                                            "いちらんのないようがかわりました。こうしんしてからおためしください。")
            default:
                fileNotice = language.title("ゴミ箱に移せませんでした。フォルダへの書き込み権限を確認してください。",
                                            "Could not move the file to the Trash. Check permission to write to the folder.",
                                            "ごみばこにうつせませんでした。ふぉるだにかきこむけんげんをかくにんしてください。")
            }
            return
        }
        guard stillOwnsResult() else { return }
        sidebar.needsRefresh.insert(folder.id)
        guard outcome == .trashed else {
            fileNotice = language.title(
                "ゴミ箱への移動結果を確認できませんでした。再試行せず、一覧を更新してゴミ箱を確認してください。",
                "Could not verify the move to the Trash. Refresh the list and check the Trash before trying again.",
                "ごみばこにうつしたけっかをたしかめられませんでした。やりなおすまえに、いちらんをこうしんしてごみばこをかくにんしてください。"
            )
            return
        }
        let refreshed: SelectedFolderCatalog? = if let parent {
            try? await parent.catalog.refreshSubfolder(folder.catalog, from: access.url)
        } else {
            try? await folder.catalog.refresh(from: access.url)
        }
        guard stillOwnsResult() else { return }
        var didRefresh = false
        if let refreshed, !Task.isCancelled, folderInputIsCommitted {
            let report = FolderCatalogReport(id: id, catalog: refreshed, language: folder.language)
            if let parent {
                didRefresh = replaceSidebarChildReport(report, replacing: folder, in: parent)
            } else {
                sidebar.trail = [report]
                didRefresh = true
            }
        }
        fileNotice = didRefresh
            ? language.title("「\(entry.name)」をゴミ箱に移しました。", "Moved “\(entry.name)” to the Trash.",
                             "「\(entry.name)」をごみばこにうつしました。")
            : language.title("ゴミ箱に移しましたが、一覧を更新できませんでした。",
                             "Moved the file to the Trash, but could not refresh the list.",
                             "ごみばこにうつしましたが、いちらんをこうしんできませんでした。")
    }

    func canReceiveSidebarRenameSelection(_ id: UUID) -> Bool {
        guard folderInputIsCommitted,
              case let .sidebarRename(_, _, _, _, presentationID)? = folderCatalogPresentation(for: id) else { return false }
        return isCurrentDocumentsPresentation(presentationID)
    }

    func renameSidebarEntry(
        _ id: UUID, chooseParent: @MainActor () async throws -> SelectedOpenAccess? = { nil },
        using rename: @MainActor (SelectedFolderCatalog, SelectedFolderCatalog?, Data, String, URL) async throws
            -> SelectedFolderCatalog.RenameOutcome = { folder, parent, entryID, name, url in
                if let parent {
                    try await parent.renameEntry(entryID, to: name, inListedChild: folder, from: url)
                } else {
                    try await folder.renameEntry(entryID, to: name, in: url)
                }
            }
    ) async {
        guard activeFolderReadID == nil, let language = folderCatalogLanguage(for: id),
              case let .sidebarRename(folder, parent, entry, name, _)? = folderCatalogPresentation(for: id) else { return }
        activeFolderReadID = id
        defer {
            activeFolderReadID = nil
            cancelFolderCatalog(id)
        }
        guard !Task.isCancelled, canReceiveSidebarRenameSelection(id),
              let owner = window, owner.attachedSheet == nil else { return }
        // Only reuse the retained selection when it names the exact parent (or the
        // root itself). A deeper parent must be explicitly selected for this request.
        let retainedAccess = sidebar.trail.count <= 2 ? sidebar.rootAccess : nil
        let access: SelectedOpenAccess
        if let retainedAccess {
            access = retainedAccess
        } else {
            guard parent != nil, let picked = try? await chooseParent() else { return }
            access = picked
        }
        defer { withExtendedLifetime(access) {} }
        func stillOwnsResult() -> Bool {
            window === owner && (retainedAccess == nil || sidebar.rootAccess === retainedAccess) &&
                folderCatalogPresentation(for: id) != nil
        }
        guard !Task.isCancelled, stillOwnsResult(), canReceiveSidebarRenameSelection(id), owner.attachedSheet == nil else { return }
        // Recheck after selection, on the turn that hands the verified row to the worker.
        guard !mutationTouchesOpenFile(entry, destination: name) else {
            showSidebarRenameOpenFileNotice(language)
            return
        }
        let outcome: SelectedFolderCatalog.RenameOutcome
        do {
            outcome = try await rename(folder.catalog, parent?.catalog, entry.id, name, access.url)
        } catch is CancellationError {
            return // The writer only throws cancellation before the syscall.
        } catch {
            guard stillOwnsResult() else { return }
            let reason: String
            switch error {
            case SelectedFolderCatalog.RenamePreflightError.alreadyExists:
                reason = language.title("変更先は既存の名前と区別できません。大文字・小文字だけでなく、別の名前を指定してください。",
                                        "The destination matches an existing name. Choose a distinct name, not just a different capitalization.",
                                        "かえたいなまえは、すでにあるなまえとくべつできません。おおもじ・こもじだけではなく、べつのなまえをいれてください。")
            case SelectedFolderCatalog.ScanError.selectionChanged, SelectedFolderCatalog.ScanError.entryNotListed:
                sidebar.needsRefresh.insert(folder.id)
                reason = language.title("一覧の内容が変わりました。更新してからお試しください。",
                                        "The list changed. Refresh it before trying again.",
                                        "いちらんのないようがかわりました。こうしんしてからおためしください。")
            default:
                reason = language.title("名前とフォルダへの書き込み権限を確認してください。",
                                        "Check the name and permission to write to the folder.",
                                        "なまえとふぉるだにかきこむけんげんをかくにんしてください。")
            }
            fileNotice = language.title("名前を変更できませんでした。", "Could not rename the file. ",
                                        "なまえをかえられませんでした。") + reason
            return
        }
        guard stillOwnsResult() else { return }
        // A verified change or an uncertain outcome retires this report for mutations.
        sidebar.needsRefresh.insert(folder.id)
        guard outcome == .renamed else {
            fileNotice = language.title("名前の変更結果を確認できませんでした。再試行せず、一覧を更新して確認してください。",
                                        "Could not verify the rename. Refresh the list to check the result before trying again.",
                                        "なまえをかえたけっかをたしかめられませんでした。やりなおすまえに、いちらんをこうしんしてかくにんしてください。")
            return
        }
        let refreshed: SelectedFolderCatalog? = if let parent {
            try? await parent.catalog.refreshSubfolder(folder.catalog, from: access.url)
        } else {
            try? await folder.catalog.refresh(from: access.url)
        }
        guard stillOwnsResult() else { return }
        var didRefresh = false
        if let refreshed, !Task.isCancelled, folderInputIsCommitted {
            let report = FolderCatalogReport(id: id, catalog: refreshed, language: folder.language)
            if let parent {
                didRefresh = replaceSidebarChildReport(report, replacing: folder, in: parent)
            } else {
                sidebar.trail = [report]
                didRefresh = true
            }
        }
        if didRefresh {
            fileNotice = language.title("名前を「\(name)」に変更しました。", "Renamed to “\(name)”.", "なまえを「\(name)」にかえました。")
        } else {
            fileNotice = language.title("名前を変更しましたが、一覧を更新できませんでした。",
                                        "Renamed the file, but could not refresh the list.",
                                        "なまえをかえましたが、いちらんをこうしんできませんでした。")
        }
    }

    func canReceiveSidebarMarkdownSelection(_ id: UUID) -> Bool {
        guard !isCreatingSidebarMarkdown, folderInputIsCommitted,
              case let .sidebarCreate(_, _, _, presentationID)? = folderCatalogPresentation(for: id) else { return false }
        return isCurrentDocumentsPresentation(presentationID)
    }

    /// Own the operation through publication and the optional metadata refresh. The
    /// view lends a freshly selected URL only for the duration of the callback.
    func createSidebarMarkdown(
        _ id: UUID, selecting: @MainActor (_ useSelection: @MainActor (URL) async -> Void) async -> Void
    ) async {
        guard activeFolderReadID == nil, let language = folderCatalogLanguage(for: id),
              case let .sidebarCreate(folder, parent, name, _)? = folderCatalogPresentation(for: id) else { return }
        activeFolderReadID = id
        defer {
            isCreatingSidebarMarkdown = false
            activeFolderReadID = nil
            cancelFolderCatalog(id)
        }
        guard !Task.isCancelled, canReceiveSidebarMarkdownSelection(id) else { return }
        await selecting { url in
            guard !Task.isCancelled, canReceiveSidebarMarkdownSelection(id) else { return }
            let directory: URL
            if parent != nil {
                guard let child = folder.catalog.folderName,
                      let listed = SelectedFolderCatalog.listedChildURL(child, in: url) else { return }
                directory = listed
            } else {
                directory = url
            }
            guard validateNewFileDestination(directory.appending(path: name), language: language) else { return }
            isCreatingSidebarMarkdown = true
            do {
                if let parent {
                    try await parent.catalog.createEmptyMarkdown(named: name, inListedChild: folder.catalog, from: url)
                } else {
                    try await folder.catalog.createEmptyMarkdown(named: name, in: url)
                }
            } catch is CancellationError {
                return
            } catch {
                guard folderCatalogRequest == id else { return }
                let reason: String = switch error {
                case SelectedFolderCatalog.CreateError.alreadyExists:
                    language.title("同じ名前の項目が既にあります。", "An item with that name already exists.",
                                   "おなじなまえのこうもくがすでにあります。")
                case SelectedFolderCatalog.CreateError.invalidName:
                    language.title("有効な .md ファイル名を指定してください。", "Enter a valid .md filename.",
                                   "つかえる .md ふぁいるめいをいれてください。")
                case SelectedFolderCatalog.ScanError.selectionChanged:
                    language.title("同じフォルダの現在の版を確認できませんでした。一覧を更新してからお試しください。",
                                   "Could not verify the current version of the same folder. Refresh the list and try again.",
                                   "おなじふぉるだのいまのばんをかくにんできませんでした。いちらんをこうしんしてからおためしください。")
                default:
                    language.title("選び直したローカルフォルダへの書き込み権限を確認してください。",
                                   "Check that you have permission to write to the local folder you selected again.",
                                   "えらびなおした、このMacのふぉるだにかきこむけんげんをかくにんしてください。")
                }
                let prefix = language.title("原稿を作成できませんでした。", "Could not create the manuscript. ",
                                            "げんこうをつくれませんでした。")
                fileNotice = prefix + reason
                return
            }
            // Exclusive creation already succeeded. Refresh failure or cancellation
            // must not be reported as a failed creation or trigger a retry.
            let refreshed: SelectedFolderCatalog? = if let parent {
                try? await parent.catalog.refreshSubfolder(folder.catalog, from: url)
            } else {
                try? await folder.catalog.refresh(from: url)
            }
            guard folderCatalogPresentation(for: id) != nil else { return }
            var didRefresh = false
            if let refreshed, !Task.isCancelled, folderInputIsCommitted {
                let report = FolderCatalogReport(id: id, catalog: refreshed, language: folder.language)
                if let parent {
                    didRefresh = replaceSidebarChildReport(report, replacing: folder, in: parent)
                } else {
                    sidebar.trail = [report]
                    didRefresh = true
                }
            }
            fileNotice = didRefresh
                ? language.title("「\(name)」を作成しました。", "Created “\(name)”.", "「\(name)」をつくりました。")
                : language.title("「\(name)」を作成しましたが、一覧を更新できませんでした。",
                                 "Created “\(name)”, but could not refresh the list.",
                                 "「\(name)」をつくりましたが、いちらんをこうしんできませんでした。")
        }
    }

    func dismissFolderCatalogReport(_ id: UUID) {
        guard folderCatalogReport?.id == id else { return }
        folderCatalogReport = nil
    }

    func returnToSidebarParent(from id: UUID) {
        guard canRequestFolderCatalog, canReturnToSidebarParent, sidebarFolderCatalog?.id == id else { return }
        sidebar.trail.removeLast()
        if sidebar.folderURLs.count > sidebar.trail.count { sidebar.folderURLs.removeLast() }
        fileNotice = nil
    }

    func dismissSidebarFolderCatalog(_ id: UUID) {
        guard canRequestFolderCatalog, sidebarFolderCatalog?.id == id else { return }
        recentWorkspaceStore?.setRestoresOnLaunch(false)
        sidebar.rootAccess = nil
        sidebar.trail = []
        sidebar.folderURLs = []
    }

    func clearFolderCatalog() {
        invalidateQuickOpen()
        if let id = workspaceBookRequest?.id { dismissWorkspaceBook(id) }
        pendingFolderCatalog = nil
        folderCatalogReport = nil
        sidebar.rootAccess = nil
        sidebar.trail = []
        sidebar.folderURLs = []
        folderEntryOpening = nil
    }

    /// Stage exactly one row. A second action on the parent window starts a fresh folder selection.
    @discardableResult
    func prepareFolderEntry(reportID: UUID, entryID: Data) -> Bool {
        guard stageFolderEntry(in: folderCatalogReport, reportID: reportID, entryID: entryID, sidebarPresentationID: nil) else {
            return false
        }
        folderCatalogReport = nil
        return true
    }

    @discardableResult
    func prepareSidebarFolderEntry(reportID: UUID, presentationID: UUID, entryID: Data) -> Bool {
        guard canRequestFolderCatalog, isCurrentDocumentsPresentation(presentationID),
              stageFolderEntry(in: sidebarFolderCatalog, reportID: reportID, entryID: entryID,
                               sidebarPresentationID: presentationID) else {
            return false
        }
        fileNotice = nil
        exitNotice = nil
        if canReuseSidebarFolderAccess {
            folderEntryOpening?.hasStarted = true
        }
        return true
    }

    private func stageFolderEntry(in report: FolderCatalogReport?, reportID: UUID, entryID: Data,
                                  sidebarPresentationID: UUID?) -> Bool {
        guard let report, report.id == reportID, folderEntryOpening == nil, activeFolderReadID == nil,
              let entry = report.catalog.entries.first(where: { $0.id == entryID }),
              canOpenFolderEntry(entry, fromSidebar: sidebarPresentationID != nil) else { return false }
        // A modal list and its reselection are one flow. Sidebar rows can outlive a settings change.
        let language = sidebarPresentationID == nil ? report.language : savedMenuLanguage
        folderEntryOpening = FolderEntryOpening(catalog: report.catalog, entry: entry,
                                               sidebarPresentationID: sidebarPresentationID,
                                               sidebarReportID: sidebarPresentationID == nil ? nil : report.id,
                                               language: language,
                                               forEditing: sidebarPresentationID != nil && supportsEditableOriginals)
        return true
    }

    func canStartPreparedFolderEntry(_ id: UUID) -> Bool {
        guard let opening = folderEntryOpening, opening.id == id, !opening.hasStarted,
              activeFolderReadID == nil else { return false }
        return canOpenFolderEntry(opening.entry, fromSidebar: opening.isFromSidebar)
    }

    func startOpeningFolderEntry(_ id: UUID) {
        guard canStartPreparedFolderEntry(id) else { return }
        folderEntryOpening?.hasStarted = true
    }

    func cancelFolderEntry(_ id: UUID) {
        guard folderEntryOpening?.id == id else { return }
        folderEntryOpening = nil
    }

    func canReadFolderEntry(_ id: UUID) -> Bool {
        guard let opening = folderEntryOpening, opening.id == id, opening.hasStarted,
              canOpenFolderEntry(opening.entry, fromSidebar: opening.isFromSidebar) else { return false }
        if let presentationID = opening.sidebarPresentationID {
            guard isCurrentDocumentsPresentation(presentationID) else { return false }
        }
        if let reportID = opening.sidebarReportID {
            return sidebarFolderCatalog?.id == reportID
        }
        return true
    }

    /// `read` receives only the reserved entry. An explicit folder selection can
    /// outlive the picker only if the sidebar opens its verified file for editing.
    func readPreparedFolderEntry(
        _ id: UUID, using read: @MainActor (FolderEntryOpening) async throws -> FolderEntryRead?
    ) async {
        guard let opening = folderEntryOpening, opening.id == id, opening.hasStarted,
              activeFolderReadID == nil else { return }
        let owner = window
        activeFolderReadID = id
        defer {
            activeFolderReadID = nil
            cancelFolderEntry(id)
        }
        guard !Task.isCancelled, canReadFolderEntry(id) else { return }
        do {
            let result: FolderEntryRead?
            if opening.isFromSidebar, let access = retainedSidebarFolderAccess() {
                guard let owner, owner.attachedSheet == nil else { return }
                defer { withExtendedLifetime(access) {} }
                result = try await FolderEntryRead.read(opening, access: access)
            } else {
                result = try await read(opening)
            }
            guard let result, !Task.isCancelled, window === owner, canReadFolderEntry(id) else { return }
            if case .image(let preview) = result {
                imagePreviewReport = ImagePreviewReport(id: id, language: opening.language, name: opening.entry.name, image: preview.image)
                return
            }
            guard case .manuscript(let file, let folderAccess) = result else { return }
            let originalDestination: Result<(url: URL, folderAccess: SelectedOpenAccess), FolderOriginalRefusal>?
            if opening.forEditing, supportsEditableOriginals {
                if owner == nil {
                    originalDestination = .failure(.noOwner)
                } else if let folderAccess {
                    originalDestination = opening.catalog.resolveOriginalURL(for: opening.entry.id, in: folderAccess.url, reading: file)
                        .map { (url: $0, folderAccess: folderAccess) }
                        .mapError(FolderOriginalRefusal.catalog)
                } else {
                    originalDestination = .failure(.missingSelectedFolderAccess)
                }
            } else {
                originalDestination = nil
            }
            if case .success(let destination)? = originalDestination {
                let url = destination.url
                // The row is a hint until the parent and selected file have been checked.
                switch openTab(matching: file, at: url) {
                case .otherName:
                    fileNotice = Self.otherOpenNameNotice(opening.language)
                    return
                case .exact(let existing):
                    guard activateTab(existing.id) else { return }
                    if let change = reopenedDiskChange(for: existing, disk: file, language: opening.language) {
                        currentFileNotice = .reopenedDiskChange(change)
                    }
                    return
                case .none: break
                }
                if selectedOriginalAccess.values.contains(where: { SourceEquality.matches($0.url.path, url.path) }) {
                    fileNotice = opening.language.title("同じ場所の原稿が開いています。原本の版を比較してください。",
                        "A manuscript at the same path is already open. Compare versions from its tab.",
                        "おなじばしょのげんこうがひらいています。もとのはんをくらべてください。")
                    return
                }
            }
            guard tabs.canCreateTab else {
                fileNotice = opening.language.title("既存のタブを確認できませんでした。別のタブを閉じてから開き直してください。",
                    "The existing tab could not be verified. Close another tab before opening this file.",
                    "ひらいているたぶをかくにんできませんでした。べつのたぶをとじてからひらきなおしてください。")
                return
            }
            guard admitSourceToEditor(file.source, language: opening.language) else { return }
            switch originalDestination {
            case .success(let destination)?:
                openEditableOriginal(file, access: SelectedOpenAccess(validatedDescendant: destination.url,
                                                                               retaining: destination.folderAccess),
                                     language: opening.language)
            case .failure(let refusal)?:
                // The observed bytes and original baseline are not permissions. Keep the
                // editor writable, but do not invent a URL or retain an unverified grant.
                guard let id = openEditableOriginal(file, access: nil, language: opening.language) else { return }
                originalLocationCodes[id] = refusal.code
                if let folder = folderAccess?.url {
                    openedPaths[id] = SelectedFolderCatalog.listedChildURL(opening.entry.name, in: folder)?.path(percentEncoded: false)
                }
            case nil:
                if let id = appendReadOnlyTab(file), let folder = folderAccess?.url {
                    openedPaths[id] = SelectedFolderCatalog.listedChildURL(opening.entry.name, in: folder)?.path(percentEncoded: false)
                }
            }
        } catch is CancellationError {
            // A cancelled picker/read never creates a tab or a failure notice.
        } catch {
            guard !Task.isCancelled, canReadFolderEntry(id) else { return }
            let language = opening.language
            let reason: String
            if error is SelectedFolderCatalog.ScanError {
                reason = language.title(
                    "同じフォルダとファイルを確認できませんでした。フォルダのファイル一覧を取り直してください。",
                    "Could not verify the same folder and file. List the folder’s files again.",
                    "おなじふぉるだとふぁいるをかくにんできませんでした。ふぉるだのふぁいるいちらんをとりなおしてください。"
                )
            } else {
                reason = Self.readFailure(error, language: language, fromFolderList: true)
            }
            let prefix = language.title("一覧から原稿を開けませんでした。", "Could not open the manuscript from the list. ",
                                        "いちらんからげんこうをひらけませんでした。")
            fileNotice = prefix + reason
        }
    }

    /// Only a successfully listed sidebar root keeps its explicit selection.
    func readFolderCatalog(
        _ id: UUID, chooseSidebarRoot: (@MainActor () async throws -> SelectedOpenAccess?)? = nil,
        reselectRecentRoot: (@MainActor (RecentWorkspaceStore.OpenError) async throws -> SelectedOpenAccess?)? = nil,
        using read: @MainActor () async throws -> SelectedFolderCatalog?
    ) async {
        guard let request = pendingFolderCatalog, request.id == id, activeFolderReadID == nil else { return }
        switch request.presentation {
        case .sidebarCreate, .sidebarRename, .sidebarTrash: return
        default: break
        }
        activeFolderReadID = id
        defer {
            if activeFolderReadID == id { activeFolderReadID = nil }
            cancelFolderCatalog(id)
        }
        guard !Task.isCancelled, folderInputIsCommitted, folderCatalogPresentation(for: id) != nil else { return }
        do {
            func acceptsPickedRoot(_ access: SelectedOpenAccess) -> Bool {
                guard case let .document(tabID) = request.reason else { return true }
                guard let file = workspaceDocumentURL(for: id),
                      SelectedTextCopyWriter.matchesSaveParent(access.url, of: file) else {
                    fileNotice = request.language.title("原稿を含むフォルダと異なるため、原稿だけを開きました。",
                        "Only the file was opened because a different folder was selected.",
                        "えらんだふぉるだがちがうため、げんこうだけをひらきました。")
                    return false
                }
                // Folder listing limits do not invalidate the confirmed parent for this tab.
                selectedOriginalAccess[tabID]?.retainWorkspace(access)
                return true
            }
            var snapshot: SelectedFolderCatalog?
            var newRootAccess: SelectedOpenAccess?
            var pickedRoot = false
            var appendedFolderURL: URL?
            var refreshedChildURL: URL?
            switch request.presentation {
            case .sidebar where chooseSidebarRoot != nil:
                guard let chooseSidebarRoot, let owner = window,
                      let access = try await chooseSidebarRoot(), window === owner,
                      !Task.isCancelled, folderInputIsCommitted,
                      folderCatalogPresentation(for: id) != nil else { return }
                guard acceptsPickedRoot(access) else { return }
                newRootAccess = access
                pickedRoot = true
                snapshot = try await SelectedFolderCatalog.read(from: access.url, includingSubfolders: true)
            case let .sidebarRecent(record):
                guard let store = recentWorkspaceStore, let owner = window, owner.attachedSheet == nil else { return }
                do {
                    (newRootAccess, snapshot) = try await store.read(record)
                } catch let reason as RecentWorkspaceStore.OpenError {
                    if case .launch = request.reason {
                        guard window === owner, !Task.isCancelled, folderCatalogPresentation(for: id) != nil else { return }
                        fileNotice = request.language.title("前回のワークスペースを開けませんでした。フォルダを選び直してください。",
                            "Select the workspace folder again to reopen it.", "ぜんかいのふぉるだをえらびなおしてください。")
                        return
                    }
                    guard let reselectRecentRoot, window === owner, !Task.isCancelled, folderInputIsCommitted,
                          folderCatalogPresentation(for: id) != nil,
                          let access = try await reselectRecentRoot(reason), window === owner, !Task.isCancelled,
                          folderInputIsCommitted, folderCatalogPresentation(for: id) != nil else { return }
                    guard acceptsPickedRoot(access) else { return }
                    newRootAccess = access
                    pickedRoot = true
                    snapshot = try await SelectedFolderCatalog.read(from: access.url, includingSubfolders: true)
                }
            case let .sidebarRootRefresh(root) where sidebar.rootAccess != nil:
                guard let access = sidebar.rootAccess, let window, window.attachedSheet == nil else { return }
                defer { withExtendedLifetime(access) {} }
                snapshot = try await root.catalog.refresh(from: access.url)
            case let .sidebarChild(parent, child):
                if canReuseSidebarFolderAccess, sidebarFolderCatalog?.id == parent.id,
                   let root = sidebar.rootAccess, let parentURL = retainedSidebarFolderURL {
                    do {
                        snapshot = try await parent.catalog.readSubfolder(child.id, from: parentURL)
                        appendedFolderURL = parentURL.appendingPathComponent(child.name, isDirectory: true)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // The root grant was retained, but the listed parent changed.
                        // Keep the old recovery path available instead of dead-ending.
                        snapshot = try await read()
                    }
                    guard sidebar.rootAccess === root else { return }
                } else {
                    snapshot = try await read()
                }
            case let .sidebarChildRefresh(parent, child):
                if canReuseSidebarFolderAccess, sidebarFolderCatalog?.id == child.id,
                   sidebar.trail.dropLast().last?.id == parent.id,
                   sidebar.folderURLs.count >= 2, let root = sidebar.rootAccess {
                    let parentURL = sidebar.folderURLs[sidebar.folderURLs.count - 2]
                    do {
                        let refreshed = try await parent.catalog.refreshSubfolder(child.catalog, from: parentURL)
                        snapshot = refreshed
                        if let name = refreshed.folderName {
                            refreshedChildURL = parentURL.appendingPathComponent(name, isDirectory: true)
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        snapshot = try await read()
                    }
                    guard sidebar.rootAccess === root else { return }
                } else {
                    snapshot = try await read()
                }
            default:
                snapshot = try await read()
            }
            guard let snapshot, !Task.isCancelled, folderInputIsCommitted,
                  folderCatalogPresentation(for: id) != nil else { return }
            var pickedRecord: RecentWorkspaceStore.Record?
            if pickedRoot, let store = recentWorkspaceStore, let access = newRootAccess {
                pickedRecord = try? await RecentWorkspaceStore.makeRecord(for: access.url, catalog: snapshot, scope: store.scope)
                guard !Task.isCancelled, folderInputIsCommitted, folderCatalogPresentation(for: id) != nil else { return }
            }
            // A reauthorization can resume the old tabs only for the same root identity.
            let fingerprint = snapshot.workspaceRootFingerprint
            var historyTarget = newRootAccess.map {
                WorkspaceTabHistoryTarget(components: $0.url.pathComponents, fingerprint: fingerprint)
            }
            if supportsEditableOriginals, let store = recentWorkspaceStore, let access = newRootAccess,
               let saved = store.loadTabs(rootFingerprint: fingerprint), !saved.tabs.isEmpty {
                if case .sidebarRecent = request.presentation, let owner = window {
                    let retry = try await resumeWorkspaceTabs(saved, root: access, catalog: snapshot,
                                                              requestID: id, owner: owner, language: request.language)
                    historyTarget?.retry = retry
                    historyTarget?.skippedAll = retry.count == saved.tabs.count
                } else if let previous = workspaceTabHistoryTarget, previous.fingerprint == fingerprint {
                    historyTarget?.retry = previous.retry
                    historyTarget?.skippedAll = previous.skippedAll
                } else {
                    // A root selection alone does not authorize replacing an
                    // unattempted list of manuscripts from the last session.
                    historyTarget = nil
                }
            }
            guard !Task.isCancelled, folderInputIsCommitted, folderCatalogPresentation(for: id) != nil else { return }
            if pickedRoot, let store = recentWorkspaceStore {
                store.save(pickedRecord)
                recentWorkspace = pickedRecord
                if pickedRecord == nil {
                    fileNotice = request.language.title("フォルダを開きました。次回はフォルダを選び直してください。",
                                                        "Folder opened. Select it again next time.",
                                                        "ふぉるだをひらきました。つぎはふぉるだをえらびなおしてください。")
                }
            }
            let report = FolderCatalogReport(id: id, catalog: snapshot, language: request.language)
            switch request.presentation {
            case .sheet: folderCatalogReport = report
            case .sidebar, .sidebarRecent:
                if newRootAccess != nil { recentWorkspaceStore?.setRestoresOnLaunch(true) }
                if case .sidebarRecent = request.presentation { hiddenSidePanes.remove(.documents) }
                if case let .document(tabID) = request.reason, let root = newRootAccess, let access = selectedOriginalAccess[tabID] {
                    if !pickedRoot { access.retainWorkspace(root) }
                    hiddenSidePanes.remove(.documents)
                }
                sidebar.rootAccess = newRootAccess
                workspaceTabHistoryTarget = historyTarget
                sidebar.trail = [report]
                sidebar.folderURLs = newRootAccess.map { [$0.url] } ?? []
            case .sidebarRootRefresh: sidebar.trail = [report]
            case .sidebarChild:
                sidebar.trail.append(report)
                if let appendedFolderURL { sidebar.folderURLs.append(appendedFolderURL) }
            case .sidebarCreate, .sidebarRename, .sidebarTrash: return // Writes have their own handlers.
            case let .sidebarChildRefresh(parent, child):
                guard replaceSidebarChildReport(report, replacing: child, in: parent) else {
                    throw SelectedFolderCatalog.ScanError.selectionChanged
                }
                if let refreshedChildURL, sidebar.folderURLs.count == sidebar.trail.count {
                    sidebar.folderURLs[sidebar.folderURLs.count - 1] = refreshedChildURL
                }
            }
        } catch is CancellationError {
            // Cancellation has no result or failure notice.
        } catch {
            guard !Task.isCancelled, folderInputIsCommitted, folderCatalogPresentation(for: id) != nil else { return }
            let language = request.language
            let reason: String = switch error as? SelectedFolderCatalog.ScanError {
            case .changedWhileScanning, .selectionChanged, .entryNotListed:
                language.title("一覧の取得中にフォルダが変わりました。選び直してください。",
                               "The folder changed while listing manuscripts. Select it again.",
                               "いちらんをつくるあいだにふぉるだがかわりました。えらびなおしてください。")
            case .invalidLocation, .accessDenied, nil:
                language.title("リンクを含まないローカルフォルダを選び、アクセス権を確認してください。",
                               "Choose a local folder without links in its path and check your access permissions.",
                               "りんくをとおらずにえらべる、このMacのふぉるだをえらび、よみとるけんげんをかくにんしてください。")
            }
            let prefix = language.title("フォルダの一覧を取得できませんでした。", "Could not list manuscripts in the folder. ",
                                        "ふぉるだのいちらんをつくれませんでした。")
            fileNotice = prefix + reason
        }
    }

    func replaceSidebarChildReport(
        _ updated: FolderCatalogReport, replacing child: FolderCatalogReport, in parent: FolderCatalogReport
    ) -> Bool {
        guard sidebarFolderCatalog?.id == child.id, sidebar.trail.dropLast().last?.id == parent.id,
              let updatedParent = parent.catalog.updatingSubfolder(child.catalog, with: updated.catalog) else { return false }
        let parentReport = FolderCatalogReport(id: UUID(), catalog: updatedParent, language: parent.language)
        // Updating one child row does not refresh the parent's manuscript entries.
        if sidebar.needsRefresh.contains(parent.id) { sidebar.needsRefresh.insert(parentReport.id) }
        sidebar.trail.replaceSubrange((sidebar.trail.count - 2)..., with: [parentReport, updated])
        return true
    }

    func installRefreshedSidebar(_ catalog: SelectedFolderCatalog, replacing report: FolderCatalogReport) -> Bool {
        let updated = FolderCatalogReport(id: UUID(), catalog: catalog, language: report.language)
        if let parent = sidebarFolderTrail.dropLast().last {
            return replaceSidebarChildReport(updated, replacing: report, in: parent)
        }
        sidebar.trail = [updated]
        return true
    }
}
