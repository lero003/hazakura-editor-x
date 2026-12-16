import AppKit
import Foundation
import HazakuraNextCore
import HazakuraNextEditor

extension WorkspaceSession {
    struct WorkspaceTabHistoryTarget {
        let components: [String]
        let fingerprint: Data
        var retry: [RecentWorkspaceStore.SavedTabs.Tab] = []
        var skippedAll = false
    }

    var remembersWorkspace: Bool { recentWorkspaceStore != nil }
    var canRequestRecentWorkspace: Bool {
        recentWorkspace != nil && canRequestFolderCatalog && !hasUnconfirmedReviewedEdit
    }

    func requestRecentWorkspace() {
        guard canRequestRecentWorkspace, let recentWorkspace else { return }
        enqueueFolderCatalog(.sidebarRecent(recentWorkspace))
    }

    func restoreWorkspaceOnLaunch() {
        guard recentWorkspaceStore?.restoresOnLaunch == true, canRequestRecentWorkspace, let recentWorkspace else { return }
        enqueueFolderCatalog(.sidebarRecent(recentWorkspace), reason: .launch)
    }

    /// Only a successfully opened editable document can offer its containing folder.
    func requestWorkspaceForDocument(_ id: UUID, isCurrent: () -> Bool) async {
        guard remembersWorkspace, tabs.selectedID == id, let access = selectedOriginalAccess[id] else { return }
        if let root = sidebarRootAccess, let catalog = sidebarFolderTrail.first?.catalog,
           access.url.deletingLastPathComponent().pathComponents.starts(with: root.url.pathComponents) {
            let stillIdentifiesRoot = (try? await catalog.directoryContentsMayHaveChanged(at: root.url)) != nil
            guard isCurrent(), tabs.selectedID == id, selectedOriginalAccess[id] === access, sidebarRootAccess === root else { return }
            if stillIdentifiesRoot {
                access.retainWorkspace(root)
                return
            }
        }
        let presentation: FolderCatalogPresentation = if let recentWorkspace, recentWorkspace.contains(access.url) {
            .sidebarRecent(recentWorkspace)
        } else { .sidebar }
        enqueueFolderCatalog(presentation, reason: .document(id))
    }

    func workspaceDocumentURL(for requestID: UUID) -> URL? {
        guard let request = pendingFolderCatalog, request.id == requestID,
              case let .document(tabID) = request.reason, tabs.selectedID == tabID else { return nil }
        return selectedOriginalAccess[tabID]?.url
    }

    func takeInitialEditorPosition(for id: UUID, source: String) -> EditorResumePosition? {
        guard !deferredEditorIDs.contains(id), let position = initialEditorPositions.removeValue(forKey: id),
              let tab = tabs.tabs.first(where: { $0.id == id && $0.document.revision == 0 }),
              SourceEquality.matches(source, tab.document.source) else { return nil }
        return position
    }

    func rememberWorkspaceTabsOnExit() {
        guard supportsEditableOriginals, let store = recentWorkspaceStore,
              let target = workspaceTabHistoryTarget else { return }
        var saved: [RecentWorkspaceStore.SavedTabs.Tab] = []
        var selected: Int?
        for tab in tabs.tabs {
            guard let baseline = tab.originalSaveBaseline, let access = selectedOriginalAccess[tab.id] else { continue }
            let position: EditorResumePosition? = tab.isDirty || unverifiedOriginalSaves[tab.id] != nil ? nil :
                initialEditorPositions[tab.id] ??
                    window.flatMap { TextKitEditor.captureResumePosition(in: $0, documentID: tab.id, source: baseline.source) }
            guard let record = RecentWorkspaceStore.savedTab(for: baseline, at: access.url, below: target.components,
                                                             position: position) else { continue }
            if tab.id == tabs.selectedID { selected = saved.count }
            saved.append(record)
        }
        // At capacity we may not have attempted even one original. Preserve
        // the prior order, selection and positions unless we have new tabs.
        guard !saved.isEmpty || !target.skippedAll else { return }
        let paths = Set(saved.map(\.components))
        let retry = target.retry.filter { !paths.contains($0.components) }
        store.saveTabs(saved, selectedIndex: selected, rootFingerprint: target.fingerprint, retry: retry)
    }

    private var hasPristineStarterTab: Bool {
        guard tabs.tabs.count == 1, let tab = tabs.selectedTab else { return false }
        return tab.number == 1 && tab.document.revision == 0 && tab.originalSaveBaseline == nil && !tab.isReadOnly
    }

