import AppKit
import Foundation
import HazakuraNextCore
import HazakuraNextEditor
import Observation

/// Shared by the editor view, menu actions and AppKit's close/quit delegates.
@MainActor @Observable
final class WorkspaceSession {

    var insertedWorkspaceImage: InsertedWorkspaceImage?
    var displayedWorkspaceImage: (target: WorkspaceImageTarget, image: CGImage)?

    var imagePreviewRequest: ImagePreviewRequest?
    var queuedImageReports: [ImagePreviewReport] = []
    var imagePreviewReport: ImagePreviewReport?
    var imagePreviewReadingID: UUID?
    var imagePreviewNotice: String?
    var activeImagePreviewID: UUID?

    @ObservationIgnored var firstSaveWindowGeneration = UUID()

    var savedHistoryPanel: SavedHistoryPanel?
    var reviewedSavedHistoryRestore: SavedHistoryRestore?
    var pendingSavedHistoryRestore: SavedHistoryRestore?
    // Keep the reservation after dismissing a sheet until its operation actually returns.
    var activeSavedHistoryOperationID: UUID?

    @ObservationIgnored weak var window: NSWindow? {
        didSet {
            if oldValue !== window {
                cancelManuscriptCheck()
                dismissManuscriptNotice()
                previewLinkRequestID = nil
                insertedWorkspaceImage = nil
                invalidateWindowSavedHistory()
                writingExtension?.windowChanged()
                invalidateWindowTabComparison()
                invalidateWindowSourceNavigation()
                invalidateWindowImages()
                invalidateWindowSaves()
                invalidateWindowOpenRequests()
                invalidateWindowWorkspaceResume()
                originalSaveConflicts.removeAll()
                switch currentFileNotice {
                case .manuscript, .reopenedDiskChange, .originalSaveFollowUp: currentFileNotice = nil
                default: break
                }
                invalidateWindowOriginalComparison()
                if oldValue != nil || sidebarRootAccess != nil { clearFolderCatalog() }
            }
        }
    }
    var reviewedEditCommit: ReviewedEditCommit?

    // Only newly restored, never-selected tabs are deferred. Once selected, keep the
    // native editor's identity for the lifetime of the tab (selection, scroll, Undo).
    var deferredEditorIDs: Set<UUID> = []

