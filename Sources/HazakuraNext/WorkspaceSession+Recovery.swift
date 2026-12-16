import AppKit
import Foundation
import HazakuraNextCore
import HazakuraNextEditor

extension WorkspaceSession {
    struct TabDiscardRequest {
        let id = UUID()
        let ticket: ScratchTabs.DiscardTicket
    }
    var recoveryCopyTarget: ExitSaveTarget? {
        guard case .recoveryCopy(let target, _) = currentFileNotice,
              let tab = tabs.selectedTab, tab.id == target.id, tab.document.revision == target.revision,
              !tabs.isComposing else { return nil }
        return target
    }

    func requestRecoveryCopy(_ target: ExitSaveTarget) {
        guard target == recoveryCopyTarget, canSaveCopy else { return }
        requestSaveCopy()
    }

    func offerLargeDraftCopy(id: UUID, revision: UInt64, language: WorkspaceMenuLanguage) {
        let message = language.title(
            "保存時の上限（10 MiB）を超えたため、保存を中止しました。「コピーを保存…」で本文を新しいファイルに残せます。再び開くには分割が必要です。",
            "The draft exceeds the 10 MiB save limit. Use Save a Copy to keep the text in a new file. Split it before reopening.",
            "10 MiBをこえるため、ほぞんしていません。「こぴーをほぞん…」でのこせます。もういちどひらくにはわけてください。")
        currentFileNotice = .recoveryCopy(.init(id: id, revision: revision), message)
    }

    func offerCopyAfterCheckpointFailure(id: UUID, revision: UInt64, language: WorkspaceMenuLanguage) {
        let message = language.title(
            "この版を復旧用に退避できなかったため、保存を中止しました。「コピーを保存…」で編集中の本文を別のファイルに残せます。",
            "Recovery is unavailable for this revision. Choose Save a Copy to keep your edits in a new file.",
            "ふっきゅうようにのこせず、ほぞんをとめました。「こぴーをほぞん…」でべつのふぁいるにのこせます。")
        currentFileNotice = .recoveryCopy(.init(id: id, revision: revision), message)
    }

    func requestTabClose(_ target: UUID? = nil) {
        guard let window, window.isVisible, window.isKeyWindow, let id = prepareTabClose(target) else { return }
        presentTabDiscard(id, in: window)
    }

    /// Closes a clean tab or reserves the confirmation before any UI is presented.
    @discardableResult
    func prepareTabClose(_ target: UUID? = nil) -> UUID? {
        guard canRequestTabClose, let id = target ?? tabs.selectedID, case let .confirm(ticket) = requestCloseTabInModel(id) else { return nil }
        let request = TabDiscardRequest(ticket: ticket)
        pendingDiscard = request
        return request.id
    }

    func invalidateTabDiscard() { pendingDiscard = nil }

    private func presentTabDiscard(_ id: UUID, in window: NSWindow) {
        let offersSave = canSaveFromTabClose(id)
        let alert = DraftDiscardAlert.make(scope: .tab, language: savedMenuLanguage, includesRecovery: recovery != nil,
                                           offersSaveAndClose: offersSave)
        let sheet = alert.window
        alert.beginSheetModal(for: window) { [weak self, weak window] result in
            guard let self else { return }
            guard let window, window === self.window else {
                self.resolveTabDiscard(id, discard: false)
                return
            }
            guard offersSave, result == .alertThirdButtonReturn else {
                self.resolveTabDiscard(id, discard: result == .alertSecondButtonReturn)
                return
            }
            Task { @MainActor [weak self, weak window] in
                // The reply can precede sheet detachment. Retain the request until
                // another save sheet or the writer can safely take over.
                let clock = ContinuousClock()
                let deadline = clock.now + .seconds(2)
                while let window, window.attachedSheet === sheet || sheet.sheetParent != nil {
                    guard let self, self.window === window, window.isVisible, self.pendingDiscard?.id == id,
                          clock.now < deadline else { break }
                    do { try await clock.sleep(for: .milliseconds(20)) } catch { break }
                }
                guard let self, self.pendingDiscard?.id == id else { return }
                guard let window, window === self.window, window.isVisible, sheet.sheetParent == nil else {
                    self.resolveTabDiscard(id, discard: false)
                    return
                }
                self.saveAndCloseTab(id)
            }
        }
    }