    func resumeWorkspaceTabs(
        _ saved: RecentWorkspaceStore.SavedTabs, root: SelectedOpenAccess,
        catalog: SelectedFolderCatalog, requestID: UUID, owner: NSWindow, language: WorkspaceMenuLanguage
    ) async throws -> [RecentWorkspaceStore.SavedTabs.Tab] {
        // Collect candidates before publishing. A cancelled request or a new IME composition
        // leaves both the folder presentation and the live tabs untouched.
        var opened: [(index: Int, file: SelectedTextFile, url: URL, parent: URL, position: EditorResumePosition?)] = []
        defer { withExtendedLifetime(root) {} }
        let records = saved.tabs
        let rootPath = root.url.pathComponents
        let openedFingerprints = Set(tabs.tabs.compactMap { $0.originalSaveBaseline?.workspaceTabFingerprint })
        let available = ScratchTabs.limit - tabs.tabs.count + (hasPristineStarterTab ? 1 : 0)
        var skippedForCapacity = 0
        var legacyReadFailed = false
        for (index, tab) in records.enumerated() where !openedFingerprints.contains(tab.fingerprint) {
            try Task.checkCancellation()
            guard window === owner, folderInputIsCommitted, !hasUnconfirmedReviewedEdit,
                  folderCatalogPresentation(for: requestID) != nil else {
                throw CancellationError()
            }
            guard opened.count < available else {
                skippedForCapacity += 1
                continue
            }
            do {
                let candidate = try await RecentWorkspaceStore.readTab(tab, from: root.url, in: catalog)
                // An already-open original may no longer name the same file. Do not
                // attach a second editor to that path or count it against free slots.
                guard !selectedOriginalAccess.values.contains(where: { SourceEquality.matches($0.url.path, candidate.url.path) }) else {
                    continue
                }
                opened.append((index, candidate.file, candidate.url, candidate.parent, candidate.position))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Keep read failures separate from tabs not attempted due to capacity.
                if tab.legacyVersion != nil { legacyReadFailed = true }
            }
        }
        try Task.checkCancellation()
        guard window === owner, owner.attachedSheet == nil, folderInputIsCommitted, !hasUnconfirmedReviewedEdit,
              folderCatalogPresentation(for: requestID) != nil else { throw CancellationError() }
        // Appending selects the new tab in ScratchTabs. Publish once, so these temporary
        // selections do not create editors or move focus before the final selection.
        var resumedTabs = tabs
        if !opened.isEmpty && hasPristineStarterTab { _ = resumedTabs.requestCloseSelected() }
        let previous = resumedTabs.selectedID
        let preserveSelection = workspaceDocumentURL(for: requestID) != nil || resumedTabs.selectedTab?.isDirty == true
        var restored: [Int: UUID] = [:]
        var otherName = false
        for (index, tab) in records.enumerated() {
            if let existing = resumedTabs.tabs.first(where: { $0.originalSaveBaseline?.workspaceTabFingerprint == tab.fingerprint }) {
                guard let access = selectedOriginalAccess[existing.id],
                      RecentWorkspaceStore.relativeComponents(of: access.url, below: rootPath) == tab.components else {
                    otherName = true
                    continue
                }
                restored[index] = existing.id
            } else if let candidate = opened.first(where: { $0.index == index }), let id = resumedTabs.openEditable(candidate.file) {
                let parentAccess = candidate.parent == root.url ? root
                    : SelectedOpenAccess(validatedDescendant: candidate.parent, retaining: root)
                bindOriginalAccess(SelectedOpenAccess(validatedDescendant: candidate.url, retaining: parentAccess), to: id)
                initialEditorPositions[id] = candidate.position
                deferredEditorIDs.insert(id)
                restored[index] = id
            }
        }
        if let target = (preserveSelection ? previous : nil) ?? saved.selectedIndex.flatMap({ restored[$0] }) ??
            previous ?? restored.min(by: { $0.key < $1.key })?.value { resumedTabs.select(target) }
        publishRestoredTabs(resumedTabs)
        let skipped = records.count - restored.count
        if skipped > 0 {
            var notice = language.title("前回の原稿を\(skipped)件開けませんでした。",
                                        "Could not reopen \(skipped) previous manuscripts.",
                                        "ぜんかいのげんこうを\(skipped)けんひらけませんでした。")
            if skippedForCapacity > 0 {
                notice += language.title("タブに空きがないため、\(skippedForCapacity)件を確認していません。不要なタブを閉じて、もう一度再開してください。",
                                         " \(skippedForCapacity) were not checked because there were no free tabs. Close tabs you no longer need and resume again.",
                                         "たぶにあきがないため、\(skippedForCapacity)けんをかくにんしていません。つかわないたぶをとじて、もういちどさいかいしてください。")
            }
            if legacyReadFailed {
                notice += language.title("旧文字コードの原稿は「文字コードを指定して開く」から選び直してください。",
                                         " For legacy-encoded manuscripts, open them again with an explicit encoding.",
                                         "きゅうもじこーどのげんこうは「もじこーどをえらんでひらく」からえらびなおしてください。")
            } else if skipped > skippedForCapacity && !otherName {
                notice += language.title("一覧から確認できます。", " Check the folder list.", "いちらんからかくにんできます。")
            }
            if otherName { notice += " " + Self.otherOpenNameNotice(language) }
            fileNotice = notice
        }
        return records.enumerated().compactMap { restored[$0.offset] == nil ? $0.element : nil }
    }

    func invalidateWindowWorkspaceResume() {
        workspaceTabHistoryTarget = nil
        initialEditorPositions.removeAll()
    }
}