    @ObservationIgnored var draftTabTitles: [UUID: (revision: UInt64, heading: String?)] = [:]
    private(set) var tabs: ScratchTabs {
        didSet {
            if oldValue.selectedID != tabs.selectedID ||
                oldValue.selectedTab?.document.revision != tabs.selectedTab?.document.revision {
                previewSelectionCount = nil
                sharedMarkdownParse = MarkdownPreview.SharedParse()
            }
            if let jump = paneJump, jump.documentID != tabs.selectedID || jump.revision != tabs.selectedTab?.document.revision {
                paneJump = nil
            }
            if oldValue.selectedID != tabs.selectedID {
                paneReadingPosition = nil
                previewWasLastActive = false
                previewFindID = nil
                previewLinkRequestID = nil
                cancelManuscriptCheck()
                dismissManuscriptNotice()
            }
            if oldValue.selectedTab?.document.revision != tabs.selectedTab?.document.revision {
                previewFindID = nil
                previewLinkRequestID = nil
                cancelManuscriptCheck()
            }
            if tabs.isComposing { cancelManuscriptCheck() }
            if let review = manuscriptReview, tabs.isComposing || review.revision != tabs.selectedTab?.document.revision {
                dismissManuscriptNotice()
            }
            for id in navigationHistory.keys where !tabs.tabs.contains(where: {
                $0.id == id && $0.document.revision == navigationHistory[id]?.revision
            }) { navigationHistory[id] = nil }
            if !deferredEditorIDs.isEmpty {
                if let selected = tabs.selectedID, deferredEditorIDs.contains(selected) { deferredEditorIDs.remove(selected) }
                let removed = deferredEditorIDs.filter { id in !tabs.tabs.contains { $0.id == id } }
                if !removed.isEmpty { deferredEditorIDs.subtract(removed) }
            }
            if case .reopenedDiskChange(let change) = currentFileNotice, !matchesReopenedDiskChange(change) {
                currentFileNotice = nil
            }
            switch currentFileNotice {
            case .originalSaveFollowUp(let notice):
                if matchingOriginalSaveAccess(for: notice) == nil { currentFileNotice = nil }
            default: break
            }
            if let request = comparisonRequest, request.diskSource.dependsOnOriginalContext,
               tabs.selectedID != request.documentID || tabs.selectedTab?.document.revision != request.revision || tabs.isComposing {
                cancelOriginalComparison(request.id)
            }
            // Check each mutation, so a round trip to another tab cannot revive the request.
            writingExtension?.tabsChanged(tabs)
            // Covers all tab mutation paths, including native commits and confirmed discard.
            for id in markdownReadingPositions.keys {
                if !tabs.tabs.contains(where: { $0.id == id }) {
                    markdownReadingPositions[id] = nil
                }
            }
            for id in lastSourceQueryByTab.keys where !tabs.tabs.contains(where: { $0.id == id }) {
                lastSourceQueryByTab[id] = nil
            }
            for id in copyWrittenRevisions.keys where !tabs.tabs.contains(where: { $0.id == id }) {
                copyWrittenRevisions[id] = nil
            }
            let liveIDs = Set(tabs.tabs.map(\.id))
            verifiedCopyRevisions = verifiedCopyRevisions.filter { liveIDs.contains($0.key) }
            for id in draftTabTitles.keys where !liveIDs.contains(id) { draftTabTitles[id] = nil }
            backedUpRevisions = backedUpRevisions.filter { liveIDs.contains($0.key) }
            for id in automaticBackupProblems.keys where tabs.recoveryDraft(for: id) == nil {
                automaticBackupProblems[id] = nil
            }
            manuscriptImages.retainDocuments(liveIDs)
            for id in openedPaths.keys where !liveIDs.contains(id) { openedPaths[id] = nil }
            for id in originalLocationCodes.keys where !liveIDs.contains(id) { originalLocationCodes[id] = nil }
            for id in selectedOriginalAccess.keys where !tabs.tabs.contains(where: { $0.id == id }) {
                selectedOriginalAccess[id] = nil
                originalAccessNeedsReselection.remove(id)
                unverifiedOriginalSaves[id] = nil
                originalSaveConflicts[id] = nil
            }
            for id in initialEditorPositions.keys where !tabs.tabs.contains(where: { $0.id == id && $0.document.revision == 0 }) {
                initialEditorPositions[id] = nil
            }
            // Includes tabs opened/closed through picker, recovery, and other non-tab-button paths.
            if let request = lineJumpRequest, !matchesSourceNavigation(request) {
                dismissLineJump(request.id)
            }
            if let request = headingJumpRequest, !matchesSourceNavigation(request) {
                dismissHeadingJump(request.id)
            }
            if let request = sourceSearchRequest, !matchesSourceNavigation(request) {
                dismissSourceSearch(request.id)
            }
            if let request = recentSourceMatches?.request, !matchesSourceNavigation(request) {
                if tabs.tabs.contains(where: { $0.id == request.documentID && $0.document.revision == request.revision }) {
                    // Switching tabs or starting IME composition suspends navigation on this revision.
                    cancelRepeatedSourceLookup()
                } else {
                    recentSourceMatches = nil
                }
            }
            if insertedWorkspaceImage.map({ !matchesInsertedWorkspaceImage($0) }) == true ||
                displayedWorkspaceImage.map({ !matchesWorkspaceImage($0.target) }) == true ||
                imagePreviewRequest?.workspaceImage.map({ !matchesWorkspaceImage($0) }) == true {
                discardWorkspaceImage()
            }
            if let report = paneComparisonReport, !isSelectedComparisonRevision(report) {
                paneComparisonReport = nil
            }
            if let request = tabComparisonRequest, !matchesTabComparison(request.pair) { tabComparisonRequest = nil }
            if let report = tabComparisonReport, !matchesTabComparison(report.pair) { tabComparisonReport = nil }
            if let panel = savedHistoryPanel, !matchesSavedHistoryPanel(panel) { dismissSavedHistory(panel.id) }
            if let restore = pendingSavedHistoryRestore, !matchesSavedHistoryPanel(restore.panel) {
                pendingSavedHistoryRestore = nil
            }
            if let pendingSourceReplacement, !matchesSourceNavigation(pendingSourceReplacement.request) {
                self.pendingSourceReplacement = nil
            }
            guard let reveal = sourceReveal else { return }
            if tabs.selectedID != reveal.documentID || tabs.isComposing {
                sourceReveal = nil
            }
        }
    }

