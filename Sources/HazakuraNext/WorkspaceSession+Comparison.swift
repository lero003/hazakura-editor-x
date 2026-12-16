import AppKit
import Foundation
import HazakuraNextCore
import HazakuraNextEditor

extension WorkspaceSession {
    enum ComparisonPresentation { case sheet, pane }

    struct ComparisonRequest: Identifiable {
        enum DiskSource {
            case picker
            case captured(SelectedTextFile)
            case saveConflict(UUID)
            case retainedOriginal(SelectedOpenAccess)

            var dependsOnOriginalContext: Bool {
                switch self {
                case .picker: false
                case .captured, .saveConflict, .retainedOriginal: true
                }
            }
        }

        var isDiskCheck: Bool {
            if case .retainedOriginal = diskSource, presentation == .sheet { return true }
            return false
        }

        let id = UUID()
        let presentation: ComparisonPresentation
        let documentID: UUID
        let revision: UInt64
        let baseline: SelectedTextFile
        let draftSource: String
        let language: WorkspaceMenuLanguage
        var diskSource: DiskSource = .picker

        var initialSheetDiffPair: ComparisonLineDiffPair? {
            guard presentation == .sheet else { return nil }
            switch diskSource {
            case .saveConflict, .captured: return .baselineToDisk
            case .picker, .retainedOriginal: return nil
            }
        }

        var initialPaneDiffPair: ComparisonLineDiffPair {
            if case .retainedOriginal = diskSource { return .diskToDraft }
            return .baselineToDisk
        }
    }

    struct ComparisonReport: Identifiable {
        let id: UUID
        let documentID: UUID
        let revision: UInt64
        let comparison: OriginalFileComparison
        let language: WorkspaceMenuLanguage
        let initialSheetDiffPair: ComparisonLineDiffPair?
        let initialPaneDiffPair: ComparisonLineDiffPair
        let diskTabRejection: EditorSourceAdmission.Rejection?
    }

    struct TabComparisonPair {
        let beforeID: UUID
        let beforeRevision: UInt64
        let afterID: UUID
        let afterRevision: UInt64
    }

    struct TabComparisonRequest {
        let id = UUID()
        let pair: TabComparisonPair
        let beforeTitle: String
        let afterTitle: String
        let beforeSource: String
        let afterSource: String
        let language: WorkspaceMenuLanguage
    }

    struct TabComparisonReport: Identifiable {
        let id: UUID
        let pair: TabComparisonPair
        let beforeTitle: String
        let afterTitle: String
        let language: WorkspaceMenuLanguage
        let diff: LineDiff.Result
    }

    var comparisonRequestID: UUID? { comparisonRequest?.id }
    var comparisonOperationLanguage: WorkspaceMenuLanguage? { comparisonRequest?.language ?? readingComparison?.language }
    var isCheckingOriginalDisk: Bool { comparisonRequest?.isDiskCheck ?? readingComparison?.isDiskCheck ?? false }
    var isFinishingCancelledComparison: Bool { comparisonRequest == nil && readingComparison != nil }

    var canCompareTabs: Bool {
        tabs.tabs.count >= 2 && tabs.selectedID != nil && !hasUnconfirmedReviewedEdit && canStartPresentationAction
    }

    func tabDisplayTitle(for tab: ScratchTabs.Tab, in language: WorkspaceMenuLanguage) -> String {
        let name = tabName(for: tab, in: language)
        guard let qualifier = tabQualifier(for: tab, in: language) else { return name }
        return language.title("\(name)（\(qualifier)）", "\(name) (\(qualifier))", "\(name)（\(qualifier)）")
    }

    static func tabAccessibilityLabel(for tab: ScratchTabs.Tab, title: String, in language: WorkspaceMenuLanguage) -> String {
        let state: String
        if tab.isReadOnly {
            state = language.title("読み取り専用", "Read-only", "よみとりせんよう")
        } else if tab.isDirty {
            state = language.title("未保存の変更あり", "Unsaved changes", "みほぞんのへんこうあり")
        } else {
            return title
        }
        return title + (language == .english ? ", " : "、") + state
    }

