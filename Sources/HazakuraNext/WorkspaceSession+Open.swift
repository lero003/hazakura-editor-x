import AppKit
import Foundation
import HazakuraNextCore
import HazakuraNextEditor

extension WorkspaceSession {
    struct OpenRequest {
        let id = UUID()
        let legacyEncoding: SelectedTextFile.LegacyJapaneseEncoding?
        let replacingTabID: UUID?
        let language: WorkspaceMenuLanguage
        var forEditing = false
        var droppedAccess: SelectedOpenAccess? = nil
        var conflictID: UUID? = nil
    }
    struct SystemDocumentRequest {
        let id = UUID()
        let selection: SystemDocumentSelection
        let language: WorkspaceMenuLanguage
    }
    var systemDocumentRequestID: UUID? { pendingSystemDocuments?.id }
    var systemDocumentLanguage: WorkspaceMenuLanguage? { pendingSystemDocuments?.language ?? readingSystemDocuments }
    var openRequest: UUID? { pendingOpen?.id }
    enum OpenPhase { case choosing, reading }
    var openOperationLanguage: WorkspaceMenuLanguage? { pendingOpen?.language ?? activeOpen?.language }

    static func readFailure(_ error: Error, language: WorkspaceMenuLanguage = .japanese, fromFolderList: Bool = false) -> String {
        if let imageError = error as? LocalImagePreview.PreparationError {
            return switch imageError {
            case .inputTooLarge: language.title("20 MiB以下の画像を選んでください。", "Choose an image up to 20 MiB.", "20 MiBいかのがぞうをえらんでください。")
            case .dimensionsTooLarge: language.title("画像の寸法が大きすぎます。", "The image dimensions are too large.", "がぞうがおおきすぎます。")
            default: language.title("画像の形式と拡張子を確認してください。", "Check the image format and filename extension.", "がぞうのけいしきとかくちょうしをたしかめてください。")
            }
        }
        return switch error as? SelectedTextFile.ReadError {
        case .tooLarge:
            language.title("10 MiB以下のテキストを選んでください。", "Choose a text file of 10 MiB or less.", "10 MiBまでのてきすとをえらんでください。")
        case .invalidUTF8, .invalidUTF16:
            language.title("文字コードが不正です。UTF-8またはBOM付きUTF-16のテキストを選んでください。",
                           "The file has an invalid encoding. Choose UTF-8 text or UTF-16 text with a BOM.",
                           "もじこーどがただしくありません。UTF-8かBOMつきUTF-16のてきすとをえらんでください。")
        case .invalidLegacyEncoding:
            language.title("指定した文字コードで原稿のバイト列を保ったまま読み込めません。",
                           "The file cannot be read with the selected encoding without losing its original bytes.",
                           "えらんだもじこーどでは、もとのばいとをたもったままよみこめません。")
        case .unsupportedEncoding:
            language.title("対応する文字コードはUTF-8とBOM付きUTF-16です。",
                           "This option supports UTF-8 and UTF-16 with a BOM.",
                           "このひらきかたではUTF-8とBOMつきUTF-16がつかえます。")
        case .unsupportedFileFormat:
            language.title("PDFの形式と判定したため、テキストとしては開けません。",
                           "This file has a PDF header and cannot be opened as plain text.",
                           "PDFのけいしきとわかったため、てきすととしてはひらけません。")
        case .nonTextControls:
            language.title("テキストとして扱えない制御文字が含まれています。",
                           "The file contains control characters that are not supported as text.",
                           "てきすととしてあつかえないせいぎょもじがはいっています。")
        case .changedWhileReading:
            language.title("読み込み中にファイルが更新されました。もう一度選んでください。",
                           "The file changed while it was being read. Select it again.",
                           "よみこみちゅうにふぁいるがかわりました。もういちどえらんでください。")
        case .notDownloaded:
            if fromFolderList {
                language.title("このファイルの本文はまだダウンロードされていません。Finderでこのファイルをダウンロードし、完了したら一覧を取り直して選んでください。",
                               "The file’s contents have not been downloaded. Download this file in Finder, then refresh the folder list and select it again.",
                               "このふぁいるのほんぶんはまだだうんろーどされていません。Finderでこのふぁいるをだうんろーどし、おわったらいちらんをとりなおしてえらんでください。")
            } else {
                language.title("このファイルの本文はまだダウンロードされていません。Finderでこのファイルをダウンロードし、完了したら選び直してください。",
                               "The file’s contents have not been downloaded. Download this file in Finder, then select it again.",
                               "このふぁいるのほんぶんはまだだうんろーどされていません。Finderでこのふぁいるをだうんろーどし、おわったらえらびなおしてください。")
            }
        case .notRegularFile, .invalidLocation:
            language.title("通常のテキストファイルを選んでください。", "Choose a regular text file.", "ふつうのてきすとふぁいるをえらんでください。")
        case .accessDenied, nil:
            language.title("ファイルを読み取れません。リンク先ではなくファイルそのものを選び、アクセス権も確認してください。",
                           "Choose the file itself rather than a link, and check that you have permission to read it.",
                           "りんくではなくふぁいるそのものをえらび、よみとるけんげんがあるかたしかめてください。")
        }
    }

