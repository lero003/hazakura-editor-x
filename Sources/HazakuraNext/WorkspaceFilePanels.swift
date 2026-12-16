import AppKit
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI
import UniformTypeIdentifiers

import Observation

@MainActor @Observable
final class WorkspaceFilePanels {
    private let session: WorkspaceSession
    @ObservationIgnored private var activeOpenPanel: OpenPanelPresentation?
    @ObservationIgnored private var savePanel: NSSavePanel?
    @ObservationIgnored private var rescueCloseAlert: NSAlert?
    @ObservationIgnored private var sidebarTrashPrompt: SidebarTrashPrompt?
    private var rescueClosePrompt: RescueClosePrompt?

    init(session: WorkspaceSession) { self.session = session }

    var rescueClosePromptID: UUID? { rescueClosePrompt?.id }
    private var openPanel: NSOpenPanel? { activeOpenPanel?.panel }
    private var openLanguage: WorkspaceMenuLanguage { session.openOperationLanguage ?? .japanese }

    func cancelOpenPanel() { openPanel?.cancel(nil) }

    func cancelOpenPanel(forFolderEntry id: UUID) {
        if let activeOpenPanel, activeOpenPanel.folderEntryID == id { activeOpenPanel.panel.cancel(nil) }
    }

    func cancelOpenPanel(forComparison id: UUID) {
        if let activeOpenPanel, activeOpenPanel.comparisonID == id { activeOpenPanel.panel.cancel(nil) }
    }

    func requestRescueClose() {
        guard rescueClosePrompt == nil, let window = session.window,
              window.isVisible, window.isKeyWindow else { return }
        guard let receiptID = session.currentEditRescueReceiptID() else {
            session.exitNotice = "救出後の本文を照合できません。変換を確定または取り消し、必要なら救出コピーを保存し直してください。"
            return
        }
        rescueClosePrompt = RescueClosePrompt(receiptID: receiptID, windowID: ObjectIdentifier(window))
    }

    func confirmEditRescueCloseRequest(_ id: UUID) async {
        guard let rescueClosePrompt, rescueClosePrompt.id == id else { return }
        await confirmEditRescueClose(rescueClosePrompt)
    }

    func didChangeKeyWindow(_ keyWindow: NSWindow) {
        guard let prompt = sidebarTrashPrompt, keyWindow !== prompt.window else { return }
        if let sheet = prompt.sheet, keyWindow === sheet || keyWindow.sheetParent === sheet { return }
        dismissSidebarTrashPrompt(prompt)
    }

    func dismissSidebarTrash() {
        if let prompt = sidebarTrashPrompt { dismissSidebarTrashPrompt(prompt) }
    }

    func workspaceDidDisappear() {
        dismissSidebarTrash()
        let open = openPanel
        let save = savePanel
        session.workspaceViewDidDisappear()
        let alertWindow = rescueCloseAlert?.window
        rescueClosePrompt = nil
        rescueCloseAlert = nil
        if let alertWindow, let parent = alertWindow.sheetParent, parent.attachedSheet === alertWindow {
            parent.endSheet(alertWindow, returnCode: .alertFirstButtonReturn)
        }
        activeOpenPanel = nil
        savePanel = nil
        open?.cancel(nil)
        save?.cancel(nil)
    }

    func presentFolderOperation(_ id: UUID) async {
        if session.hasSidebarTrashRequest {
            await presentSidebarTrash(id)
        } else if session.hasSidebarRenameRequest {
            await session.renameSidebarEntry(id, chooseParent: { try await chooseParentForSidebarRename(id) })
        } else if case let .sidebarCreate(folder, parent, name, _)? = session.folderCatalogPresentation(for: id) {
            await pickFolderForMarkdownCreation(id, folder: folder.catalog, parent: parent?.catalog, name: name)
        } else {
            await session.readFolderCatalog(id, chooseSidebarRoot: {
                try await self.chooseSidebarRoot(id)
            }, reselectRecentRoot: { reason in
                try await self.chooseSidebarRoot(id, reselecting: reason)
            }) {
                try await pickFolderCatalog(id)
            }
        }
    }

    func presentFolderEntry(_ id: UUID) async {
        await session.readPreparedFolderEntry(id) { try await pickFolderForEntry($0) }
    }

    func presentCopySave(_ id: UUID) async {
        defer { session.cancelSaveCopy(id) }
        guard session.prepareSaveCopyDestination(id), let request = session.saveCopyRequest else { return }
        let warnAboutSize = request.isEditRescue ? false : await request.mayExceedOpenLimit
        guard session.prepareSaveCopyDestination(id) else { return }
        await withSelectedDestination(for: .copy(request, warnAboutSize: warnAboutSize)) { destination in
            await session.writeRequestedCopy(id, to: destination.url)
        }
    }

    func presentExport(_ id: UUID) async {
        defer { session.cancelExport(id) }
        guard let request = await session.prepareExportDestination(id) else { return }
        let purpose: SavePurpose
        if request.bookCount == nil {
            purpose = .export(request.format, request)
        } else {
            purpose = request.format == .pdf ? .bookPDF(request) : .bookEPUB(request)
        }
        await withSelectedDestination(for: purpose) { destination in
            await session.writeRequestedExport(id, to: destination.url)
        }
    }

    func presentOriginalComparison(_ id: UUID) async {
        await session.readOriginalComparison(id) { encoding in
            try await readThroughOpenPanel(for: .compare(encoding), comparisonID: id, beforeRead: {
                session.canReadComparisonSelection(id)
            }) { session.comparisonRequestID == id }
        }
    }

    @MainActor
    private final class SidebarTrashPrompt {
        let id: UUID
        let window: NSWindow
        var sheet: NSWindow?

        init(id: UUID, window: NSWindow) {
            self.id = id
            self.window = window
        }
    }

    private struct OpenPanelPresentation {
        let panel: NSOpenPanel
        let comparisonID: UUID?
        let folderEntryID: UUID?
    }

    private struct RescueClosePrompt: Identifiable {
        let id = UUID()
        let receiptID: UUID
        let windowID: ObjectIdentifier
    }

    private enum SavePurpose {
        case firstSave(WorkspaceSession.FirstSaveRequest)
        case copy(WorkspaceSession.SaveCopyRequest, warnAboutSize: Bool)
        case export(WorkspaceSession.ExportFormat, WorkspaceSession.ExportRequest)
        case bookEPUB(WorkspaceSession.ExportRequest)
        case bookPDF(WorkspaceSession.ExportRequest)
    }
    private enum OpenPurpose {
        case open(SelectedTextFile.LegacyJapaneseEncoding?, WorkspaceMenuLanguage)
        case reopen(SelectedTextFile.LegacyJapaneseEncoding?, WorkspaceMenuLanguage)
        case compare(SelectedTextFile.LegacyJapaneseEncoding?)
    }

