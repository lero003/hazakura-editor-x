import AppKit
import Foundation
import HazakuraNextCore
import HazakuraNextEditor
#if DEBUG
import os
#endif

extension WorkspaceSession {
    #if DEBUG
    private static let saveSignposter = OSSignposter(subsystem: "dev.hazakura.editor-x.dev", category: "OriginalSave")
    #endif

    /// Development profiling uses fixed phase names only. No file identifiers,
    /// paths, manuscript contents or operation results enter the trace.
    private static func timedSavePhase<T>(_ name: StaticString, _ action: @MainActor () async throws -> T) async rethrows -> T {
        #if DEBUG
        let interval = saveSignposter.beginInterval(name, id: saveSignposter.makeSignpostID())
        defer { saveSignposter.endInterval(name, interval) }
        #endif
        return try await action()
    }

    struct OriginalSaveConflict {
        let id: UUID
        let language: WorkspaceMenuLanguage
    }

    enum OriginalSaveConflictAction {
        case compare, saveAs, openLatest
    }
    var selectedOriginalSaveConflict: OriginalSaveConflict? {
        guard let id = tabs.selectedID else { return nil }
        return originalSaveConflicts[id]
    }

    func performOriginalSaveConflictAction(_ action: OriginalSaveConflictAction, conflictID: UUID) {
        guard let conflict = selectedOriginalSaveConflict, conflict.id == conflictID else { return }
        switch action {
        case .compare:
            guard canCompareOriginal, canOutputSelectedSource, let tab = tabs.selectedTab,
                  let baseline = tab.originalSaveBaseline, selectedOriginalAccess[tab.id] != nil else { return }
            fileNotice = nil
            exitNotice = nil
            comparisonRequest = ComparisonRequest(presentation: .sheet, documentID: tab.id,
                                                  revision: tab.document.revision, baseline: baseline,
                                                  draftSource: tab.document.source, language: conflict.language,
                                                  diskSource: .saveConflict(conflict.id))
        case .saveAs: requestSaveAs()
        case .openLatest:
            guard supportsEditableOriginals, canStartPresentationAction, canOutputSelectedSource,
                  let id = tabs.selectedID,
                  selectedOriginalAccess[id] != nil else { return }
            guard tabs.canCreateTab else {
                fileNotice = conflict.language.title("別タブで開くには、先にほかのタブを閉じてください。手元の原稿はそのままです。",
                    "Close another tab to make room. Your draft is unchanged.",
                    "べつのたぶでひらくには、ほかのたぶをとじてください。てもとのげんこうはそのままです。")
                return
            }
            enqueueOpen(OpenRequest(legacyEncoding: nil, replacingTabID: id, language: conflict.language, conflictID: conflictID))
        }
    }

    struct OriginalSaveWarning: Equatable {
        let id: UUID
        let language: WorkspaceMenuLanguage
        let message: String
    }
    var selectedOriginalSaveWarning: OriginalSaveWarning? {
        guard let id = tabs.selectedID else { return nil }
        return unverifiedOriginalSaves[id]
    }

    var canRequestUnverifiedOriginalSaveCopy: Bool {
        selectedOriginalSaveWarning != nil && canSaveCopy
    }

    func requestUnverifiedOriginalSaveCopy(_ id: UUID) {
        guard let window, window.isKeyWindow, window.isVisible, canRequestUnverifiedOriginalSaveCopy,
              selectedOriginalSaveWarning?.id == id else { return }
        // Keep the unresolved publication and its recovery record attached to this tab.
        requestSaveCopy()
    }
    var isSavingOriginal: Bool { originalSaveAttemptID != nil }

    var cancellableOriginalSaveID: UUID? { canCancelOriginalSave ? originalSaveAttemptID : nil }

    func cancelOriginalSave(_ id: UUID) {
        guard cancellableOriginalSaveID == id else { return }
        canCancelOriginalSave = false
        originalSaveTask?.cancel()
    }
    enum SaveFollowUp {
        case none, closeTab, finishExit(@MainActor (Bool) -> Void)

        @MainActor func resolveExit(_ ready: Bool) {
            if case let .finishExit(reply) = self { reply(ready) }
        }
    }

    struct FirstSaveRequest {
        let attempt: ScratchTabs.FirstSaveAttempt
        let language: WorkspaceMenuLanguage
        let followUp: SaveFollowUp
        var id: UUID { attempt.id }
    }
    struct ReopenedDiskChange {
        let id = UUID()
        let language: WorkspaceMenuLanguage
        let documentID: UUID
        let baselineVersion: SelectedTextFile.Version
        let disk: SelectedTextFile
        let skippedSearchJump: Bool
    }

    struct OriginalSaveFollowUpNotice {
        enum Action { case finder, copy, saveAs }
        let action: Action
        let id: UUID
        let language: WorkspaceMenuLanguage
        let documentID: UUID
        let revision: UInt64
        fileprivate let accessID: ObjectIdentifier
        var message: String
    }

    func matchingOriginalSaveAccess(for notice: OriginalSaveFollowUpNotice) -> SelectedOpenAccess? {
        guard tabs.selectedID == notice.documentID, let access = selectedOriginalAccess[notice.documentID],
              ObjectIdentifier(access) == notice.accessID else { return nil }
        return access
    }

    var originalSaveFinderNotice: OriginalSaveFollowUpNotice? {
        // A refused save is still worth reporting after further input. The
        // optional Finder action, however, belongs to the attempted revision.
        guard case .originalSaveFollowUp(let notice) = currentFileNotice, notice.action == .finder,
              tabs.selectedTab?.document.revision == notice.revision,
              matchingOriginalSaveAccess(for: notice) != nil else { return nil }
        return notice
    }

