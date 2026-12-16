import AppKit
import Foundation
import HazakuraNextCore
import HazakuraNextEditor

extension WorkspaceSession {
    enum ExportFormat: String, Sendable {
        case html, pdf, epub

        var name: String { rawValue.uppercased() }

        fileprivate func inputLimitMessage(language: WorkspaceMenuLanguage) -> String {
            let limitKiB = MarkdownPreview.exportInputByteLimit / 1_024
            return language.title("原稿が書き出しの上限（\(limitKiB) KiB）を超えています。",
                                  "The draft exceeds the \(limitKiB) KiB export limit.",
                                  "げんこうがかきだしのじょうげん（\(limitKiB) KiB）をこえています。")
        }

        func failure(_ reason: String, language: WorkspaceMenuLanguage) -> String {
            language.title("\(name)を書き出せませんでした。", "Could not export \(name). ",
                           "\(name)をかきだせませんでした。") + reason
        }
    }

    struct BookExportInput {
        let sources: [MarkdownBookPreview.Source]
        let revisions: [UUID: UInt64]
    }

    struct ExportRequest: Identifiable {
        enum Phase { case waitingForBookMetadata, waitingForMetadata, waitingForDestination, picking, rendering, cancelled, writing }
        enum Input {
            case document(id: UUID, revision: UInt64, source: String, isHTML: Bool)
            case book(BookExportInput)

            func includesDocument(_ id: UUID) -> Bool {
                switch self {
                case .document(let documentID, _, _, _): documentID == id
                case .book(let book): book.revisions[id] != nil
                }
            }

            var includesHTMLDocument: Bool {
                switch self {
                case .document(_, _, _, let isHTML): isHTML
                case .book(let book): book.sources.contains(where: \.isHTMLDocument)
                }
            }
        }

        let id = UUID()
        let format: ExportFormat
        let language: WorkspaceMenuLanguage
        let input: Input

        func failure(_ reason: String) -> String {
            format.failure(reason, language: language)
        }

        /// Explain lossy presentation changes before the user chooses the destination.
        var htmlContentNotice: String? {
            guard input.includesHTMLDocument else { return nil }
            return language.title(
                "HTML文書は本文と見出しなどの簡易書式で出力します。画像は代替テキストがあればその文を使い、元のレイアウトやリンク先は含めません。",
                "HTML documents use simplified text formatting and image alt text when available. Original layouts and link destinations are omitted.",
                "HTMLぶんしょは ほんぶんと みだしなどを かきだします。がぞうは せつめいぶんが あれば つかいます。もとの れいあうとや りんくさきは ふくみません。")
        }
        var phase: Phase = .picking
        fileprivate struct EPUBDetails {
            let metadata: MarkdownEPUBExport.Metadata
            let cover: EPUBCover?
        }
        fileprivate var epubDetails: EPUBDetails?
        // A consent token, not a file URL, security scope, or a retained raster.
        fileprivate var workspaceFigureTargetID: UUID? = nil
        fileprivate var imagePlan: ExportImagePlan?

        var waitsForBookMetadata: Bool { phase == .waitingForBookMetadata }
        var waitsForDestination: Bool { phase == .waitingForDestination }
        var isChoosingDestination: Bool { phase == .picking }
        var bookCount: Int? {
            if case .book(let snapshot) = input { return snapshot.sources.count }
            return nil
        }
    }

    struct ExportOperations {
        typealias Captures = [MarkdownHTMLExport.CapturedImage]