    func requestOpen(legacyEncoding: SelectedTextFile.LegacyJapaneseEncoding? = nil) {
        guard canAddTab else { return }
        enqueueOpen(OpenRequest(legacyEncoding: legacyEncoding, replacingTabID: nil, language: savedMenuLanguage))
    }

    var supportsEditableOriginals: Bool { recovery != nil && !recoveryUnavailable }
    var canOpenForEditing: Bool {
        supportsEditableOriginals && canChangeTab && (tabs.canCreateTab || !selectedOriginalAccess.isEmpty)
    }

    func requestOpenForEditing(legacyEncoding: SelectedTextFile.LegacyJapaneseEncoding? = nil) {
        guard canOpenForEditing else { return }
        enqueueOpen(OpenRequest(legacyEncoding: legacyEncoding, replacingTabID: nil,
                                language: savedMenuLanguage, forEditing: true))
    }

    func noticeBlockedSystemDocumentOpen() {
        fileNotice = savedMenuLanguage.title("操作や文字変換を終えてから、もう一度原稿を開いてください。",
                                            "Finish the current operation or text composition, then open the manuscripts again.",
                                            "そうさやもじのへんかんをおえてから、もういちどげんこうをひらいてください。")
    }

    @discardableResult
    func requestSystemDocumentOpen(_ selection: SystemDocumentSelection) -> Bool {
        guard !selection.isEmpty else { return false }
        // Finder may deliver its launch event just after didFinishLaunching.
        if let pending = pendingFolderCatalog, case .launch = pending.reason {
            cancelFolderCatalog(pending.id)
            if activeFolderReadID == pending.id { activeFolderReadID = nil }
        }
        guard window != nil, canChangeTab, !hasUnconfirmedReviewedEdit else {
            noticeBlockedSystemDocumentOpen()
            return false
        }
        fileNotice = nil
        exitNotice = nil
        pendingSystemDocuments = SystemDocumentRequest(selection: selection, language: savedMenuLanguage)
        return true
    }

    func cancelSystemDocumentOpen(_ id: UUID) {
        if pendingSystemDocuments?.id == id { pendingSystemDocuments = nil }
    }