    func canSaveFromTabClose(_ id: UUID) -> Bool {
        guard let request = pendingDiscard, request.id == id, supportsEditableOriginals,
              !hasExclusiveOperation, !hasUnconfirmedReviewedEdit, !hasNativeMarkedText,
              let tab = tabs.selectedTab, !tab.isReadOnly, tabs.draftForDiscard(request.ticket) != nil else { return false }
        return documentSaveRoute(for: tab) != nil
    }

    @discardableResult
    func saveAndCloseTab(
        _ id: UUID,
        writeOriginal: OriginalWrite? = nil
    ) -> Task<Void, Never>? {
        guard pendingDiscard?.id == id else { return nil }
        let canStart = canSaveFromTabClose(id) && window?.attachedSheet == nil
        pendingDiscard = nil
        guard canStart else {
            let language = savedMenuLanguage
            fileNotice = language.title("状態が変わったため、保存せずにタブを残しました。",
                                        "The state changed. Nothing was saved, and the tab is still open.",
                                        "じょうたいがかわったため、ほぞんせずにたぶをのこしました。")
            return nil
        }
        guard let tab = tabs.selectedTab else { return nil }
        switch documentSaveRoute(for: tab) {
        case .newDestination:
            requestSaveAs(followUp: .closeTab)
            return nil
        case .original:
            return requestOriginalSave(followUp: .closeTab, write: writeOriginal)
        case nil:
            return nil
        }
    }

    struct ExitSaveTarget: Equatable {
        let id: UUID
        let revision: UInt64
    }

    // A batch must cover every dirty tab. Ask for a new destination when no
    // original grant is attached, but never skip or retry an unverified replacement.
    var exitSaveTargets: [ExitSaveTarget]? {
        guard supportsEditableOriginals, !isBusy, !hasUnconfirmedReviewedEdit,
              !tabs.isComposing, !hasNativeMarkedText else { return nil }
        let dirtyTabs = tabs.tabs.filter(\.isDirty)
        guard dirtyTabs.allSatisfy({ tab in
            reviewedEditCommit?.documentID != tab.id && documentSaveRoute(for: tab) != nil
        }) else { return nil }
        return dirtyTabs.map { ExitSaveTarget(id: $0.id, revision: $0.document.revision) }
    }

    @discardableResult
    func saveDraftsBeforeExit(
        _ targets: [ExitSaveTarget],
        writeOriginal: OriginalWrite? = nil,
        reply: @escaping @MainActor (Bool) -> Void
    ) -> Task<Void, Never>? {
        guard !targets.isEmpty else { reply(false); return nil }
        let generation = firstSaveWindowGeneration
        let selectedBeforeSaving = tabs.selectedID
        let language = savedMenuLanguage
        // Each writer releases its request before calling back. Revalidate all
        // remaining IDs and revisions before opening a new panel or writing again.
        func stop(after completed: Int, in workspace: WorkspaceSession?, includeSaveError: Bool = false) {
            if let workspace, workspace.firstSaveWindowGeneration == generation, completed > 0 {
                let partial = language.title("途中まで保存しました。ウィンドウを閉じず、原稿を開いたままにしました。",
                    "Some drafts were saved. The window remains open.",
                    "とちゅうまでほぞんしました。うぃんどうをとじず、げんこうをひらいたままにしました。")
                // Keep actions attached to the exact failed tab and grant. A
                // separate exit notice would hide them in the workspace.
                if includeSaveError, case .originalSaveFollowUp(var notice) = workspace.currentFileNotice,
                   workspace.matchingOriginalSaveAccess(for: notice) != nil {
                    notice.message = partial + "\n" + notice.message
                    workspace.currentFileNotice = .originalSaveFollowUp(notice)
                    workspace.exitNotice = nil
                } else if includeSaveError, case .recoveryCopy(let target, let message) = workspace.currentFileNotice,
                          workspace.recoveryCopyTarget == target {
                    workspace.currentFileNotice = .recoveryCopy(target, partial + "\n" + message)
                    workspace.exitNotice = nil
                } else if includeSaveError, case .ordinary(let details) = workspace.currentFileNotice {
                    workspace.exitNotice = partial + "\n" + details
                } else {
                    workspace.exitNotice = partial
                }
            }
            reply(false)
        }
        func advance(_ completed: Int, in candidate: WorkspaceSession?) -> Task<Void, Never>? {
            guard let workspace = candidate, workspace.firstSaveWindowGeneration == generation,
                  workspace.window?.attachedSheet == nil, !Task.isCancelled,
                  let current = workspace.exitSaveTargets, current.elementsEqual(targets.dropFirst(completed)) else {
                stop(after: completed, in: candidate)
                return nil
            }
            if completed == targets.count {
                // The save steps temporarily select each target. Restore the working
                // tab before hiding the window or recording the workspace on quit.
                if let selectedBeforeSaving { workspace.activateTab(selectedBeforeSaving) }
                reply(true)
                return nil
            }
            guard let target = current.first, workspace.activateTab(target.id) else {
                stop(after: completed, in: workspace)
                return nil
            }
            let followUp = SaveFollowUp.finishExit { [weak workspace] verified in
                if verified {
                    _ = advance(completed + 1, in: workspace)
                } else {
                    stop(after: completed, in: workspace, includeSaveError: true)
                }
            }
            switch workspace.tabs.selectedTab.flatMap({ workspace.documentSaveRoute(for: $0) }) {
            case .newDestination:
                if workspace.requestSaveAs(followUp: followUp) == nil { stop(after: completed, in: workspace) }
                return nil
            case .original:
                let task = workspace.requestOriginalSave(followUp: followUp, write: writeOriginal)
                if task == nil { stop(after: completed, in: workspace) }
                return task
            case nil:
                stop(after: completed, in: workspace)
                return nil
            }
        }
        return advance(0, in: self)
    }

