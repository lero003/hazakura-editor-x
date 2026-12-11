import AppKit
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI
import UniformTypeIdentifiers

struct WorkspaceSheets: ViewModifier {
    let session: WorkspaceSession
    let panels: WorkspaceFilePanels
    @Binding var editorTextSize: Double
    @Binding var previewPoints: Double?
    @Binding var workspacePoints: Double
    let previewTextSize: Double

    func body(content: Content) -> some View {
        let primary = sheetPresentation
        let epubMetadataID = session.epubMetadataRequestID
        let extensionSheet = session.writingExtension?.sheet
        return content
            .modifier(WorkspaceFolderSheets(session: session))
            .modifier(WorkspaceDocumentSheets(session: session))
            .sheet(item: Binding(get: { sheetPresentation }, set: { request in
                if request == nil, let primary { session.dismissWorkspacePresentation(primary.id) }
            })) { presentation in
                primarySheet(presentation)
                    .hazakuraSheet(choice: session.paletteChoice)
            }
            .sheet(item: Binding(get: {
                session.epubMetadataRequestID == nil ? nil : session.exportRequest
            }, set: { request in
                if request == nil, let epubMetadataID { session.dismissEPUBMetadata(epubMetadataID) }
            })) { request in
                EPUBMetadataSheet(language: request.language,
                                  accept: { session.confirmEPUBMetadata(request.id, metadata: $0, cover: $1) },
                                  cancel: { session.cancelEPUBMetadata(request.id) },
                                  isCurrent: { session.epubMetadataRequestID == request.id })
                    .hazakuraSheet(choice: session.paletteChoice)
            }
            .sheet(item: Binding(get: { session.writingExtension?.sheet }, set: { sheet in
                if sheet == nil { extensionSheet?.dismiss() }
            })) { sheet in
                WorkspaceExtensionSheetContent(sheet: sheet)
                    .hazakuraSheet(choice: session.paletteChoice)
            }
    }

    private var sheetPresentation: WorkspaceSession.Presentation? {
        switch session.presentation {
        case .markdown, .sourceSearch, nil: nil
        default: session.presentation
        }
    }

    @ViewBuilder
    private func primarySheet(_ presentation: WorkspaceSession.Presentation) -> some View {
        switch presentation {
        case .lineJump(let request):
            SourceLineJumpView(title: request.title, language: session.savedMenuLanguage,
                               hasMarkedText: { session.lineJumpHasMarkedText },
                               move: { session.confirmLineJump(request.id, line: $0) },
                               cancel: { session.cancelLineJump(request.id) })
        case .headingJump(let request):
            SourceHeadingJumpView(session: session, request: request)
        case .okf(let request):
            OKFWorkspaceView(request: request, close: { session.dismissWorkspacePresentation(request.id) }, open: { url in
                guard session.okfRequest?.id == request.id, let window = session.window, let sheet = window.attachedSheet else { return }
                session.dismissWorkspacePresentation(request.id)
                Task { @MainActor in
                    guard await panels.panelDetached(sheet, window: window, isCurrent: { session.okfRequest == nil }) else { return }
                    let access = SelectedOpenAccess(validatedDescendant: url, retaining: request.root)
                    session.requestSystemDocumentOpen(SystemDocumentSelection(createdFile: access))
                }
            })
        case .settings(let request):
            AppearanceSettingsView(session: session, request: request, sizes: (editorTextSize, previewTextSize, workspacePoints)) { editor, preview, workspace in
                editorTextSize = editor
                previewPoints = preview
                workspacePoints = workspace
            }
        case .book(let request):
            BookPreviewView(session: session, request: request, initialTextSize: session.readerTextSizeDefault)
        case .workspaceBook(let request):
            WorkspaceBookReaderView(session: session, request: request, initialTextSize: session.readerTextSizeDefault)
        case .recovery:
            DraftRecoveryView(session: session, language: session.savedMenuLanguage)
        case .markdown, .sourceSearch:
            EmptyView()
        }
    }
}

private struct WorkspaceFolderSheets: ViewModifier {
    let session: WorkspaceSession

    func body(content: Content) -> some View {
        attachingQuickOpenSheet(to: attachingFolderCatalogSheet(to: content))
    }

    private func attachingFolderCatalogSheet<Content: View>(to content: Content) -> some View {
        let folderReportID = session.folderCatalogReport?.id
        return content.sheet(item: Binding(get: { session.folderCatalogReport }, set: { report in
            if report == nil, let folderReportID { session.dismissFolderCatalogReport(folderReportID) }
        })) { report in
            FolderCatalogView(catalog: report.catalog, language: report.language, canChoose: session.canOpenFolderEntry) { entryID in
                session.prepareFolderEntry(reportID: report.id, entryID: entryID)
            }
            .hazakuraSheet(choice: session.paletteChoice)
        }
    }

    private func attachingQuickOpenSheet<Content: View>(to content: Content) -> some View {
        let id = session.quickOpenRequest?.id
        return content.sheet(item: Binding(get: { session.quickOpenRequest }, set: { request in
            if request == nil, let id { session.dismissQuickOpen(id) }
        }), onDismiss: session.quickOpenSheetDidClose) { request in
            Group {
                if request.searchesContents {
                    WorkspaceSourceSearchView(session: session, request: request)
                } else {
                    WorkspaceQuickOpenView(session: session, request: request)
                }
            }
            .hazakuraSheet(choice: session.paletteChoice)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndSheetNotification)) { event in
            if let window = event.object as? NSWindow, window === session.window {
                session.quickOpenSheetDidClose()
            }
        }
    }

}

private struct WorkspaceDocumentSheets: ViewModifier {
    let session: WorkspaceSession

    func body(content: Content) -> some View {
        attachingImagePreview(to: attachingSavedHistorySheet(to: content))
    }

    private func attachingImagePreview<Content: View>(to content: Content) -> some View {
        let requestID = session.imagePreviewRequest?.id
        let reportID = session.imagePreviewReport?.id
        return content
            .sheet(item: Binding(get: { session.imagePreviewReport }, set: { report in
                if report == nil, let reportID { session.dismissImagePreview(reportID) }
            })) { report in
                LocalImagePreviewSheet(report: report) { session.dismissImagePreview(report.id) }
                    .hazakuraSheet(choice: session.paletteChoice)
            }
            .onDisappear {
                if let id = requestID ?? reportID { session.dismissImagePreview(id) }
            }
    }

    private func attachingSavedHistorySheet<Content: View>(to content: Content) -> some View {
        let id = session.savedHistoryPanel?.id
        return content.sheet(item: Binding(get: { session.savedHistoryPanel }, set: { panel in
            if panel == nil, let id { session.dismissSavedHistory(id) }
        })) { panel in
            SavedVersionHistoryView(session: session, panel: panel)
                .id(panel.id)
                .hazakuraSheet(choice: session.paletteChoice)
        }
    }
}