    private func confirmEditRescueClose(_ prompt: RescueClosePrompt) async {
        defer {
            if rescueClosePrompt?.id == prompt.id { rescueClosePrompt = nil }
        }
        guard !Task.isCancelled, rescueClosePrompt?.id == prompt.id, rescueCloseAlert == nil,
              let window = session.window, ObjectIdentifier(window) == prompt.windowID,
              window.isVisible, window.isKeyWindow,
              session.currentEditRescueReceiptID() == prompt.receiptID,
              let title = session.editRescueTargetTitle else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "「\(title)」のタブを閉じますか？"
        alert.informativeText = "必要な本文が救出コピーにあることを確認した場合だけ閉じてください。このタブの編集履歴は失われますが、救出コピーと復旧記録は変更しません。"
        let cancel = alert.addButton(withTitle: "キャンセル")
        cancel.keyEquivalent = "\u{1B}"
        let close = alert.addButton(withTitle: "確認してタブを閉じる")
        close.keyEquivalent = ""
        close.hasDestructiveAction = true
        rescueCloseAlert = alert
        defer {
            if rescueCloseAlert === alert { rescueCloseAlert = nil }
        }
        let answer = await alert.beginSheetModal(for: window)
        let approved = answer == .alertSecondButtonReturn
        if approved {
            // The modal response can arrive before AppKit finishes detaching the sheet.
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
        guard !Task.isCancelled, rescueClosePrompt?.id == prompt.id, rescueCloseAlert === alert,
              session.window === window, window.isVisible else { return }
        if approved, window.attachedSheet != nil || alert.window.sheetParent != nil {
            session.exitNotice = "確認画面の終了を確かめられなかったため、タブは閉じていません。"
            return
        }
        session.completeEditRescueCloseConfirmation(prompt.receiptID, approved: approved)
    }

    func presentRequestedOpen(_ id: UUID) async {
        if session.isOpeningLatestAfterConflict(id) {
            await session.openLatestAfterConflict(id)
        } else if session.isOpeningDroppedFile(id) {
            await session.readDroppedFile(id)
        } else if session.isOpeningForEditing(id) {
            await session.openSelectedFileForEditing(id) { encoding in
                let language = openLanguage
                let panel = Self.makeTextFilePanel()
                if let encoding {
                    let name = encoding == .shiftJIS ? "Shift-JIS" : "EUC-JP"
                    panel.title = language.title("\(name)で編集する原稿を選ぶ", "Choose a File to Edit as \(name)",
                                                 "\(name) でへんしゅうするげんこうをえらぶ")
                    panel.message = language.title(
                        "選んだ原稿を\(name)で開きます。⌘Sで原本に保存するときも、この文字コードを使います。",
                        "The selected file will open as \(name). Save (⌘S) writes to the original using the same encoding.",
                        "えらんだげんこうを \(name) でひらきます。⌘S でもとのふぁいるにほぞんするときも、おなじもじこーどをつかいます。"
                    )
                } else {
                    panel.title = language.title("ファイルを開く", "Open File", "ふぁいるをひらく")
                    panel.message = language.title(
                        "原稿は編集用に、画像はプレビューで開きます。",
                        "Open a manuscript for editing or an image for viewing.",
                        "げんこうはへんしゅう、がぞうはぷれびゅーでひらきます。"
                    )
                }
                panel.prompt = language.title("開く", "Open", "ひらく")
                return try await chooseOpenAccess(panel) { session.isOpeningForEditing(id) }
            }
        } else {
            var displayURL: URL?
            await session.openSelectedFile(id, displayURL: { displayURL }) { encoding in
                let language = openLanguage
                let purpose: OpenPurpose = session.isReopeningFile(id) ? .reopen(encoding, language) : .open(encoding, language)
                return try await readThroughOpenPanel(for: purpose, openRequest: id, selectedURL: { displayURL = $0 }, beforeRead: {
                    session.beginOpenRead(id)
                }) { session.openRequest == id }
            }
        }
    }

    func presentImagePreview(_ id: UUID) async {
        guard let request = session.imagePreviewRequest, request.id == id else { return }
        await session.openImagePreview(id, select: {
            try await chooseImagePreviewAccess(request)
        })
    }

    private func chooseImagePreviewAccess(_ request: WorkspaceSession.ImagePreviewRequest) async throws -> SelectedOpenAccess? {
        guard let window = session.window, window.isVisible else { return nil }
        let isCurrent = { [session] in
            session.imagePreviewRequest?.id == request.id && session.window === window && window.isVisible
        }
        let language = request.language
        let panel = NSOpenPanel()
        if request.isInsertion {
            panel.title = language.title("参照する画像を選ぶ", "Choose an Image to Reference", "さんしょうするがぞうをえらぶ")
            panel.message = language.title(
                "原稿と同じフォルダにあるPNGまたはJPEGを1枚選んでください。本文に画像参照を挿入し、選択範囲があれば置き換えます。原稿ファイルや画像は変更しません。",
                "Select one PNG or JPEG in the same folder as the manuscript. The reference will be inserted, replacing any selected text. The manuscript and image files won’t be changed.",
                "げんこうとおなじふぉるだにある PNG または JPEG を1まいえらんでください。ほんぶんにがぞうさんしょうをいれ、えらんだぶんがあればおきかえます。げんこうのふぁいるやがぞうはかえません。"
            )
            panel.prompt = language.title("参照を挿入", "Insert Reference", "さんしょうをいれる")
        } else if request.isWorkspaceImage {
            panel.title = language.title("本文に表示する画像を選ぶ", "Choose an Image for the Preview", "ほんぶんにひょうじするがぞうをえらぶ")
            panel.message = language.title(
                "原稿と同じフォルダにある、本文の参照と同じ名前のPNGまたはJPEGを1枚選んでください。原稿や画像は変更しません。",
                "Choose the PNG or JPEG in the manuscript’s folder with the name used in the reference. The manuscript and image won’t be modified.",
                "げんこうとおなじふぉるだにある、ほんぶんのさんしょうとおなじなまえの PNG または JPEG を1まいえらんでください。げんこうやがぞうはかえません。"
            )
            panel.prompt = language.title("画像を表示", "Show Image", "がぞうをひょうじ")
        } else {
            panel.title = language.title("見る画像を選ぶ", "Choose an Image to Preview", "みるがぞうをえらぶ")
            panel.message = language.title("PNG・JPEG・GIF・WebPをプレビューできます。",
                                           "Preview a PNG, JPEG, GIF, or WebP image.",
                                           "PNG・JPEG・GIF・WebPをぷれびゅーできます。")
            panel.prompt = language.title("画像を見る", "Preview Image", "がぞうをみる")
        }
        panel.allowedContentTypes = request.isInsertion || request.isWorkspaceImage ? [.png, .jpeg] : [.png, .jpeg, .gif, .webP]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.canDownloadUbiquitousContents = false
        panel.canResolveUbiquitousConflicts = false

        return try await withTaskCancellationHandler {
            try await chooseOpenAccess(panel, isCurrent: isCurrent)
        } onCancel: {
            Task { @MainActor in
                // A late task cancellation must not close a different open panel.
                if openPanel === panel { panel.cancel(nil) }
            }
        }
    }

    private static func makeTextFilePanel() -> NSOpenPanel {
        let panel = NSOpenPanel()
        // File type labels come from names and metadata. The bounded reader decides
        // whether the explicitly chosen bytes may be opened as text.
        panel.allowedContentTypes = []
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.canDownloadUbiquitousContents = false
        panel.canResolveUbiquitousConflicts = false
        return panel
    }

    private func readThroughOpenPanel(
        for purpose: OpenPurpose, comparisonID: UUID? = nil, openRequest: UUID? = nil, selectedURL: (URL) -> Void = { _ in },
        beforeRead: () -> Bool = { true }, isCurrent: () -> Bool
    ) async throws -> SelectedTextFile? {
        let panel = Self.makeTextFilePanel()
        let legacyEncoding: SelectedTextFile.LegacyJapaneseEncoding?
        switch purpose {
        case let .compare(encoding):
            legacyEncoding = encoding
            guard let comparisonID, let language = session.originalComparisonLanguage(for: comparisonID) else { return nil }
            panel.title = language.title("比較する原本を選ぶ", "Choose the Original to Compare", "くらべるもとのげんこうをえらぶ")
            if let encoding {
                let name = encoding == .shiftJIS ? "Shift-JIS" : "EUC-JP"
                panel.message = language.title("比較する原本を選び直してください。開いたときと同じ\(name)で読み取ります。",
                                               "Select the original again. It will be read using \(name), the same encoding used to open it.",
                                               "くらべるもとのげんこうをえらびなおしてください。ひらいたときとおなじ \(name) でよみとります。")
            } else {
                panel.message = language.title("基準版と比べるファイルを選び直してください。ファイルは読み取るだけです。",
                                               "Select the file to compare with the baseline. The file will not be modified.",
                                               "きじゅんばんとくらべるふぁいるをえらびなおしてください。ふぁいるはよみとるだけです。")
            }
            panel.prompt = language.title("比較", "Compare", "くらべる")
        case let .reopen(encoding, language):
            legacyEncoding = encoding
            let name = encoding.map { $0 == .shiftJIS ? "Shift-JIS" : "EUC-JP" }
                ?? language.title("UTF-8／BOM付きUTF-16", "UTF-8 or UTF-16 with a BOM", "UTF-8／BOMつきUTF-16")
            panel.title = language.title(
                "読み直す原本を選ぶ", "Choose the Original to Reopen", "よみなおすもとのげんこうをえらぶ"
            )
            panel.message = language.title(
                "開いたときと同じ版のファイルを選び直してください。\(name)で読み取ります。",
                "Select the same version of the original file again. It will be read using \(name).",
                "ひらいたときとおなじばんのふぁいるをえらびなおしてください。\(name) でよみとります。"
            )
            panel.prompt = language.title("読み直す", "Reopen", "よみなおす")
        case let .open(encoding, language):
            legacyEncoding = encoding
            if let encoding {
                let name = encoding == .shiftJIS ? "Shift-JIS" : "EUC-JP"
                panel.title = language.title(
                    "\(name)で開く原稿を選ぶ", "Choose a File to Open with \(name)", "\(name) でひらくげんこうをえらぶ"
                )
                panel.message = language.title(
                    "今回選ぶファイルだけを\(name)として読み取り専用で開きます。",
                    "Only the file you select now will be opened read-only using \(name).",
                    "こんかいえらぶふぁいるだけを \(name) でよみとりせんようでひらきます。"
                )
            } else {
                panel.title = language.title("読み取り専用で開く原稿を選ぶ", "Choose a File to Open Read-Only", "よみとりせんようでひらくげんこうをえらぶ")
                panel.message = language.title(
                    "選んだファイルを読み取り専用で開きます。元のファイルには書き込みません。",
                    "The selected file will open read-only. The original file won’t be modified.",
                    "えらんだふぁいるをよみとりせんようでひらきます。もとのふぁいるにはかきこみません。"
                )
            }
        }
        return try await withChosenOpenURL(panel, comparisonID: comparisonID, isCurrent: isCurrent) { url in
            guard beforeRead() else { throw CancellationError() }
            selectedURL(url)
            if case .open(nil, _) = purpose, let openRequest, try await session.previewDocumentIfRequested(url, request: openRequest) { return nil }
            if let legacyEncoding {
                return try await SelectedTextFile.read(from: url, legacyEncoding: legacyEncoding)
            }
            return try await SelectedTextFile.read(from: url)
        } ?? nil
    }

    private func chooseSidebarRoot(_ id: UUID, reselecting reason: RecentWorkspaceStore.OpenError? = nil)
        async throws -> SelectedOpenAccess? {
        guard let language = session.folderCatalogLanguage(for: id) else { return nil }
        let panel = Self.makeInitialFolderPanel(language: language, sidebar: true)
        if let file = session.workspaceDocumentURL(for: id) {
            let parent = file.deletingLastPathComponent()
            panel.directoryURL = parent
            panel.title = language.title("原稿のフォルダを開く", "Open the Manuscript’s Folder", "げんこうのふぉるだをひらく")
            panel.message = language.title(
                "「\(parent.lastPathComponent)」を選ぶと、このフォルダをワークスペースとして記憶し、次回も原稿の編集・保存に使えます。キャンセルすると原稿だけを開きます。",
                "Choose “\(parent.lastPathComponent)” to remember this workspace for editing and saving. Cancel to open just the file.",
                "「\(parent.lastPathComponent)」をえらぶと、つぎもこのふぉるだでかいたりほぞんしたりできます。きゃんせるするとげんこうだけをひらきます。")
        } else if let reason {
            panel.title = language.title("ワークスペースを選び直す", "Choose the Workspace Again", "わーくすぺーすをえらびなおす")
            panel.message = switch reason {
            case .changed:
                language.title("前回のフォルダが移動したか、別のフォルダに変わりました。作業するフォルダを選んでください。",
                               "The last folder moved or was replaced. Select the folder you want to work in.",
                               "ぜんかいのふぉるだがいどうしたか、べつのふぉるだにかわりました。さぎょうするふぉるだをえらんでください。")
            case .expired:
                language.title("前回のフォルダが移動したか、記録を使えなくなりました。作業するフォルダを選んでください。",
                               "The last folder may have moved, or its saved reference is no longer usable. Select the folder you want to work in.",
                               "ぜんかいのふぉるだがいどうしたか、きろくをつかえなくなりました。さぎょうするふぉるだをえらんでください。")
            case .accessDenied:
                language.title("前回のフォルダにアクセスできません。作業するフォルダを選んでください。",
                               "The last folder cannot be accessed. Select the folder you want to work in.",
                               "ぜんかいのふぉるだをよめません。さぎょうするふぉるだをえらんでください。")
            }
        } else if session.remembersWorkspace {
            panel.message = language.title("このフォルダを記憶し、次回の起動時に前回のワークスペースを開きます。",
                                           "Remember this folder and reopen the last workspace on launch.",
                                           "このふぉるだをおぼえ、つぎのきどうでまえのわーくすぺーすをひらきます。")
        }
        return try await chooseOpenAccess(panel, isCurrent: {
            switch session.folderCatalogPresentation(for: id) {
            case .sidebar? where reason == nil, .sidebarRecent? where reason != nil: session.folderInputIsCommitted
            default: false
            }
        })
    }

    private static func makeInitialFolderPanel(language: WorkspaceMenuLanguage, sidebar: Bool) -> NSOpenPanel {
        let panel = makeFolderPanel()
        panel.title = language.title("一覧を確認するフォルダを選ぶ", "Choose a Folder to List", "いちらんをみるふぉるだをえらぶ")
        panel.message = sidebar ? language.title(
            "直下の一覧を表示し、このウィンドウで選択中のフォルダへのアクセスを保持します。本文は原稿を選ぶまで読み込みません。",
            "List items directly in the folder and keep access while it is selected in this window. File contents are read only when you choose a file.",
            "すぐしたのいちらんをだし、このまどでえらんでいるあいだは、ふぉるだにあくせすできます。ほんぶんは、ふぁいるをえらぶまでよみこみません。"
        ) : language.title(
            "選んだフォルダの直下にある候補名だけを確認します。本文は開きません。",
            "Only the names of eligible items directly in the selected folder will be listed. No file contents will be read.",
            "えらんだふぉるだのすぐしたにあるこうほのなまえだけをかくにんします。ほんぶんはひらきません。"
        )
        panel.prompt = language.title("一覧を確認", "Show List", "いちらんをみる")
        return panel
    }

    private func pickFolderCatalog(_ id: UUID) async throws -> SelectedFolderCatalog? {
        guard let presentation = session.folderCatalogPresentation(for: id) else { return nil }
        let language = session.folderCatalogLanguage(for: id) ?? .japanese
        let panel: NSOpenPanel
        switch presentation {
        case let .sidebarChild(parent, child):
            // A listed directory can be a Finder package. Its identity is still
            // checked by readSubfolder after the user explicitly reselects it.
            panel = Self.makeFolderPanel(treatsPackagesAsDirectories: true)
            let name = child.name
            let parentName = language.folderLabel(for: parent.catalog.folderName)
            panel.title = language.title("親フォルダを選び直す", "Choose the Parent Folder Again", "おやのふぉるだをえらびなおす")
            panel.message = language.title(
                "「\(name)」の一覧を表示するには、子ではなく親の「\(parentName)」を選び直してください。",
                "To list the contents of “\(name)”, select its parent folder “\(parentName)” again, not the subfolder.",
                "「\(name)」のいちらんをみるには、こではなく、おやの「\(parentName)」をえらびなおしてください。"
            )
            panel.prompt = language.title("子フォルダの一覧を表示", "List Subfolder Contents", "こふぉるだのいちらんをみる")
        case let .sidebarChildRefresh(parent, child):
            panel = Self.makeFolderPanel(treatsPackagesAsDirectories: true)
            let name = language.folderLabel(for: child.catalog.folderName)
            let parentName = language.folderLabel(for: parent.catalog.folderName)
            panel.title = language.title("親フォルダを選び直す", "Choose the Parent Folder Again", "おやのふぉるだをえらびなおす")
            panel.message = language.title(
                "「\(name)」の一覧を更新するには、親の「\(parentName)」を選び直してください。本文は開きません。",
                "To refresh the list for “\(name)”, select its parent folder “\(parentName)” again. No file contents will be read.",
                "「\(name)」のいちらんをこうしんするには、おやの「\(parentName)」をえらびなおしてください。ほんぶんはひらきません。"
            )
            panel.prompt = language.title("一覧を更新", "Refresh List", "いちらんをこうしん")
        case let .sidebarRootRefresh(root):
            panel = Self.makeFolderPanel()
            let name = language.folderLabel(for: root.catalog.folderName)
            panel.title = language.title("更新するフォルダを選び直す", "Reselect the Folder to Refresh",
                                        "こうしんするふぉるだをえらびなおす")
            panel.message = language.title(
                "同じ「\(name)」を選ぶと、直下の一覧を更新します。原稿の本文は開きません。",
                "Select the same folder, “\(name)”, to refresh the list of items directly in it. No file contents will be read.",
                "おなじ「\(name)」をえらぶと、ふぉるだのすぐしたのいちらんをこうしんします。げんこうのほんぶんはひらきません。"
            )
            panel.prompt = language.title("一覧を更新", "Refresh List", "いちらんをこうしん")
        case .sidebarCreate, .sidebarRename, .sidebarTrash:
            return nil
        case .sheet:
            panel = Self.makeInitialFolderPanel(language: language, sidebar: false)
        case .sidebar, .sidebarRecent:
            return nil // The session takes ownership of this selection separately.
        }
        return try await withChosenOpenURL(panel, isCurrent: {
            session.folderCatalogPresentation(for: id) != nil && session.folderInputIsCommitted
        }) { url in
            switch presentation {
            case .sheet: try await SelectedFolderCatalog.read(from: url)
            case let .sidebarRootRefresh(root): try await root.catalog.refresh(from: url)
            case let .sidebarChildRefresh(parent, child): try await parent.catalog.refreshSubfolder(child.catalog, from: url)
            case let .sidebarChild(parent, child): try await parent.catalog.readSubfolder(child.id, from: url)
            case .sidebar, .sidebarRecent, .sidebarCreate, .sidebarRename, .sidebarTrash: throw CancellationError()
            }
        }
    }

    private func chooseParentForSidebarRename(_ id: UUID) async throws -> SelectedOpenAccess? {
        guard case let .sidebarRename(folder, parent?, entry, name, _)? = session.folderCatalogPresentation(for: id),
              let language = session.folderCatalogLanguage(for: id) else { return nil }
        let parentName = language.folderLabel(for: parent.catalog.folderName)
        let folderName = language.folderLabel(for: folder.catalog.folderName)
        let panel = Self.makeFolderPanel(treatsPackagesAsDirectories: true)
        panel.title = language.title("親フォルダを選び直す", "Choose the Parent Folder Again", "おやのふぉるだをえらびなおす")
        panel.message = language.title(
            "親の「\(parentName)」を選び直すと、子の「\(folderName)」にある「\(entry.name)」を「\(name)」に変更します。",
            "Select the parent folder “\(parentName)” again to rename “\(entry.name)” in its subfolder “\(folderName)” to “\(name)”.",
            "おやの「\(parentName)」をえらびなおすと、こふぉるだ「\(folderName)」の「\(entry.name)」を「\(name)」にかえます。"
        )
        panel.prompt = language.title("親フォルダを選択", "Select Parent Folder", "おやのふぉるだをえらぶ")
        // AppKit may still attach this panel when its completion runs. Detach
        // this panel only; the session rejects any other attached sheet.
        defer { if panel.sheetParent != nil { panel.orderOut(nil) } }
        return try await chooseOpenAccess(panel, isCurrent: {
            session.canReceiveSidebarRenameSelection(id) && session.window?.isVisible == true
        })
    }

    private func presentSidebarTrash(_ id: UUID) async {
        guard session.folderCatalogRequest == id, sidebarTrashPrompt == nil,
              let window = session.window, let language = session.folderCatalogLanguage(for: id),
              case let .sidebarTrash(folder, parent, entry, _)? = session.folderCatalogPresentation(for: id) else {
            session.cancelFolderCatalog(id)
            return
        }
        let prompt = SidebarTrashPrompt(id: id, window: window)
        sidebarTrashPrompt = prompt
        defer { dismissSidebarTrashPrompt(prompt) }
        await session.trashSidebarEntry(id, confirm: {
            await confirmSidebarTrash(prompt, entry: entry.name,
                                      folder: language.folderLabel(for: folder.catalog.folderName), language: language)
        }, chooseParent: {
            guard let parent else { return nil }
            return try await chooseParentForSidebarTrash(prompt, entry: entry.name,
                                                         folder: language.folderLabel(for: folder.catalog.folderName),
                                                         parent: language.folderLabel(for: parent.catalog.folderName),
                                                         language: language)
        })
    }

    private func sidebarTrashPromptIsCurrent(_ prompt: SidebarTrashPrompt) -> Bool {
        guard !Task.isCancelled, sidebarTrashPrompt === prompt, session.window === prompt.window,
              prompt.window.isVisible, session.canReceiveSidebarTrashSelection(prompt.id),
              let width = prompt.window.contentView?.bounds.width else { return false }
        return session.workspacePaneLayout(width: width).sidebarWidth != nil
    }

    func dismissStaleSidebarTrashPrompt() {
        if let prompt = sidebarTrashPrompt, !sidebarTrashPromptIsCurrent(prompt) {
            dismissSidebarTrashPrompt(prompt)
        }
    }

    private func dismissSidebarTrashPrompt(_ prompt: SidebarTrashPrompt) {
        guard sidebarTrashPrompt === prompt else { return }
        sidebarTrashPrompt = nil
        guard let sheet = prompt.sheet, sheet.sheetParent === prompt.window,
              prompt.window.attachedSheet === sheet else { return }
        if let panel = sheet as? NSOpenPanel {
            if openPanel === panel { activeOpenPanel = nil }
            panel.cancel(nil)
        } else {
            prompt.window.endSheet(sheet, returnCode: .alertFirstButtonReturn)
        }
    }

    private func confirmSidebarTrash(_ prompt: SidebarTrashPrompt, entry: String, folder: String,
                                     language: WorkspaceMenuLanguage) async -> Bool {
        let window = prompt.window
        guard sidebarTrashPromptIsCurrent(prompt), window.isKeyWindow, window.attachedSheet == nil else { return false }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = language.title("「\(entry)」をゴミ箱に移動しますか？", "Move “\(entry)” to the Trash?",
                                           "「\(entry)」をごみばこにうつしますか？")
        alert.informativeText = language.title(
            "「\(folder)」にあるこのファイルだけをゴミ箱に移動します。完全には削除しません。",
            "Only this file in “\(folder)” will be moved to the Trash. It will not be permanently deleted.",
            "「\(folder)」にあるこのふぁいるだけをごみばこにうつします。かんぜんにはけしません。"
        )
        let cancel = alert.addButton(withTitle: language.title("キャンセル", "Cancel", "とりけす"))
        let move = alert.addButton(withTitle: language.title("ゴミ箱に移動", "Move to Trash", "ごみばこにうつす"))
        move.hasDestructiveAction = true
        let sheet = alert.window
        // Cancel is the default and handles Escape, in every menu language.
        sheet.defaultButtonCell = cancel.cell as? NSButtonCell
        cancel.keyEquivalent = "\u{1B}"
        move.keyEquivalent = ""
        prompt.sheet = sheet
        defer { prompt.sheet = nil }
        let answer = await alert.beginSheetModal(for: window)
        guard answer == .alertSecondButtonReturn else { return false }
        return await sidebarTrashSheetDidDetach(sheet, from: prompt)
    }

    private func chooseParentForSidebarTrash(_ prompt: SidebarTrashPrompt, entry: String, folder: String,
                                             parent: String, language: WorkspaceMenuLanguage) async throws -> SelectedOpenAccess? {
        guard sidebarTrashPromptIsCurrent(prompt) else { return nil }
        let panel = Self.makeFolderPanel(treatsPackagesAsDirectories: true)
        panel.title = language.title("親フォルダを選び直す", "Choose the Parent Folder Again", "おやのふぉるだをえらびなおす")
        panel.message = language.title(
            "親の「\(parent)」を選び直すと、子フォルダ「\(folder)」にある「\(entry)」をゴミ箱に移動します。",
            "Select the parent folder “\(parent)” again to move “\(entry)” in its subfolder “\(folder)” to the Trash.",
            "おやの「\(parent)」をえらびなおすと、こふぉるだ「\(folder)」の「\(entry)」をごみばこにうつします。"
        )
        panel.prompt = language.title("親フォルダを選択", "Select Parent Folder", "おやのふぉるだをえらぶ")
        prompt.sheet = panel
        defer { prompt.sheet = nil }
        let access: SelectedOpenAccess?
        do {
            // An open panel can still be onscreen when its selection callback returns.
            defer { if panel.sheetParent === prompt.window { panel.orderOut(nil) } }
            access = try await chooseOpenAccess(panel, isCurrent: { sidebarTrashPromptIsCurrent(prompt) })
        }
        guard let access, await sidebarTrashSheetDidDetach(panel, from: prompt) else { return nil }
        return access
    }

    private func sidebarTrashSheetDidDetach(_ sheet: NSWindow, from prompt: SidebarTrashPrompt) async -> Bool {
        // Let AppKit finish removing its sheet before another sheet or the write can begin.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        return sidebarTrashPromptIsCurrent(prompt) && prompt.window.isKeyWindow &&
            prompt.window.attachedSheet == nil && sheet.sheetParent == nil
    }

    private func pickFolderForMarkdownCreation(
        _ id: UUID, folder: SelectedFolderCatalog, parent: SelectedFolderCatalog?, name: String
    ) async {
        guard let language = session.folderCatalogLanguage(for: id) else { return }
        let folderName = language.folderLabel(for: folder.folderName)
        await session.createSidebarMarkdown(id) { useSelection in
            let panel = Self.makeFolderPanel(treatsPackagesAsDirectories: parent != nil)
            if let parent {
                let parentName = language.folderLabel(for: parent.folderName)
                panel.title = language.title("親フォルダを選び直す", "Choose the Parent Folder Again", "おやのふぉるだをえらびなおす")
                panel.message = language.title(
                    "親の「\(parentName)」を選び直すと、子の「\(folderName)」の直下に空の「\(name)」を作成します。既存の項目は置き換えません。",
                    "Select the parent folder “\(parentName)” again to create an empty “\(name)” in its subfolder “\(folderName)”. Existing items won’t be replaced.",
                    "おやの「\(parentName)」をえらびなおすと、こふぉるだ「\(folderName)」のすぐしたに、からの「\(name)」をつくります。すでにあるこうもくはおきかえません。"
                )
            } else {
                panel.title = language.title("作成先のフォルダを選び直す", "Choose the Destination Folder Again", "つくるばしょのふぉるだをえらびなおす")
                panel.message = language.title(
                    "「\(folderName)」を選び直すと、空の「\(name)」を作成します。既存の項目は置き換えません。",
                    "Select “\(folderName)” again to create an empty “\(name)”. Existing items won’t be replaced.",
                    "「\(folderName)」をえらびなおすと、からの「\(name)」をつくります。すでにあるこうもくはおきかえません。"
                )
            }
            panel.prompt = language.title("空の原稿を作成", "Create Empty Manuscript", "からのげんこうをつくる")
            // The session records publication separately; a cancelled or stale picker
            // result must not undo or reinterpret a completed write.
            let _: Void? = try? await withChosenOpenURL(panel, isCurrent: {
                session.canReceiveSidebarMarkdownSelection(id) && session.window?.isVisible == true
            }, read: useSelection)
        }
    }

    private func pickFolderForEntry(_ opening: WorkspaceSession.FolderEntryOpening) async throws -> WorkspaceSession.FolderEntryRead? {
        let panel = Self.makeFolderPanel(treatsPackagesAsDirectories: opening.isFromSidebar)
        let language = opening.language
        let name = opening.entry.name
        panel.title = language.title("一覧を取得したフォルダを選び直す", "Choose the Folder You Listed Again",
                                    "いちらんをとったふぉるだをえらびなおす")
        panel.message = opening.forEditing ? language.title(
            "「\(name)」を編集用に開くには、先ほどと同じフォルダを選んでください。開くだけでは原本を変更しません。",
            "Choose the same folder to open “\(name)” for editing. Opening it does not change the original.",
            "「\(name)」をへんしゅうようにひらくには、さきほどとおなじふぉるだをえらんでください。ひらくだけではもとのふぁいるはかわりません。"
        ) : language.title(
            "「\(name)」の内容を確認し、対応するテキストなら読み取り専用で開きます。先ほどと同じフォルダを選んでください。",
            "Choose the same folder to check “\(name)” and open it read-only if it is supported text.",
            "「\(name)」のないようをたしかめ、よめるてきすとならよみとりせんようでひらきます。さきほどとおなじふぉるだをえらんでください。"
        )
        panel.prompt = language.title("ファイルを開く", "Open File", "ふぁいるをひらく")
        guard let access = try await chooseOpenAccess(panel, folderEntryID: opening.id, isCurrent: {
            session.canReadFolderEntry(opening.id) && session.window?.isVisible == true
        }) else { return nil }
        defer { withExtendedLifetime(access) {} }
        let result = try await WorkspaceSession.FolderEntryRead.read(opening, access: access)
        guard session.canReadFolderEntry(opening.id), session.window?.isVisible == true else { return nil }
        try Task.checkCancellation()
        return result
    }

    static func makeFolderPanel(treatsPackagesAsDirectories: Bool = false) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.canCreateDirectories = false
        panel.treatsFilePackagesAsDirectories = treatsPackagesAsDirectories
        panel.canDownloadUbiquitousContents = false
        panel.canResolveUbiquitousConflicts = false
        // Changing package treatment can update both selection flags in recent macOS versions.
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        return panel
    }

