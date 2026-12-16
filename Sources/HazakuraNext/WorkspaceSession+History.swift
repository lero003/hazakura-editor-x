import AppKit
import Foundation
import HazakuraNextCore
import HazakuraNextEditor

extension WorkspaceSession {
    struct SavedHistoryPanel: Identifiable {
        let id = UUID()
        let title: String
        let language: WorkspaceMenuLanguage
        let documentID: UUID
        let revision: UInt64
        let baselineVersion: SelectedTextFile.Version
        let key: SavedVersionHistory.DocumentKey
        weak var association: SelectedOpenAccess?
    }

    struct SavedHistoryRestore {
        let panel: SavedHistoryPanel
        let entry: SavedVersionHistory.Entry
        let comparedSource: String
        let repairRange: NSRange?
        let repairNotice: String?
    }
    var readySavedHistoryRestoreID: UUID? { pendingSavedHistoryRestore?.panel.id }

    var canRequestSavedHistory: Bool {
        guard savedVersionHistoryStore != nil, canOfferTabBarActions, let tab = tabs.selectedTab,
              !tab.isReadOnly, tab.originalSaveBaseline != nil, selectedOriginalAccess[tab.id] != nil,
              unverifiedOriginalSaves[tab.id] == nil else { return false }
        return true
    }

    func requestSavedHistory() {
        guard canRequestSavedHistory, canChangeTab, let window, window.isVisible, window.isKeyWindow,
              let tab = tabs.selectedTab, let baseline = tab.originalSaveBaseline,
              let association = selectedOriginalAccess[tab.id],
              let key = try? SavedVersionHistory.DocumentKey(exactFileURL: association.url, version: baseline.version)
        else { return }
        let language = savedMenuLanguage
        savedHistoryPanel = SavedHistoryPanel(title: Self.title(for: tab, language: language), language: language,
                                              documentID: tab.id, revision: tab.document.revision,
                                              baselineVersion: baseline.version, key: key, association: association)
    }

    func dismissSavedHistory(_ id: UUID) {
        guard savedHistoryPanel?.id == id else { return }
        savedHistoryPanel = nil
        reviewedSavedHistoryRestore = nil
    }

    func matchesSavedHistoryPanel(_ panel: SavedHistoryPanel) -> Bool {
        guard let association = panel.association, selectedOriginalAccess[panel.documentID] === association,
              !tabs.isComposing, !hasNativeMarkedText, let tab = tabs.selectedTab, tab.id == panel.documentID,
              !tab.isReadOnly, tab.document.revision == panel.revision, tab.originalSaveBaseline?.version == panel.baselineVersion,
              unverifiedOriginalSaves[tab.id] == nil else { return false }
        return true
    }

    /// The operation uses snapshots only. No source path or grant is passed to persistence or comparison.
    private func performSavedHistoryOperation<Output>(
        _ id: UUID,
        using operation: @MainActor (SavedVersionHistoryStore, SavedHistoryPanel, ScratchTabs.Tab) async throws -> Output?
    ) async throws -> Output? {
        guard activeSavedHistoryOperationID == nil, let panel = savedHistoryPanel, panel.id == id,
              let store = savedVersionHistoryStore, let owner = window, owner.isVisible,
              matchesSavedHistoryPanel(panel), let tab = tabs.selectedTab else { return nil }
        try Task.checkCancellation()
        activeSavedHistoryOperationID = id
        defer { activeSavedHistoryOperationID = nil }
        let output = try await operation(store, panel, tab)
        try Task.checkCancellation()
        guard savedHistoryPanel?.id == id, window === owner, owner.isVisible, matchesSavedHistoryPanel(panel) else { return nil }
        return output
    }

    func loadSavedHistory(_ id: UUID, earlierFiles: Bool, automatic: Bool = false) async throws -> [SavedVersionHistory.Entry]? {
        try await performSavedHistoryOperation(id) { store, panel, _ in
            if automatic { return try await store.automaticArchive.versions(for: panel.key) }
            if earlierFiles { return try await store.earlierFiles(at: panel.key) }
            return try await store.versions(for: panel.key)
        }
    }

    enum AutomaticBackupProblem { case tooLarge, failed }

    var selectedAutomaticBackupNotice: String? {
        guard writingOptions.automaticBackups, let id = tabs.selectedID,
              let issue = automaticBackupProblems[id] else { return nil }
        switch issue {
        case .tooLarge:
            return savedMenuLanguage.title(
                "前回はUTF-8で1 MiBを超えていたため、自動バックアップできませんでした。復旧用の退避状況は下部で確認できます。",
                "The last automatic backup exceeded the 1 MiB UTF-8 limit. Check the separate recovery status below.",
                "ぜんかいは UTF-8 で1 MiBをこえたため、じどうばっくあっぷできませんでした。ふっきゅうのじょうたいはしたにあります。")
        case .failed:
            return savedMenuLanguage.title("この原稿の自動バックアップに失敗しました。原本への保存と復旧用の退避は別に行われます。",
                                           "Automatic backup failed for this draft. Saving and recovery are separate.",
                                           "このげんこうのじどうばっくあっぷにしっぱいしました。ほぞんやふっきゅうとはべつです。")
        }
    }

