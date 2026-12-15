import AppKit
import HazakuraNextAssist
import HazakuraNextCore
import SwiftUI

@MainActor
package protocol AssistWorkspaceHost: AnyObject {
    var window: NSWindow? { get }
    var assistSelection: AssistSelectionSnapshot { get }
    var assistTargetTitle: String { get }
    var hasRecovery: Bool { get }
    var recoveryUnavailable: Bool { get }
    var isBusy: Bool { get }
    var canEditSource: Bool { get }
    var hasUnconfirmedReviewedEdit: Bool { get }
    var savedMenuLanguage: WorkspaceMenuLanguage { get }
    var assistIsEnabled: Bool { get }
    var assistCoreAIIsEnabled: Bool { get }
    var assistDiffIsExpanded: Bool { get }
    var assistSystemCoordinator: AssistGenerationCoordinator? { get }
    var assistSystemNotice: String? { get set }

    func assistEditLimitNotice(_ rejection: EditorSourceAdmission.Rejection) -> String
    func registerAssistReview(_ handoff: AssistReviewHandoff)
    func releaseAssistReview(_ handoff: AssistReviewHandoff)
    func prepareReviewedEdit(origin: ReviewedEditOrigin, expectedEditor: NSTextView?) throws -> ReviewedEditContext
    func recordAppliedAssist(_ receipt: AssistNativeReview.Receipt)
}

extension EnvironmentValues {
    @Entry package var assistReviewPaper = Color(red: 250.0 / 255, green: 249.0 / 255, blue: 245.0 / 255)
}

@MainActor
package protocol AssistDemoHost: AssistWorkspaceHost {
    var window: NSWindow? { get set }
    func setDemoComposing(_ composing: Bool, documentID: UUID)
    func applyCommittedSource(_ source: String, to id: UUID)
}
