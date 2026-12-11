import AppKit
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI
import UniformTypeIdentifiers

struct ScratchWorkspaceView: View {
    let session: WorkspaceSession
    var body: some View {
        WorkspaceWindowContent(session: session)
            .id(ObjectIdentifier(session))
    }
}

private struct WorkspaceWindowContent: View {
    let session: WorkspaceSession
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("HazakuraEditorTextSize") private var editorTextSize = 14.0
    @AppStorage("HazakuraPreviewTextSizeLarge") private var legacyLargePreview = false
    @AppStorage("HazakuraPreviewPointSize") private var previewPoints: Double?
    @AppStorage("HazakuraWorkspacePointSize") private var workspacePoints = 13.0
    private var previewTextSize: Double { WorkspaceTextSizeControl.clamped(previewPoints ?? (legacyLargePreview ? 20 : 15)) }

    @State private var panels: WorkspaceFilePanels
    @State private var workspaceWidth: CGFloat?

    init(session: WorkspaceSession) {
        self.session = session
        _panels = State(initialValue: WorkspaceFilePanels(session: session))
    }

    private var materialTint: Double {
        switch session.writingOptions.materialStrength {
        case .clear: 0
        case .normal: 0.05
        case .quiet: 0.38
        case .off: 1
        }
    }

    private var theme: HazakuraTheme { HazakuraTheme(colorScheme: colorScheme, choice: session.paletteChoice) }

    var body: some View {
        workspaceContent
            .environment(\.workspaceIsComposing, session.tabs.isComposing)
            .modifier(WorkspaceFilePanelTasks(session: session, panels: panels))
            .modifier(WorkspaceSheets(session: session, panels: panels, editorTextSize: $editorTextSize,
                                      previewPoints: $previewPoints, workspacePoints: $workspacePoints,
                                      previewTextSize: previewTextSize))
    }

    private var workspaceContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            WorkspaceToolbar(session: session, workspaceWidth: workspaceWidth, editorTextSize: $editorTextSize,
                             previewPoints: $previewPoints, workspacePoints: $workspacePoints,
                             previewTextSize: previewTextSize)
            GeometryReader { geometry in
                let layout = session.workspacePaneLayout(width: geometry.size.width)
                VStack(spacing: 0) {
                    WorkspaceTabBar(session: session)
                    let showsInlineDiff = session.comparisonReport != nil || session.tabComparisonReport != nil
                    HStack(spacing: 0) {
                        if let width = layout.sidebarWidth {
                            WorkspaceOpenDocumentsPane(session: session, points: WorkspaceTextSizeControl.clamped(workspacePoints))
                                .frame(width: width)
                            WorkspacePaneDivider(pane: .documents, width: width, workspaceWidth: geometry.size.width,
                                                 session: session)
                        }
                        // Keep the editor in this slot at every width and in every display mode.
                        VStack(spacing: 0) {
                            if let searchRequest = session.sourceSearchRequest, layout.editorWidth > 0, !showsInlineDiff {
                                SourceSearchView(session: session, request: searchRequest)
                                    .id(searchRequest.id)
                            }
                            WorkspaceEditors(session: session, editorTextSize: editorTextSize)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .frame(width: showsInlineDiff ? 0 : layout.editorWidth)
                        .frame(maxHeight: .infinity)
                        .modifier(WorkspacePaneCard(theme: theme))
                        .opacity(!showsInlineDiff && layout.editorWidth > 0 ? 1 : 0)
                        .allowsHitTesting(!showsInlineDiff && layout.editorWidth > 0)
                        .accessibilityHidden(showsInlineDiff || layout.editorWidth == 0)

                        if let report = session.comparisonReport {
                            InlineDiffWorkspaceView(
                                session: session,
                                target: .original(report),
                                fontSize: CGFloat(WorkspaceTextSizeControl.clamped(editorTextSize)),
                                onFontSizeChange: { editorTextSize = WorkspaceTextSizeControl.clamped($0) }
                            )
                                .id(report.id)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .modifier(WorkspacePaneCard(theme: theme, showsTopHighlight: false))
                        } else if let tabReport = session.tabComparisonReport {
                            InlineDiffWorkspaceView(
                                session: session,
                                target: .tabs(tabReport),
                                fontSize: CGFloat(WorkspaceTextSizeControl.clamped(editorTextSize)),
                                onFontSizeChange: { editorTextSize = WorkspaceTextSizeControl.clamped($0) }
                            )
                                .id(tabReport.id)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .modifier(WorkspacePaneCard(theme: theme, showsTopHighlight: false))
                        } else if let width = layout.previewWidth {
                            if layout.editorWidth > 0 {
                                WorkspacePaneDivider(pane: .preview, width: width, workspaceWidth: geometry.size.width,
                                                     session: session)
                            }
                            WorkspaceMarkdownPane(session: session, previewTextSize: previewTextSize)
                                .id(session.workspacePreviewPresentationID)
                                .frame(width: width)
                                .modifier(WorkspacePaneCard(theme: theme))
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                }
                .onChange(of: geometry.size.width, initial: true) { _, width in
                    workspaceWidth = width
                }
                .onChange(of: layout.sidebarWidth != nil, initial: true) {
                    if let id = session.workspaceDocumentsLayoutChanged(width: geometry.size.width) {
                        panels.cancelOpenPanel(forFolderEntry: id)
                    }
                    panels.dismissStaleSidebarTrashPrompt()
                }
                .onChange(of: layout.previewWidth != nil, initial: true) {
                    if let id = session.workspacePreviewLayoutChanged(width: geometry.size.width) {
                        panels.cancelOpenPanel(forComparison: id)
                    }
                }
            }
            WorkspaceNoticeBar(session: session, panels: panels)
            WorkspaceStatusBar(session: session)
        }
        .frame(minWidth: 720, minHeight: 480)
        .background {
            if reduceTransparency || contrast == .increased || session.writingOptions.materialStrength == .off {
                theme.windowBackground
            } else {
                WorkspaceWindowMaterial(strength: session.writingOptions.materialStrength)
                    .overlay(theme.navigation.opacity(materialTint))
                    .accessibilityHidden(true)
            }
            WorkspaceThemeWash(choice: session.paletteChoice,
                               animate: session.writingOptions.themeAnimation && session.markdownPreview == nil)
            editorTextSizeShortcuts
        }
        .disabled(session.markdownPreview != nil)
        .accessibilityHidden(session.markdownPreview != nil)
        .allowsHitTesting(session.markdownPreview == nil)
        .overlay {
            if let preview = session.markdownPreview {
                markdownReader(preview)
                    .id(preview.id)
                    .background(theme.windowBackground)
            }
        }
        .hazakuraTheme(colorScheme, choice: session.paletteChoice)
        .ignoresSafeArea(.container, edges: .top)
        .task(id: session.writingOptions.automaticBackups) {
            guard session.writingOptions.automaticBackups else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                await session.checkpointAutomaticBackup()
            }
        }
    }