    private func chooseOpenAccess(
        _ panel: NSOpenPanel, comparisonID: UUID? = nil, folderEntryID: UUID? = nil,
        isCurrent: () -> Bool
    ) async throws -> SelectedOpenAccess? {
        guard !Task.isCancelled, isCurrent(), openPanel == nil, let window = session.window,
              window.isKeyWindow, window.attachedSheet == nil else { return nil }
        activeOpenPanel = OpenPanelPresentation(panel: panel, comparisonID: comparisonID, folderEntryID: folderEntryID)
        let answer = await panel.beginSheetModal(for: window)
        if openPanel === panel { activeOpenPanel = nil }
        guard answer == .OK, let url = panel.url else { return nil }
        // Own the panel's grant before any stale or cancelled callback can exit.
        let access = SelectedOpenAccess(url: url)
        guard isCurrent(), session.window === window else { return nil }
        // A new preview sheet can be ready while AppKit is still dismissing the picker.
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while window.attachedSheet === panel || panel.sheetParent != nil {
            try Task.checkCancellation()
            guard isCurrent(), session.window === window, clock.now < deadline else { return nil }
            try await clock.sleep(for: .milliseconds(20))
        }
        guard window.attachedSheet == nil else { return nil }
        try Task.checkCancellation()
        return access
    }