    func readSystemDocuments(
        _ id: UUID, read: ((URL) async throws -> SelectedTextFile)? = nil
    ) async {
        guard let request = pendingSystemDocuments, request.id == id, readingSystemDocuments == nil,
              let owner = window else { return }
        let language = request.language
        let forEditing = supportsEditableOriginals
        readingSystemDocuments = language
        defer {
            cancelSystemDocumentOpen(id)
            readingSystemDocuments = nil
        }
        func stillCurrent() -> Bool {
            guard !Task.isCancelled, pendingSystemDocuments?.id == id, window === owner else { return false }
            guard owner.attachedSheet == nil, folderInputIsCommitted, !hasUnconfirmedReviewedEdit else {
                noticeBlockedSystemDocumentOpen()
                return false
            }
            return true
        }
        var images: [ImagePreviewReport] = []
        var firstSelected: UUID?
        var firstDiskChange: ReopenedDiskChange?
        var failed = request.selection.skipped
        var firstFailure: String?
        for access in request.selection.files {
            guard stillCurrent() else { return }
            do {
                if LocalImagePreview.supportsDocument(named: access.url.lastPathComponent) {
                    let preview = try await LocalImagePreview.readDocument(from: access.url)
                    guard stillCurrent() else { return }
                    images.append(ImagePreviewReport(id: UUID(), language: language, name: access.url.lastPathComponent, image: preview.image))
                    continue
                }
                let file = if let read {
                    try await read(access.url)
                } else if forEditing {
                    try await SelectedTextFile.readForEditing(from: access.url)
                } else {
                    try await SelectedTextFile.read(from: access.url)
                }
                guard stillCurrent() else { return }
                switch openTab(matching: file, at: access.url) {
                case .otherName:
                    failed += 1
                    firstFailure = firstFailure ?? Self.otherOpenNameNotice(language)
                    continue
                case .exact(let existing):
                    if firstSelected == nil {
                        firstSelected = existing.id
                        firstDiskChange = reopenedDiskChange(for: existing, disk: file, language: language)
                    }
                    continue
                case .none: break
                }
                // A replaced path may still have an unsaved editable tab. Do not open it for writing again.
                if selectedOriginalAccess.values.contains(where: { $0.url.pathComponents == access.url.pathComponents }) {
                    failed += 1
                    firstFailure = firstFailure ?? language.title("同じ場所の原稿が開いています。原本の版を比較してください。",
                                                                  "A manuscript at the same path is already open. Compare versions from its tab.",
                                                                  "おなじばしょのげんこうがひらいています。もとのはんをくらべてください。")
                    continue
                }
                guard tabs.canCreateTab else {
                    failed += 1
                    firstFailure = firstFailure ?? language.title("別のタブを閉じてから開き直してください。",
                                                                  "Close another tab and try again.",
                                                                  "べつのたぶをとじてから、ひらきなおしてください。")
                    continue
                }
                if let rejection = EditorSourceAdmission.rejection(for: file.source) {
                    failed += 1
                    firstFailure = firstFailure ?? Self.editorAdmissionNotice(rejection, language: language)
                    continue
                }
                if let opened = forEditing
                    ? openEditableOriginal(file, access: access, language: language) : appendReadOnlyTab(file) {
                    if !forEditing { openedPaths[opened] = access.url.path(percentEncoded: false) }
                    firstSelected = firstSelected ?? opened
                    // Subsequent reads never take the eventual focus away from the first delivered manuscript.
                    if let firstSelected { activateTab(firstSelected) }
                } else {
                    failed += 1
                }
            } catch is CancellationError {
                return
            } catch {
                guard stillCurrent() else { return }
                failed += 1
                firstFailure = firstFailure ?? Self.readFailure(error, language: language)
            }
        }
        guard stillCurrent() else { return }
        if let firstSelected { activateTab(firstSelected) }
        if let first = images.first {
            queuedImageReports = Array(images.dropFirst())
            imagePreviewReport = first
        }
        if failed > 0 {
            fileNotice = language.title("開けなかったファイル：\(failed)件。",
                                        failed == 1 ? "1 file could not be opened." : "\(failed) files could not be opened.",
                                        "ひらけなかったふぁいる：\(failed)けん。") + (firstFailure.map { " \($0)" } ?? "")
        } else if let firstDiskChange, matchesReopenedDiskChange(firstDiskChange) {
            currentFileNotice = .reopenedDiskChange(firstDiskChange)
        } else if images.isEmpty, let firstSelected {
            await requestWorkspaceForDocument(firstSelected, isCurrent: stillCurrent)
        }
    }

    func canAcceptDroppedFile(from documentID: UUID?) -> Bool {
        // Like the Open menu, a drop can return to an existing original without allocating a tab.
        window != nil && tabs.selectedID == documentID && (canAddTab || canOpenForEditing)
    }

    /// Reserve the ordinary open slot before returning to AppKit. This is an explicit
    /// selection of this URL only, not authority to open or retain its parent folder.
    func requestDroppedFile(_ url: URL, from documentID: UUID?) -> Bool {
        guard canAcceptDroppedFile(from: documentID), SelectedFileURL.isLocalAbsolute(url) else { return false }
        enqueueOpen(OpenRequest(legacyEncoding: nil, replacingTabID: nil, language: savedMenuLanguage,
                                forEditing: supportsEditableOriginals, droppedAccess: SelectedOpenAccess(droppedURL: url)))
        return true
    }

    func isOpeningDroppedFile(_ id: UUID) -> Bool {
        pendingOpen?.id == id && pendingOpen?.droppedAccess != nil
    }

