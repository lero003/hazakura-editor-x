import AppKit
import Foundation
import HazakuraNextCore
import HazakuraNextEditor

extension WorkspaceSession {
    func setOpenDocumentsExpanded(_ expanded: Bool) {
        openDocumentsExpanded = expanded
        appearanceStore?.saveOpenDocumentsExpanded(expanded)
    }

    enum WorkspaceDisplayMode: Int, CaseIterable {
        case editorOnly, split, previewOnly

        func title(in language: WorkspaceMenuLanguage) -> String {
            switch self {
            case .editorOnly: language.title("本文のみ", "Editor Only", "ほんぶんのみ")
            case .split: language.title("プレビュー併記", "With Preview", "ぷれびゅーをならべる")
            case .previewOnly: language.title("プレビューのみ", "Preview Only", "ぷれびゅーのみ")
            }
        }
    }

    var workspaceDisplayMode: WorkspaceDisplayMode {
        if isPreviewOnly { return .previewOnly }
        return showsSidePane(.preview) ? .split : .editorOnly
    }

    func setWorkspaceDisplayMode(_ mode: WorkspaceDisplayMode) {
        guard canToggleSidePane else { return }
        applyDisplayMode(mode)
    }

    // A verified sheet action already owns the presentation slot. Activate
    // its target before reserving work that only a visible editor can consume.
    func prepareSourceEditor() {
        previewWasLastActive = false
        previewFindID = nil
        if isPreviewOnly { applyDisplayMode(.editorOnly) }
    }

    private func applyDisplayMode(_ mode: WorkspaceDisplayMode) {
        preparePreviewTransition(to: mode)
        previewFindID = nil
        previewWasLastActive = mode == .previewOnly
        switch mode {
        case .editorOnly:
            let wasPreviewOnly = isPreviewOnly
            isPreviewOnly = false
            if showsSidePane(.preview) {
                toggleVisiblePane(.preview)
            } else if wasPreviewOnly {
                retireMarkdownPanePresentation()
            }
        case .split:
            isPreviewOnly = false
            if !showsSidePane(.preview) { toggleVisiblePane(.preview) }
        case .previewOnly:
            isPreviewOnly = true
        }
    }

    enum SidePane: Int, CaseIterable {
        case documents, preview

        var title: String { menuTitle(in: .japanese) }

        func menuTitle(in language: WorkspaceMenuLanguage) -> String {
            switch self {
            case .documents: language.title("原稿一覧ペインを自動表示", "Automatically Show Manuscripts Pane", "げんこういちらんをじどうでひょうじ")
            case .preview: language.title("プレビューペインを自動表示", "Automatically Show Preview Pane", "ぷれびゅーをじどうでひょうじ")
            }
        }
    }

    var canToggleSidePane: Bool { canStartPresentationAction }

    func showsSidePane(_ pane: SidePane) -> Bool { !hiddenSidePanes.contains(pane) }

    func toggleSidePane(_ pane: SidePane) {
        guard canToggleSidePane else { return }
        if pane == .preview, isPreviewOnly {
            isPreviewOnly = false
            if !showsSidePane(.preview) { toggleVisiblePane(.preview) }
            return
        }
        toggleVisiblePane(pane)
    }

    private func toggleVisiblePane(_ pane: SidePane) {
        if hiddenSidePanes.remove(pane) == nil {
            hiddenSidePanes.insert(pane)
            switch pane {
            case .documents: retireDocumentsPanePresentation()
            case .preview: retireMarkdownPanePresentation()
            }
        }
    }

    @discardableResult
    func workspaceDocumentsLayoutChanged(width: CGFloat?) -> UUID? {
        guard let width, workspacePaneLayout(width: width).sidebarWidth != nil else {
            workspaceDocumentsPresentationID = nil
            invalidateQuickOpen()
            if let id = workspaceBookRequest?.id { dismissWorkspaceBook(id) }
            return invalidateSidebarEntryOpening()
        }
        if workspaceDocumentsPresentationID == nil { workspaceDocumentsPresentationID = UUID() }
        return nil
    }