    private func withChosenOpenURL<Result>(
        _ panel: NSOpenPanel, comparisonID: UUID? = nil, folderEntryID: UUID? = nil,
        isCurrent: () -> Bool, read: (URL) async throws -> Result
    ) async throws -> Result? {
        guard let window = session.window,
              let access = try await chooseOpenAccess(panel, comparisonID: comparisonID, folderEntryID: folderEntryID,
                                                      isCurrent: isCurrent) else { return nil }
        // Read-only and folder operations borrow the grant only for this operation.
        defer { withExtendedLifetime(access) {} }
        guard session.window === window, isCurrent() else { return nil }
        try Task.checkCancellation()
        let result = try await read(access.url)
        guard session.window === window, isCurrent() else { return nil }
        try Task.checkCancellation()
        return result
    }

    func saveToNewFile(_ id: UUID) async {
        defer { session.cancelFirstSave(id) }
        guard let request = session.prepareFirstSaveDestination(id) else { return }
        await withSelectedDestination(for: .firstSave(request)) { access in
            await session.writeRequestedFirstSave(id, to: access)
        }
    }

    nonisolated static func suggestedDraftFilename(_ source: String) -> String? {
        guard let name = draftHeading(source, forFilename: true) else { return nil }
        return name.lowercased().hasSuffix(".md") ? name : name + ".md"
    }