    var pendingDiscard: TabDiscardRequest?

    // Presentation hints only; neither a path copied by the user nor a support code grants write access.
    let manuscriptImages = ManuscriptImages()

    var openedPaths: [UUID: String] = [:]
    var originalLocationCodes: [UUID: String] = [:]

    private(set) var selectedOriginalAccess: [UUID: SelectedOpenAccess] = [:]
    // A confirmed pre-replacement access refusal makes only this binding eligible
    // for an explicit fresh picker grant. Keep the old path reserved in the meantime.
    private(set) var originalAccessNeedsReselection: Set<UUID> = []

    private(set) var originalSaveConflicts: [UUID: OriginalSaveConflict] = [:]

    private(set) var unverifiedOriginalSaves: [UUID: OriginalSaveWarning] = [:]
    var originalSaveAttemptID: UUID?
    @ObservationIgnored var originalSaveTask: Task<Void, Never>?
    var canCancelOriginalSave = false
    var pendingOpen: OpenRequest?
    var pendingSystemDocuments: SystemDocumentRequest?
    var readingSystemDocuments: WorkspaceMenuLanguage?
    // Cancellation invalidates the request but keeps its slot and display language until the picker/read returns.
    var activeOpen: (phase: OpenPhase, language: WorkspaceMenuLanguage)?
    var pendingFolderCatalog: FolderCatalogRequest?
    var recentWorkspace: RecentWorkspaceStore.Record?
    var workspaceSourceReport: WorkspaceSourceReport?
    var workspaceSourceRunID: UUID?
    var runningWorkspaceSourceSearches: Set<UUID> = []
    var quickOpenRequest: QuickOpenRequest?
    var quickOpenSnapshot: WorkspaceQuickOpen?
    var quickOpenScanFailed = false
    var quickOpenSelection: QuickOpenSelection?
    var activeQuickOpenID: UUID?
    // No scope: closing just the sidebar may release access, not the session's metadata.
    // The current order and the paths still awaiting verification are independent.
    @ObservationIgnored var workspaceTabHistoryTarget: WorkspaceTabHistoryTarget?
    @ObservationIgnored var initialEditorPositions: [UUID: EditorResumePosition] = [:]
    var folderCatalogRequest: UUID? { pendingFolderCatalog?.id }
    let sidebar = WorkspaceSidebarState()
    var sidebarFolderTrail: [FolderCatalogReport] { sidebar.trail }
    var sidebarRootAccess: SelectedOpenAccess? { sidebar.rootAccess }
    var workspaceDocumentsPresentationID: UUID?
    static let sidebarFolderDepthLimit = 8
    var activeFolderReadID: UUID?
    var isCreatingSidebarMarkdown = false
    var folderCatalogReport: FolderCatalogReport?
    var folderEntryOpening: FolderEntryOpening?
    var firstSaveRequest: FirstSaveRequest?
    var isWritingFirstSave = false
    var saveCopyRequest: SaveCopyRequest?
    // A live-tab record of successful writes, not a saved-document baseline or a URL.
    var copyWrittenRevisions: [UUID: UInt64] = [:]
    // Only copies read back at publication can stand in for a damaged recovery store.
    var verifiedCopyRevisions: [UUID: UInt64] = [:]
    var exportRequest: ExportRequest?
    @ObservationIgnored var cancelActiveExportRenderer: (() -> Void)?
    var comparisonRequest: ComparisonRequest?
    var readingComparison: (id: UUID, language: WorkspaceMenuLanguage, isDiskCheck: Bool)?
    var comparisonReport: ComparisonReport?
    // Presentation only: unlike the sheet, this does not reserve the editing slot.
    var paneComparisonReport: ComparisonReport?
    var tabComparisonRequest: TabComparisonRequest?
    var readingTabComparisonID: UUID?
    var tabComparisonReport: TabComparisonReport?
    var tabComparisonRequestID: UUID? { tabComparisonRequest?.id }
    var workspaceBookSelection: WorkspaceBookSelectionState?
    var workspaceBookWideCatalog: WorkspaceQuickOpen?
    var workspaceBookWideChoices: [WorkspaceBookChoice]?
    // A closed sheet cannot free the read slot while a descriptor or parser is still in use.
    var isLoadingWorkspaceBook = false
    var confirmedBookInput: BookExportInput?
    // Window-local presentation, independent of the selected document and its recovery state.
    var openDocumentsExpanded: Bool