        var renderHTML: @Sendable (String) async throws -> String = MarkdownHTMLExport.render
        var renderHTMLDocumentAsHTML: @Sendable (String) async throws -> String = MarkdownHTMLExport.renderHTMLDocument
        var renderHTMLWithImages: @Sendable (String, Captures) async throws -> String = MarkdownHTMLExport.render
        var renderHTMLIncludingFigure: @Sendable (String, Int, LocalMarkdownImageReference.Leaf, CGImage) async throws -> String =
            MarkdownHTMLExport.renderIncludingFigure
        var writeHTML: @Sendable (String, URL) async throws -> Void = SelectedTextCopyWriter.writeHTML
        var renderPDF: @MainActor (String) async throws -> Data = MarkdownPDFExport.render
        var renderHTMLDocumentAsPDF: @MainActor (String) async throws -> Data = MarkdownPDFExport.renderHTMLDocument
        var renderPDFWithImages: @MainActor (String, Captures) async throws -> Data = MarkdownPDFExport.render
        var renderPDFIncludingFigure: @MainActor (String, Int, LocalMarkdownImageReference.Leaf, CGImage) async throws -> Data =
            MarkdownPDFExport.renderIncludingFigure
        var writePDF: @Sendable (Data, URL) async throws -> Void = SelectedTextCopyWriter.writePDF
        var renderEPUB: @Sendable (String, MarkdownEPUBExport.Metadata, EPUBCover?) async throws -> Data = MarkdownEPUBExport.render
        var renderHTMLDocumentAsEPUB: @Sendable (String, MarkdownEPUBExport.Metadata, EPUBCover?) async throws -> Data =
            MarkdownEPUBExport.renderHTMLDocument
        var renderEPUBWithImages: @Sendable (String, MarkdownEPUBExport.Metadata, EPUBCover?, Captures) async throws -> Data =
            MarkdownEPUBExport.render
        var renderEPUBIncludingFigure: @Sendable (
            String, MarkdownEPUBExport.Metadata, EPUBCover?, Int, LocalMarkdownImageReference.Leaf, CGImage
        ) async throws -> Data = MarkdownEPUBExport.renderIncludingFigure
        var writeEPUB: @Sendable (Data, URL) async throws -> Void = SelectedTextCopyWriter.writeEPUB
        var renderBookPDF: @MainActor ([MarkdownBookPreview.Source]) async throws -> Data = MarkdownPDFExport.renderBook
        var renderBookEPUB: @Sendable ([MarkdownBookPreview.Source], MarkdownEPUBExport.Metadata, EPUBCover?) async throws -> Data = MarkdownEPUBExport.renderBook
    }

    struct CompletedExport {
        let id: UUID
        let language: WorkspaceMenuLanguage
        let destination: URL
        var message: String
    }
    var canExport: Bool {
        canOutputSelectedSource && !isBusy && !tabs.isComposing && !hasNativeMarkedText && window?.attachedSheet == nil
    }

    var completedExport: CompletedExport? {
        guard case .completedExport(let export) = currentFileNotice else { return nil }
        return export
    }

    var canRevealExport: Bool { completedExport != nil && exitNotice == nil && canStartPresentationAction }