    func readDroppedFile(
        _ id: UUID, read: ((URL) async throws -> SelectedTextFile)? = nil
    ) async {
        guard isOpeningDroppedFile(id), let request = pendingOpen, let access = request.droppedAccess else { return }
        await finishOpen(id) { _ in
            guard beginOpenRead(id) else { return nil }
            if try await previewDocumentIfRequested(access.url, request: id) { return nil }
            let file = if let read {
                try await read(access.url)
            } else if request.forEditing {
                try await SelectedTextFile.readForEditing(from: access.url)
            } else {
                try await SelectedTextFile.read(from: access.url)
            }
            return (file, access)
        }
    }

    func isOpeningForEditing(_ id: UUID) -> Bool {
        pendingOpen?.id == id && pendingOpen?.forEditing == true && pendingOpen?.droppedAccess == nil
    }

    var canReopenSelectedFile: Bool {
        guard let tab = tabs.selectedTab else { return false }
        return tab.isReadOnly && !tab.isComparisonSnapshot && canChangeTab
    }

    func requestReopenSelectedFile(legacyEncoding: SelectedTextFile.LegacyJapaneseEncoding?) {
        guard canReopenSelectedFile, let id = tabs.selectedID else { return }
        enqueueOpen(OpenRequest(legacyEncoding: legacyEncoding, replacingTabID: id, language: savedMenuLanguage))
    }

    func isReopeningFile(_ id: UUID) -> Bool {
        pendingOpen?.id == id && pendingOpen?.replacingTabID != nil && pendingOpen?.conflictID == nil
    }

    func isOpeningLatestAfterConflict(_ id: UUID) -> Bool {
        pendingOpen?.id == id && pendingOpen?.conflictID != nil
    }

    func openLatestAfterConflict(
        _ request: UUID, read: @MainActor (URL, SelectedTextFile) async throws -> SelectedTextFile = {
            try await SelectedTextFile.readLatest(from: $0, matching: $1)
        }
    ) async {
        guard isOpeningLatestAfterConflict(request), let pendingOpen, let conflictID = pendingOpen.conflictID,
              let id = pendingOpen.replacingTabID, activeOpen == nil else { return }
        let owner = window
        let language = pendingOpen.language
        activeOpen = (.reading, language)
        defer {
            activeOpen = nil
            cancelOpen(request)
        }
        guard selectedOriginalSaveConflict?.id == conflictID, let access = selectedOriginalAccess[id],
              canContinueOpen(request), supportsEditableOriginals, canOutputSelectedSource,
              window?.attachedSheet == nil, let attempt = tabs.prepareOriginalSave(for: id) else { return }
        let unchanged = language.title("最新版を開けませんでした。手元の原稿はそのままです。",
                                      "Could not open the latest version. Your draft is unchanged.",
                                      "さいしんばんをひらけませんでした。てもとのげんこうはそのままです。")
        func canFinish() -> Bool {
            window === owner && selectedOriginalSaveConflict?.id == conflictID &&
                selectedOriginalAccess[id] === access && window?.attachedSheet == nil &&
                canOutputSelectedSource && canContinueOpen(request)
        }
        do {
            let latest = try await read(access.url, attempt.baseline)
            guard canFinish(), admitSourceToEditor(latest.source, language: language) else { return }
            guard let latestID = appendLatestOriginalTab(latest, preserving: attempt) else {
                fileNotice = unchanged
                return
            }
            releaseOriginalAccess(for: id)
            bindOriginalAccess(access, to: latestID)
            clearOriginalSaveConflict(for: id)
            fileNotice = language.title("ディスクの最新版を編集用に開きました。手元の原稿は保存先を持たない別タブに残っています。",
                                        "Opened the latest disk version for editing. Your draft remains in its tab, without a save location.",
                                        "でぃすくのさいしんばんをへんしゅうようにひらきました。てもとのげんこうは、ほぞんさきのないべつのたぶにのこっています。")
        } catch is CancellationError {
            return
        } catch {
            guard canFinish() else { return }
            if error as? SelectedTextFile.ReadError == .changedWhileReading {
                fileNotice = unchanged + language.title(" 同じファイルであることを確認できません。比較または別名保存をお試しください。",
                    " Could not verify the same file. Try comparing versions or saving your draft under a new name.",
                    " おなじふぁいるかかくにんできません。くらべるか、べつのなまえでほぞんしてください。")
            } else {
                fileNotice = unchanged + " " + Self.readFailure(error, language: language)
            }
        }
    }

    func enqueueOpen(_ request: OpenRequest) {
        exitNotice = nil
        fileNotice = nil
        pendingOpen = request
    }

