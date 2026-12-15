import AppKit
import HazakuraNextCore
import HazakuraNextAssist

/// One native edit for a reviewed candidate, shared by the normal workspace and the isolated demo.
@MainActor
package enum AssistNativeReview {
    /// Identifies the adoption context, not the inference backend.
    package typealias Origin = ReviewedEditOrigin
    package typealias Confirmation = ReviewedEditConfirmation
    package typealias ApplyError = ReviewedEditError

    /// Evidence of an observed edit, not a permission to replay it. The caller holds it in memory.
    package struct Receipt {
        package let reviewID: UUID
        package let origin: Origin
        package let documentID: UUID
        package let appliedRevision: UInt64
        package let confirmation: Confirmation
        package let selection: NSRange
        package let before: String
        package let after: String
        package let rows: [LineDiff.Row]
    }

    package static func approve(reviewID: UUID, flow: AssistProposalFlow, session: any AssistWorkspaceHost, origin: Origin,
                        expectedEditor: NSTextView? = nil) throws -> Receipt {
        guard let review = flow.review, review.id == reviewID else { throw AssistProposalFlow.FlowError.inactive }
        defer { flow.discardReview(id: reviewID) }
        let context = try session.prepareReviewedEdit(origin: origin, expectedEditor: expectedEditor)
        var receipt: Receipt?
        try flow.approve(reviewID: reviewID, snapshot: session.assistSelection, editorSource: context.source) { edit in
            let applied = try context.apply(edit)
            receipt = Receipt(reviewID: review.id, origin: origin, documentID: edit.documentID,
                              appliedRevision: applied.revision, confirmation: applied.confirmation,
                              selection: edit.selection, before: review.before, after: review.after, rows: review.rows)
        }
        guard let receipt else { throw ApplyError.commitNotConfirmed }
        if origin == .workspace { session.recordAppliedAssist(receipt) }
        return receipt
    }
}