    enum RecoveryStatus {
        case unconfirmed, checkpointed
    }

    var selectedRecoveryStatus: RecoveryStatus? {
        guard let recovery, !recoveryUnavailable, !tabs.isComposing, !hasNativeMarkedText, !isDiscarding,
              let id = tabs.selectedID, let draft = tabs.recoveryDraft(for: id) else { return nil }
        return recovery.hasCheckpointed(draft) ? .checkpointed : .unconfirmed
    }

    var canRequestRecovery: Bool {
        recovery != nil && !isBusy && !tabs.isComposing && !hasNativeMarkedText && window?.attachedSheet == nil
    }

    var canOfferRecoveryCheckpointRetry: Bool {
        !recoveryUnavailable && recovery?.canRetryFailedCheckpoints == true && canOfferTabBarActions
    }

    func retryRecoveryCheckpoints() {
        guard canOfferRecoveryCheckpointRetry, !hasNativeMarkedText, window?.attachedSheet == nil else { return }
        recovery?.retryFailedCheckpoints()
    }

    func requestRecovery() {
        guard canRequestRecovery else { return }
        showsRecovery = true
    }

    func recoveryCandidates() async throws -> [RecoveryDraft] {
        let drafts = try await recovery?.candidates() ?? []
        let activeIDs = Set(tabs.recoveryDrafts.map(\.id))
        return drafts.filter { !activeIDs.contains($0.id) }
    }

    enum RecoveryCopyError: Error, Equatable {
        case candidateChanged
    }

    func writeRecoveryCopy(_ draft: RecoveryDraft, to destination: URL, whilePresented: () -> Bool = { true }) async throws {
        guard showsRecovery, !isDiscarding, let recovery, whilePresented() else { throw CancellationError() }
        try Task.checkCancellation()
        let owner = window
        let persisted = try await recovery.candidates()
        try Task.checkCancellation()
        guard showsRecovery, !isDiscarding, window === owner, whilePresented() else { throw CancellationError() }
        guard !tabs.recoveryDrafts.contains(where: { $0.id == draft.id }), persisted.contains(draft) else {
            throw RecoveryCopyError.candidateChanged
        }
        // This operation reads a frozen, persisted snapshot, not the live editor or its selection.
        try await SelectedTextCopyWriter.writeRecoveryCopy(draft, to: destination)
    }

    enum RecoveryCandidateDeletionError: Error {
        case uncommittedInput
    }

    var recoveryDeletionInputIsCommitted: Bool { !tabs.isComposing && !hasNativeMarkedText }

    func forgetRecoveryCandidate(_ draft: RecoveryDraft) async throws {
        guard let recovery else { throw CancellationError() }
        try validateRecoveryCandidateDeletion(draft.id)
        try await recovery.discardCandidate(draft) {
            try validateRecoveryCandidateDeletion(draft.id)
        }
    }

    private func validateRecoveryCandidateDeletion(_ id: UUID) throws {
        guard showsRecovery, !isDiscarding, !tabs.recoveryDrafts.contains(where: { $0.id == id }) else {
            throw CancellationError()
        }
        guard recoveryDeletionInputIsCommitted else { throw RecoveryCandidateDeletionError.uncommittedInput }
    }

    var canRestoreRecoveryDraft: Bool {
        showsRecovery && !isDiscarding && openRequest == nil && pendingDiscard == nil &&
            tabs.canCreateTab && !hasNativeMarkedText
    }