    var cancellableOpenReadID: UUID? { activeOpen?.phase == .reading ? openRequest : nil }
    var isFinishingCancelledOpen: Bool { openRequest == nil && activeOpen != nil }

    /// Called only after a picker selection or an accepted drop, before reading its contents.
    func beginOpenRead(_ request: UUID) -> Bool {
        guard activeOpen?.phase == .choosing, canContinueOpen(request) else { return false }
        activeOpen?.phase = .reading
        return true
    }

    func cancelOpenRead(_ request: UUID) {
        guard cancellableOpenReadID == request else { return }
        cancelOpen(request)
    }

    func cancelOpen(_ request: UUID) {
        if openRequest == request { pendingOpen = nil }
    }

    func openSelectedFile(
        _ request: UUID, displayURL: () -> URL? = { nil }, read: (SelectedTextFile.LegacyJapaneseEncoding?) async throws -> SelectedTextFile?
    ) async {
        guard !isOpeningForEditing(request), !isOpeningDroppedFile(request), !isOpeningLatestAfterConflict(request) else { return }
        await finishOpen(request, displayURL: displayURL) { encoding in
            guard let file = try await read(encoding) else { return nil }
            return (file, nil)
        }
    }

    func previewDocumentIfRequested(_ url: URL, request: UUID) async throws -> Bool {
        guard let pendingOpen, pendingOpen.id == request, pendingOpen.legacyEncoding == nil,
              pendingOpen.replacingTabID == nil, pendingOpen.conflictID == nil,
              LocalImagePreview.supportsDocument(named: url.lastPathComponent) else { return false }
        let owner = window
        let preview = try await LocalImagePreview.readDocument(from: url)
        if window === owner, owner?.attachedSheet == nil, canContinueOpen(request) {
            imagePreviewReport = ImagePreviewReport(id: request, language: pendingOpen.language,
                                                    name: url.lastPathComponent, image: preview.image)
        }
        return true
    }

    func openSelectedFileForEditing(
        _ request: UUID, choose: (SelectedTextFile.LegacyJapaneseEncoding?) async throws -> SelectedOpenAccess?
    ) async {
        guard isOpeningForEditing(request), supportsEditableOriginals else { return }
        let owner = window
        await finishOpen(request) { encoding in
            guard let access = try await choose(encoding), window === owner, beginOpenRead(request) else { return nil }
            defer { withExtendedLifetime(access) {} }
            if try await previewDocumentIfRequested(access.url, request: request) { return nil }
            let file = try await SelectedTextFile.readForEditing(from: access.url, legacyEncoding: encoding)
            return (file, access)
        }
    }

    @discardableResult
    func openEditableOriginal(_ file: SelectedTextFile, access: SelectedOpenAccess?, language: WorkspaceMenuLanguage) -> UUID? {
        guard let id = appendEditableTab(file) else {
            fileNotice = language.title("同じ原本がすでに開いているか、タブが上限に達しています。",
                                        "The original is already open for editing, or the tab limit has been reached.",
                                        "おなじもとのふぁいるがすでにひらいているか、たぶがいっぱいです。")
            return nil
        }
        if let access { bindOriginalAccess(access, to: id) }
        return id
    }