    func revealExport(_ id: UUID, selectInFinder: @MainActor (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) }) {
        guard canRevealExport, let export = completedExport, export.id == id else { return }
        // This is an explicit Finder selection, not a request to open or run the file.
        selectInFinder(export.destination)
    }

    func hasWorkspaceFigureForExport(for revision: MarkdownPreviewRevision) -> Bool {
        guard let displayed = displayedWorkspaceImage, displayed.target.revision == revision else { return false }
        return matchesWorkspaceImage(displayed.target)
    }

    func canExportWorkspaceFigure(for revision: MarkdownPreviewRevision) -> Bool {
        guard canExport, !selectedDocumentIsHTML, let window, window.isKeyWindow, window.isVisible else { return false }
        return hasWorkspaceFigureForExport(for: revision)
    }

    func requestWorkspaceFigureExport(_ format: ExportFormat, for revision: MarkdownPreviewRevision) {
        guard canExportWorkspaceFigure(for: revision), let displayed = displayedWorkspaceImage else { return }
        requestExport(format, workspaceFigureTargetID: displayed.target.id)
    }

    func requestExport(_ format: ExportFormat) {
        let includesImages = !selectedDocumentIsHTML && appearanceStore != nil && writingOptions.embedImages
        let target = includesImages ? displayedWorkspaceImage?.target : nil
        requestExport(format, workspaceFigureTargetID: target.flatMap { matchesWorkspaceImage($0) ? $0.id : nil },
                      includesManuscriptImages: includesImages)
    }

    private func requestExport(_ format: ExportFormat, workspaceFigureTargetID: UUID?, includesManuscriptImages: Bool = false) {
        guard canExport, let selected = tabs.selectedTab else { return }
        exitNotice = nil
        let language = savedMenuLanguage
        let source = selected.document.source
        let limit = MarkdownPreview.exportInputByteLimit
        // Only check the bounded input size on the UI path. Structure and output
        // size still require rendering, and remain checked before publication.
        guard source.utf8.prefix(limit + 1).count <= limit else {
            fileNotice = format.failure(format.inputLimitMessage(language: language), language: language)
            return
        }
        let imagePlan = includesManuscriptImages && source.contains("!")
            ? ExportImagePlan(snapshot: manuscriptImages.exportSnapshot(for: selected.id),
                              base: mediaBase(for: selected.id), root: sidebarRootAccess.map(ObjectIdentifier.init),
                              options: writingOptions) : nil
        fileNotice = nil
        exportRequest = ExportRequest(format: format, language: language, input: .document(
            id: selected.id, revision: selected.document.revision, source: source, isHTML: Self.isHTMLDocument(selected)
        ), phase: format == .epub ? .waitingForMetadata : .picking, workspaceFigureTargetID: workspaceFigureTargetID,
           imagePlan: imagePlan)
    }

    var epubMetadataRequestID: UUID? {
        guard let request = exportRequest, request.phase == .waitingForMetadata else { return nil }
        return request.id
    }

    var exportPickerID: UUID? {
        guard let request = exportRequest else { return nil }
        switch request.phase {
        case .waitingForBookMetadata, .waitingForMetadata, .waitingForDestination: return nil
        case .picking, .rendering, .cancelled, .writing: return request.id
        }
    }

    func startBookExportMetadata(_ id: UUID) {
        guard let request = exportRequest, request.id == id, request.waitsForBookMetadata,
              window?.attachedSheet == nil else { return }
        guard validateExportSource(request) else { cancelExport(id); return }
        exportRequest?.phase = .waitingForMetadata
    }

    private var epubMetadataHasMarkedText: Bool {
        (window?.attachedSheet?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
    }

    func confirmEPUBMetadata(_ id: UUID, metadata: MarkdownEPUBExport.Metadata, cover: EPUBCover? = nil) -> Bool {
        guard let request = exportRequest, request.id == id, request.phase == .waitingForMetadata,
              !epubMetadataHasMarkedText else { return false }
        guard validateExportSource(request) else { dismissEPUBMetadata(id); return false }
        exportRequest?.epubDetails = .init(metadata: metadata, cover: cover)
        exportRequest?.phase = .waitingForDestination
        return true
    }

    func cancelEPUBMetadata(_ id: UUID) {
        guard !epubMetadataHasMarkedText else { return }
        dismissEPUBMetadata(id)
    }

    // Lifecycle cleanup must still clear the matching request if the sheet is removed.
    func dismissEPUBMetadata(_ id: UUID) {
        guard epubMetadataRequestID == id else { return }
        cancelExport(id)
    }

    func startPickingExportDestination(_ id: UUID) {
        guard let request = exportRequest, request.id == id, request.waitsForDestination,
              (request.format == .pdf || request.epubDetails != nil), window?.attachedSheet == nil else { return }
        guard validateExportSource(request) else { cancelExport(id); return }
        exportRequest?.phase = .picking
    }

    func exportDestinationRequest(_ id: UUID) -> ExportRequest? {
        guard let request = exportRequest, request.id == id, request.phase == .picking,
              !Task.isCancelled, validateExportSource(request) else { return nil }
        return request
    }

    /// Resolve local rasters before the destination sheet. Opening or
    /// cancelling that sheet must never fetch a remote image.
    func prepareExportDestination(_ id: UUID) async -> ExportRequest? {
        guard let request = exportDestinationRequest(id) else { return nil }
        guard let plan = request.imagePlan, plan.pending == nil else { return request }
        do {
            let prepared = try await resolveImages(request, includeRemote: false)
            guard exportDestinationRequest(id) != nil else { return nil }
            exportRequest?.imagePlan = prepared
            return exportRequest
        } catch is CancellationError {
            return nil
        } catch {
            guard exportDestinationRequest(id) != nil else { return nil }
            fileNotice = request.failure(Self.exportRenderFailure(error, format: request.format, language: request.language))
            return nil
        }
    }

    var cancellableExportRenderID: UUID? { exportRequest?.phase == .rendering ? exportRequest?.id : nil }
    var isFinishingCancelledExport: Bool { exportRequest?.phase == .cancelled }

    func cancelExportRendering(_ id: UUID) {
        guard cancellableExportRenderID == id else { return }
        cancelExport(id)
    }

    func cancelExport(_ id: UUID) {
        guard let request = exportRequest, request.id == id else { return }
        switch request.phase {
        case .waitingForBookMetadata, .waitingForMetadata, .waitingForDestination, .picking: exportRequest = nil
        case .rendering:
            exportRequest?.phase = .cancelled
            cancelActiveExportRenderer?()
        case .cancelled, .writing: break
        }
    }

    func writeRequestedExport(_ id: UUID, to destination: URL) async {
        await writeRequestedExport(id, to: destination, using: .init())
    }

    /// One picker choice authorizes this format and destination only; keep it reserved until completion.
    func writeRequestedExport(_ id: UUID, to destination: URL, using operations: ExportOperations) async {
        guard let request = exportRequest, request.id == id, request.phase == .picking else { return }
        exportRequest?.phase = .rendering
        defer { exportRequest = nil }

        guard !Task.isCancelled, validateExportSource(request) else { return }
        let language = request.language
        let localDestination = language.title("ローカルの保存先を選んでください。", "Choose a location on this Mac.",
                                              "このMacにあるほぞんさきをえらんでください。")
        guard destination.isFileURL else {
            fileNotice = request.failure(localDestination)
            return
        }
        let fileExtension = request.format.rawValue
        guard !destination.hasDirectoryPath, destination.pathExtension.lowercased() == fileExtension else {
            fileNotice = request.failure(language.title("拡張子が .\(fileExtension) の新しいファイル名を選んでください。",
                                                        "Choose a new filename ending in .\(fileExtension).",
                                                        ".\(fileExtension) でおわるあたらしいふぁいるめいをえらんでください。"))
            return
        }

        guard SelectedTextCopyWriter.isValidDestinationURL(destination) else {
            fileNotice = request.failure(localDestination)
            return
        }

        switch request.input {
        case .book(let book):
            if request.format == .pdf {
                await renderAndWriteExport(request, to: destination, render: {
                    try await operations.renderBookPDF(book.sources)
                }, write: operations.writePDF)
                return
            }
            guard let details = request.epubDetails else { return }
            await renderAndWriteExport(request, to: destination, render: {
                try await operations.renderBookEPUB(book.sources, details.metadata, details.cover)
            }, write: operations.writeEPUB)
        case .document(_, _, let source, let isHTML):
            var unreadableImages = 0
            func captures() async throws -> [MarkdownHTMLExport.CapturedImage] {
                guard let images = try await resolveImages(request, includeRemote: true) else { return [] }
                unreadableImages = images.unreadable
                return images.captures.sorted { $0.blockIndex < $1.blockIndex }
            }
            switch request.format {
            case .html:
                await renderAndWriteExport(request, to: destination, render: {
                    if isHTML { return try await operations.renderHTMLDocumentAsHTML(source) }
                    let images = try await captures()
                    if !images.isEmpty { return try await operations.renderHTMLWithImages(source, images) }
                    if let targetID = request.workspaceFigureTargetID {
                        guard let figure = self.currentWorkspaceFigure(targetID) else { throw CancellationError() }
                        return try await operations.renderHTMLIncludingFigure(source, figure.target.blockIndex,
                                                                               figure.target.leaf, figure.image)
                    }
                    return try await operations.renderHTML(source)
                }, write: operations.writeHTML)
            case .pdf:
                await renderAndWriteExport(request, to: destination, render: {
                    if isHTML { return try await operations.renderHTMLDocumentAsPDF(source) }
                    let images = try await captures()
                    if !images.isEmpty { return try await operations.renderPDFWithImages(source, images) }
                    if let targetID = request.workspaceFigureTargetID {
                        guard let figure = self.currentWorkspaceFigure(targetID) else { throw CancellationError() }
                        return try await operations.renderPDFIncludingFigure(source, figure.target.blockIndex,
                                                                              figure.target.leaf, figure.image)
                    }
                    return try await operations.renderPDF(source)
                }, write: operations.writePDF)
            case .epub:
                guard let details = request.epubDetails else { return }
                await renderAndWriteExport(request, to: destination, render: {
                    if isHTML {
                        return try await operations.renderHTMLDocumentAsEPUB(source, details.metadata, details.cover)
                    }
                    let images = try await captures()
                    if !images.isEmpty {
                        return try await operations.renderEPUBWithImages(source, details.metadata, details.cover, images)
                    }
                    if let targetID = request.workspaceFigureTargetID {
                        guard let figure = self.currentWorkspaceFigure(targetID) else { throw CancellationError() }
                        return try await operations.renderEPUBIncludingFigure(
                            source, details.metadata, details.cover, figure.target.blockIndex, figure.target.leaf, figure.image
                        )
                    }
                    return try await operations.renderEPUB(source, details.metadata, details.cover)
                }, write: operations.writeEPUB)
            }
            if unreadableImages > 0, var result = completedExport, result.id == id {
                result.message += language.title(
                    " 読み込めない画像が\(unreadableImages)件あり、代替テキストを使用しました。",
                    " Used alternative text for \(unreadableImages) unavailable image(s).",
                    " よみこめないがぞう\(unreadableImages)けんを、せつめいぶんでかきだしました。"
                )
                currentFileNotice = .completedExport(result)
            }
        }
    }

    private func renderAndWriteExport<Payload: Sendable>(
        _ request: ExportRequest, to destination: URL,
        render: @escaping @MainActor () async throws -> Payload,
        write: @MainActor (Payload, URL) async throws -> Void
    ) async {
        let name = request.format.name
        let language = request.language
        let owner = window
        let payload: Payload
        do {
            payload = try await runExportRenderer {
                // The renderer starts in a separate task; recheck after that scheduling hop.
                guard self.validateExportSource(request) else { throw CancellationError() }
                return try await render()
            }
        } catch is CancellationError {
            return
        } catch {
            guard canFinishRendering(request, owner: owner) else { return }
            if request.input.includesHTMLDocument,
               case .unavailable(.parseFailed) = error as? MarkdownHTMLExport.ExportError {
                fileNotice = request.failure(language.title(
                    "HTML文書の本文をすべて読み取れないか、書き出せる本文がありません。bodyタグの範囲や画像の代替テキストを確認してください。",
                    "Could not read the whole HTML document or find text to export. Check that the text is inside a single body element and that images have alt text.",
                    "HTMLぶんしょの ほんぶんを すべて よめないか、かきだせる ほんぶんが ありません。bodyたぐの はんいと がぞうの せつめいを たしかめてください。"))
            } else {
                fileNotice = request.failure(Self.exportRenderFailure(error, format: request.format, language: language))
            }
            return
        }
        // Recheck authorization after rendering; a late native callback can still commit text.
        guard canFinishRendering(request, owner: owner) else { return }
        exportRequest?.phase = .writing
        do {
            try await write(payload, destination)
            // The writer may return after cancellation if it already published the file.
            let filename = destination.lastPathComponent
            var message = language.title("\(name)を書き出しました：「\(filename)」。原稿はそのままです。",
                                         "Exported \(name): “\(filename)”. The draft is unchanged.",
                                         "\(name)をかきだしました：「\(filename)」。げんこうはそのままです。")
            if let notice = request.htmlContentNotice { message += " " + notice }
            currentFileNotice = .completedExport(.init(id: request.id, language: language, destination: destination, message: message))
        } catch is CancellationError {
            // The writer only reports cancellation before publishing the new file.
        } catch {
            let reason: String
            switch error as? SelectedTextCopyWriter.WriteError {
            case .tooLarge:
                reason = language.title("生成した\(name)が書き出しの上限を超えています。",
                                        "The generated \(name) exceeds the export limit.",
                                        "つくった\(name)がかきだしのじょうげんをこえています。")
            case .invalidPDF, .invalidEPUB:
                reason = language.title("有効な\(name)を生成できませんでした。", "Could not generate a valid \(name) file.",
                                        "ゆうこうな\(name)をつくれませんでした。")
            default: reason = Self.copyWriteFailure(error, language: language)
            }
            fileNotice = request.failure(reason)
        }
    }

    private func runExportRenderer<Payload: Sendable>(
        _ render: @escaping @MainActor () async throws -> Payload
    ) async throws -> Payload {
        // The window action can cancel only generation, not the surrounding picker or writer.
        let task = Task { @MainActor in
            try Task.checkCancellation()
            return try await render()
        }
        cancelActiveExportRenderer = { task.cancel() }
        defer { cancelActiveExportRenderer = nil }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func canFinishRendering(_ request: ExportRequest, owner: NSWindow?) -> Bool {
        guard !Task.isCancelled, window === owner, owner?.isVisible != false,
              exportRequest?.id == request.id, exportRequest?.phase == .rendering else { return false }
        return validateExportSource(request)
    }

    private func currentWorkspaceFigure(_ targetID: UUID) -> (target: WorkspaceImageTarget, image: CGImage)? {
        guard let displayed = displayedWorkspaceImage, displayed.target.id == targetID,
              matchesWorkspaceImage(displayed.target) else { return nil }
        return displayed
    }

    func validateExportSource(_ request: ExportRequest) -> Bool {
        let language = request.language
        let name = request.format.name
        if let commit = reviewedEditCommit, request.input.includesDocument(commit.documentID) {
            fileNotice = language.title("編集後の本文をまだ確認できないため、\(name)を書き出していません。",
                                        "\(name) was not exported because the edited text could not yet be verified.",
                                        "へんしゅうごのほんぶんをまだかくにんできないため、\(name)をかきだしていません。")
            return false
        }
        guard !tabs.isComposing, !hasNativeMarkedText else {
            currentFileNotice = .blockedByComposition(language.title(
                "原稿の変換を確定またはキャンセルしてから、もう一度\(name)を書き出してください。",
                "Confirm or cancel text composition, then try exporting \(name) again.",
                "げんこうのへんかんをかくていするか、とりけしてから、もういちど\(name)をかきだしてください。"
            ))
            return false
        }
        if let targetID = request.workspaceFigureTargetID,
           (window?.isVisible != true || currentWorkspaceFigure(targetID) == nil) {
            fileNotice = request.failure(language.title(
                "右プレビューの図版が変わったため、保存していません。もう一度お試しください。",
                "The figure in the right preview changed. Nothing was saved. Try again.",
                "みぎのぷれびゅーのずはんがかわったため、ほぞんしていません。もういちどおためしください。"
            ))
            return false
        }
        switch request.input {
        case .document(let id, let revision, let source, let isHTML):
            if let plan = request.imagePlan,
               !manuscriptImages.isCurrent(plan.snapshot) || plan.base != mediaBase(for: id)
                || plan.root != sidebarRootAccess.map(ObjectIdentifier.init) || plan.options != writingOptions {
                fileNotice = request.failure(Self.imageChangeNotice(language))
                return false
            }
            if let selected = tabs.selectedTab, selected.id == id, selected.document.revision == revision,
               Self.isHTMLDocument(selected) == isHTML,
               request.workspaceFigureTargetID == nil || SourceEquality.matches(selected.document.source, source) { return true }
        case .book(let book):
            if bookVersionsMatch(book) { return true }
        }
        fileNotice = language.title("原稿の状態が変わったため、\(name)を書き出していません。もう一度お試しください。",
                                    "The draft changed, so \(name) was not exported. Try again.",
                                    "げんこうのじょうたいがかわったため、\(name)をかきだしていません。もういちどおためしください。")
        return false
    }

    private static func exportRenderFailure(_ error: Error, format: ExportFormat, language: WorkspaceMenuLanguage) -> String {
        if error is ManuscriptImages.ExportError { return imageChangeNotice(language) }
        let structureLimit = language.title("原稿の構造が変換処理の上限を超えています。",
                                            "The draft is too complex to export.",
                                            "げんこうのこうぞうがかきだしのじょうげんをこえています。")
        switch error as? MarkdownHTMLExport.ExportError {
        case .unavailable(.inputTooLarge):
            return format.inputLimitMessage(language: language)
        case .unavailable(.tooManyBlocks), .unavailable(.tooComplex): return structureLimit
        case .figureMismatch:
            return language.title("原稿内の図版の位置を確認できません。右プレビューで選び直してください。",
                                  "Could not verify the figure’s location in the draft. Select it again in the right preview.",
                                  "げんこうのずはんのいちをかくにんできません。みぎのぷれびゅーでえらびなおしてください。")
        case .figureUnavailable:
            return language.title("図版を上限内のPNGに変換できません。図版なしの\(format.name)でも書き出せます。",
                                  "Could not encode the figure as a PNG within the limit. You can export \(format.name) without the figure.",
                                  "ずはんをじょうげんないのPNGにできません。ずはんなしの\(format.name)でもかきだせます。")
        case .tooLarge:
            if format == .html {
                return language.title("生成したHTMLが書き出しの上限を超えています。",
                                      "The generated HTML exceeds the export limit.",
                                      "つくったHTMLがかきだしのじょうげんをこえています。")
            }
            return language.title("\(format.name)変換用の本文が書き出しの上限を超えています。",
                                  "The text prepared for \(format.name) exceeds the export limit.",
                                  "\(format.name)にへんかんするほんぶんがかきだしのじょうげんをこえています。")
        case .unavailable(.parseFailed), nil: break
        }
        if format == .pdf {
            func pageLimitMessage() -> String {
                let limit = MarkdownPDFPaper.pageLimit
                return language.title("PDFのページ数が書き出しの上限（\(limit)ページ）を超えています。",
                                      "The PDF exceeds the \(limit)-page export limit.",
                                      "PDFのページすうがかきだしのじょうげん（\(limit)ページ）をこえています。")
            }
            if let rejection = error as? MarkdownPDFPaper.LayoutRejection {
                if rejection == .pageLimit { return pageLimitMessage() }
                if rejection == .figureUnavailable || rejection == .figureBounds {
                    return language.title("図版をページ内に配置できません。図版なしのPDFでも書き出せます。",
                                          "Could not place the figure on a page. You can export PDF without the figure.",
                                          "ずはんをぺーじのなかにおけません。ずはんなしのPDFでもかきだせます。")
                }
                return language.title("原稿の描画範囲が書き出しの上限を超えています。",
                                      "The draft layout exceeds the export limit.",
                                      "げんこうをえがくはんいがかきだしのじょうげんをこえています。")
            }
            switch error as? MarkdownPDFExportError {
            case .documentTooLarge: return pageLimitMessage()
            case .pdfTooLarge: return exportSizeLimit(format, language: language)
            case .timedOut:
                return language.title("PDFへの変換に時間がかかりすぎました。", "PDF conversion took too long.",
                                      "PDFへのへんかんにじかんがかかりすぎました。")
            case .renderingFailed, nil: break
            }
        }
        switch error as? MarkdownBookPreview.Failure {
        case .invalidSelection:
            return language.title("対象の原稿を選び直してください。", "Select the drafts again.", "げんこうをえらびなおしてください。")
        case .tooLarge:
            return language.title("選んだ原稿の合計が上限（256 KiB）を超えています。",
                                  "The selected drafts exceed the combined 256 KiB limit.",
                                  "えらんだげんこうのごうけいがじょうげん（256 KiB）をこえています。")
        case .unavailable(_, .inputTooLarge):
            return language.title("原稿1件あたりの上限（128 KiB）を超えています。",
                                  "A draft exceeds the 128 KiB per-draft limit.",
                                  "げんこう1けんあたりのじょうげん（128 KiB）をこえています。")
        case .unavailable(_, .tooManyBlocks), .unavailable(_, .tooComplex): return structureLimit
        case .unavailable(_, .parseFailed), nil: break
        }
        if format == .epub {
            switch error as? MarkdownEPUBExport.ExportError {
            case .emptyDocument:
                return language.title("書き出す本文がありません。", "There is no text to export.", "かきだすほんぶんがありません。")
            case .tooManyChapters:
                return language.title("章の数が書き出しの上限（128章）を超えています。",
                                      "The book exceeds the 128-chapter export limit.",
                                      "しょうのかずがかきだしのじょうげん（128しょう）をこえています。")
            default: break
            }
            if (error as? EPUBStoredArchive.ArchiveError) == .tooLarge {
                return exportSizeLimit(format, language: language)
            }
        }
        return language.title("原稿を\(format.name)に変換できませんでした。", "Could not convert the draft to \(format.name).",
                              "げんこうを\(format.name)にへんかんできませんでした。")
    }

    private static func exportSizeLimit(_ format: ExportFormat, language: WorkspaceMenuLanguage) -> String {
        let bytes = format == .epub ? EPUBStoredArchive.byteLimit : SelectedTextCopyWriter.pdfByteLimit
        let mib = bytes / (1024 * 1024)
        return language.title("生成した\(format.name)が書き出しの上限（\(mib) MiB）を超えています。",
                              "The generated \(format.name) exceeds the \(mib) MiB export limit.",
                              "つくった\(format.name)がかきだしのじょうげん（\(mib) MiB）をこえています。")
    }
}

extension WorkspaceSession {
    fileprivate struct ExportImagePlan {
        struct Item {
            let index: Int
            let destination: URL
            let reference: ManuscriptImages.Reference
            let leaf: LocalMarkdownImageReference.Leaf?
        }
        let snapshot: ManuscriptImages.ExportSnapshot
        let base: URL?
        let root: ObjectIdentifier?
        let options: WritingOptions
        var pending: [Item]?
        var captures: [MarkdownHTMLExport.CapturedImage] = []
        var decodedBytes = 0
        var unreadable = 0
    }

    private static func imageChangeNotice(_ language: WorkspaceMenuLanguage) -> String {
        language.title("画像の内容または読み込みの許可が変わりました。プレビューで確認してから書き出し直してください。",
                       "An image or its access permission changed. Check the preview before exporting again.",
                       "がぞうか よみこみの きょかが かわりました。ぷれびゅーで たしかめて かきだしなおしてください。")
    }

    /// A single plan serves HTML, PDF and EPUB. Once local images are prepared,
    /// no path is read again even if a sync provider replaces it under the sheet.
    private func resolveImages(_ request: ExportRequest, includeRemote: Bool) async throws -> ExportImagePlan? {
        guard var plan = request.imagePlan, case .document(let documentID, _, let source, _) = request.input,
              sidebarRootAccess != nil || writingOptions.allowExternalFiles || writingOptions.allowHTTPSImages ||
                manuscriptImages.hasSelections(for: documentID) else { return nil }
        let items: [ExportImagePlan.Item]
        if let pending = plan.pending {
            items = pending
        } else {
            let result = try await MarkdownPreview.renderForExport(source, includesSiblingImages: true)
            guard case .rendered(let blocks) = result else { return nil }
            items = blocks.enumerated().compactMap { index, block in
                guard let run = block.runs.first, let url = run.imageDestination,
                      let reference = ManuscriptImages.Reference(url, manuscript: plan.base) else { return nil }
                return .init(index: index, destination: url, reference: reference, leaf: run.siblingImage)
            }
        }
        var resolved: [ManuscriptImages.Reference: CGImage] = [:]
        var failed: Set<ManuscriptImages.Reference> = []
        plan.pending = []
        for item in items {
            try Task.checkCancellation()
            guard exportRequest?.id == request.id, validateExportSource(request) else { throw CancellationError() }
            let reference = item.reference
            if !includeRemote, case .remote = reference {
                plan.pending?.append(item)
                continue
            }
            let image: CGImage?
            if let id = request.workspaceFigureTargetID, let selected = currentWorkspaceFigure(id),
               selected.target.blockIndex == item.index, selected.target.leaf == item.leaf {
                image = selected.image
            } else if let previous = resolved[reference] {
                image = previous
            } else if failed.contains(reference) {
                plan.unreadable += 1
                continue
            } else {
                do {
                    image = try await manuscriptImages.readForExport(
                        reference, snapshot: plan.snapshot, options: imageOptions(for: reference, document: documentID)
                    )
                    resolved[reference] = image
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError || error is ManuscriptImages.ExportError { throw error }
                    failed.insert(reference)
                    plan.unreadable += 1
                    continue
                }
            }
            if let image {
                plan.decodedBytes += image.bytesPerRow * image.height
                guard plan.captures.count < MarkdownHTMLExport.capturedImageLimit,
                      plan.decodedBytes <= ManuscriptImages.ExportSnapshot.maximumDecodedBytes else {
                    throw MarkdownHTMLExport.ExportError.tooLarge
                }
                plan.captures.append(.init(blockIndex: item.index, destination: item.destination, image: image))
            }
        }
        return plan
    }
}