    enum RecoveryRestoreResult: Equatable {
        case restored
        case unavailable
        case exceedsEditorLimit(EditorSourceAdmission.Rejection)
    }

    func restore(_ draft: RecoveryDraft) -> RecoveryRestoreResult {
        guard canRestoreRecoveryDraft, !tabs.recoveryDrafts.contains(where: { $0.id == draft.id }) else {
            return .unavailable
        }
        // Validate only on an explicit open, before the new tab can reach TextKit.
        // The persisted snapshot remains available to the separate full-copy path.
        if let rejection = EditorSourceAdmission.rejection(for: draft.source, editing: 0) {
            return .exceedsEditorLimit(rejection)
        }
        guard appendRecoveredTab(draft) != nil else { return .unavailable }
        if let restored = tabs.recoveryDrafts.last { recovery?.enqueue(restored) }
        return .restored
    }

    @discardableResult
    func resolveTabDiscard(_ id: UUID, discard: Bool) -> Task<Void, Never>? {
        guard let request = pendingDiscard, request.id == id else { return nil }
        // Consume only the current request, including cancellation or a now-invalid approval.
        defer { pendingDiscard = nil }
        guard discard else { return nil }
        let ticket = request.ticket
        guard !hasUnconfirmedReviewedEdit, !hasExclusiveOperation, !hasNativeMarkedText,
              let draft = tabs.draftForDiscard(ticket) else {
            exitNotice = "原稿の状態が変わったため、閉じませんでした。操作をやり直してください。"
            return nil
        }
        // Reserve synchronously, before releasing the confirmation.
        isDiscarding = true
        return Task {
            defer { isDiscarding = false }
            _ = await finishDiscard([draft]) { !self.hasNativeMarkedText && self.discardConfirmedTab(ticket) }
        }
    }

    func reserveExitDiscard() -> [RecoveryDraft]? {
        guard !hasUnconfirmedReviewedEdit, !isBusy, !tabs.isComposing, !hasNativeMarkedText else { return nil }
        isDiscarding = true
        return tabs.recoveryDrafts
    }

    /// Keep editing reserved until the delegate synchronously dispatches its native decision.
    func finishExitDiscard(_ confirmed: [RecoveryDraft], reply: (Bool) -> Void) async {
        defer { isDiscarding = false }
        let ready = await finishDiscard(confirmed) {
            !self.tabs.isComposing && !self.hasNativeMarkedText && self.tabs.recoveryDrafts == confirmed
        }
        reply(ready)
    }

    private func finishDiscard(_ confirmed: [RecoveryDraft], then accept: () -> Bool) async -> Bool {
        if let notice = unconfirmedEditCloseNotice {
            exitNotice = notice
            return false
        }
        exitNotice = nil
        do {
            let copiesVerified = confirmed.allSatisfy { draft in
                // The tab identity and its recovery record have independent lifetimes.
                tabs.tabs.contains { tab in
                    verifiedCopyRevisions[tab.id] == draft.revision && tabs.recoveryDraft(for: tab.id) == draft
                }
            }
            try await recovery?.discardConfirmed(confirmed, copiesVerified: copiesVerified)
        } catch let error as DraftRecoveryStore.StoreError where error == .corruptManifest || error == .unsupportedVersion {
            exitNotice = savedMenuLanguage.title(
                "復旧記録を読み取れないため、閉じていません。未保存の各タブで「コピーを保存…」を実行し、内容を確認してから変更を破棄してください。復旧記録は残ります。",
                "Recovery records cannot be read. Save and verify a copy of each unsaved tab before discarding changes. Recovery records will be kept.",
                "ふっきゅうきろくをよめません。ほぞんしていないたぶごとにこぴーをほぞんし、なかみをかくにんしてからへんこうをすててください。きろくはのこります。")
            return false
        } catch {
            exitNotice = "復旧記録を整理できなかったため、原稿は閉じていません。もう一度お試しください。"
            return false
        }
        guard !hasUnconfirmedReviewedEdit, accept() else {
            // If the authorization no longer applies, re-stage any still-open drafts whose
            // older checkpoint may have just been removed. Never discard the new in-memory text.
            for draft in tabs.recoveryDrafts { recovery?.enqueue(draft) }
            exitNotice = unconfirmedEditCloseNotice ?? "原稿の状態が変わったため、閉じませんでした。操作をやり直してください。"
            return false
        }
        return true
    }
}