    var automaticBackupNotice: String? {
        guard writingOptions.automaticBackups, !automaticBackupProblems.isEmpty else { return nil }
        if let selectedAutomaticBackupNotice { return selectedAutomaticBackupNotice }
        return savedMenuLanguage.title("別のタブで自動バックアップに失敗しています。各タブで詳細を確認できます。",
                                       "Automatic backup failed in another tab. Check each tab for details.",
                                       "べつのたぶでじどうばっくあっぷにしっぱいしています。")
    }

    func checkpointAutomaticBackup() async {
        guard writingOptions.automaticBackups, !Task.isCancelled, !isBusy, !tabs.isComposing,
              !hasNativeMarkedText, !hasUnconfirmedReviewedEdit, let store = savedVersionHistoryStore?.automaticArchive,
              let tab = tabs.selectedTab, tab.isDirty, !tab.isReadOnly,
              let association = selectedOriginalAccess[tab.id], let version = tab.originalSaveBaseline?.version,
              unverifiedOriginalSaves[tab.id] == nil, backedUpRevisions[tab.id] != tab.document.revision,
              let key = try? SavedVersionHistory.DocumentKey(exactFileURL: association.url, version: version) else { return }
        if tab.document.source.utf8.count > SavedVersionHistory.maximumSourceBytes {
            automaticBackupProblems[tab.id] = .tooLarge
            return
        }
        func stillCurrent() -> Bool {
            selectedOriginalAccess[tab.id] === association &&
                tabs.recoveryDraft(for: tab.id)?.revision == tab.document.revision &&
                unverifiedOriginalSaves[tab.id] == nil
        }
        do {
            _ = try await store.record(tab.document.source, for: key, at: .now)
            guard stillCurrent() else { return }
            backedUpRevisions[tab.id] = tab.document.revision
            automaticBackupProblems[tab.id] = nil
        } catch is CancellationError { } catch {
            if stillCurrent() { automaticBackupProblems[tab.id] = .failed }
        }
    }

    func recordSavedHistory(_ id: UUID) async throws -> SavedVersionHistory.Entry? {
        try await performSavedHistoryOperation(id) { store, panel, tab in
            guard let savedSource = tab.originalSaveBaseline?.source else { return nil }
            return try await store.record(savedSource, for: panel.key, at: .now)
        }
    }

    /// Removes only the confirmed record for this live panel's exact document key.
    /// Records of earlier files at this location are comparison-only.
    func removeSavedHistory(_ entryID: UUID, for panelID: UUID) async throws -> Bool? {
        try await performSavedHistoryOperation(panelID) { store, panel, _ in
            if reviewedSavedHistoryRestore?.panel.id == panelID,
               reviewedSavedHistoryRestore?.entry.id == entryID {
                reviewedSavedHistoryRestore = nil
            }
            return try await store.remove(entryID, for: panel.key)
        }
    }

    func compareSavedHistory(_ entryID: UUID, earlierFiles: Bool, automatic: Bool = false, for panelID: UUID) async throws -> LineDiff.Result? {
        guard savedHistoryPanel?.id == panelID, activeSavedHistoryOperationID == nil else { return nil }
        reviewedSavedHistoryRestore = nil
        let result: (LineDiff.Result, SavedHistoryRestore?)? = try await performSavedHistoryOperation(panelID) { store, panel, tab in
            let entries = if automatic { try await store.automaticArchive.versions(for: panel.key) }
                          else if earlierFiles { try await store.earlierFiles(at: panel.key) }
                          else { try await store.versions(for: panel.key) }
            guard savedHistoryPanel?.id == panelID, matchesSavedHistoryPanel(panel),
                  let entry = entries.first(where: { $0.id == entryID }) else { return nil }
            let source = tab.document.source
            let diff = try await LineDiff.compare(before: entry.source, after: source)
            let restore: SavedHistoryRestore?
            if !earlierFiles, case .rows = diff, EditorSourceAdmission.rejection(for: entry.source) == nil {
                let text = entry.source
                var range: NSRange?
                var notice: String?
                if let index = SelectedTextFile.firstUnsupportedControl(in: text) {
                    let line = SourceLineLookup.lineCount(in: String(text[..<index]))
                    let code = String(format: "U+%04X", text.utf8[index])
                    range = NSRange(location: index.utf16Offset(in: text), length: 1)
                    notice = panel.language.title(
                        "この版の\(line)行目に保存できない制御文字（\(code)）があります。修復用の新しいタブで確認し、取り除いてください。",
                        "Line \(line) contains an unsupported control character (\(code)). Open a new tab to review and remove it.",
                        "このはんの\(line)ぎょうめにほぞんできないせいぎょもじ（\(code)）があります。あたらしいたぶでたしかめて、とりのぞいてください。")
                }
                restore = SavedHistoryRestore(panel: panel, entry: entry, comparedSource: source,
                                              repairRange: range, repairNotice: notice)
            } else {
                restore = nil
            }
            return (diff, restore)
        }
        reviewedSavedHistoryRestore = result?.1
        return result?.0
    }