    func requestTabComparison(with otherID: UUID) {
        guard canCompareTabs, let before = tabs.selectedTab, before.id != otherID,
              let after = tabs.tabs.first(where: { $0.id == otherID }) else { return }
        let language = savedMenuLanguage
        let pair = TabComparisonPair(beforeID: before.id, beforeRevision: before.document.revision,
                                     afterID: after.id, afterRevision: after.document.revision)
        fileNotice = nil
        exitNotice = nil
        tabComparisonRequest = TabComparisonRequest(pair: pair,
            beforeTitle: tabDisplayTitle(for: before, in: language),
            afterTitle: tabDisplayTitle(for: after, in: language),
            beforeSource: before.document.source, afterSource: after.document.source, language: language)
    }

    func dismissTabComparison(_ id: UUID) {
        if tabComparisonRequest?.id == id { tabComparisonRequest = nil }
        if tabComparisonReport?.id == id { tabComparisonReport = nil }
    }

    func matchesTabComparison(_ pair: TabComparisonPair) -> Bool {
        !tabs.isComposing && !hasUnconfirmedReviewedEdit && tabs.selectedID == pair.beforeID &&
            tabs.selectedTab?.document.revision == pair.beforeRevision &&
            tabs.tabs.first(where: { $0.id == pair.afterID })?.document.revision == pair.afterRevision
    }

    func readTabComparison(
        _ id: UUID,
        compare: @MainActor (String, String) async throws -> LineDiff.Result = {
            try await LineDiff.compare(before: $0, after: $1)
        }
    ) async {
        guard readingTabComparisonID == nil, let request = tabComparisonRequest, request.id == id else { return }
        readingTabComparisonID = id
        defer {
            readingTabComparisonID = nil
            if tabComparisonRequest?.id == id { tabComparisonRequest = nil }
        }
        func stillCurrent() -> Bool {
            !Task.isCancelled && tabComparisonRequest?.id == id && !hasNativeMarkedText &&
                window?.attachedSheet == nil && matchesTabComparison(request.pair)
        }
        guard stillCurrent() else { return }
        do {
            let diff = try await compare(request.beforeSource, request.afterSource)
            guard stillCurrent() else { return }
            tabComparisonReport = TabComparisonReport(id: id, pair: request.pair, beforeTitle: request.beforeTitle,
                                                      afterTitle: request.afterTitle, language: request.language, diff: diff)
        } catch is CancellationError {
            return
        } catch {
            guard stillCurrent() else { return }
            fileNotice = request.language.title("タブを比較できませんでした。", "Could not compare the tabs.", "たぶをくらべられませんでした。")
        }
    }

    private var selectedComparisonBaseline: SelectedTextFile? {
        tabs.selectedTab?.originalSaveBaseline ?? tabs.selectedTab?.copyOrigin?.baseline
    }

    var canOfferOriginalComparison: Bool { canOfferTabBarActions && selectedComparisonBaseline != nil }

    var canCompareOriginal: Bool {
        canOfferOriginalComparison && !hasNativeMarkedText && window?.attachedSheet == nil
    }

    func canOfferPaneOriginalComparison(for revision: MarkdownPreviewRevision) -> Bool {
        canOfferMarkdownPaneAction(for: revision) && selectedComparisonBaseline != nil
    }

    func requestOriginalComparison(fromPane revision: MarkdownPreviewRevision) {
        guard canOfferPaneOriginalComparison(for: revision), let tab = tabs.selectedTab else { return }
        if selectedOriginalAccess[tab.id] != nil, unverifiedOriginalSaves[tab.id] == nil {
            requestRetainedOriginalComparison(in: .pane)
        } else {
            requestOriginalComparison(in: .pane)
        }
    }

    func requestOriginalComparison() {
        requestOriginalComparison(in: .sheet)
    }

    var canCheckOriginalDisk: Bool {
        guard canCompareOriginal, let window, window.isVisible, window.isKeyWindow,
              let tab = tabs.selectedTab, !tab.isReadOnly, tab.originalSaveBaseline != nil,
              unverifiedOriginalSaves[tab.id] == nil else { return false }
        return selectedOriginalAccess[tab.id] != nil
    }

    /// Use only the retained grant for the active original. No picker, writer, or automatic reload.
    func requestOriginalDiskCheck() {
        requestRetainedOriginalComparison(in: .sheet)
    }

