import AppKit
import Foundation
import HazakuraNextCore
import HazakuraNextEditor

extension WorkspaceSession {
    struct EditRescueReceipt {
        let id: UUID
        let source: String
    }

    struct ReviewedEditCommit {
        let id = UUID()
        let documentID: UUID
        let sourceBeforeEdit: String
        // Keep the exact buffer alive if focus changes or its view is removed.
        let editor: NSTextView
        var isApplying = true
        var rescueReceipt: EditRescueReceipt?
    }
    var hasUnconfirmedReviewedEdit: Bool { reviewedEditCommit != nil }
    var canOfferEditRescue: Bool { reviewedEditCommit?.isApplying == false && !isBusy && !tabs.isComposing }
    var hasEditRescueReceipt: Bool { reviewedEditCommit?.rescueReceipt != nil }
    var editRescueTargetTitle: String? {
        guard let id = reviewedEditCommit?.documentID, let tab = tabs.tabs.first(where: { $0.id == id }) else { return nil }
        return Self.title(for: tab)
    }
    var unconfirmedEditCloseNotice: String? {
        hasUnconfirmedReviewedEdit ? "編集後の本文をまだ確認できないため、閉じられません。対象の原稿に戻り、元に戻す操作をお試しください。" : nil
    }

    func beginReviewedEditCommit(documentID: UUID, editor: NSTextView, sourceBeforeEdit: String) -> Bool {
        guard reviewedEditCommit == nil else { return false }
        reviewedEditCommit = ReviewedEditCommit(documentID: documentID, sourceBeforeEdit: sourceBeforeEdit, editor: editor)
        return true
    }

    func finishReviewedEditCommit(confirmed: Bool) {
        if confirmed {
            reviewedEditCommit = nil
        } else {
            reviewedEditCommit?.isApplying = false
        }
    }

    func resolveReviewedEditCommitIfMatching(source: String, documentID: UUID) {
        guard let commit = reviewedEditCommit, !commit.isApplying, commit.documentID == documentID,
              let window, commit.editor.window === window, window.firstResponder === commit.editor,
              !commit.editor.hasMarkedText(), !tabs.isComposing, tabs.selectedID == documentID,
              let model = tabs.selectedTab?.document,
              source.utf8.elementsEqual(commit.sourceBeforeEdit.utf8),
              commit.editor.string.utf8.elementsEqual(source.utf8), model.source.utf8.elementsEqual(source.utf8) else { return }
        if exitNotice == unconfirmedEditCloseNotice { exitNotice = nil }
        reviewedEditCommit = nil
    }
}
