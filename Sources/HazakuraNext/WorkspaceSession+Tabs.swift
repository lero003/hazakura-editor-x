import AppKit
import Foundation
import HazakuraNextCore
import HazakuraNextEditor

extension WorkspaceSession {
    var editorTabs: [ScratchTabs.Tab] {
        guard !deferredEditorIDs.isEmpty else { return tabs.tabs }
        return tabs.tabs.filter { !deferredEditorIDs.contains($0.id) }
    }

    func fullPath(for id: UUID) -> String? {
        selectedOriginalAccess[id]?.url.path(percentEncoded: false) ?? openedPaths[id]
    }

    func unboundOriginalCode(for id: UUID) -> String? {
        selectedOriginalAccess[id] == nil ? originalLocationCodes[id] : nil
    }
    var canAddTab: Bool { canChangeTab && tabs.canCreateTab }

    enum TabDirection: Int { case previous = -1, next = 1 }

    // Consult the native editor as well as the model, even before its IME callback reaches us.
    var hasNativeMarkedText: Bool {
        (window?.firstResponder as? NSTextView)?.hasMarkedText() == true
    }

    // SwiftUI uses observable state only; AppKit may detach its sheet after the request ends.
    var canOfferTabBarActions: Bool { !isBusy && !tabs.isComposing }

    var canChangeTab: Bool {
        canOfferTabBarActions && !hasNativeMarkedText && window?.attachedSheet == nil
    }

    var canCycleTabs: Bool { tabs.tabs.count > 1 && tabs.selectedID != nil && canChangeTab }
    var canRequestTabClose: Bool { !hasUnconfirmedReviewedEdit && tabs.selectedID != nil && canChangeTab }

    func selectTab(_ id: UUID) {
        guard canChangeTab else { return }
        activateTab(id)
    }

    func cycleTab(_ direction: TabDirection) {
        guard canCycleTabs, let index = tabs.tabs.firstIndex(where: { $0.id == tabs.selectedID }) else { return }
        let count = tabs.tabs.count
        activateTab(tabs.tabs[(index + direction.rawValue + count) % count].id)
    }

    func canMoveSelectedTab(_ direction: TabDirection) -> Bool {
        guard canChangeTab, let index = tabs.tabs.firstIndex(where: { $0.id == tabs.selectedID }) else { return false }
        return tabs.tabs.indices.contains(index + direction.rawValue)
    }

    func moveSelectedTab(_ direction: TabDirection) {
        guard canMoveSelectedTab(direction) else { return }
        moveActiveTab(by: direction.rawValue)
    }

    var canReorderTabs: Bool { tabs.tabs.count > 1 && canChangeTab }

    func moveTab(_ id: UUID, relativeTo targetID: UUID, after: Bool) {
        guard canReorderTabs else { return }
        reorderTab(id, relativeTo: targetID, after: after)
    }

    static func title(for tab: ScratchTabs.Tab, language: WorkspaceMenuLanguage = .japanese) -> String {
        if let file = tab.selectedFile {
            return tab.isComparisonSnapshot
                ? language.title("比較時：\(file.name)", "Disk snapshot: \(file.name)", "くらべたとき：\(file.name)")
                : file.name
        }
        if let original = tab.originalSaveBaseline { return original.name }
        if let origin = tab.copyOrigin {
            return language.title("\(origin.name) のコピー", "Copy of \(origin.name)", "\(origin.name) のこぴー")
        }
        return language.title("原稿 \(tab.number)", "Manuscript \(tab.number)", "げんこう \(tab.number)")
    }

    // Avoid reparsing the same headings for every pair of open tabs. Keep
    // filenames, book chapter metadata and save destinations independent.
    func tabName(for tab: ScratchTabs.Tab, in language: WorkspaceMenuLanguage) -> String {
        if tab.workspaceFilename == nil {
            if draftTabTitles[tab.id]?.revision != tab.document.revision {
                draftTabTitles[tab.id] = (tab.document.revision, WorkspaceFilePanels.draftHeading(tab.document.source))
            }
            if let heading = draftTabTitles[tab.id]?.heading { return heading }
        }
        return Self.title(for: tab, language: language)
    }

    /// A display hint only. Use a single known folder name, never read the
    /// filesystem or expose a full path just to distinguish open tabs.
    func tabQualifier(for tab: ScratchTabs.Tab, in language: WorkspaceMenuLanguage) -> String? {
        let title = tabName(for: tab, in: language)
        let peers = tabs.tabs.filter { tabName(for: $0, in: language) == title }
        guard peers.count > 1 else { return nil }
        func folder(for id: UUID) -> String? {
            guard let url = selectedOriginalAccess[id]?.url else { return nil }
            let name = url.deletingLastPathComponent().lastPathComponent
            guard !name.isEmpty, name != "/", name.rangeOfCharacter(from: .controlCharacters) == nil,
                  name == name.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            return name
        }
        let folders = peers.compactMap { folder(for: $0.id) }
        if Set(folders).count == peers.count, let name = folder(for: tab.id) { return name + "/" }
        return language.title("タブ \(tab.number)", "Tab \(tab.number)", "たぶ \(tab.number)")
    }

    var canMakeEditableCopy: Bool { canAddTab && tabs.selectedTab?.isReadOnly == true }

    func makeEditableCopy() {
        guard canMakeEditableCopy, let id = appendEditableCopyOfSelection() else { return }
        if let draft = tabs.recoveryDraft(for: id) { recovery?.enqueue(draft) }
        fileNotice = nil
    }

    func newTab() {
        guard canAddTab, appendScratchTab() != nil else { return }
        if isPreviewOnly { setWorkspaceDisplayMode(.editorOnly) }
    }

    func canCreatePreviewDraft(for revision: MarkdownPreviewRevision) -> Bool {
        canAddTab && !hasUnconfirmedReviewedEdit && canOfferMarkdownPaneAction(for: revision)
    }

    func createPreviewDraft(_ text: String, for revision: MarkdownPreviewRevision) {
        guard canCreatePreviewDraft(for: revision), let id = appendScratchTab(with: text) else { return }
        if let draft = tabs.recoveryDraft(for: id) { recovery?.enqueue(draft) }
        fileNotice = nil
        if isPreviewOnly { setWorkspaceDisplayMode(.editorOnly) }
    }
}