    private func requestRetainedOriginalComparison(in presentation: ComparisonPresentation) {
        guard canCheckOriginalDisk, let tab = tabs.selectedTab, let baseline = tab.originalSaveBaseline,
              let access = selectedOriginalAccess[tab.id] else { return }
        if presentation == .pane {
            fileNotice = nil
            exitNotice = nil
        }
        comparisonRequest = ComparisonRequest(presentation: presentation, documentID: tab.id,
                                              revision: tab.document.revision, baseline: baseline,
                                              draftSource: tab.document.source, language: savedMenuLanguage,
                                              diskSource: .retainedOriginal(access))
    }

    func requestReopenedDiskComparison(_ id: UUID) {
        guard canCompareOriginal, canOutputSelectedSource, let change = reopenedDiskChange, change.id == id,
              let tab = tabs.selectedTab, let baseline = tab.originalSaveBaseline else { return }
        fileNotice = nil
        exitNotice = nil
        comparisonRequest = ComparisonRequest(presentation: .sheet, documentID: tab.id,
                                              revision: tab.document.revision, baseline: baseline,
                                              draftSource: tab.document.source, language: change.language,
                                              diskSource: comparisonSource(for: change, baseline: baseline))
    }

    private func comparisonSource(for change: ReopenedDiskChange, baseline: SelectedTextFile) -> ComparisonRequest.DiskSource {
        if case .legacyJapanese = baseline.format.encoding, baseline.format.encoding != change.disk.format.encoding {
            return .picker
        }
        return .captured(change.disk)
    }

    private func requestOriginalComparison(in presentation: ComparisonPresentation) {
        guard canCompareOriginal, let selected = tabs.selectedTab, let baseline = selectedComparisonBaseline else { return }
        fileNotice = nil
        exitNotice = nil
        comparisonRequest = ComparisonRequest(presentation: presentation, documentID: selected.id,
                                              revision: selected.document.revision, baseline: baseline,
                                              draftSource: selected.document.source, language: savedMenuLanguage)
    }

    // The picker and result share the same saved language for the lifetime of this request.
    func originalComparisonLanguage(for id: UUID) -> WorkspaceMenuLanguage? {
        guard let request = comparisonRequest, request.id == id else { return nil }
        return request.language
    }

    func cancelOriginalComparison(_ id: UUID) {
        guard comparisonRequest?.id == id else { return }
        comparisonRequest = nil
    }

    func dismissOriginalComparison(_ id: UUID) {
        guard comparisonReport?.id == id else { return }
        comparisonReport = nil
    }

    func dismissPaneComparison(_ id: UUID) {
        guard paneComparisonReport?.id == id else { return }
        paneComparisonReport = nil
    }

    @discardableResult
    func workspacePreviewLayoutChanged(width: CGFloat?) -> UUID? {
        if let width, workspacePaneLayout(width: width).previewWidth != nil {
            if workspacePreviewPresentationID == nil { workspacePreviewPresentationID = UUID() }
            return nil
        }
        paneJump = nil
        previewWasLastActive = false
        previewFindID = nil
        workspacePreviewPresentationID = nil
        discardWorkspaceImage()
        return invalidatePaneComparison()
    }

    func retireMarkdownPanePresentation() {
        paneJump = nil
        previewWasLastActive = false
        previewFindID = nil
        // An explicit close/reopen can happen before SwiftUI reports a layout change.
        if workspacePreviewPresentationID != nil { workspacePreviewPresentationID = UUID() }
        discardWorkspaceImage()
        invalidatePaneComparison()
    }

    @discardableResult
    private func invalidatePaneComparison() -> UUID? {
        paneComparisonReport = nil
        guard let request = comparisonRequest, request.presentation == .pane else { return nil }
        cancelOriginalComparison(request.id)
        // The in-flight read keeps its slot until the picker/read/comparison returns.
        return request.id
    }

    func isSelectedComparisonRevision(_ report: ComparisonReport) -> Bool {
        guard let tab = tabs.selectedTab else { return false }
        return tab.id == report.documentID && tab.document.revision == report.revision
    }