    var writingOptions: WritingOptions
    var typewriterScroll = false
    @ObservationIgnored var manuscriptCheck: (id: UUID, task: Task<Void, Never>)?
    @ObservationIgnored var previewLinkRequestID: UUID?

    @ObservationIgnored var previewWasLastActive = false
    @ObservationIgnored var sharedMarkdownParse = MarkdownPreview.SharedParse()
    var manuscriptReview: ManuscriptReview?
    var sourceMarkers: SearchMarkers?
    var previewSelectionCount: (revision: MarkdownPreviewRevision, count: Int, limitedToSection: Bool)?
    var previewFindSeed: PreviewFind.Seed?
    var previewFindID: UUID? {
        didSet { if previewFindID == nil { previewFindSeed = nil } }
    }
    var previewFindFocusID = UUID()
    var unavailablePaneRevision: MarkdownPreviewRevision?
    @ObservationIgnored var paneReadingPosition: MarkdownPaneReadingPosition?
    var paneJump: PaneJump?
    @ObservationIgnored var navigationHistory: [UUID: (revision: UInt64, ranges: [NSRange])] = [:]
    var isPreviewOnly = false
    var hiddenSidePanes: Set<SidePane>
    var preferredSidePaneWidths: [SidePane: CGFloat] = [:]
    // One identity per right-pane presentation; nil until the layout reports it visible.
    var workspacePreviewPresentationID: UUID?
    // Scrolling updates only this live-tab state, not the editor or the open sheet.
    @ObservationIgnored var markdownReadingPositions: [UUID: (revision: UInt64, blockIndex: Int, anchor: MarkdownReadingAnchor?)] = [:]
    var sourceReveal: SourceReveal? {
        didSet { cancelRepeatedSourceLookup() }
    }
    var pendingSourceReplacement: SourceReplacement?
    @ObservationIgnored var sourceHeadings: [SourceHeading] = []
    @ObservationIgnored var sourceSearchAutoSelection: NSRange?
    @ObservationIgnored var sourceSearchRunID: UUID?
    @ObservationIgnored var sourceSearchReport: SourceSearchReport?
    // Recall only the last completed query per live tab. Never carry match offsets across versions.
    @ObservationIgnored var lastSourceQueryByTab: [UUID: String] = [:]
    @ObservationIgnored var recentSourceMatches: RecentSourceMatches? {
        didSet { if recentSourceMatches == nil { cancelRepeatedSourceLookup() } }
    }
    @ObservationIgnored var repeatedSourceLookup: (id: UUID, task: Task<Void, Never>)?

