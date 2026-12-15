import AppKit
import Darwin
import Foundation
@testable import HazakuraNext
import HazakuraNextCore
import Testing

@MainActor
struct WorkspaceEditRescueTests {
    @Test func rescueSavesTheProtectedNativeBytesWithAnotherTabSelected() async throws {
        let fixture = try ProtectedEdit()
        let session = fixture.session
        session.newTab()
        let siblingID = try #require(session.tabs.selectedID)
        try #require(siblingID != fixture.documentID)
        session.applyCommittedSource("別タブの原稿", to: siblingID)
        let drafts = session.tabs.recoveryDrafts
        let selection = fixture.editor.selectedRange()
        try #require(fixture.editor.window == nil)
        try #require(session.hasUnconfirmedReviewedEdit)
        #expect(session.currentEditRescueReceiptID() == nil)
        session.exitNotice = try #require(session.unconfirmedEditCloseNotice)

        session.requestEditRescueCopy()
        let request = try #require(session.saveCopyRequest)
        #expect(request.documentID == fixture.documentID)
        #expect(request.encoding == .utf8BOM)
        #expect(request.isEditRescue)
        try #require(session.prepareSaveCopyDestination(request.id))
        #expect(session.currentEditRescueReceiptID() == nil)

        let writer = WriterProbe()
        await session.writeRequestedCopy(request.id, to: destination) { source, encoding, url in
            await writer.record(source, encoding, url)
            await MainActor.run {
                #expect(session.isBusy)
                #expect(session.currentEditRescueReceiptID() == nil)
            }
        }

        #expect(await writer.calls == [WriterProbe.Call(bytes: Data(fixture.nativeSource.utf8), encoding: .utf8BOM, url: destination)])
        #expect(session.saveCopyRequest == nil)
        #expect(session.currentEditRescueReceiptID() == request.id)
        #expect(session.exitNotice == nil)
        #expect(session.fileNotice == "救出用のコピーを保存しました。元の原稿と復旧記録は変更していません。")
        #expect(session.hasUnconfirmedReviewedEdit)
        #expect(session.tabs.selectedID == siblingID)
        #expect(session.tabs.recoveryDrafts == drafts)
        let protectedModel = try #require(session.tabs.tabs.first { $0.id == fixture.documentID }?.document)
        #expect(protectedModel.source.utf8.elementsEqual(fixture.modelSource.utf8))
        #expect(protectedModel.revision == fixture.modelRevision)
        #expect(fixture.editor.string.utf8.elementsEqual(fixture.nativeSource.utf8))
        #expect(fixture.editor.selectedRange() == selection)
        #expect(session.selectedCopySaveStatus == nil)
        session.selectTab(fixture.documentID)
        #expect(session.tabs.selectedID == fixture.documentID)
        #expect(session.canSaveCopy == false)
        #expect(session.prepareTabClose() == nil)
        #expect(session.reserveExitDiscard() == nil)
        #expect(session.hasUnconfirmedReviewedEdit)
        // Protection masks ordinary copy status, so check again after clearing the fixture state.
        session.finishReviewedEditCommit(confirmed: true)
        #expect(session.selectedCopySaveStatus == nil)
        #expect(session.currentEditRescueReceiptID() == nil)
    }