    func canOpenComparedDisk(_ id: UUID) -> Bool {
        guard let report = comparisonReport, report.id == id,
              report.comparison.diskStatus == .modified, report.diskTabRejection == nil, pendingDiscard == nil,
              !hasExclusiveOperation(excluding: .comparisonReport), tabs.canCreateTab, !hasNativeMarkedText,
              let tab = tabs.selectedTab else { return false }
        return tab.id == report.documentID && tab.document.revision == report.revision
    }

    /// Consumes the current comparison only when the captured disk version opens. No I/O or draft update.
    @discardableResult
    func openComparedDisk(_ id: UUID) -> UUID? {
        guard !Task.isCancelled, canOpenComparedDisk(id), let report = comparisonReport,
              let opened = appendComparisonTab(report.comparison.disk) else { return nil }
        comparisonReport = nil
        fileNotice = report.language.title("比較時に読み取ったディスク版を別タブに開きました。編集用コピーは変更していません。",
                                           "Opened the disk snapshot in a separate tab. Your edited copy is unchanged.",
                                           "くらべたときのふぁいるをべつのたぶでひらきました。へんしゅうようのこぴーはそのままです。")
        return opened
    }

    func canReadComparisonSelection(_ id: UUID) -> Bool {
        guard readingComparison?.id == id, let request = comparisonRequest, request.id == id else { return false }
        return canFinishOriginalComparison(request)
    }

    /// The caller handles one explicit picker selection and releases its scope before returning the snapshot.
    /// Only a legacy baseline fixes the decoder; Unicode baselines retain BOM detection.
    func readOriginalComparison(
        _ id: UUID, using readSelected: @MainActor (SelectedTextFile.LegacyJapaneseEncoding?) async throws -> SelectedTextFile?
    ) async {
        await readOriginalComparison(id, using: readSelected) { baseline, disk, draft in
            await Self.compareOriginal(baseline, disk, draft)
        }
    }

    func readOriginalComparison(
        _ id: UUID, using readSelected: @MainActor (SelectedTextFile.LegacyJapaneseEncoding?) async throws -> SelectedTextFile?,
        compare: @MainActor (SelectedTextFile, SelectedTextFile, String) async -> OriginalFileComparison,
        readLatest: @MainActor (URL, SelectedTextFile) async throws -> SelectedTextFile = {
            try await SelectedTextFile.readLatest(from: $0, matching: $1)
        }
    ) async {
        guard let request = comparisonRequest, request.id == id, readingComparison == nil else { return }
        readingComparison = (id, request.language, request.isDiskCheck)
        defer {
            readingComparison = nil
            cancelOriginalComparison(id)
        }
        guard !Task.isCancelled, validateComparisonSource(request) else { return }
        do {
            let legacyEncoding: SelectedTextFile.LegacyJapaneseEncoding?
            if case let .legacyJapanese(encoding) = request.baseline.format.encoding {
                legacyEncoding = encoding
            } else {
                legacyEncoding = nil
            }
            let disk: SelectedTextFile?
            switch request.diskSource {
            case .picker:
                disk = try await readSelected(legacyEncoding)
            case .captured(let captured):
                disk = captured
            case .retainedOriginal(let access):
                if request.isDiskCheck {
                    await performOriginalDiskCheck(request, access: access, readLatest: readLatest)
                    return
                }
                guard canFinishOriginalComparison(request) else { return }
                disk = try await readRetainedOriginal(request, access: access, readLatest: readLatest)
            case .saveConflict:
                guard canFinishOriginalComparison(request), window?.attachedSheet == nil,
                      let access = selectedOriginalAccess[request.documentID] else { return }
                do {
                    defer { withExtendedLifetime(access) {} }
                    disk = try await readRetainedOriginal(request, access: access, readLatest: readLatest)
                } catch is CancellationError {
                    return
                } catch SelectedTextFile.ReadError.notDownloaded {
                    // Selecting the same offline file again does not make its bytes available.
                    throw SelectedTextFile.ReadError.notDownloaded
                } catch {
                    // A replacement, or a file no longer readable through the retained
                    // access, still requires an explicit selection before comparison.
                    guard canFinishOriginalComparison(request), window?.attachedSheet == nil else { return }
                    disk = try await readSelected(legacyEncoding)
                }
            }
            guard let disk, canFinishOriginalComparison(request) else { return }
            if let legacyEncoding, disk.format.encoding != .legacyJapanese(legacyEncoding) {
                throw SelectedTextFile.ReadError.invalidLegacyEncoding
            }
            let comparison = await compare(request.baseline, disk, request.draftSource)
            // Keep the read slot reserved through calculation, then revalidate before displaying it.
            guard canFinishOriginalComparison(request) else { return }
            let report = ComparisonReport(id: id, documentID: request.documentID,
                                          revision: request.revision, comparison: comparison, language: request.language,
                                          initialSheetDiffPair: request.initialSheetDiffPair,
                                          initialPaneDiffPair: request.initialPaneDiffPair,
                                          diskTabRejection: comparison.diskStatus == .modified
                                              ? EditorSourceAdmission.rejection(for: comparison.disk.source) : nil)
            switch request.presentation {
            case .sheet: comparisonReport = report
            case .pane:
                discardWorkspaceImage()
                paneComparisonReport = report
            }
        } catch is CancellationError {
            // Cancelling the picker or the read must not publish a comparison.
        } catch {
            guard canFinishOriginalComparison(request) else { return }
            let language = request.language
            if request.diskSource.dependsOnOriginalContext, error as? SelectedTextFile.ReadError == .notDownloaded {
                fileNotice = Self.originalComparisonNotDownloadedNotice(language)
            } else if case .retainedOriginal = request.diskSource {
                fileNotice = language.title(
                    "同じ原本を確認できませんでした。必要なら「ファイル」→「原本の版を比較…」で比較先を選んでください。",
                    "Could not verify the same original. If needed, use File → Compare Original Versions… to choose a file to compare.",
                    "おなじげんぽんをかくにんできませんでした。ひつようなら「ふぁいる」→「もとのげんこうとくらべる…」でくらべるふぁいるをえらんでください。")
            } else {
                let prefix = language.title("比較先を読み取れませんでした。", "Could not read the file for comparison. ",
                                            "くらべるふぁいるをよみとれませんでした。")
                fileNotice = prefix + Self.readFailure(error, language: language)
            }
        }
    }