    private func markdownReader(_ preview: WorkspaceSession.MarkdownPreviewSnapshot) -> MarkdownPreviewView {
        let previewID = preview.id
        let workspaceImage: ((Int, LocalMarkdownImageReference.Leaf) -> CGImage?)?
        if preview.includesWorkspaceImage {
            workspaceImage = { [session] index, leaf in
                session.workspaceImageForMarkdownReader(previewID, blockIndex: index, leaf: leaf)
            }
        } else {
            workspaceImage = nil
        }
        return MarkdownPreviewView(
            title: preview.title, source: preview.source, readingResume: preview.readingResume,
            initialTextSize: session.readerTextSizeDefault,
            preservesSoftBreaks: session.writingOptions.previewSoftBreaks,
            language: preview.language,
            isCurrent: { session.markdownPreview?.id == previewID },
            onClose: { session.dismissMarkdownPreview(previewID) },
            workspaceFigureIndex: preview.includesWorkspaceImage ? { [session] in
                session.workspaceImageIndexForMarkdownReader(previewID)
            } : nil,
            workspaceImage: workspaceImage,
            onOpenLink: { [session] url in
                session.openPreviewLink(url, from: preview.documentID, previewID: previewID)
            },
            rememberReadingBlock: { index, anchor in
                session.rememberMarkdownReadingPosition(index, previewID: preview.id, anchor: anchor)
            }
        ) { location in
            session.requestMarkdownReveal(preview.id, offset: location.utf16Offset)
        }
    }

    private var editorTextSizeShortcuts: some View {
        Group {
            Button("") { editorTextSize = WorkspaceTextSizeControl.clamped(editorTextSize - 1) }
                .keyboardShortcut("-", modifiers: .command)
            Button("") { editorTextSize = 14 }
                .keyboardShortcut("0", modifiers: .command)
            Button("") { editorTextSize = WorkspaceTextSizeControl.clamped(editorTextSize + 1) }
                .keyboardShortcut("=", modifiers: .command)
        }
        .hidden()
        .accessibilityHidden(true)
    }
}