    private func retireDocumentsPanePresentation() {
        // Explicit hide and re-show can be coalesced before SwiftUI reports the layout.
        if workspaceDocumentsPresentationID != nil { workspaceDocumentsPresentationID = UUID() }
    }

    private func invalidateSidebarEntryOpening() -> UUID? {
        guard let opening = folderEntryOpening, opening.isFromSidebar else { return nil }
        cancelFolderEntry(opening.id)
        // Keep an in-flight reader's slot until its callback actually returns.
        return opening.id
    }

    func isCurrentDocumentsPresentation(_ id: UUID) -> Bool {
        showsSidePane(.documents) && workspaceDocumentsPresentationID == id
    }

    func workspacePaneLayout(width: CGFloat) -> WorkspacePaneLayout {
        WorkspacePaneLayout(width: width,
                            showsDocuments: showsSidePane(.documents), showsPreview: showsSidePane(.preview),
                            isPreviewOnly: isPreviewOnly,
                            preferredWidths: preferredSidePaneWidths)
    }

    @discardableResult
    func resizeSidePane(_ pane: SidePane, to proposed: CGFloat, workspaceWidth: CGFloat) -> Bool {
        guard canToggleSidePane else { return false }
        let layout = workspacePaneLayout(width: workspaceWidth)
        guard let width = layout.resizedWidth(for: pane, proposed: proposed) else { return false }
        if width != layout.width(for: pane) { preferredSidePaneWidths[pane] = width }
        return true
    }

    enum Appearance: Int, CaseIterable {
        case system, light, dark, yakou, shokou, edohigan, shinkai, crt

        var hasSidebarIllustration: Bool {
            switch self {
            case .system, .light, .dark: false
            case .yakou, .shokou, .edohigan, .shinkai, .crt: true
            }
        }

        var title: String { menuTitle(in: .japanese) }

        func menuTitle(in language: WorkspaceMenuLanguage) -> String {
            switch self {
            case .system: language.title("システム設定に従う", "Follow System Settings", "しすてむのせっていにしたがう")
            case .light: language.title("ライト", "Light", "らいと")
            case .dark: language.title("ダーク", "Dark", "だーく")
            case .yakou: language.title("夜光", "Yakou", "よるひかり")
            case .shokou: language.title("曙光", "Shokou", "あけぼのひかり")
            case .edohigan: language.title("江戸彼岸", "Edohigan", "えどひがん")
            case .shinkai: language.title("深海", "Shinkai", "しんかい")
            case .crt: language.title("CRT", "CRT", "しーあーるてぃー")
            }
        }
    }

    var appearance: Appearance {
        switch paletteChoice {
        case .system, .light, .dark: break
        default: return paletteChoice
        }
        return switch window?.appearance?.name {
        case .aqua: .light
        case .darkAqua: .dark
        default: .system
        }
    }

    struct AppearanceSettingsRequest: Identifiable {
        let id = UUID()
        var opensAssistSettings = false
        let initialChoice: Appearance
        let initialReaderTextSize: MarkdownReaderTextSize
        let initialHiddenSidePanes: Set<SidePane>
        let initialMenuLanguage: WorkspaceMenuLanguage
    }

    var readerTextSizeDefault: MarkdownReaderTextSize { appearanceStore?.loadReaderTextSize() ?? .standard }

    var canSetAppearance: Bool { window != nil && canStartPresentationAction }
    var canRequestAppearanceSettings: Bool { appearanceStore != nil && canSetAppearance }

    func requestAppearanceSettings(opensAssist: Bool = false) {
        guard canRequestAppearanceSettings, let appearanceStore else { return }
        present(.settings(AppearanceSettingsRequest(
            opensAssistSettings: opensAssist && writingExtension != nil, initialChoice: appearance, initialReaderTextSize: readerTextSizeDefault,
            initialHiddenSidePanes: appearanceStore.loadHiddenSidePanes(),
            initialMenuLanguage: appearanceStore.loadMenuLanguage())
        ))
    }