    /// Only a complete first nonblank line in a bounded prefix. The display
    /// title may contain punctuation that must never reach NSSavePanel.
    nonisolated static func draftHeading(_ source: String, forFilename: Bool = false) -> String? {
        let bytes = source.utf8.prefix(4097)
        let prefix = String(decoding: bytes, as: UTF8.self)
        guard let line = prefix.split(whereSeparator: \.isNewline).first(where: {
            !$0.allSatisfy(\.isWhitespace)
        }), bytes.count <= 4096 || line.endIndex < prefix.endIndex else { return nil }
        let spaces = line.prefix(while: { $0 == " " }).count
        guard spaces < 4 else { return nil }
        let heading = line.dropFirst(spaces)
        let level = heading.prefix(while: { $0 == "#" }).count
        let body = heading.dropFirst(level)
        guard (1...6).contains(level), body.first == " " || body.first == "\t" else { return nil }
        var words = body.split(whereSeparator: \.isWhitespace)
        if words.last?.allSatisfy({ $0 == "#" }) == true { words.removeLast() }
        let title = words.joined(separator: " ")
        guard !forFilename || title.rangeOfCharacter(from: CharacterSet(charactersIn: "/:\\")) == nil,
              !title.unicodeScalars.contains(where: {
                  $0.properties.isBidiControl || CharacterSet.controlCharacters.contains($0) && $0.value != 0x200D
              }) else { return nil }
        var name = ""
        for character in title {
            guard name.utf8.count + character.utf8.count <= 150 else { break }
            name.append(character)
        }
        name = name.trimmingCharacters(in: .whitespaces)
        // A combining mark can join a leading dot or tilde into one Character.
        guard let first = name.unicodeScalars.first, first != ".", first != "~",
              !first.properties.isDefaultIgnorableCodePoint else { return nil }
        return name
    }

