import Foundation

extension WorkspaceSession {
    struct OperationExclusions: OptionSet {
        let rawValue: UInt8
        static let comparisonReport = Self(rawValue: 1 << 0)
        static let systemDocumentOpen = Self(rawValue: 1 << 1)
        static let markdownPreview = Self(rawValue: 1 << 2)
        static let sourceSearch = Self(rawValue: 1 << 3)
    }

    var isBusy: Bool { pendingDiscard != nil || hasExclusiveOperation }
    var hasExclusiveOperation: Bool { hasExclusiveOperation(excluding: []) }

    var isBusyForApplicationQuit: Bool {
        // A clean session can abandon an OS-initiated read. Dirty tabs must
        // still wait for the read slot before entering the usual exit confirmation.
        guard hasSystemDocumentOpenOperation, !tabs.tabs.contains(where: \.isDirty) else { return isBusy }
        return pendingDiscard != nil || hasExclusiveOperation(excluding: .systemDocumentOpen)
    }

    func hasExclusiveOperation(excluding exclusions: OperationExclusions) -> Bool {
        let ignoredPresentationID = exclusions.contains(.markdownPreview) ? markdownPreview?.id : nil
        let ignoredSearchID = exclusions.contains(.sourceSearch) ? sourceSearchRequest?.id : nil
        return hasFileOpenOperation || (!exclusions.contains(.systemDocumentOpen) && hasSystemDocumentOpenOperation)
            || hasFolderCatalogOperation || hasQuickOpenOperation
            || hasOriginalOrFirstSave || saveCopyRequest != nil || exportRequest != nil
            || hasImagePreviewOperation || hasSavedHistoryOperation
            || hasOriginalComparisonRead || hasTabComparisonOperation
            || (!exclusions.contains(.comparisonReport) && comparisonReport != nil)
            || presentation?.id != (ignoredPresentationID ?? ignoredSearchID) || isLoadingWorkspaceBook
            || writingExtension?.hasPresentedSheet == true || isDiscarding || hasSourceReplacementReservation
    }

    var canEditSource: Bool {
        !isDiscarding && !hasFolderCatalogOperation && !hasQuickOpenOperation
            && saveCopyRequest == nil && exportRequest == nil && !hasOriginalComparisonRead && comparisonReport == nil
            && !isLoadingWorkspaceBook && presentation?.blocksSourceEditing != true
            && writingExtension?.hasPresentedSheet != true
    }

    /// The view releases its presentations. In-flight file operations still own their
    /// cancellation reservations, and AppKit panels are closed by their presenter.
    func workspaceViewDidDisappear() {
        if let id = openRequest { cancelOpen(id) }
        clearFolderCatalog()
        dismissWorkspaceComparisons()
        workspaceDocumentsLayoutChanged(width: nil)
        workspacePreviewLayoutChanged(width: nil)
        cancelSourceNavigation()
        if let id = presentation?.id { dismissWorkspacePresentation(id) }
        writingExtension?.dismissPresentedSheets()
        if let id = exportRequest?.id { cancelExport(id) }
    }
}
