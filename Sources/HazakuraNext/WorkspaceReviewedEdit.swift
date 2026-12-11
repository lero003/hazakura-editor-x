import AppKit
import HazakuraNextCore
import HazakuraNextEditor

extension WorkspaceSession {
    func prepareReviewedEdit(origin: ReviewedEditOrigin, expectedEditor: NSTextView?) throws -> ReviewedEditContext {
        // The fixture must never reach a recovery store. A workspace must already have its own
        // normal recovery queue; the reviewed edit does not open or manage that store.
        let recoveryMatches = switch origin {
        case .syntheticFixture: recovery == nil
        case .workspace: recovery != nil
        }
        guard !self.recoveryUnavailable, recoveryMatches,
              let window = self.window, let tab = self.tabs.selectedTab,
              let editor = window.firstResponder as? NSTextView,
              expectedEditor == nil || editor === expectedEditor else { throw ReviewedEditError.editorUnavailable }

        func sameEditingContext() -> Bool {
            self.window === window &&
                window.isKeyWindow && window.attachedSheet == nil && window.firstResponder === editor &&
                editor.window === window && !self.isBusy && self.canEditSource && !self.tabs.isComposing &&
                self.tabs.selectedID == tab.id && self.tabs.selectedTab?.isReadOnly == false
        }

        func confirmedEditorSource() -> String? {
            guard sameEditingContext(), let text = TextKitEditor.captureReviewedEdit(in: window, documentID: tab.id),
                  sameEditingContext() else { return nil }
            return text
        }

        guard let source = confirmedEditorSource() else { throw ReviewedEditError.editorUnavailable }
        return ReviewedEditContext(source: source) { edit in
            guard sameEditingContext(), edit.documentID == tab.id,
                  self.tabs.selectedTab?.document.revision == edit.revision else {
                throw ReviewedEditError.editorUnavailable
            }
            let protectsWorkspace = origin == .workspace
            if protectsWorkspace {
                guard self.beginReviewedEditCommit(documentID: edit.documentID, editor: editor, sourceBeforeEdit: source) else {
                    throw ReviewedEditError.editorUnavailable
                }
            }
            var confirmed = false
            var limitRejection: EditorSourceAdmission.Rejection?
            defer { if protectsWorkspace { self.finishReviewedEditCommit(confirmed: confirmed) } }
            guard TextKitEditor.applyReviewedEdit(in: window, documentID: edit.documentID, expectedSource: source,
                                                 selection: edit.selection, replacement: edit.replacement,
                                                 resultingSource: edit.resultingSource,
                                                 onLimitExceeded: { limitRejection = $0 }, stillCurrent: {
                sameEditingContext() && self.tabs.selectedTab?.document.revision == edit.revision
            }) else {
                // On refusal, exact unchanged bytes are sufficient even if focus moved.
                if protectsWorkspace, let model = self.tabs.tabs.first(where: { $0.id == edit.documentID })?.document {
                    confirmed = !editor.hasMarkedText() && editor.string.utf8.elementsEqual(source.utf8) &&
                        model.revision == edit.revision && model.source.utf8.elementsEqual(source.utf8)
                }
                if let limitRejection { throw ReviewedEditError.exceedsEditorLimit(limitRejection) }
                throw ReviewedEditError.nativeRefused
            }

            guard let native = confirmedEditorSource(), native.utf8.elementsEqual(edit.resultingSource.utf8),
                  let model = self.tabs.selectedTab?.document else { throw ReviewedEditError.commitNotConfirmed }
            let confirmation: ReviewedEditConfirmation
            if model.revision == edit.revision, model.source.utf8.elementsEqual(source.utf8) {
                guard origin == .syntheticFixture else { throw ReviewedEditError.commitNotConfirmed }
                // Only in the memory-only demo, reconcile an unchanged model with the verified
                // native buffer. Do not perform another replacement or Undo automatically.
                self.applyCommittedSource(native, to: edit.documentID)
                guard let checked = confirmedEditorSource(), checked.utf8.elementsEqual(native.utf8) else {
                    throw ReviewedEditError.commitNotConfirmed
                }
                confirmation = .reconciledFromEditor
            } else {
                confirmation = .nativeCallback
            }

            guard let committed = self.tabs.selectedTab?.document,
                  committed.id == edit.documentID, committed.revision > edit.revision,
                  committed.revision - edit.revision == 1, committed.source.utf8.elementsEqual(native.utf8) else {
                throw ReviewedEditError.commitNotConfirmed
            }
            confirmed = true
            return (committed.revision, confirmation)
        }
    }
}