    private func withSelectedDestination(for purpose: SavePurpose, write: @MainActor (SelectedOpenAccess) async -> Void) async {
        guard !Task.isCancelled, savePanel == nil,
              let window = session.window, window.isVisible, window.isKeyWindow, window.attachedSheet == nil else { return }
        let panel = NSSavePanel()
        switch purpose {
        case let .firstSave(request):
            let language = request.language
            let encodingName = request.attempt.encoding.displayName(in: language)
            if let priorOriginal = request.attempt.priorOriginal {
                panel.title = language.title("別名で保存", "Save As", "べつめいでほぞん")
                panel.message = language.title(
                    "\(encodingName)で新しいファイルに保存します。既存のファイルは上書きしません。このタブでは以後、⌘Sで新しいファイルに保存します。",
                    "Save as \(encodingName). Existing files won’t be overwritten. After saving, ⌘S in this tab will save to the new file.",
                    "\(encodingName)であたらしいふぁいるにほぞんします。いまあるふぁいるはうわがきしません。このたぶでは、つぎから⌘Sであたらしいふぁいるにほぞんします。"
                )
                if let code = session.unboundOriginalCode(for: request.attempt.documentID) {
                    panel.message = language.title(
                        "原本の保存先を確認できないため、別名で保存してください（\(code)）。原本はそのまま残ります。",
                        "Choose a new name to save your changes. The original location could not be verified (\(code)).",
                        "もとのほぞんさきをかくにんできないため、べつのなまえでほぞんしてください（\(code)）。"
                    )
                }
                panel.nameFieldStringValue = priorOriginal.name
            } else {
                panel.title = language.title("原稿を保存", "Save Draft", "げんこうをほぞん")
                panel.message = language.title("\(encodingName)で保存します。既存のファイルは置き換えません。",
                                               "Save as \(encodingName). Existing files won’t be replaced.",
                                               "\(encodingName)でほぞんします。いまあるふぁいるはおきかえません。")
                panel.nameFieldStringValue = Self.suggestedDraftFilename(request.attempt.source)
                    ?? language.title("名称未設定.md", "Untitled.md", "なまえなし.md")
            }
            panel.prompt = language.title("保存", "Save", "ほぞん")
            panel.allowedContentTypes = []
            panel.isExtensionHidden = false
        case let .copy(request, _) where request.isEditRescue:
            panel.title = "本文の救出コピーを保存"
            panel.message = "保持中の本文をBOM付きUTF-8で保存します。既存ファイルは置き換えません。保存してもタブは閉じません。"
            panel.prompt = "救出コピーを保存"
            panel.nameFieldStringValue = "原稿-救出.md"
            panel.allowedContentTypes = [.plainText] + [UTType(filenameExtension: "md")].compactMap { $0 }
        case let .copy(request, warnAboutSize):
            let language = request.language
            let encodingName = request.encoding.displayName(in: language)
            panel.title = language.title("原稿のコピーを保存", "Save a Copy", "げんこうのこぴーをほぞん")
            panel.message = language.title(
                "\(encodingName)で保存します。既存のファイルは置き換えません。新しいファイル名を選んでください。",
                "Save as \(encodingName). Choose a new filename. Existing files won’t be replaced.",
                "\(encodingName)でほぞんします。あたらしいふぁいるめいをえらんでください。いまあるふぁいるはおきかえません。"
            )
            panel.prompt = language.title("コピーを保存", "Save Copy", "こぴーをほぞん")
            if warnAboutSize {
                panel.message += language.title(
                    " 10 MiBを超えるコピーは、このアプリで開く前に分割が必要です。",
                    " Copies over 10 MiB must be split before reopening them in this app.",
                    " 10 MiBをこえるこぴーは、このあぷりでひらくまえにわけてください。")
            }
            panel.nameFieldStringValue = "原稿-コピー.md"
            panel.allowedContentTypes = []
            panel.isExtensionHidden = false
        case let .export(.html, request):
            let language = request.language
            panel.title = language.title("HTMLを書き出す", "Export HTML", "HTML をかきだす")
            panel.message = language.title(
                "確定済みの原稿からHTMLを作ります。既存のファイルは置き換えません。",
                "Create HTML from the confirmed draft text. Existing files won’t be replaced.",
                "かくていしたげんこうから HTML をつくります。いまあるふぁいるはおきかえません。"
            )
            panel.prompt = language.title("書き出す", "Export", "かきだす")
            panel.nameFieldStringValue = "原稿.html"
            panel.allowedContentTypes = [.html]
        case let .bookPDF(request):
            let language = request.language
            panel.title = language.title("選んだ原稿を1冊のPDFに書き出す", "Export Selected Drafts as One PDF", "えらんだげんこうを1さつのPDFにかきだす")
            panel.prompt = language.title("書き出す", "Export", "かきだす")
            panel.nameFieldStringValue = language.title("本.pdf", "Book.pdf", "ほん.pdf")
            panel.allowedContentTypes = [.pdf]
        case let .export(.pdf, request):
            let language = request.language
            panel.title = language.title("PDFを書き出す", "Export PDF", "PDF をかきだす")
            panel.message = language.title(
                "確定済みの原稿からPDFを作ります。既存のファイルは置き換えません。",
                "Create a PDF from the confirmed draft text. Existing files won’t be replaced.",
                "かくていしたげんこうから PDF をつくります。いまあるふぁいるはおきかえません。"
            )
            panel.prompt = language.title("書き出す", "Export", "かきだす")
            panel.nameFieldStringValue = "原稿.pdf"
            panel.allowedContentTypes = [.pdf]
        case let .export(.epub, request), let .bookEPUB(request):
            let language = request.language
            guard let epub = UTType(filenameExtension: "epub") else { return }
            let isBook = if case .bookEPUB = purpose { true } else { false }
            panel.title = isBook
                ? language.title("選んだ原稿を1冊のEPUBに書き出す", "Export Selected Drafts as One EPUB",
                                 "えらんだげんこうを1さつの EPUB にかきだす")
                : language.title("EPUBを書き出す", "Export EPUB", "EPUB をかきだす")
            panel.message = isBook
                ? language.title(
                    "選んだ原稿を読んだ順にまとめます。既存のファイルは置き換えません。",
                    "Combine the selected drafts in reading order. Existing files won’t be replaced.",
                    "えらんだげんこうをよんだじゅんにまとめます。いまあるふぁいるはおきかえません。"
                )
                : language.title(
                    "確定済みの原稿から章と目次付きのEPUBを作ります。既存のファイルは置き換えません。",
                    "Create an EPUB with chapters and a table of contents from the confirmed draft text. Existing files won’t be replaced.",
                    "かくていしたげんこうから、しょうともくじがある EPUB をつくります。いまあるふぁいるはおきかえません。"
                )
            panel.prompt = language.title("書き出す", "Export", "かきだす")
            panel.nameFieldStringValue = isBook ? "選んだ原稿.epub" : "原稿.epub"
            panel.allowedContentTypes = [epub]
        }
        switch purpose {
        case let .export(_, request), let .bookPDF(request), let .bookEPUB(request):
            if let notice = request.htmlContentNotice {
                panel.message = [panel.message, notice].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            }
        case .firstSave, .copy: break
        }
        panel.canCreateDirectories = false
        savePanel = panel
        let answer = await panel.beginSheetModal(for: window)
        if savePanel === panel { savePanel = nil }
        guard answer == .OK, let destination = panel.url else { return }
        // Balance the panel's implicit scope. Copy/export borrow it; a verified first save
        // or Save As transfers ownership to the same tab for subsequent saves, without a bookmark.
        let access = SelectedOpenAccess(url: destination)
        defer { withExtendedLifetime(access) {} }
        let language: WorkspaceMenuLanguage
        let isCurrent: () -> Bool
        let canChooseParent: () -> Bool
        switch purpose {
        case .firstSave(let request):
            language = request.language
            isCurrent = { [session] in session.firstSaveRequest?.id == request.id }
            canChooseParent = { [session] in session.prepareFirstSaveDestination(request.id) != nil }
        case .copy(let request, _):
            language = request.language
            isCurrent = { [session] in session.saveCopyRequest?.id == request.id }
            canChooseParent = { [session] in session.prepareSaveCopyDestination(request.id) }
        case let .export(_, request), let .bookPDF(request), let .bookEPUB(request):
            language = request.language
            isCurrent = { [session] in session.exportPickerID == request.id }
            canChooseParent = { [session] in session.exportDestinationRequest(request.id) != nil }
        }
        guard await panelDetached(panel, window: window, isCurrent: isCurrent) else {
            if case .firstSave(let request) = purpose, !Task.isCancelled, session.window === window, window.isVisible,
               window.attachedSheet === panel || panel.sheetParent != nil {
                session.reportFirstSaveSheetDidNotDetach(request.id)
            }
            return
        }
        guard let granted = await Self.saveAccess(access, isCurrent: {
            session.window === window && window.isVisible && isCurrent()
        }, chooseParent: { parent in
            guard canChooseParent() else { return nil }
            return await chooseSaveFolder(parent, language: language, window: window, isCurrent: isCurrent)
        }, mismatch: { session.reportSaveFolderMismatch(language: language) }) else { return }
        defer { withExtendedLifetime(granted) {} }
        await write(granted)
    }