    /// Only a direct file picker may attach a new grant, never a successful read
    /// by itself. A denied old grant remains reserved until this check succeeds.
    private func confirmOriginalAccess(_ file: SelectedTextFile, access: SelectedOpenAccess, for tab: ScratchTabs.Tab,
                                       replacing previous: SelectedOpenAccess?, request: UUID, owner: NSWindow?,
                                       language: WorkspaceMenuLanguage) async {
        guard let baseline = tab.originalSaveBaseline else { return }
        let generation = firstSaveWindowGeneration
        let selectedID = tabs.selectedID
        func matchesPickedVersion(_ picked: SelectedTextFile) -> Bool {
            baseline.version == picked.version && baseline.originalBytes == picked.originalBytes &&
                baseline.format.encoding == picked.format.encoding && SourceEquality.matches(baseline.name, picked.name)
        }
        let verified: SelectedTextFile?
        let pathMatches = previous.map { SourceEquality.matches($0.url.path, access.url.path) } ?? true
        if baseline.hasObservedParent, file.hasObservedParent, matchesPickedVersion(file),
           pathMatches {
            // Recheck the observed parent, exact leaf and pinned file under the new grant.
            verified = try? await SelectedTextFile.readLatest(from: access.url, matching: baseline)
        } else {
            verified = nil
        }
        guard !Task.isCancelled, firstSaveWindowGeneration == generation, window === owner,
              window?.attachedSheet == nil, canContinueOpen(request) else { return }
        guard tabs.selectedID == selectedID, selectedOriginalAccess[tab.id] === previous,
              previous == nil || originalAccessNeedsReselection.contains(tab.id),
              unverifiedOriginalSaves[tab.id] == nil,
              let liveTab = tabs.tabs.first(where: { $0.id == tab.id }), liveTab.document.revision == tab.document.revision,
              let live = liveTab.originalSaveBaseline, matchesPickedVersion(live),
              let verified, matchesPickedVersion(verified),
              !selectedOriginalAccess.contains(where: { id, held in
                  id != tab.id && SourceEquality.matches(held.url.path, access.url.path)
              }), activateTab(tab.id) else {
            fileNotice = language.title(
                "開いたときと同じ原本と版を確認できなかったため、保存先は変更していません。編集中の原稿は別の名前で保存できます。",
                "Could not confirm the same original and version. The save location is unchanged. You can save your edits under a new name.",
                "おなじふぁいるとばんをかくにんできなかったため、ほぞんさきはかえていません。べつのなまえでほぞんできます。"
            )
            return
        }
        bindOriginalAccess(access, to: tab.id)
        fileNotice = previous == nil ? nil : language.title(
            "原本を選び直しました。まだ保存していません。⌘Sで保存を試してください。",
            "The original was selected again. Nothing has been saved yet. Press Command-S to retry saving.",
            "もとのふぁいるをえらびなおしました。まだほぞんしていません。⌘Sでもういちどほぞんをためしてください。"
        )
    }