    @Test func rescueRoundTripsALeadingBodyBOMThroughTheDefaultWriter() async throws {
        let fixture = try ProtectedEdit()
        let source = "\u{FEFF}" + fixture.nativeSource
        fixture.editor.string = source
        let session = fixture.session
        let drafts = session.tabs.recoveryDrafts
        let canonical = try #require(FileManager.default.temporaryDirectory.withUnsafeFileSystemRepresentation {
            $0.flatMap { Darwin.realpath($0, nil) }
        })
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
        let folder = root.appending(path: "hazakura-assist-rescue-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer {
            if folder.resolvingSymlinksInPath().path == folder.path {
                try? FileManager.default.removeItem(at: folder)
            }
        }
        let copy = folder.appending(path: "rescue.md")
        session.requestEditRescueCopy()
        let request = try #require(session.saveCopyRequest?.id)
        try #require(session.prepareSaveCopyDestination(request))
        await session.writeRequestedCopy(request, to: copy)

        let expectedBytes = Data([0xEF, 0xBB, 0xBF]) + Data(source.utf8)
        #expect(try Data(contentsOf: copy) == expectedBytes)
        let reopened = try await SelectedTextFile.read(from: copy)
        #expect(reopened.source.utf8.elementsEqual(source.utf8))
        #expect(session.hasUnconfirmedReviewedEdit)
        #expect(session.tabs.recoveryDrafts == drafts)
    }

    @Test(arguments: [RescueBlocker.adoptionInFlight, .modelComposition, .nativeComposition])
    func rescueDoesNotReserveUntilTheBlockingStateClears(_ blocker: RescueBlocker) throws {
        let fixture = try ProtectedEdit(finishAdoption: blocker != .adoptionInFlight)
        let session = fixture.session
        switch blocker {
        case .adoptionInFlight: break
        case .modelComposition:
            session.setEditorComposition(true, in: fixture.documentID)
            try #require(session.tabs.isComposing)
        case .nativeComposition:
            fixture.editor.reportsMarkedText = true
            try #require(fixture.editor.hasMarkedText())
            try #require(session.tabs.isComposing == false)
        }

        session.requestEditRescueCopy()
        #expect(session.saveCopyRequest == nil)
        #expect(session.hasUnconfirmedReviewedEdit)

        switch blocker {
        case .adoptionInFlight: session.finishReviewedEditCommit(confirmed: false)
        case .modelComposition: session.setEditorComposition(false, in: fixture.documentID)
        case .nativeComposition: fixture.editor.reportsMarkedText = false
        }
        session.requestEditRescueCopy()
        let request = try #require(session.saveCopyRequest)
        #expect(request.documentID == fixture.documentID)
        session.cancelSaveCopy(request.id)
    }

    @Test func cancelledRescueCannotWriteOrConsumeALaterRequest() async throws {
        let fixture = try ProtectedEdit()
        let session = fixture.session
        session.requestEditRescueCopy()
        let cancelled = try #require(session.saveCopyRequest?.id)
        try #require(session.prepareSaveCopyDestination(cancelled))
        session.cancelSaveCopy(cancelled)
        #expect(session.saveCopyRequest == nil)
        #expect(session.currentEditRescueReceiptID() == nil)

        session.requestEditRescueCopy()
        let retry = try #require(session.saveCopyRequest?.id)
        try #require(retry != cancelled)
        #expect(session.prepareSaveCopyDestination(cancelled) == false)
        let writer = WriterProbe()
        await session.writeRequestedCopy(cancelled, to: destination, using: { await writer.record($0, $1, $2) })

        #expect(await writer.calls.isEmpty)
        #expect(session.saveCopyRequest?.id == retry)
        #expect(session.hasUnconfirmedReviewedEdit)
        session.cancelSaveCopy(retry)
        #expect(session.currentEditRescueReceiptID() == nil)
    }

    @Test(arguments: [false, true])
    func byteDifferentNativeTextInvalidatesRescue(_ changeAfterPreparation: Bool) async throws {
        let fixture = try ProtectedEdit()
        let session = fixture.session
        let drafts = session.tabs.recoveryDrafts
        session.requestEditRescueCopy()
        let request = try #require(session.saveCopyRequest?.id)
        if changeAfterPreparation {
            try #require(session.prepareSaveCopyDestination(request))
        }
        // The display is equivalent, but the reserved document bytes are no longer the same.
        let changed = fixture.nativeSource.precomposedStringWithCanonicalMapping
        try #require(changed == fixture.nativeSource)
        try #require(changed.utf8.elementsEqual(fixture.nativeSource.utf8) == false)
        fixture.editor.string = changed
        try #require(fixture.editor.string.utf8.elementsEqual(changed.utf8))
        if !changeAfterPreparation {
            #expect(session.prepareSaveCopyDestination(request) == false)
        }
        let writer = WriterProbe()
        await session.writeRequestedCopy(request, to: destination, using: { await writer.record($0, $1, $2) })

        #expect(await writer.calls.isEmpty)
        #expect(session.hasUnconfirmedReviewedEdit)
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(fixture.editor.string.utf8.elementsEqual(changed.utf8))
    }

    @Test func replacingProtectionInvalidatesRescueEvenWithIdenticalBytes() async throws {
        let fixture = try ProtectedEdit()
        let session = fixture.session
        let receiptID = try await saveRescue(in: session)
        try #require(session.currentEditRescueReceiptID() == receiptID)
        session.requestEditRescueCopy()
        let request = try #require(session.saveCopyRequest)
        try #require(session.prepareSaveCopyDestination(request.id))

        // Simulate another adoption on the same tab and editor with the same resulting bytes.
        session.finishReviewedEditCommit(confirmed: true)
        fixture.editor.string = fixture.modelSource
        try #require(session.beginReviewedEditCommit(documentID: fixture.documentID, editor: fixture.editor,
                                               sourceBeforeEdit: fixture.modelSource))
        fixture.editor.string = fixture.nativeSource
        session.finishReviewedEditCommit(confirmed: false)
        try #require(fixture.editor.string.utf8.elementsEqual(request.source.utf8))
        try #require(session.hasUnconfirmedReviewedEdit)

        #expect(session.prepareSaveCopyDestination(request.id) == false)
        let writer = WriterProbe()
        await session.writeRequestedCopy(request.id, to: destination, using: { await writer.record($0, $1, $2) })
        #expect(await writer.calls.isEmpty)
        #expect(session.isBusy == false)
        #expect(session.currentEditRescueReceiptID() == nil)
        #expect(session.hasUnconfirmedReviewedEdit)
    }

    @Test(arguments: [false, true])
    func retainedEditorCompositionBlocksReservedRescue(_ startsAfterPreparation: Bool) async throws {
        let fixture = try ProtectedEdit()
        let session = fixture.session
        session.requestEditRescueCopy()
        let request = try #require(session.saveCopyRequest?.id)
        if startsAfterPreparation {
            try #require(session.prepareSaveCopyDestination(request))
        }

        fixture.editor.reportsMarkedText = true
        try #require(fixture.editor.hasMarkedText())
        try #require(session.tabs.isComposing == false && session.hasNativeMarkedText == false)
        if !startsAfterPreparation {
            #expect(session.prepareSaveCopyDestination(request) == false)
        }
        let writer = WriterProbe()
        await session.writeRequestedCopy(request, to: destination, using: { await writer.record($0, $1, $2) })

        #expect(await writer.calls.isEmpty)
        #expect(fixture.editor.hasMarkedText())
        #expect(fixture.editor.string.utf8.elementsEqual(fixture.nativeSource.utf8))
        #expect(session.hasUnconfirmedReviewedEdit)
    }

    @Test func failedRescuePreservesProtectionAndAllowsExplicitRetry() async throws {
        let fixture = try ProtectedEdit()
        let session = fixture.session
        let drafts = session.tabs.recoveryDrafts
        session.requestEditRescueCopy()
        let request = try #require(session.saveCopyRequest?.id)
        try #require(session.prepareSaveCopyDestination(request))
        let writer = WriterProbe()
        await session.writeRequestedCopy(request, to: destination) { source, encoding, url in
            await writer.record(source, encoding, url)
            throw SelectedTextCopyWriter.WriteError.alreadyExists
        }

        #expect(await writer.calls.count == 1)
        #expect(session.saveCopyRequest == nil)
        #expect(session.currentEditRescueReceiptID() == nil)
        #expect(session.fileNotice != nil)
        #expect(session.hasUnconfirmedReviewedEdit)
        #expect(session.prepareTabClose() == nil)
        #expect(session.tabs.selectedID == fixture.documentID)
        #expect(session.tabs.selectedTab?.document.revision == fixture.modelRevision)
        #expect(session.tabs.selectedTab?.document.source.utf8.elementsEqual(fixture.modelSource.utf8) == true)
        #expect(session.tabs.recoveryDrafts == drafts)
        #expect(fixture.editor.string.utf8.elementsEqual(fixture.nativeSource.utf8))

        session.requestEditRescueCopy()
        let retry = try #require(session.saveCopyRequest?.id)
        #expect(retry != request)
        session.cancelSaveCopy(retry)
    }

    @Test func receiptIsOnlyUsableWhileIdleAndWithoutModelOrRetainedEditorComposition() async throws {
        let fixture = try ProtectedEdit(dirtyModel: false)
        let session = fixture.session
        let receiptID = try await saveRescue(in: session)
        try #require(session.currentEditRescueReceiptID() == receiptID)

        session.requestOpen()
        let openID = try #require(session.openRequest)
        try #require(session.isBusy)
        #expect(session.currentEditRescueReceiptID() == nil)
        #expect(session.closeAfterEditRescue(receiptID) == false)
        session.cancelOpen(openID)
        try #require(session.isBusy == false)
        #expect(session.currentEditRescueReceiptID() == receiptID)

        session.setEditorComposition(true, in: fixture.documentID)
        try #require(session.tabs.isComposing)
        #expect(session.currentEditRescueReceiptID() == nil)
        #expect(session.closeAfterEditRescue(receiptID) == false)
        session.setEditorComposition(false, in: fixture.documentID)
        #expect(session.currentEditRescueReceiptID() == receiptID)

        fixture.editor.reportsMarkedText = true
        try #require(fixture.editor.hasMarkedText())
        try #require(session.tabs.isComposing == false && session.hasNativeMarkedText == false)
        #expect(session.currentEditRescueReceiptID() == nil)
        #expect(session.closeAfterEditRescue(receiptID) == false)
        #expect(fixture.editor.hasMarkedText())
        fixture.editor.reportsMarkedText = false
        #expect(session.currentEditRescueReceiptID() == receiptID)
        #expect(session.hasUnconfirmedReviewedEdit)
        #expect(session.tabs.selectedID == fixture.documentID)
        #expect(session.pendingDiscard == nil)
    }

    @Test func onlyTheLatestSuccessfulRescueCanMatchTheRetainedBytes() async throws {
        let fixture = try ProtectedEdit(dirtyModel: false)
        let session = fixture.session
        let first = try await saveRescue(in: session)
        try #require(session.currentEditRescueReceiptID() == first)

        let changed = fixture.nativeSource.precomposedStringWithCanonicalMapping
        try #require(changed == fixture.nativeSource)
        try #require(changed.utf8.elementsEqual(fixture.nativeSource.utf8) == false)
        fixture.editor.string = changed
        try #require(fixture.editor.string.utf8.elementsEqual(changed.utf8))
        #expect(session.currentEditRescueReceiptID() == nil)
        #expect(session.closeAfterEditRescue(first) == false)
        #expect(session.tabs.selectedID == fixture.documentID)
        #expect(fixture.editor.string.utf8.elementsEqual(changed.utf8))

        let newest = try await saveRescue(in: session)
        try #require(newest != first)
        #expect(session.currentEditRescueReceiptID() == newest)

        fixture.editor.string = fixture.nativeSource
        try #require(fixture.editor.string.utf8.elementsEqual(fixture.nativeSource.utf8))
        #expect(session.currentEditRescueReceiptID() == nil)
        #expect(session.hasUnconfirmedReviewedEdit)
    }

    @Test func rescueDoesNotCertifyBytesThatChangeDuringTheWrite() async throws {
        let fixture = try ProtectedEdit()
        let session = fixture.session
        let editor = fixture.editor
        let changed = fixture.nativeSource + "追記"
        session.requestEditRescueCopy()
        let request = try #require(session.saveCopyRequest)
        try #require(session.prepareSaveCopyDestination(request.id))

        let writer = WriterProbe()
        await session.writeRequestedCopy(request.id, to: destination) { source, encoding, url in
            await writer.record(source, encoding, url)
            // Change the retained buffer before the successful writer return.
            await MainActor.run { editor.string = changed }
        }

        #expect(await writer.calls == [WriterProbe.Call(bytes: Data(fixture.nativeSource.utf8), encoding: .utf8BOM, url: destination)])
        #expect(editor.string.utf8.elementsEqual(changed.utf8))
        #expect(session.isBusy == false)
        #expect(session.currentEditRescueReceiptID() == nil)
        #expect(session.hasUnconfirmedReviewedEdit)
    }

    @Test func lateWriterSuccessCannotCertifyAReplacementProtectionWithTheSameBytes() async throws {
        let fixture = try ProtectedEdit()
        let session = fixture.session
        let editor = fixture.editor
        let documentID = fixture.documentID
        let before = fixture.modelSource
        let rescued = fixture.nativeSource
        session.requestEditRescueCopy()
        let request = try #require(session.saveCopyRequest)
        try #require(session.prepareSaveCopyDestination(request.id))

        let writer = WriterProbe()
        await session.writeRequestedCopy(request.id, to: destination) { source, encoding, url in
            await writer.record(source, encoding, url)
            try await MainActor.run {
                session.finishReviewedEditCommit(confirmed: true)
                editor.string = before
                try #require(session.beginReviewedEditCommit(documentID: documentID, editor: editor, sourceBeforeEdit: before))
                editor.string = rescued
                session.finishReviewedEditCommit(confirmed: false)
            }
        }

        #expect(await writer.calls == [.init(bytes: Data(rescued.utf8), encoding: .utf8BOM, url: destination)])
        #expect(editor.string.utf8.elementsEqual(rescued.utf8))
        #expect(session.fileNotice == "救出用のコピーを保存しました。元の原稿と復旧記録は変更していません。")
        #expect(session.currentEditRescueReceiptID() == nil)
        #expect(session.hasUnconfirmedReviewedEdit)
    }

    @Test func ordinaryCopyDoesNotCreateARescueReceiptEvenWithMatchingBytes() async throws {
        let fixture = try ProtectedEdit()
        let session = fixture.session
        session.newTab()
        let siblingID = try #require(session.tabs.selectedID)
        try #require(siblingID != fixture.documentID)
        session.applyCommittedSource(fixture.nativeSource, to: siblingID)

        session.requestSaveCopy(encoding: .utf8BOM)
        let request = try #require(session.saveCopyRequest)
        #expect(request.isEditRescue == false)
        try #require(session.prepareSaveCopyDestination(request.id))
        let writer = WriterProbe()
        await session.writeRequestedCopy(request.id, to: destination, using: { await writer.record($0, $1, $2) })

        #expect(await writer.calls == [WriterProbe.Call(bytes: Data(fixture.nativeSource.utf8), encoding: .utf8BOM, url: destination)])
        #expect(session.selectedCopySaveStatus == .currentRevision)
        #expect(session.currentEditRescueReceiptID() == nil)
        #expect(session.hasUnconfirmedReviewedEdit)
    }

    @Test func cancellingRescueClosePreservesTheTabProtectionAndReceipt() async throws {
        let fixture = try ProtectedEdit(dirtyModel: false)
        let session = fixture.session
        let receiptID = try await saveRescue(in: session)
        let presentedID = try #require(session.currentEditRescueReceiptID())
        try #require(presentedID == receiptID)
        try #require(session.hasUnconfirmedReviewedEdit)

        #expect(session.completeEditRescueCloseConfirmation(presentedID, approved: false) == false)

        #expect(session.tabs.tabs.map(\.id) == [fixture.documentID])
        #expect(session.tabs.selectedID == fixture.documentID)
        #expect(session.hasUnconfirmedReviewedEdit)
        #expect(session.currentEditRescueReceiptID() == presentedID)
        #expect(session.pendingDiscard == nil)
        #expect(fixture.editor.string.utf8.elementsEqual(fixture.nativeSource.utf8))
    }

    @Test func approvingStaleRescueDoesNotCloseAndFreshApprovalClosesOnlyTheProtectedTab() async throws {
        let fixture = try ProtectedEdit(dirtyModel: false)
        let session = fixture.session
        try #require(fixture.modelRevision == 0)
        try #require(fixture.nativeSource.utf8.elementsEqual(fixture.modelSource.utf8) == false)
        session.newTab()
        let siblingID = try #require(session.tabs.selectedID)
        try #require(siblingID != fixture.documentID)
        let siblingSource = "別タブの未保存原稿\r\nか\u{3099}"
        session.applyCommittedSource(siblingSource, to: siblingID)
        let siblingDraft = try #require(session.tabs.recoveryDraft(for: siblingID))
        let originalTabIDs = session.tabs.tabs.map(\.id)

        let firstReceiptID = try await saveRescue(in: session)
        let presentedID = try #require(session.currentEditRescueReceiptID())
        try #require(presentedID == firstReceiptID)
        // A second successful copy of the same bytes supersedes the receipt shown by the first prompt.
        let latestReceiptID = try await saveRescue(in: session)
        try #require(presentedID != latestReceiptID)
        try #require(session.currentEditRescueReceiptID() == latestReceiptID)

        #expect(session.completeEditRescueCloseConfirmation(UUID(), approved: true) == false)
        #expect(session.completeEditRescueCloseConfirmation(presentedID, approved: true) == false)
        #expect(session.tabs.tabs.map(\.id) == originalTabIDs)
        #expect(session.tabs.selectedID == siblingID)
        #expect(session.hasUnconfirmedReviewedEdit)
        #expect(session.currentEditRescueReceiptID() == latestReceiptID)
        #expect(session.pendingDiscard == nil)
        #expect(fixture.editor.string.utf8.elementsEqual(fixture.nativeSource.utf8))

        let newlyPresentedID = try #require(session.currentEditRescueReceiptID())
        try #require(newlyPresentedID == latestReceiptID)
        #expect(session.completeEditRescueCloseConfirmation(newlyPresentedID, approved: true))
        #expect(session.tabs.tabs.map(\.id) == [siblingID])
        #expect(session.tabs.selectedID == siblingID)
        #expect(session.pendingDiscard == nil)
        #expect(session.hasUnconfirmedReviewedEdit == false)
        #expect(session.currentEditRescueReceiptID() == nil)

        #expect(session.completeEditRescueCloseConfirmation(newlyPresentedID, approved: true) == false)
        let remainingDraft = try #require(session.tabs.recoveryDraft(for: siblingID))
        #expect(remainingDraft.id == siblingDraft.id)
        #expect(remainingDraft.revision == siblingDraft.revision)
        #expect(remainingDraft.source.utf8.elementsEqual(siblingSource.utf8))
        #expect(session.tabs.tabs.map(\.id) == [siblingID])
    }

    @Test func dirtyModelNeedsItsExactBytesRescuedWhenThereIsNoRecoveryCheckpoint() async throws {
        let fixture = try ProtectedEdit()
        let session = fixture.session
        try #require(session.recovery == nil)
        // The committed model looks the same, but its exact UTF-8 is not in the first copy.
        let modelSource = fixture.nativeSource.precomposedStringWithCanonicalMapping
        try #require(modelSource == fixture.nativeSource)
        try #require(modelSource.utf8.elementsEqual(fixture.nativeSource.utf8) == false)
        session.applyCommittedSource(modelSource, to: fixture.documentID)
        let draft = try #require(session.tabs.recoveryDraft(for: fixture.documentID))
        try #require(draft.source.utf8.elementsEqual(modelSource.utf8))

        let divergentID = try await saveRescue(in: session)
        try #require(session.currentEditRescueReceiptID() == divergentID)

        #expect(session.closeAfterEditRescue(divergentID) == false)
        #expect(session.hasUnconfirmedReviewedEdit)
        #expect(session.currentEditRescueReceiptID() == divergentID)
        #expect(session.tabs.selectedID == fixture.documentID)
        #expect(session.pendingDiscard == nil)
        let retained = try #require(session.tabs.recoveryDraft(for: fixture.documentID))
        #expect(retained.id == draft.id)
        #expect(retained.revision == draft.revision)
        #expect(retained.source.utf8.elementsEqual(modelSource.utf8))
        #expect(fixture.editor.string.utf8.elementsEqual(fixture.nativeSource.utf8))

        fixture.editor.string = modelSource
        try #require(fixture.editor.string.utf8.elementsEqual(modelSource.utf8))
        #expect(session.closeAfterEditRescue(divergentID) == false)
        let matchingID = try await saveRescue(in: session)
        try #require(matchingID != divergentID)
        try #require(session.currentEditRescueReceiptID() == matchingID)

        #expect(session.closeAfterEditRescue(matchingID))
        #expect(session.tabs.tabs.isEmpty)
        #expect(session.tabs.selectedID == nil)
        #expect(session.pendingDiscard == nil)
        #expect(session.hasUnconfirmedReviewedEdit == false)
        #expect(session.currentEditRescueReceiptID() == nil)
    }

    private func saveRescue(in session: WorkspaceSession) async throws -> UUID {
        session.requestEditRescueCopy()
        let id = try #require(session.saveCopyRequest?.id)
        try #require(session.prepareSaveCopyDestination(id))
        await session.writeRequestedCopy(id, to: destination) { _, _, _ in }
        return id
    }

    enum RescueBlocker: Sendable {
        case adoptionInFlight, modelComposition, nativeComposition
    }

    private let destination = URL(fileURLWithPath: "/synthetic/rescue.md")

    // Inject the missed commit notification without a window, picker or actual IME session.
    @MainActor
    private struct ProtectedEdit {
        let session: WorkspaceSession
        let documentID: UUID
        let modelSource: String
        let nativeSource = "冒頭\r\nか\u{3099}🌸\r中段\n末尾"
        let modelRevision: UInt64
        let editor: NativeEditor

        init(finishAdoption: Bool = true, dirtyModel: Bool = true) throws {
            let editor = NativeEditor(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
            let modelSource = "採用前の原稿\r\n"
            let session = WorkspaceSession(source: dirtyModel ? "初稿" : modelSource)
            let documentID = try #require(session.tabs.selectedID)
            if dirtyModel { session.applyCommittedSource(modelSource, to: documentID) }
            modelRevision = try #require(session.tabs.selectedTab?.document.revision)
            self.session = session
            self.documentID = documentID
            self.modelSource = modelSource
            self.editor = editor

            editor.string = modelSource
            try #require(session.beginReviewedEditCommit(documentID: documentID, editor: editor, sourceBeforeEdit: modelSource))
            editor.string = nativeSource
            editor.setSelectedRange(NSRange(location: 0, length: 2))
            if finishAdoption { session.finishReviewedEditCommit(confirmed: false) }
        }
    }

    @MainActor
    private final class NativeEditor: NSTextView {
        var reportsMarkedText = false

        override func hasMarkedText() -> Bool { reportsMarkedText }
    }

    private actor WriterProbe {
        struct Call: Equatable, Sendable {
            let bytes: Data
            let encoding: SelectedTextFile.Encoding
            let url: URL
        }

        private(set) var calls: [Call] = []

        func record(_ source: String, _ encoding: SelectedTextFile.Encoding, _ url: URL) {
            calls.append(.init(bytes: Data(source.utf8), encoding: encoding, url: url))
        }
    }
}