    /// All new files are staged beside the chosen name. A leaf-only grant can
    /// be supplemented only by a fresh choice of that same parent.
    static func saveAccess(_ access: SelectedOpenAccess, isCurrent: () -> Bool,
                           chooseParent: (URL) async -> SelectedOpenAccess?, mismatch: () -> Void) async -> SelectedOpenAccess? {
        guard !Task.isCancelled, isCurrent() else { return nil }
        let parent = await SelectedTextCopyWriter.firstSaveParentNeedingAccess(for: access.url)
        guard !Task.isCancelled, isCurrent() else { return nil }
        guard let parent else { return access }
        guard let folder = await chooseParent(parent), !Task.isCancelled, isCurrent() else { return nil }
        guard SelectedTextCopyWriter.matchesSaveParent(folder.url, of: access.url) else {
            mismatch()
            return nil
        }
        return SelectedOpenAccess(validatedDescendant: access.url, retaining: folder)
    }

    static func makeSaveFolderPanel(_ parent: URL, language: WorkspaceMenuLanguage) -> NSOpenPanel {
        let folderPanel = makeFolderPanel()
        folderPanel.directoryURL = parent
        folderPanel.title = language.title("保存先のフォルダを許可", "Allow Access to the Save Folder", "ほぞんさきのふぉるだをきょか")
        folderPanel.message = language.title(
            "この原稿を安全に保存するため、「\(parent.lastPathComponent)」を選んでください。",
            "Choose “\(parent.lastPathComponent)” to allow safe saving of this manuscript.",
            "このげんこうをほぞんするため「\(parent.lastPathComponent)」をえらんでください。")
        folderPanel.prompt = language.title("このフォルダを使う", "Use This Folder", "このふぉるだをつかう")
        return folderPanel
    }