    private func finishOpen(
        _ request: UUID, displayURL: () -> URL? = { nil },
        read: (SelectedTextFile.LegacyJapaneseEncoding?) async throws -> (SelectedTextFile, SelectedOpenAccess?)?
    ) async {
        guard let pendingOpen, pendingOpen.id == request, activeOpen == nil else { return }
        let owner = window
        let language = pendingOpen.language
        activeOpen = (.choosing, language)
        defer {
            activeOpen = nil
            cancelOpen(request)
        }
        guard canContinueOpen(request) else { return }
        do {
            // The editor may have regained focus and started composing during the read.
            guard let (file, access) = try await read(pendingOpen.legacyEncoding),
                  window === owner, canContinueOpen(request) else { return }
            let choseDirectly = pendingOpen.forEditing && pendingOpen.droppedAccess == nil &&
                pendingOpen.conflictID == nil && supportsEditableOriginals
            if pendingOpen.forEditing, let access, supportsEditableOriginals,
               let existing = tabs.tabs.first(where: { tab in
                   guard let held = selectedOriginalAccess[tab.id] else { return false }
                   return SourceEquality.matches(held.url.path, access.url.path)
               }), let baseline = existing.originalSaveBaseline {
                if choseDirectly, originalAccessNeedsReselection.contains(existing.id),
                   let previous = selectedOriginalAccess[existing.id] {
                    await confirmOriginalAccess(file, access: access, for: existing, replacing: previous,
                                                request: request, owner: owner, language: language)
                    return
                }
                // Otherwise reuse the native editor without changing its baseline or grant.
                guard baseline.workspaceTabFingerprint == file.workspaceTabFingerprint,
                      baseline.format.encoding == file.format.encoding || baseline.originalBytes != file.originalBytes else {
                    fileNotice = language.title(
                        "同じ場所の原稿が開いています。原本の版を比較してください。",
                        "A manuscript at the same path is already open. Compare versions from its tab.",
                        "おなじばしょのげんこうがひらいています。もとのはんをくらべてください。"
                    )
                    return
                }
                guard activateTab(existing.id) else { return }
                if let change = reopenedDiskChange(for: existing, disk: file, language: language) {
                    currentFileNotice = .reopenedDiskChange(change)
                }
                return
            }
            if choseDirectly, let access, let unbound = tabs.tabs.first(where: { tab in
                selectedOriginalAccess[tab.id] == nil &&
                    tab.originalSaveBaseline?.version.identifiesSameObject(as: file.version) == true
            }) {
                await confirmOriginalAccess(file, access: access, for: unbound, replacing: nil,
                                            request: request, owner: owner, language: language)
                return
            }
            guard admitSourceToEditor(file.source, language: language) else { return }
            if pendingOpen.forEditing {
                guard let access, supportsEditableOriginals else { return }
                if case .otherName = openTab(matching: file, at: access.url) {
                    fileNotice = Self.otherOpenNameNotice(language)
                    return
                }
                guard tabs.canCreateTab else {
                    fileNotice = language.title("新しい原稿を開くには、別のタブを閉じてください。",
                                                "Close another tab to open a new manuscript.",
                                                "あたらしいげんこうをひらくには、べつのたぶをとじてください。")
                    return
                }
                if let opened = openEditableOriginal(file, access: access, language: language), choseDirectly {
                    await requestWorkspaceForDocument(opened) { window === owner && canContinueOpen(request) }
                }
            } else if let replacingID = pendingOpen.replacingTabID {
                switch (pendingOpen.legacyEncoding, file.format.encoding) {
                case let (.some(requested), .legacyJapanese(actual)) where requested == actual:
                    break
                case (.none, .utf8), (.none, .utf8BOM), (.none, .utf16LE), (.none, .utf16BE):
                    break
                default:
                    fileNotice = language.title("指定した文字コードで読み直せませんでした。元のタブはそのままです。",
                                                "Could not reopen with the selected encoding. The original tab is unchanged.",
                                                "えらんだもじこーどでよみなおせませんでした。もとのたぶはそのままです。")
                    return
                }
                guard replaceReadOnlyTab(file, replacing: replacingID) else {
                    fileNotice = language.title(
                        "開いたときと同じ版のファイルではないため、読み直しませんでした。別のタブで開いて確認してください。",
                        "The selected file does not match the version you opened. Open it in a separate tab to review it.",
                        "ひらいたときとおなじばんではないため、よみなおしませんでした。べつのたぶでひらいてかくにんしてください。"
                    )
                    return
                }
                if let id = tabs.selectedID { openedPaths[id] = displayURL()?.path(percentEncoded: false) }
            } else if let opened = appendReadOnlyTab(file) {
                openedPaths[opened] = (access?.url ?? displayURL())?.path(percentEncoded: false)
            } else {
                fileNotice = language.title("開けませんでした。別のタブを閉じてから、もう一度お試しください。",
                                            "Could not open the file. Close another tab and try again.",
                                            "ひらけませんでした。べつのたぶをとじてから、もういちどおためしください。")
            }
        } catch is CancellationError {
            return
        } catch {
            guard window === owner, canContinueOpen(request) else { return }
            let failure = pendingOpen.replacingTabID == nil
                ? language.title("開けませんでした。", "Could not open the file. ", "ひらけませんでした。")
                : language.title("読み直せませんでした。", "Could not reopen the file. ", "よみなおせませんでした。")
            fileNotice = failure + Self.readFailure(error, language: language)
        }
    }

    private func canContinueOpen(_ request: UUID) -> Bool {
        guard !Task.isCancelled, let pendingOpen, pendingOpen.id == request else { return false }
        if pendingOpen.droppedAccess != nil, window == nil || window?.attachedSheet != nil { return false }
        if let replacingID = pendingOpen.replacingTabID, tabs.selectedID != replacingID {
            fileNotice = pendingOpen.language.title("選択中のタブが変わったため、読み直しませんでした。",
                                                    "The selected tab changed, so the file was not reopened.",
                                                    "えらんだたぶがかわったため、よみなおしませんでした。")
            return false
        }
        guard !tabs.isComposing, !hasNativeMarkedText else {
            fileNotice = pendingOpen.language.title("変換を確定またはキャンセルしてから、もう一度ファイルを開いてください。",
                                                    "Confirm or cancel text composition, then try opening the file again.",
                                                    "へんかんをかくていするか、とりけしてから、もういちどふぁいるをひらいてください。")
            return false
        }
        return true
    }

    var hasFileOpenOperation: Bool { pendingOpen != nil || activeOpen != nil }
    var hasSystemDocumentOpenOperation: Bool { systemDocumentLanguage != nil }

    func invalidateWindowOpenRequests() {
        if let pendingOpen, pendingOpen.droppedAccess != nil || pendingOpen.conflictID != nil { cancelOpen(pendingOpen.id) }
        pendingSystemDocuments = nil
        releaseWindowOriginalAccess()
    }
}