    enum FileNotice {
        case manuscript(String)
        case ordinary(String)
        case originalSaveFollowUp(OriginalSaveFollowUpNotice)
        case recoveryCopy(ExitSaveTarget, String)
        case completedExport(CompletedExport)
        case reopenedDiskChange(ReopenedDiskChange)
        case blockedByComposition(String)
        case sourceReplacementRejected(WorkspaceMenuLanguage)
        case nativeEditLimit(documentID: UUID, revision: UInt64, message: String)
        case originalSaved(documentID: UUID, revision: UInt64, message: String)
        case originalDiskCheck(documentID: UUID, revision: UInt64, message: String)
    }

    var currentFileNotice: FileNotice? {
        didSet {
            if case .manuscript = oldValue, !hasManuscriptNotice { clearManuscriptMarks() }
        }
    }
    var fileNotice: String? {
        get {
            switch currentFileNotice {
            case .recoveryCopy(_, let message): return recoveryCopyTarget == nil ? nil : message
            case .ordinary(let message), .manuscript(let message), .blockedByComposition(let message): return message
            case .originalSaveFollowUp(let notice):
                return matchingOriginalSaveAccess(for: notice) != nil ? notice.message : nil
            case .completedExport(let export): return export.message
            case .reopenedDiskChange(let change):
                guard matchesReopenedDiskChange(change) else { return nil }
                if let previous = tabs.selectedTab?.originalSaveBaseline?.format.encoding,
                   previous != change.disk.format.encoding {
                    let pair = previous.displayName(in: change.language) + " → " + change.disk.format.encoding.displayName(in: change.language)
                    return change.language.title(
                        "ディスク上の原稿と文字コード（\(pair)）が変更されています。手元の本文はそのままです。原本の版を比較してください。",
                        "The file changed on disk, including its encoding (\(pair)). Compare versions. Your open text is unchanged.",
                        "でぃすくのげんこうともじこーど（\(pair)）がかわりました。てもとのほんぶんはそのままです。もとのはんをくらべてください。")
                }
                if change.skippedSearchJump {
                    return change.language.title(
                        "ディスク上の原稿が変更されています。手元の本文を変えず、検索結果の位置には移動しませんでした。",
                        "The manuscript on disk changed. Your open text is unchanged, and the match was not selected.",
                        "でぃすくのげんこうがかわっています。てもとのほんぶんをかえず、けんさくしたいちにいどうしませんでした。")
                }
                return change.language.title("ディスク上の原稿が変更されています。手元の本文はそのままです。",
                    "The draft on disk has changed. Your open text is unchanged.",
                    "でぃすくのげんこうがかわっています。てもとのほんぶんはそのままです。")
            case .sourceReplacementRejected(let language):
                return language.title("対象の原稿や入力状態を確認できなかったため、置換していません。",
                    "The manuscript or its input state could not be verified. Nothing was replaced.",
                    "たいしょうのげんこうやにゅうりょくのじょうたいをかくにんできなかったため、おきかえていません。")
            case .nativeEditLimit(let id, let revision, let message), .originalSaved(let id, let revision, let message),
                 .originalDiskCheck(let id, let revision, let message):
                guard let tab = tabs.selectedTab, tab.id == id, tab.document.revision == revision,
                      !tabs.isComposing else { return nil }
                return message
            case nil: return nil
            }
        }
        set { currentFileNotice = newValue.map(FileNotice.ordinary) }
    }

    var nativeEditLimitNotice: String? {
        guard case .nativeEditLimit = currentFileNotice else { return nil }
        return fileNotice
    }