    var canRevealOriginalSaveInFinder: Bool {
        originalSaveFinderNotice != nil && exitNotice == nil && canStartPresentationAction
    }

    var originalSaveCopyNotice: OriginalSaveFollowUpNotice? {
        guard case .originalSaveFollowUp(let notice) = currentFileNotice, notice.action == .copy,
              matchingOriginalSaveAccess(for: notice) != nil else { return nil }
        return notice
    }

    struct OriginalSaveFolderSelection {
        fileprivate let noticeID: UUID
        let revision: UInt64
        let file: URL
    }

    func originalSaveFolderSelection(_ id: UUID) -> OriginalSaveFolderSelection? {
        guard let window, window.isVisible, window.attachedSheet == nil, exitNotice == nil, canSaveOriginal,
              let notice = originalSaveCopyNotice, notice.id == id,
              let access = matchingOriginalSaveAccess(for: notice), let tab = tabs.selectedTab else { return nil }
        return .init(noticeID: id, revision: tab.document.revision, file: access.url)
    }

    @discardableResult
    func retryOriginalSave(_ ticket: OriginalSaveFolderSelection, folder: SelectedOpenAccess) -> Task<Void, Never>? {
        guard let current = originalSaveFolderSelection(ticket.noticeID), current.revision == ticket.revision,
              let tab = tabs.selectedTab, var notice = originalSaveCopyNotice else { return nil }
        guard SelectedTextCopyWriter.matchesSaveParent(folder.url, of: current.file) else {
            notice.message = Self.saveFolderMismatchMessage(language: notice.language)
            currentFileNotice = .originalSaveFollowUp(notice)
            return nil
        }
        // The grant changes, the baseline does not. The ordinary writer must still
        // confirm identity, version, bytes and attributes before publishing.
        selectedOriginalAccess[tab.id]?.retainWorkspace(folder)
        return requestOriginalSave()
    }

    var originalSaveAsNotice: OriginalSaveFollowUpNotice? {
        guard case .originalSaveFollowUp(let notice) = currentFileNotice, notice.action == .saveAs,
              matchingOriginalSaveAccess(for: notice) != nil else { return nil }
        return notice
    }

    func requestOriginalSaveAs(_ id: UUID) {
        guard let window, window.isKeyWindow, window.isVisible, exitNotice == nil,
              originalSaveAsNotice?.id == id else { return }
        requestSaveAs()
    }

    var canRequestOriginalSaveCopy: Bool {
        originalSaveCopyNotice != nil && exitNotice == nil && canSaveCopy
    }

    func requestOriginalSaveCopy(_ id: UUID) {
        guard let window, window.isKeyWindow, window.isVisible, canRequestOriginalSaveCopy,
              originalSaveCopyNotice?.id == id else { return }
        // Independent copy of the active, committed draft; never retry the original write.
        requestSaveCopy()
    }