    private func currentHistoryReview(_ entryID: UUID, for panelID: UUID) -> SavedHistoryRestore? {
        guard let review = reviewedSavedHistoryRestore, review.panel.id == panelID, review.entry.id == entryID,
              savedHistoryPanel?.id == panelID, activeSavedHistoryOperationID == nil, pendingSavedHistoryRestore == nil,
              window?.isVisible == true, canEditSource, !hasUnconfirmedReviewedEdit,
              matchesSavedHistoryPanel(review.panel) else { return nil }
        return review
    }

    func canRestoreSavedHistory(_ entryID: UUID, for panelID: UUID) -> Bool {
        guard let review = currentHistoryReview(entryID, for: panelID) else { return false }
        return review.repairRange == nil
    }

    // A damaged historical version stays available byte-for-byte, without
    // inheriting the original's write grant or replacing the active draft.
    func openHistoryForRepair(_ entryID: UUID, for panelID: UUID) -> Bool {
        guard let review = currentHistoryReview(entryID, for: panelID),
              let range = review.repairRange, tabs.canCreateTab,
              let id = appendScratchTab(with: review.entry.source), let tab = tabs.selectedTab, tab.id == id else { return false }
        if let draft = tabs.recoveryDraft(for: id) { recovery?.enqueue(draft) }
        dismissSavedHistory(panelID)
        revealEditor(range, in: tab)
        fileNotice = review.repairNotice
        return true
    }

    /// Called by the separate confirmation only. The exact bytes that were compared are retained
    /// until the sheet detaches; no second lookup can substitute another entry after consent.
    func prepareSavedHistoryRestore(_ entryID: UUID, for panelID: UUID) -> Bool {
        guard canRestoreSavedHistory(entryID, for: panelID), let review = reviewedSavedHistoryRestore else { return false }
        fileNotice = nil
        prepareSourceEditor()
        pendingSavedHistoryRestore = review
        dismissSavedHistory(panelID)
        return true
    }

    func performSavedHistoryRestore(_ id: UUID, documentID: UUID, in editor: NSTextView) {
        guard let restore = pendingSavedHistoryRestore, restore.panel.id == id, restore.panel.documentID == documentID,
              let window, editor.window === window, window.isVisible, window.isKeyWindow, window.attachedSheet == nil else { return }
        func targetIsCurrent() -> Bool {
            self.window === window && editor.window === window && window.isVisible && window.isKeyWindow
                && window.attachedSheet == nil && savedHistoryPanel == nil && canEditSource && !hasUnconfirmedReviewedEdit
                && matchesSavedHistoryPanel(restore.panel) && !editor.hasMarkedText()
        }
        // Preserve the reservation while focus moves; a re-entrant observer may retire it.
        let ready = targetIsCurrent() && SourceEquality.matches(editor.string, restore.comparedSource)
            && (window.firstResponder === editor || window.makeFirstResponder(editor)) && window.firstResponder === editor
        guard pendingSavedHistoryRestore?.panel.id == id else { return }
        pendingSavedHistoryRestore = nil
        let language = restore.panel.language
        var refusal: EditorSourceAdmission.Rejection?
        guard ready, targetIsCurrent(), !isBusy,
              TextKitEditor.applyWholeDocumentEdit(in: window, documentID: documentID, expectedSource: restore.comparedSource,
                                                  replacement: restore.entry.source,
                                                  onLimitExceeded: { refusal = $0 },
                                                  stillCurrent: { targetIsCurrent() && !self.isBusy }) else {
            if let refusal {
                fileNotice = Self.editorReplacementLimitNotice(refusal, language: language)
                return
            }
            fileNotice = language.title("現在の編集面を確認できなかったため、本文を変更していません。",
                                        "The editor could not be verified. The manuscript was not changed.",
                                        "いまのへんしゅうめんをかくにんできず、ほんぶんをかえていません。")
            return
        }
        fileNotice = language.title("保存版を未保存の本文に戻しました。元に戻す操作で取り消せます。",
                                    "Restored the saved version as an unsaved edit. Use Undo to reverse it.",
                                    "ほぞんばんをみほぞんのほんぶんにもどしました。もとにもどすそうさでとりけせます。")
    }

    var hasSavedHistoryOperation: Bool {
        savedHistoryPanel != nil || activeSavedHistoryOperationID != nil || pendingSavedHistoryRestore != nil
    }

    func invalidateWindowSavedHistory() {
        savedHistoryPanel = nil
        reviewedSavedHistoryRestore = nil
        pendingSavedHistoryRestore = nil
    }
}