    var fileCompositionNotice: String? {
        guard case .blockedByComposition(let message) = currentFileNotice else { return nil }
        return message
    }
    var isWritingCopy = false
    var exitNotice: String?
    private(set) var presentation: Presentation?
    var isDiscarding = false
    let recovery: RecoveryCheckpointQueue?
    let recoveryUnavailable: Bool
    let savedVersionHistoryStore: SavedVersionHistoryStore?
    private(set) var writingExtension: (any WorkspaceWritingExtension)?
    let isDirectRelease: Bool
    let bookCompositionStore: BookCompositionStore?
    let appearanceStore: AppearancePreferenceStore?
    let recentWorkspaceStore: RecentWorkspaceStore?
    let onMenuLanguageChange: @MainActor () -> Void

    init(source: String, recovery: RecoveryCheckpointQueue? = nil, recoveryUnavailable: Bool = false,
         bookCompositionStore: BookCompositionStore? = nil, appearanceStore: AppearancePreferenceStore? = nil,
         recentWorkspaceStore: RecentWorkspaceStore? = nil,
         extensionConfiguration: WorkspaceExtensionConfiguration? = WorkspaceExtensionComposition.development,
         savedVersionHistoryStore: SavedVersionHistoryStore? = nil,
         isDirectRelease: Bool = false,
         onMenuLanguageChange: @escaping @MainActor () -> Void = {}) {
        tabs = ScratchTabs(source: source)
        self.recovery = recovery
        self.recoveryUnavailable = recoveryUnavailable
        self.savedVersionHistoryStore = savedVersionHistoryStore
        self.isDirectRelease = isDirectRelease
        self.bookCompositionStore = bookCompositionStore
        self.appearanceStore = appearanceStore
        openDocumentsExpanded = appearanceStore?.openDocumentsExpanded ?? true
        self.writingOptions = (appearanceStore?.writingOptions() ?? .init()).forDistribution(isDirectRelease: isDirectRelease)
        self.recentWorkspaceStore = recentWorkspaceStore
        recentWorkspace = recentWorkspaceStore?.load()
        self.onMenuLanguageChange = onMenuLanguageChange
        hiddenSidePanes = appearanceStore?.loadHiddenSidePanes() ?? []
        if !isDirectRelease { writingExtension = extensionConfiguration?.makeExtension(self) }
    }
    var canStartPresentationAction: Bool {
        !isBusy && window?.attachedSheet == nil && !tabs.isComposing && !hasNativeMarkedText
    }

    var openExternalPreviewURL: (URL) -> Bool = { NSWorkspace.shared.open($0) }

    var paletteChoice: Appearance = .system

    var automaticBackupProblems: [UUID: AutomaticBackupProblem] = [:]
    var backedUpRevisions: [UUID: UInt64] = [:]
}

extension WorkspaceSession {
    func present(_ request: Presentation) {
        guard presentation == nil else { return }
        previewFindID = nil
        presentation = request
    }

    func dismissPresentation(_ id: UUID) {
        guard presentation?.id == id else { return }
        presentation = nil
    }

    func bindOriginalAccess(_ access: SelectedOpenAccess, to id: UUID) {
        selectedOriginalAccess[id] = access
        originalAccessNeedsReselection.remove(id)
        // A later, successful open at a skipped path supersedes that retry,
        // even if the user closes this tab again before quitting.
        if var target = workspaceTabHistoryTarget, !target.retry.isEmpty,
           let path = RecentWorkspaceStore.relativeComponents(of: access.url, below: target.components),
           target.retry.contains(where: { $0.components == path }) {
            target.retry.removeAll { $0.components == path }
            target.skippedAll = false
            workspaceTabHistoryTarget = target
        }
    }

    func releaseOriginalAccess(for id: UUID) {
        selectedOriginalAccess[id] = nil
        originalAccessNeedsReselection.remove(id)
    }

    func releaseWindowOriginalAccess() { selectedOriginalAccess.removeAll() }