    private func retainedOriginalComparisonTab(_ request: ComparisonRequest, access: SelectedOpenAccess) -> ScratchTabs.Tab? {
        guard !Task.isCancelled, comparisonRequest?.id == request.id,
              let window, window.isVisible, window.isKeyWindow, window.attachedSheet == nil,
              !tabs.isComposing, !hasNativeMarkedText,
              let tab = tabs.selectedTab, tab.id == request.documentID, !tab.isReadOnly,
              tab.document.revision == request.revision, let baseline = tab.originalSaveBaseline,
              baseline.version == request.baseline.version, baseline.originalBytes == request.baseline.originalBytes,
              unverifiedOriginalSaves[tab.id] == nil, selectedOriginalAccess[tab.id] === access else { return nil }
        return tab
    }

    private func readRetainedOriginal(_ request: ComparisonRequest, access: SelectedOpenAccess,
        readLatest: @MainActor (URL, SelectedTextFile) async throws -> SelectedTextFile
    ) async throws -> SelectedTextFile {
        let disk = try await readLatest(access.url, request.baseline)
        // The real reader also checks the selected parent and version before and after reading.
        guard request.baseline.version.identifiesSameObject(as: disk.version),
              request.baseline.name.utf8.elementsEqual(disk.name.utf8) else {
            throw SelectedTextFile.ReadError.changedWhileReading
        }
        return disk
    }

