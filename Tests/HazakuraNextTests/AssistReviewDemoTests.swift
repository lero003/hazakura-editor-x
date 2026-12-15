@testable import HazakuraNextAssistUI
@testable import HazakuraNext
import Testing

@MainActor
struct AssistReviewDemoTests {
    @Test func defaultInitializationCreatesOnlyAFreshInMemoryFixture() throws {
        let first = WorkspaceExtensionComposition.makeDemo()
        let second = WorkspaceExtensionComposition.makeDemo()
        let firstSession = try #require(first.session as? WorkspaceSession)
        let tab = try #require(firstSession.tabs.selectedTab)
        #expect(firstSession.tabs.tabs.count == 1)
        #expect(tab.document.id != second.session.assistSelection.document?.id)
        #expect(tab.document.revision == 0)
        #expect(tab.document.source.utf8.elementsEqual(AssistReviewDemoDelegate.source.utf8))
        #expect(tab.isReadOnly == false)
        #expect(tab.selectedFile == nil)
        #expect(tab.copyOrigin == nil)
        #expect(first.session.window == nil)
        #expect(!first.session.hasRecovery)
        #expect(first.session.recoveryUnavailable == false)
        #expect(first.session.isBusy == false)
    }
}