    func noteOriginalAccessRefusal(for id: UUID) { originalAccessNeedsReselection.insert(id) }
    func clearOriginalAccessRefusal(for id: UUID) { originalAccessNeedsReselection.remove(id) }
    func recordOriginalSaveConflict(_ conflict: OriginalSaveConflict, for id: UUID) { originalSaveConflicts[id] = conflict }
    func clearOriginalSaveConflict(for id: UUID) { originalSaveConflicts[id] = nil }
    func recordUnverifiedOriginalSave(_ warning: OriginalSaveWarning, for id: UUID) { unverifiedOriginalSaves[id] = warning }

    /// Publish a workspace restore in one transaction after its file grants and
    /// final selection have been resolved, so intermediate editors never mount.
    func publishRestoredTabs(_ snapshot: ScratchTabs) { tabs = snapshot }

    @discardableResult
    func appendScratchTab(with text: String? = nil) -> UUID? {
        if let text { return tabs.newDraft(from: text) }
        return tabs.newTab()
    }

    @discardableResult
    func appendReadOnlyTab(_ file: SelectedTextFile) -> UUID? {
        tabs.openReadOnly(file)
    }

    @discardableResult
    func appendEditableTab(_ file: SelectedTextFile) -> UUID? {
        tabs.openEditable(file)
    }

    @discardableResult
    func appendLatestOriginalTab(_ latest: SelectedTextFile, preserving attempt: ScratchTabs.OriginalSaveAttempt) -> UUID? {
        tabs.openLatestOriginal(latest, preserving: attempt)
    }

    @discardableResult
    func recordFirstTabSave(_ attempt: ScratchTabs.FirstSaveAttempt, receipt: SelectedTextCopyWriter.FirstSaveReceipt) -> Bool {
        tabs.recordFirstSave(attempt, receipt: receipt)
    }

    @discardableResult
    func recordOriginalTabSave(_ attempt: ScratchTabs.OriginalSaveAttempt, receipt: OriginalFileWriter.Receipt) -> Bool {
        tabs.recordOriginalSave(attempt, receipt: receipt)
    }

    @discardableResult
    func replaceReadOnlyTab(_ file: SelectedTextFile, replacing id: UUID) -> Bool {
        tabs.reopenReadOnly(file, replacing: id)
    }

    @discardableResult
    func appendComparisonTab(_ file: SelectedTextFile) -> UUID? {
        tabs.openComparisonSnapshot(file)
    }

    @discardableResult
    func appendEditableCopyOfSelection() -> UUID? {
        tabs.makeEditableCopyOfSelection()
    }

    @discardableResult
    func appendRecoveredTab(_ draft: RecoveryDraft) -> UUID? {
        tabs.restoreDraft(draft)
    }

    @discardableResult
    func activateTab(_ id: UUID) -> Bool {
        tabs.select(id)
    }

    func moveActiveTab(by step: Int) {
        tabs.moveSelected(by: step)
    }

    func reorderTab(_ id: UUID, relativeTo targetID: UUID, after: Bool) {
        tabs.move(id, relativeTo: targetID, after: after)
    }

    @discardableResult
    func commitTabSource(_ source: String, to id: UUID) -> RecoveryDraft? {
        tabs.applyCommittedSource(source, to: id)
    }

    func setEditorComposition(_ composing: Bool, in id: UUID) {
        tabs.setComposing(composing, in: id)
    }

    @discardableResult
    func requestCloseActiveTab() -> ScratchTabs.CloseResult {
        tabs.requestCloseSelected()
    }

    @discardableResult
    func requestCloseTabInModel(_ id: UUID) -> ScratchTabs.CloseResult {
        tabs.requestClose(id)
    }

    @discardableResult
    func discardConfirmedTab(_ ticket: ScratchTabs.DiscardTicket) -> Bool {
        tabs.discard(ticket)
    }

    @discardableResult
    func closeRescuedTab(_ id: UUID) -> Bool {
        tabs.closeAfterRescue(id)
    }
}
