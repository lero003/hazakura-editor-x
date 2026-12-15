import Foundation

package struct ReviewedEdit {
    package let documentID: UUID
    package let revision: UInt64
    package let selection: NSRange
    package let replacement: String
    package let resultingSource: String

    package init(documentID: UUID, revision: UInt64, selection: NSRange, replacement: String, resultingSource: String) {
        self.documentID = documentID
        self.revision = revision
        self.selection = selection
        self.replacement = replacement
        self.resultingSource = resultingSource
    }
}

package enum ReviewedEditOrigin: Equatable { case syntheticFixture, workspace }
package enum ReviewedEditConfirmation: Equatable { case nativeCallback, reconciledFromEditor }
package enum ReviewedEditError: Error, Equatable {
    case editorUnavailable, nativeRefused, commitNotConfirmed
    case exceedsEditorLimit(EditorSourceAdmission.Rejection)
}

package struct ReviewedEditContext {
    package let source: String
    package let apply: @MainActor (ReviewedEdit) throws -> (revision: UInt64, confirmation: ReviewedEditConfirmation)

    package init(source: String,
                 apply: @escaping @MainActor (ReviewedEdit) throws -> (revision: UInt64, confirmation: ReviewedEditConfirmation)) {
        self.source = source
        self.apply = apply
    }
}
