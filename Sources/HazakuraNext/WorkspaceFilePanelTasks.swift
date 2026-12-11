import AppKit
import SwiftUI

struct WorkspaceFilePanelTasks: ViewModifier {
    let session: WorkspaceSession
    let panels: WorkspaceFilePanels

    func body(content: Content) -> some View {
        let openID = session.openRequest
        let systemDocumentID = session.systemDocumentRequestID
        let folderID = session.folderCatalogRequest
        let quickOpenID = session.readyQuickOpenSelectionID
        let canReceiveSidebarTrash = folderID.map { session.canReceiveSidebarTrashSelection($0) } ?? false
        let folderOpening = session.folderEntryOpening
        let folderOpeningID = folderOpening?.hasStarted == true ? folderOpening?.id : nil
        let firstSaveID = session.firstSaveRequest?.id
        let saveID = session.saveCopyRequest?.id
        let exportID = session.exportPickerID
        let compareID = session.comparisonRequestID
        let tabComparisonID = session.tabComparisonRequestID
        let imagePreviewID = session.imagePreviewRequest?.id
        return content
            .task(id: imagePreviewID) {
                if let imagePreviewID { await panels.presentImagePreview(imagePreviewID) }
            }
            .task(id: openID) {
                if let openID { await panels.presentRequestedOpen(openID) }
            }
            .task(id: systemDocumentID) {
                if let systemDocumentID { await session.readSystemDocuments(systemDocumentID) }
            }
            .task(id: folderID) {
                if let folderID { await panels.presentFolderOperation(folderID) }
            }
            .task(id: folderOpeningID) {
                if let folderOpeningID { await panels.presentFolderEntry(folderOpeningID) }
            }
            .task(id: quickOpenID) {
                if let quickOpenID { await session.openQuickOpenSelection(quickOpenID) }
            }
            .task(id: firstSaveID) {
                if let firstSaveID { await panels.saveToNewFile(firstSaveID) }
            }
            .task(id: saveID) {
                if let saveID { await panels.presentCopySave(saveID) }
            }
            .task(id: panels.rescueClosePromptID) { [id = panels.rescueClosePromptID] in
                if let id { await panels.confirmEditRescueCloseRequest(id) }
            }
            .task(id: exportID) {
                if let exportID { await panels.presentExport(exportID) }
            }
            .task(id: compareID) {
                if let compareID { await panels.presentOriginalComparison(compareID) }
            }
            .task(id: tabComparisonID) {
                if let tabComparisonID { await session.readTabComparison(tabComparisonID) }
            }
            .onChange(of: canReceiveSidebarTrash) { panels.dismissStaleSidebarTrashPrompt() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notice in
                if let window = notice.object as? NSWindow { panels.didChangeKeyWindow(window) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                panels.dismissSidebarTrash()
            }
            .onDisappear { panels.workspaceDidDisappear() }
    }
}