    func revealOriginalSaveInFinder(_ id: UUID,
        selectInFinder: @MainActor (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    ) {
        guard let window, window.isKeyWindow, window.isVisible, canRevealOriginalSaveInFinder,
              let notice = originalSaveFinderNotice, notice.id == id,
              let access = matchingOriginalSaveAccess(for: notice) else { return }
        // Hand Finder the selected location, not a claim about the file currently there.
        // Do not read, open, download or rebind the original as part of revealing it.
        selectInFinder(access.url)
    }

    var reopenedDiskChange: ReopenedDiskChange? {
        guard case .reopenedDiskChange(let change) = currentFileNotice,
              matchesReopenedDiskChange(change) else { return nil }
        return change
    }

    func reopenedDiskChange(for tab: ScratchTabs.Tab, disk: SelectedTextFile,
                                    language: WorkspaceMenuLanguage, skippedSearchJump: Bool = false) -> ReopenedDiskChange? {
        // Callers have already verified the selected path and file identity.
        guard let baseline = tab.originalSaveBaseline,
              baseline.originalBytes != disk.originalBytes else { return nil }
        return ReopenedDiskChange(language: language, documentID: tab.id, baselineVersion: baseline.version,
                                  disk: disk, skippedSearchJump: skippedSearchJump)
    }

    func matchesReopenedDiskChange(_ change: ReopenedDiskChange) -> Bool {
        guard let tab = tabs.selectedTab, tab.id == change.documentID else { return false }
        return tab.originalSaveBaseline?.version == change.baselineVersion
    }

    // A first-save completion may synchronously start the next original save in a batch.
    // Join that attempt (not future attempts) when observing batch completion in tests.
    func waitForCurrentOriginalSave() async {
        await originalSaveTask?.value
    }
    enum DocumentSaveRoute {
        case newDestination, original
    }

    /// Editing and recovery do not depend on retaining a write grant. An
    /// unbound original can only be published to a user-selected new name.
    func documentSaveRoute(for tab: ScratchTabs.Tab) -> DocumentSaveRoute? {
        guard !tab.isReadOnly, unverifiedOriginalSaves[tab.id] == nil else { return nil }
        return tab.originalSaveBaseline != nil && selectedOriginalAccess[tab.id] != nil ? .original : .newDestination
    }

    var canSaveDocument: Bool {
        switch tabs.selectedTab.flatMap({ documentSaveRoute(for: $0) }) {
        case .newDestination: canSaveAs
        case .original: canSaveOriginal
        case nil: false
        }
    }

    private var canSaveNewDraft: Bool {
        guard supportsEditableOriginals, canStartPresentationAction, canOutputSelectedSource,
              let tab = tabs.selectedTab else { return false }
        return !tab.isReadOnly && tab.originalSaveBaseline == nil
    }

    func requestDocumentSave() {
        switch tabs.selectedTab.flatMap({ documentSaveRoute(for: $0) }) {
        case .newDestination: requestSaveAs()
        case .original: requestOriginalSave()
        case nil: break
        }
    }

    @discardableResult
    func requestFirstSave(followUp: SaveFollowUp = .none) -> UUID? {
        guard canSaveNewDraft, let id = tabs.selectedID, let attempt = tabs.prepareFirstSave(for: id) else { return nil }
        return beginNewFileSave(attempt, followUp: followUp)
    }

    var canSaveAs: Bool {
        guard supportsEditableOriginals, canStartPresentationAction, canOutputSelectedSource,
              let tab = tabs.selectedTab, !tab.isReadOnly else { return false }
        return unverifiedOriginalSaves[tab.id] == nil
    }

    @discardableResult
    func requestSaveAs() -> UUID? {
        requestSaveAs(followUp: .none)
    }

    @discardableResult
    func requestSaveAs(followUp: SaveFollowUp) -> UUID? {
        guard canSaveAs, let tab = tabs.selectedTab else { return nil }
        guard tab.originalSaveBaseline != nil else { return requestFirstSave(followUp: followUp) }
        guard let attempt = tabs.prepareFirstSave(for: tab.id, replacingBinding: true) else { return nil }
        return beginNewFileSave(attempt, followUp: followUp)
    }

    private func beginNewFileSave(_ attempt: ScratchTabs.FirstSaveAttempt, followUp: SaveFollowUp) -> UUID {
        firstSaveRequest = FirstSaveRequest(attempt: attempt, language: savedMenuLanguage, followUp: followUp)
        fileNotice = nil
        exitNotice = nil
        return attempt.id
    }

    // Diagnose a rejected snapshot only. A later edit must never receive
    // a selection computed from the bytes of an older save attempt.
    func reportUnsupportedControl(_ error: Error, source: String, documentID: UUID,
                                  encoding: SelectedTextFile.Encoding, language: WorkspaceMenuLanguage) -> Bool {
        guard error as? SelectedTextCopyWriter.WriteError == .invalidText,
              let index = SelectedTextFile.firstUnsupportedControl(in: source) else { return false }
        let range = NSRange(location: index.utf16Offset(in: source), length: 1)
        let code = String(format: "U+%04X", source.utf8[index])
        let line = SourceLineLookup.lineCount(in: String(source[..<index]))
        if let tab = tabs.selectedTab, tab.id == documentID, SourceEquality.matches(tab.document.source, source),
           !hasUnconfirmedReviewedEdit, !tabs.isComposing, !hasNativeMarkedText {
            revealEditor(range, in: tab)
        }
        let name = encoding.displayName(in: language)
        fileNotice = language.title(
            "\(line)行目にテキストとして扱えない制御文字（\(code)）があるため、\(name)で保存できません。文字を確認して取り除いてください。",
            "Cannot save as \(name). Remove the unsupported control character \(code) on line \(line).",
            "\(line)ぎょうめにせいぎょもじ（\(code)）があるため、\(name)でほぞんできません。もじをたしかめてとりのぞいてください。")
        return true
    }

    // The open tab still owns this path if the original has moved off disk.
    func validateNewFileDestination(_ url: URL, language: WorkspaceMenuLanguage) -> Bool {
        let path = url.standardizedFileURL.path
        guard !selectedOriginalAccess.values.contains(where: {
            $0.url.standardizedFileURL.path.caseInsensitiveCompare(path) == .orderedSame
        }) else {
            fileNotice = language.title(
                "開いているタブの保存先です。別の名前を選んでください。",
                "An open tab uses this save location. Choose a different name.",
                "ひらいているたぶのほぞんさきです。べつのなまえをえらんでください。"
            )
            return false
        }
        return true
    }

    func prepareFirstSaveDestination(_ id: UUID) -> FirstSaveRequest? {
        guard let request = firstSaveRequest, request.id == id, !isWritingFirstSave,
              !Task.isCancelled, firstSaveTargetMatches(request.attempt) else { return nil }
        return request
    }

    func cancelFirstSave(_ id: UUID) {
        guard let request = firstSaveRequest, request.id == id, !isWritingFirstSave else { return }
        firstSaveRequest = nil
        request.followUp.resolveExit(false)
    }

    func reportSaveFolderMismatch(language: WorkspaceMenuLanguage) {
        fileNotice = Self.saveFolderMismatchMessage(language: language)
    }

    private static func saveFolderMismatchMessage(language: WorkspaceMenuLanguage) -> String {
        language.title("選んだフォルダが保存先と異なるため、保存を中止しました。本文は開いたままです。",
                                            "Saving stopped because a different folder was selected. Your draft is still open.",
                                            "べつのふぉるだがえらばれたため、ほぞんをとめました。げんこうはひらいたままです。")
    }

    func reportFirstSaveSheetDidNotDetach(_ id: UUID) {
        guard let request = firstSaveRequest, request.id == id, !isWritingFirstSave else { return }
        fileNotice = request.language.title("保存画面の終了を確認できなかったため、保存していません。",
                                            "The save panel did not close. Nothing was saved.",
                                            "ほぞんのがめんがとじたことをかくにんできなかったため、ほぞんしていません。")
    }

    private func firstSaveTargetMatches(_ attempt: ScratchTabs.FirstSaveAttempt) -> Bool {
        guard supportsEditableOriginals, canOutputSelectedSource, window?.attachedSheet == nil,
              !tabs.isComposing, !hasNativeMarkedText, let tab = tabs.selectedTab else { return false }
        if unverifiedOriginalSaves[tab.id] != nil { return false }
        return attempt.matchesBinding(of: tab) && tab.document.revision == attempt.revision &&
            SourceEquality.matches(tab.document.source, attempt.source)
    }

    func writeRequestedFirstSave(
        _ id: UUID, to access: SelectedOpenAccess,
        using writer: @MainActor (ScratchTabs.FirstSaveAttempt, URL) async throws -> SelectedTextCopyWriter.FirstSaveReceipt = {
            try await SelectedTextCopyWriter.writeFirstSave($0, to: $1)
        }
    ) async {
        guard let request = firstSaveRequest, request.id == id, !isWritingFirstSave, let recovery else { return }
        let generation = firstSaveWindowGeneration
        let attempt = request.attempt
        let priorAccess = selectedOriginalAccess[attempt.documentID]
        let language = request.language
        isWritingFirstSave = true
        var readyToExit = false
        defer {
            isWritingFirstSave = false
            firstSaveRequest = nil
            request.followUp.resolveExit(readyToExit)
        }
        func requireCurrentTarget() throws {
            try Task.checkCancellation()
            guard firstSaveWindowGeneration == generation, firstSaveRequest?.id == id,
                  selectedOriginalAccess[attempt.documentID] === priorAccess,
                  firstSaveTargetMatches(attempt) else {
                throw CancellationError()
            }
        }
        var usedRestoredSnapshot = false
        do {
            try requireCurrentTarget()
            if let draft = attempt.draft {
                usedRestoredSnapshot = try await recovery.checkpointBeforeOriginalSave(
                    draft, restoredSnapshot: attempt.restoredSnapshot, revalidate: requireCurrentTarget
                )
                try requireCurrentTarget()
            }
        } catch is CancellationError {
            if firstSaveWindowGeneration == generation, !Task.isCancelled {
                fileNotice = language.title("原稿の状態が変わったため、保存していません。",
                                            "The draft changed. Nothing was saved.",
                                            "げんこうのじょうたいがかわったため、ほぞんしていません。")
            }
            return
        } catch {
            if firstSaveWindowGeneration == generation {
                offerCopyAfterCheckpointFailure(id: attempt.documentID, revision: attempt.revision, language: language)
            }
            return
        }
        do {
            guard validateNewFileDestination(access.url, language: language) else { return }
            let receipt = try await writer(attempt, access.url)
            guard firstSaveWindowGeneration == generation, firstSaveRequest?.id == id,
                  selectedOriginalAccess[attempt.documentID] === priorAccess else { return }
            let matchesReceipt = receipt.attemptID == attempt.id &&
                receipt.destination.absoluteString.utf8.elementsEqual(access.url.absoluteString.utf8)
            if matchesReceipt, case .unverifiedAfterPublication = receipt.outcome {
                fileNotice = language.title(
                    "新しいファイルの保存結果を確認できません。選んだ場所にファイルが残っている場合があります。原稿とタブの保存先はそのままです。",
                    "Could not verify the new file. A file may already exist at the selected destination. The draft and its save location are unchanged.",
                    "あたらしいふぁいるのほぞんけっかをかくにんできません。えらんだばしょにふぁいるがのこっているばあいがあります。げんこうとたぶのほぞんさきはそのままです。"
                )
                return
            }
            guard attempt.priorOriginal == nil || tabs.selectedID == attempt.documentID,
                  matchesReceipt, case let .saved(saved) = receipt.outcome,
                  recordFirstTabSave(attempt, receipt: receipt) else {
                fileNotice = language.title("新しいファイルの保存結果を確認できません。原稿とタブの保存先は変更していません。選んだ場所を確認してください。",
                                            "Could not verify the new file. The draft and its save location are unchanged. Check the selected destination.",
                                            "あたらしいふぁいるをかくにんできません。げんこうとたぶのほぞんさきはかえていません。えらんだばしょをかくにんしてください。")
                return
            }
            let sidebarFolder = sidebarFolderCatalog?.catalog.identifiesParent(of: saved) == true
                ? retainedSidebarFolderAccess() : nil
            access.retainSaveFolder(from: priorAccess, sidebar: sidebarFolder)
            bindOriginalAccess(access, to: attempt.documentID)
            if displayedWorkspaceImage?.target.revision.documentID == attempt.documentID ||
                insertedWorkspaceImage?.revision.documentID == attempt.documentID { discardWorkspaceImage() }
            copyWrittenRevisions[attempt.documentID] = nil
            verifiedCopyRevisions[attempt.documentID] = nil
            if attempt.priorOriginal != nil {
                clearOriginalSaveConflict(for: attempt.documentID)
                paneComparisonReport = nil
            }
            let cleanupFailed: Bool
            if let draft = attempt.draft {
                do {
                    try await recovery.removeSavedCheckpoint(draft, usedRestoredSnapshot: usedRestoredSnapshot)
                    cleanupFailed = false
                } catch {
                    cleanupFailed = true
                }
            } else {
                cleanupFailed = false
            }
            guard firstSaveWindowGeneration == generation,
                  selectedOriginalAccess[attempt.documentID] === access else { return }
            let listRefreshFailed = await refreshSidebarAfterSave(of: saved, at: access.url)
            guard firstSaveWindowGeneration == generation, selectedOriginalAccess[attempt.documentID] === access,
                  let tab = tabs.selectedTab, tab.id == attempt.documentID else { return }
            let laterInput = tabs.recoveryDraft(for: attempt.documentID) != nil || tabs.isComposing || hasNativeMarkedText
            var message = laterInput
                ? language.title("新しいファイルに保存しました。その後の入力は未保存です。",
                                 "Saved to a new file. Later input has not been saved.",
                                 "あたらしいふぁいるにほぞんしました。そのあとのにゅうりょくはまだほぞんしていません。")
                : language.title("新しいファイルに保存しました。", "Saved to a new file.", "あたらしいふぁいるにほぞんしました。")
            if attempt.priorOriginal != nil {
                message += language.title(" 次の保存から新しいファイルを使います。",
                                          " Future saves from this tab use the new file.",
                                          " つぎからはあたらしいふぁいるにほぞんします。")
            }
            if cleanupFailed {
                message += language.title(" 保存した版の復旧記録が残っている場合があります。",
                                          " A recovery copy of the saved version may remain.",
                                          " ほぞんしたばんのふっきゅうきろくがのこっているばあいがあります。")
            }
            if listRefreshFailed { message += Self.sidebarSaveRefreshWarning(language) }
            readyToExit = finishDocumentSave(tab: tab, savedRevision: attempt.revision, followUp: request.followUp,
                                             cleanupFailed: cleanupFailed, message: message, language: language)
        } catch is CancellationError {
            // Cancellation from the writer is only a pre-publication result.
        } catch {
            guard firstSaveWindowGeneration == generation else { return }
            if reportUnsupportedControl(error, source: attempt.source, documentID: attempt.documentID,
                                        encoding: attempt.encoding, language: language) { return }
            if error as? SelectedTextCopyWriter.WriteError == .tooLarge {
                offerLargeDraftCopy(id: attempt.documentID, revision: attempt.revision, language: language)
                return
            }
            fileNotice = language.title("原稿を保存できませんでした。", "Could not save the draft. ", "げんこうをほぞんできませんでした。")
                + Self.copyWriteFailure(error, language: language)
        }
    }

    private func finishDocumentSave(tab: ScratchTabs.Tab, savedRevision: UInt64, followUp: SaveFollowUp,
                                    cleanupFailed: Bool, message: String, language: WorkspaceMenuLanguage) -> Bool {
        // The writer and recovery cleanup both suspend. A receipt for an older
        // revision cannot authorize closing, even if that revision was saved.
        let mayClose = !cleanupFailed && !Task.isCancelled && window?.attachedSheet == nil &&
            !hasUnconfirmedReviewedEdit && !tabs.isComposing && !hasNativeMarkedText &&
            tabs.selectedID == tab.id && tab.document.revision == savedRevision && !tab.isDirty
        let notice: String
        switch followUp {
        case .none:
            notice = message
        case .closeTab:
            if mayClose, case .closed = requestCloseActiveTab() {
                fileNotice = language.title("保存してタブを閉じました。", "Saved and closed the tab.", "ほぞんしてたぶをとじました。")
                return false
            }
            notice = message + language.title(" タブは開いたままです。", " The tab is still open.", " たぶはひらいたままです。")
        case .finishExit:
            // This is a receipt for this draft only. The batch checks the other tabs.
            if mayClose {
                currentFileNotice = .originalSaved(documentID: tab.id, revision: tab.document.revision, message: message)
                return true
            }
            notice = message + language.title(" ウィンドウは開いたままです。", " The window is still open.", " うぃんどうはひらいたままです。")
        }
        currentFileNotice = .originalSaved(documentID: tab.id, revision: tab.document.revision, message: notice)
        return false
    }

    /// Publishing changes the listed directory's version, whether the document
    /// was opened from the sidebar or selected separately. Use the existing
    /// workspace selection for this list, not the file's own grant.
    private func refreshSidebarAfterSave(of saved: SelectedTextFile, at destination: URL) async -> Bool {
        guard let access = retainedSidebarFolderAccess(), let report = sidebarFolderCatalog,
              report.catalog.identifiesParent(of: saved),
              destination.deletingLastPathComponent().path(percentEncoded: false).utf8
                  .elementsEqual(access.url.path(percentEncoded: false).utf8) else { return false }
        defer { withExtendedLifetime(access) {} }
        let owner = window
        let catalog = try? await report.catalog.refresh(from: access.url)
        guard !Task.isCancelled, window === owner, sidebarFolderCatalog?.id == report.id else { return false }
        guard let catalog else { return true }
        return !installRefreshedSidebar(catalog, replacing: report)
    }

    @discardableResult
    private static func sidebarSaveRefreshWarning(_ language: WorkspaceMenuLanguage) -> String {
        language.title(" 一覧は更新できませんでした。左ペインで一覧を更新してください。",
                       " The folder list could not be refreshed. Refresh it in the sidebar.",
                       " いちらんをこうしんできませんでした。ひだりがわでいちらんをこうしんしてください。")
    }

    var canSaveOriginal: Bool {
        guard supportsEditableOriginals, canStartPresentationAction, canOutputSelectedSource,
              let tab = tabs.selectedTab, selectedOriginalAccess[tab.id] != nil,
              unverifiedOriginalSaves[tab.id] == nil else { return false }
        return tabs.recoveryDraft(for: tab.id) != nil
    }

    /// A history association is ancillary to the already confirmed save. In particular it
    /// cannot change whether saving, recovery cleanup, or the pending exit succeeded.
    private func carryForwardSavedVersionHistory(_ receipt: OriginalFileWriter.Receipt,
                                                 attempt: ScratchTabs.OriginalSaveAttempt, original: URL) async
        -> (manualFailed: Bool, automaticFailed: Bool) {
        guard let store = savedVersionHistoryStore, case .saved(let saved) = receipt.outcome,
              let transition = receipt.historyTransition else { return (false, false) }
        // Reject receipts produced for a different path, even if its inode matched the attempt.
        guard let previous = try? SavedVersionHistory.DocumentKey(exactFileURL: original, version: attempt.baseline.version),
              let current = try? SavedVersionHistory.DocumentKey(exactFileURL: original, version: saved.version),
              previous == transition.previous, current == transition.current else { return (true, true) }

        // The archives share a lock but have independent manifests. A missing
        // archive is a successful no-op, a thrown error only affects that archive.
        func failed(_ archive: SavedVersionHistoryStore) async -> Bool {
            do {
                _ = try await archive.carryForward(transition)
                return false
            } catch { return true }
        }
        let manual = await failed(store)
        return (manual, await failed(store.automaticArchive))
    }

    private static func originalSaveRefusalNotice(_ failure: OriginalFileWriter.SaveError, hasObservedParent: Bool,
                                                  language: WorkspaceMenuLanguage) -> String {
        let copySuggestion = language.title(
            "編集内容は残っています。「コピーを保存…」で別のファイルに残せます。",
            " Your edits are still open. Use “Save a Copy…” to keep them in a separate file.",
            "へんしゅうはのこっています。「こぴーをほぞん…」でべつのふぁいるにのこせます。"
        )
        switch failure {
        case .selectionAccessDenied:
            let message = hasObservedParent
                ? language.title(
                    "原本にアクセスできなかったため、保存していません。原本を開き直してアクセスを取り直すか、別の名前で保存してください。",
                    "The original was not saved because access was denied. Open the original again to renew access, or save under a new name.",
                    "もとのふぁいるにあくせすできず、ほぞんしていません。もとのふぁいるをひらきなおすか、べつのなまえでほぞんしてください。"
                )
                : language.title(
                    "原本にアクセスできなかったため、保存していません。アクセスを確認して再試行するか、別の名前で保存してください。",
                    "The original was not saved because access was denied. Check access before trying again, or save under a new name.",
                    "もとのふぁいるにあくせすできず、ほぞんしていません。けんげんをたしかめてやりなおすか、べつのなまえでほぞんしてください。"
                )
            return message + " [S01]"
        case .accessDenied:
            return language.title(
                "この保存先では原本に安全に書き込めなかったため、保存しませんでした。",
                "The original could not be saved safely at this location.",
                "このほぞんさきではもとのふぁいるにあんぜんにかきこめなかったため、ほぞんしませんでした。"
            ) + copySuggestion + " [S02]"
        case .coordinationFailed:
            return language.title(
                "原本への書き込みを調整できなかったため、保存しませんでした。",
                "Could not coordinate writing to the original, so it was not saved.",
                "もとのふぁいるへのかきこみをちょうせいできなかったため、ほぞんしませんでした。"
            ) + copySuggestion + " [S03]"
        case .unsupportedMetadata(.changing):
            return language.title(
                "保存中に原本の属性が変わりました。少し待ってから、もう一度⌘Sで保存してください。",
                "The file’s metadata changed during saving. Wait a moment, then press ⌘S again.",
                "ほぞんちゅうに、ふぁいるのじょうほうがかわりました。すこしまってから、もういちど⌘Sでほぞんしてください。"
            ) + " [S04/changing]"
        case .unsupportedMetadata(.quarantine):
            return language.title(
                "macOSの隔離情報を引き継げず、原本を変更しませんでした。「別名で保存…」で編集中の本文を新しいファイルに保存できます。",
                "The original is unchanged because macOS quarantine information could not be preserved. Choose “Save As…” to save your edits in a new file.",
                "macOSのかくりじょうほうをひきつげず、もとのふぁいるはかえていません。「べつめいでほぞん…」で、へんしゅうしたぶんをあたらしいふぁいるにのこせます。"
            ) + " [S04/quarantine]"
        case .unsupportedMetadata(let issue):
            return language.title(
                "原本の属性やアクセス権を保てないため、保存を止めました。編集中の本文は別名で保存できます。",
                "Saving stopped because the original file’s metadata or permissions could not be preserved. Use Save As to keep your edits in a new file.",
                "もとのふぁいるのじょうほうをたもてないため、ほぞんをとめました。かきかけのぶんはべつめいでほぞんできます。"
            ) + " [S04/\(issue.rawValue)]"
        case .replacementFailed:
            return language.title(
                "原本を置き換えられなかったため、保存しませんでした。",
                "Could not replace the original, so it was not saved.",
                "もとのふぁいるをおきかえられなかったため、ほぞんしませんでした。"
            ) + copySuggestion + " [S05]"
        case .parentAccessDenied:
            return language.title(
                "原本に保存するには、そのフォルダへのアクセスを許可してください。「コピーを保存…」も選べます。",
                "Allow access to the folder to save this original. You can also choose Save a Copy.",
                "もとのふぁいるにほぞんするには、ふぉるだのきょかがひつようです。「こぴーをほぞん…」もえらべます。"
            ) + " [S06]"
        case .materializationUnavailable:
            return language.title(
                "Mac上で原本を確認できなかったため、保存しませんでした。クラウド上の未取得ファイルなら、Finderで原本のダウンロードを完了してから、もう一度保存してください。",
                "The original was not saved because it could not be checked on this Mac. If it’s a cloud file that hasn’t been downloaded, download it in Finder, then try saving again.",
                "Macでもとのふぁいるをたしかめられず、ほぞんしませんでした。くらうどからまだとっていないふぁいるなら、Finderでだうんろーどがおわってから、もういちどほぞんしてください。"
            ) + copySuggestion + " [S07]"
        }
    }

    typealias OriginalWrite = @MainActor (ScratchTabs.OriginalSaveAttempt, URL) async throws -> OriginalFileWriter.Receipt

    @discardableResult
    func requestOriginalSave(
        followUp: SaveFollowUp = .none,
        write: OriginalWrite? = nil
    ) -> Task<Void, Never>? {
        guard canSaveOriginal, let recovery, let id = tabs.selectedID, let access = selectedOriginalAccess[id],
              let attempt = tabs.prepareOriginalSave(for: id) else { return nil }
        let owner = window
        let language = savedMenuLanguage
        // Reserve on the command's turn, before any other action can start or close this tab.
        originalSaveAttemptID = attempt.id
        canCancelOriginalSave = true
        fileNotice = nil
        exitNotice = nil
        let task = Task {
            var readyToExit = false
            defer {
                originalSaveTask = nil
                canCancelOriginalSave = false
                originalSaveAttemptID = nil
                followUp.resolveExit(readyToExit)
            }
            @MainActor func requireCurrentTarget() throws {
                try Task.checkCancellation()
                guard originalSaveAttemptID == attempt.id, window === owner, window?.attachedSheet == nil,
                      tabs.selectedID == id, selectedOriginalAccess[id] === access, canOutputSelectedSource,
                      !tabs.isComposing, !hasNativeMarkedText, tabs.recoveryDraft(for: id) == attempt.draft else {
                    throw CancellationError()
                }
            }
            do {
                _ = try await Self.timedSavePhase("Checkpoint") {
                    try await recovery.checkpointBeforeOriginalSave(attempt.draft, revalidate: requireCurrentTarget)
                }
                try requireCurrentTarget()
            } catch is CancellationError {
                if window === owner {
                    fileNotice = language.title("原稿の状態が変わったか、中止されたため、原本は保存していません。",
                                                "Original not saved because the draft changed or the save was cancelled.",
                                                "げんこうがかわったか、ちゅうしされたため、もとのふぁいるはほぞんしていません。")
                }
                return
            } catch {
                if window === owner {
                    offerCopyAfterCheckpointFailure(id: id, revision: attempt.draft.revision, language: language)
                }
                return
            }
            // Cancellation is offered during recovery preparation only. A replacement may
            // already have committed by the time the writer returns.
            canCancelOriginalSave = false
            clearOriginalAccessRefusal(for: id)
            do {
                // The same selection is held through the actual writer, even if the window detaches.
                let receipt = try await Self.timedSavePhase("VerifyAndWrite") {
                    if let write { return try await write(attempt, access.url) }
                    return try await OriginalFileWriter.save(attempt, at: access.url, stagingRoot: recovery.saveStagingRoot)
                }
                guard window === owner, originalSaveAttemptID == attempt.id,
                      selectedOriginalAccess[id] === access else { return }
                guard receipt.attemptID == attempt.id else {
                    fileNotice = language.title("保存結果を確認できません。原本の版を比較してください。",
                                                "Could not confirm the save result. Compare the original versions.",
                                                "ほぞんけっかをかくにんできません。もとのふぁいるとくらべてください。")
                    return
                }
                let accepted = recordOriginalTabSave(attempt, receipt: receipt)
                switch receipt.outcome {
                case .saved, .unchanged:
                    if !accepted {
                        fileNotice = language.title("保存後の状態を確認できません。原本の版を比較してください。",
                                                    "Could not confirm the state after saving. Compare the original versions.",
                                                    "ほぞんごのじょうたいをかくにんできません。もとのふぁいるとくらべてください。")
                    } else {
                        clearOriginalSaveConflict(for: id)
                        // The original is already verified. Recovery cleanup must not turn
                        // that success into a save failure or affect any later edit.
                        let cleanupFailed: Bool
                        do {
                            try await Self.timedSavePhase("RemoveCheckpoint") {
                                try await recovery.removeSavedCheckpoint(attempt.draft)
                            }
                            cleanupFailed = false
                        } catch {
                            cleanupFailed = true
                        }
                        guard window === owner, selectedOriginalAccess[id] === access else { return }
                        let history = await Self.timedSavePhase("SavedHistory") {
                            await carryForwardSavedVersionHistory(receipt, attempt: attempt, original: access.url)
                        }
                        guard window === owner, selectedOriginalAccess[id] === access else { return }
                        let listRefreshFailed: Bool
                        if case let .saved(saved) = receipt.outcome {
                            listRefreshFailed = await Self.timedSavePhase("RefreshSidebar") {
                                await refreshSidebarAfterSave(of: saved, at: access.url)
                            }
                        } else {
                            listRefreshFailed = false
                        }
                        guard window === owner, selectedOriginalAccess[id] === access,
                              let tab = tabs.selectedTab, tab.id == id else { return }
                        let laterInput = tabs.recoveryDraft(for: id) != nil || tabs.isComposing || hasNativeMarkedText
                        var message = laterInput
                            ? language.title("保存を始めた時点の版を原本に保存しました。その後の入力は未保存です。",
                                             "Saved the version from when the save began. Later input has not been saved.",
                                             "ほぞんをはじめたときのばんをほぞんしました。そのあとのにゅうりょくはまだほぞんしていません。")
                            : language.title("原本に保存しました。", "Saved to the original.", "もとのふぁいるにほぞんしました。")
                        if cleanupFailed {
                            message += language.title(" 保存した版の復旧記録が残っている場合があります。",
                                                      " A recovery copy of the saved version may remain.",
                                                      " ほぞんしたばんのふっきゅうきろくがのこっているばあいがあります。")
                        }
                        if history.manualFailed {
                            message += language.title(" 保存版履歴を新しい原本に引き継げませんでした。既存の履歴は削除していません。",
                                                      " The saved-version history could not be carried forward. Existing history was not deleted.",
                                                      " ほぞんばんのりれきをあたらしいもとのふぁいるにひきつげませんでした。いままでのりれきはけしていません。")
                        }
                        if history.automaticFailed {
                            message += language.title(" 自動バックアップを新しい原本に引き継げませんでした。過去の記録は削除していません。",
                                                      " Automatic backups could not be carried forward. Previous records were kept.",
                                                      " じどうばっくあっぷをひきつげませんでした。まえのきろくはのこっています。")
                        }
                        if listRefreshFailed { message += Self.sidebarSaveRefreshWarning(language) }
                        readyToExit = finishDocumentSave(tab: tab, savedRevision: attempt.draft.revision, followUp: followUp,
                                                         cleanupFailed: cleanupFailed, message: message, language: language)
                    }
                case .conflict:
                    recordOriginalSaveConflict(OriginalSaveConflict(id: attempt.id, language: language), for: id)
                case .unverifiedAfterReplacement(let directory, let issue):
                    clearOriginalSaveConflict(for: id)
                    let local = directory.deletingLastPathComponent().path == recovery.saveStagingRoot?.path
                    let name = local ? directory.path : directory.lastPathComponent
                    let location = local
                        ? language.title("復旧領域の", "in the recovery area", "ふっきゅうりょういきの")
                        : language.title("原本と同じフォルダの", "next to the original", "もとのふぁいるとおなじふぉるだの")
                    let message = "[S08/\(issue.rawValue)] " + language.title(
                        "置き換え後の原本を確認できないため、このタブからの原本保存を停止しました。\(location)「\(name)」に置き換え前のファイルが残っている場合があります。原本の版を比較してください。手元の編集は「コピーを保存…」で別ファイルに残せます。",
                        "Could not verify the original after replacement. Saving to it from this tab is disabled. The folder “\(name)” \(location) may contain the displaced file. Compare the original versions. Use Save a Copy to keep your edits in a separate file.",
                        "おきかえごのもとのふぁいるをかくにんできないため、このたぶからのもとのふぁいるへのほぞんをとめました。\(location)「\(name)」におきかえまえのふぁいるがのこっているばあいがあります。もとのふぁいるとくらべてください。てがもとのへんしゅうは「こぴーをほぞん…」でべつのふぁいるにのこせます。"
                    )
                    recordUnverifiedOriginalSave(OriginalSaveWarning(id: attempt.id, language: language, message: message), for: id)
                }
            } catch {
                guard window === owner, originalSaveAttemptID == attempt.id,
                      selectedOriginalAccess[id] === access else { return }
                if let reported = error as? OriginalFileWriter.SaveError {
                    let failure: OriginalFileWriter.SaveError = reported == .parentAccessDenied && access.hasFolderSelection
                        ? .accessDenied : reported
                    let hasObservedParent = attempt.baseline.hasObservedParent
                    if failure == .selectionAccessDenied, hasObservedParent {
                        noteOriginalAccessRefusal(for: id)
                    }
                    let message = Self.originalSaveRefusalNotice(failure, hasObservedParent: hasObservedParent,
                                                                 language: language)
                    let action: OriginalSaveFollowUpNotice.Action? = switch failure {
                    case .materializationUnavailable: .finder
                    case .parentAccessDenied: .copy
                    case .unsupportedMetadata: .saveAs
                    case .accessDenied where reported == .parentAccessDenied: .saveAs
                    default: nil
                    }
                    if let action {
                        let notice = OriginalSaveFollowUpNotice(action: action, id: attempt.id, language: language, documentID: id,
                            revision: attempt.draft.revision, accessID: ObjectIdentifier(access), message: message)
                        if matchingOriginalSaveAccess(for: notice) != nil {
                            currentFileNotice = .originalSaveFollowUp(notice)
                        }
                    } else {
                        fileNotice = message
                    }
                } else if error as? SelectedTextCopyWriter.WriteError == .tooLarge {
                    offerLargeDraftCopy(id: id, revision: attempt.draft.revision, language: language)
                } else if error as? SelectedTextCopyWriter.WriteError == .accessDenied {
                    fileNotice = Self.originalSaveRefusalNotice(.accessDenied, hasObservedParent: attempt.baseline.hasObservedParent,
                                                                language: language)
                } else if reportUnsupportedControl(error, source: attempt.source, documentID: id,
                                                   encoding: attempt.baseline.format.encoding, language: language) {
                    return
                } else if case .legacyJapanese = attempt.baseline.format.encoding,
                   error as? SelectedTextCopyWriter.WriteError == .invalidText {
                    let encoding = attempt.baseline.format.encoding.displayName(in: language)
                    fileNotice = language.title(
                        "\(encoding)で表せない文字、またはテキストとして扱えない文字があるため、原本に保存しませんでした。編集内容は残っています。必要なら文字コードを指定してUTF-8のコピーを保存してください。",
                        "The original was not saved because the draft contains characters that cannot be represented in \(encoding) or are not supported as text. Your edits are still open. If needed, choose UTF-8 when saving a copy.",
                        "\(encoding)であらわせないもじか、てきすととしてあつかえないもじがあるため、もとのふぁいるにほぞんしませんでした。へんしゅうはのこっています。ひつようなら UTF-8 をえらんでこぴーをほぞんしてください。"
                    )
                } else if error as? SelectedTextCopyWriter.WriteError == .unsupportedFileFormat {
                    fileNotice = language.title("原本に保存しませんでした。", "The original was not saved. ", "もとのふぁいるにほぞんしませんでした。")
                        + Self.copyWriteFailure(error, language: language)
                } else {
                    fileNotice = language.title("原本に保存できませんでした。編集内容は残っています。",
                                                "Could not save to the original. Your edits are still open.",
                                                "もとのふぁいるにほぞんできませんでした。へんしゅうしたないようはのこっています。")
                }
            }
        }
        originalSaveTask = task
        return task
    }

    var hasOriginalOrFirstSave: Bool { isSavingOriginal || firstSaveRequest != nil }

    func invalidateWindowSaves() {
        if let id = cancellableOriginalSaveID { cancelOriginalSave(id) }
        firstSaveWindowGeneration = UUID()
        if let id = firstSaveRequest?.id { cancelFirstSave(id) }
    }
}