    func dismissAppearanceSettings(_ id: UUID) {
        guard appearanceSettingsRequest?.id == id else { return }
        dismissPresentation(id)
    }

    func confirmAppearanceSettings(
        _ id: UUID, choice: Appearance, readerTextSize: MarkdownReaderTextSize, hiddenSidePanes: Set<SidePane>,
        menuLanguage: WorkspaceMenuLanguage? = nil, resettingPreferences: Bool = false, writing: WritingOptions? = nil,
        showsCurrentPreview: Bool? = nil
    ) -> Bool {
        guard let request = appearanceSettingsRequest, request.id == id, let appearanceStore, let window,
              !tabs.isComposing, !hasNativeMarkedText else { return false }
        // A displayed fallback alone does not replace an unrecognized record. Explicit reset does.
        if resettingPreferences || choice != request.initialChoice {
            guard applyAndSaveAppearance(choice, to: window) else { return false }
        }
        if resettingPreferences || readerTextSize != request.initialReaderTextSize {
            appearanceStore.saveReaderTextSize(readerTextSize)
        }
        // Save defaults independently; the layout and temporary choices of this window stay intact.
        for pane in SidePane.allCases {
            let hidden = hiddenSidePanes.contains(pane)
            if resettingPreferences || hidden != request.initialHiddenSidePanes.contains(pane) {
                appearanceStore.saveSidePane(pane, hidden: hidden)
            }
        }
        let language = menuLanguage ?? (resettingPreferences ? .japanese : request.initialMenuLanguage)
        if resettingPreferences || language != request.initialMenuLanguage {
            withMutation(keyPath: \.savedMenuLanguage) {
                appearanceStore.saveMenuLanguage(language)
            }
        }
        if var writing {
            writing = writing.forDistribution(isDirectRelease: isDirectRelease)
            writing.tabWidth = [2, 4, 8].contains(writing.tabWidth) ? writing.tabWidth : 2
            if writing.allowExternalFiles != writingOptions.allowExternalFiles || writing.allowHTTPSImages != writingOptions.allowHTTPSImages {
                manuscriptImages.reset()
            }
            writingExtension?.preferencesWillChange(to: writing)
            writingOptions = writing
            appearanceStore.saveWritingOptions(writing)
        }
        if let showsCurrentPreview, showsSidePane(.preview) != showsCurrentPreview {
            toggleVisiblePane(.preview)
        }
        dismissAppearanceSettings(id)
        if language != request.initialMenuLanguage { onMenuLanguageChange() }
        return true
    }

    // Called while constructing a new window, before any editor interaction. Never writes preferences.
    func restoreAppearance() {
        guard let window, let appearanceStore else { return }
        applyAppearance(appearanceStore.load(), to: window)
    }

    func setAppearance(_ choice: Appearance) {
        guard let window, canSetAppearance else { return }
        applyAndSaveAppearance(choice, to: window)
    }

    @discardableResult
    private func applyAndSaveAppearance(_ choice: Appearance, to window: NSWindow) -> Bool {
        guard applyAppearance(choice, to: window) else { return false }
        appearanceStore?.save(choice)
        return true
    }

    @discardableResult
    private func applyAppearance(_ choice: Appearance, to window: NSWindow) -> Bool {
        switch choice {
        case .system:
            window.appearance = nil
        case .light, .dark, .yakou, .shokou, .edohigan, .shinkai, .crt:
            let name: NSAppearance.Name = [.light, .shokou, .edohigan].contains(choice) ? .aqua : .darkAqua
            guard let appearance = NSAppearance(named: name) else { return false }
            window.appearance = appearance
        }
        paletteChoice = choice
        return true
    }

    var savedMenuLanguage: WorkspaceMenuLanguage {
        // UserDefaults is not observable; an approved settings write invalidates these labels.
        access(keyPath: \.savedMenuLanguage)
        return appearanceStore?.loadMenuLanguage() ?? .japanese
    }
}