    private func chooseSaveFolder(_ parent: URL, language: WorkspaceMenuLanguage, window: NSWindow,
                                  isCurrent: () -> Bool) async -> SelectedOpenAccess? {
        guard savePanel == nil, window.isKeyWindow, window.attachedSheet == nil, isCurrent() else { return nil }
        let folderPanel = Self.makeSaveFolderPanel(parent, language: language)
        savePanel = folderPanel
        let answer = await folderPanel.beginSheetModal(for: window)
        if savePanel === folderPanel { savePanel = nil }
        guard answer == .OK, let selected = folderPanel.url else { return nil }
        let folder = SelectedOpenAccess(url: selected)
        guard await panelDetached(folderPanel, window: window, isCurrent: isCurrent) else { return nil }
        return folder
    }

    func panelDetached(_ panel: NSWindow, window: NSWindow, isCurrent: () -> Bool) async -> Bool {
        await Self.waitForPanelDismissal(panel, window: window) { session.window === window && isCurrent() }
    }

    static func waitForPanelDismissal(_ panel: NSWindow, window: NSWindow, isCurrent: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while window.attachedSheet === panel || panel.sheetParent != nil {
            guard !Task.isCancelled, window.isVisible, isCurrent(),
                  clock.now < deadline else { return false }
            do { try await clock.sleep(for: .milliseconds(20)) } catch { return false }
        }
        return !Task.isCancelled && window.isVisible && window.attachedSheet == nil && isCurrent()
    }

    func grantOriginalSaveFolder(_ notice: WorkspaceSession.OriginalSaveFollowUpNotice) async {
        guard let window = session.window, let ticket = session.originalSaveFolderSelection(notice.id),
              let folder = await chooseSaveFolder(ticket.file.deletingLastPathComponent(), language: notice.language, window: window,
                  isCurrent: { session.originalSaveCopyNotice?.id == notice.id }) else { return }
        if let save = session.retryOriginalSave(ticket, folder: folder) { await save.value }
    }
}