    private func performOriginalDiskCheck(
        _ request: ComparisonRequest, access: SelectedOpenAccess,
        readLatest: @MainActor (URL, SelectedTextFile) async throws -> SelectedTextFile
    ) async {
        func publish(_ message: String) {
            exitNotice = nil
            currentFileNotice = .originalDiskCheck(documentID: request.documentID, revision: request.revision, message: message)
        }

        guard retainedOriginalComparisonTab(request, access: access) != nil else { return }
        let language = request.language
        do {
            let disk = try await readRetainedOriginal(request, access: access, readLatest: readLatest)
            guard let tab = retainedOriginalComparisonTab(request, access: access) else { return }
            if request.baseline.originalBytes == disk.originalBytes {
                publish(language.title("確認した原本の本文バイトは、最後に確認した保存版と同じです。",
                                       "The original’s bytes match the last confirmed saved version.",
                                       "かくにんしたげんぽんのほんぶんは、さいごにかくにんしたほぞんばんとおなじです。"))
            } else {
                exitNotice = nil
                currentFileNotice = .reopenedDiskChange(ReopenedDiskChange(
                    language: language, documentID: tab.id, baselineVersion: request.baseline.version,
                    disk: disk, skippedSearchJump: false
                ))
            }
        } catch is CancellationError {
            return
        } catch {
            guard retainedOriginalComparisonTab(request, access: access) != nil else { return }
            if error as? SelectedTextFile.ReadError == .notDownloaded {
                publish(Self.originalComparisonNotDownloadedNotice(language))
                return
            }
            publish(language.title("同じ原本の変更を確認できませんでした。必要なら原本を選び直してください。",
                                   "Could not verify changes to the same original. Select the original again if needed.",
                                   "おなじげんぽんのへんこうをかくにんできませんでした。ひつようならげんぽんをえらびなおしてください。"))
        }
    }

    private static func originalComparisonNotDownloadedNotice(_ language: WorkspaceMenuLanguage) -> String {
        language.title(
            "原本の本文はまだダウンロードされていません。Finderで原本を取得し、完了してから同じ操作をもう一度行ってください。",
            "The original’s contents have not been downloaded. Download the original in Finder, then repeat this command.",
            "もとのふぁいるのほんぶんはまだだうんろーどされていません。Finderでとり、おわってからおなじそうさをもういちどおこなってください。"
        )
    }

    @concurrent private nonisolated static func compareOriginal(
        _ baseline: SelectedTextFile, _ disk: SelectedTextFile, _ draft: String
    ) async -> OriginalFileComparison {
        OriginalFileComparison(baseline: baseline, disk: disk, draftSource: draft)
    }

    private func canFinishOriginalComparison(_ request: ComparisonRequest) -> Bool {
        guard !Task.isCancelled, comparisonRequest?.id == request.id, validateComparisonSource(request) else { return false }
        switch request.diskSource {
        case .saveConflict(let id):
            return selectedOriginalSaveConflict?.id == id && selectedOriginalAccess[request.documentID] != nil && canOutputSelectedSource
        case .retainedOriginal(let access):
            return retainedOriginalComparisonTab(request, access: access) != nil
        case .picker, .captured:
            return true
        }
    }

    private func validateComparisonSource(_ request: ComparisonRequest) -> Bool {
        let language = request.language
        guard !tabs.isComposing, !hasNativeMarkedText else {
            currentFileNotice = .blockedByComposition(language.title(
                "変換を確定またはキャンセルしてから、もう一度原本を比較してください。",
                "Confirm or cancel text composition, then compare with the original again.",
                "へんかんをかくていするか、とりけしてから、もういちどげんぽんをくらべてください。"
            ))
            return false
        }
        guard let selected = tabs.selectedTab, selected.id == request.documentID,
              selected.document.revision == request.revision else {
            fileNotice = language.title("手元の原稿が変わったため、比較をやり直してください。",
                                        "The draft changed. Compare with the original again.",
                                        "てもとのげんこうがかわったため、もういちどくらべてください。")
            return false
        }
        return true
    }

    var hasOriginalComparisonRead: Bool { comparisonRequest != nil || readingComparison != nil }
    var hasTabComparisonOperation: Bool {
        tabComparisonRequest != nil || readingTabComparisonID != nil || tabComparisonReport != nil
    }

    func invalidateWindowTabComparison() {
        tabComparisonRequest = nil
        tabComparisonReport = nil
    }

    func invalidateWindowOriginalComparison() {
        if let request = comparisonRequest, request.diskSource.dependsOnOriginalContext {
            cancelOriginalComparison(request.id)
        }
    }

    func dismissWorkspaceComparisons() {
        if let id = comparisonRequestID { cancelOriginalComparison(id) }
        if let id = comparisonReport?.id { dismissOriginalComparison(id) }
        if let id = tabComparisonRequestID ?? tabComparisonReport?.id { dismissTabComparison(id) }
    }
}
