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
            case document(id: UUID, revision: UInt64, source: String)
            case book(BookExportInput)

            func includesDocument(_ id: UUID) -> Bool {
                switch self {
                case .document(let documentID, _, _): documentID == id
                case .book(let book): book.revisions[id] != nil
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
        var phase: Phase = .picking
        fileprivate struct EPUBDetails {
            let metadata: MarkdownEPUBExport.Metadata
            let cover: EPUBCover?
        }
        fileprivate var epubDetails: EPUBDetails?
        // A consent token, not a file URL, security scope, or a retained raster.
        fileprivate var workspaceFigureTargetID: UUID? = nil
        fileprivate var includesManuscriptImages = false

        var waitsForBookMetadata: Bool { phase == .waitingForBookMetadata }
        var waitsForDestination: Bool { phase == .waitingForDestination }
        var isChoosingDestination: Bool { phase == .picking }
        var bookCount: Int? {
            if case .book(let snapshot) = input { return snapshot.sources.count }
            return nil
        }
    }

    struct ExportOperations {
        var renderHTML: @Sendable (String) async throws -> String = MarkdownHTMLExport.render
        var renderHTMLIncludingFigure: @Sendable (String, Int, LocalMarkdownImageReference.Leaf, CGImage) async throws -> String =
            MarkdownHTMLExport.renderIncludingFigure
        var writeHTML: @Sendable (String, URL) async throws -> Void = SelectedTextCopyWriter.writeHTML
        var renderPDF: @MainActor (String) async throws -> Data = MarkdownPDFExport.render
        var renderPDFIncludingFigure: @MainActor (String, Int, LocalMarkdownImageReference.Leaf, CGImage) async throws -> Data =
            MarkdownPDFExport.renderIncludingFigure
        var writePDF: @Sendable (Data, URL) async throws -> Void = SelectedTextCopyWriter.writePDF
        var renderEPUB: @Sendable (String, MarkdownEPUBExport.Metadata, EPUBCover?) async throws -> Data = MarkdownEPUBExport.render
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
        guard canExport, let window, window.isKeyWindow, window.isVisible else { return false }
        return hasWorkspaceFigureForExport(for: revision)
    }

    func requestWorkspaceFigureExport(_ format: ExportFormat, for revision: MarkdownPreviewRevision) {
        guard canExportWorkspaceFigure(for: revision), let displayed = displayedWorkspaceImage else { return }
        requestExport(format, workspaceFigureTargetID: displayed.target.id)
    }

    func requestExport(_ format: ExportFormat) {
        let includesImages = appearanceStore != nil && writingOptions.embedImages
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
        fileNotice = nil
        exportRequest = ExportRequest(format: format, language: language, input: .document(
            id: selected.id, revision: selected.document.revision, source: source
        ), phase: format == .epub ? .waitingForMetadata : .picking, workspaceFigureTargetID: workspaceFigureTargetID,
           includesManuscriptImages: includesManuscriptImages)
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
        case .document(let documentID, _, let source):
            var unreadableImages = 0
            func captures() async throws -> [MarkdownHTMLExport.CapturedImage] {
                guard request.includesManuscriptImages, source.contains("!"),
                      sidebarRootAccess != nil || writingOptions.allowExternalFiles || writingOptions.allowHTTPSImages ||
                          manuscriptImages.hasSelections(for: documentID) else { return [] }
                guard case .rendered(let blocks) = try await MarkdownPreview.renderForExport(source, includesSiblingImages: true) else {
                    return []
                }
                var captures: [MarkdownHTMLExport.CapturedImage] = []
                var decodedBytes = 0
                for (index, block) in blocks.enumerated() {
                    try Task.checkCancellation()
                    guard let run = block.runs.first, let destination = run.imageDestination,
                          let ref = ManuscriptImages.Reference(destination, manuscript: mediaBase(for: documentID)) else { continue }
                    guard validateExportSource(request) else { throw CancellationError() }
                    let image: CGImage?
                    if let id = request.workspaceFigureTargetID, let selected = currentWorkspaceFigure(id),
                       selected.target.blockIndex == index, selected.target.leaf == run.siblingImage {
                        image = selected.image
                    } else {
                        do {
                            image = try await manuscriptImages.read(ref, for: documentID, options: imageOptions(for: ref, document: documentID))
                        } catch {
                            try Task.checkCancellation()
                            if error is CancellationError { throw error }
                            unreadableImages += 1
                            continue
                        }
                    }
                    if let image {
                        decodedBytes += image.bytesPerRow * image.height
                        guard captures.count < 16, decodedBytes <= 64 * 1024 * 1024 else { throw MarkdownHTMLExport.ExportError.tooLarge }
                        captures.append(.init(blockIndex: index, destination: destination, image: image))
                    }
                }
                return captures
            }
            switch request.format {
            case .html:
                await renderAndWriteExport(request, to: destination, render: {
                    let images = try await captures()
                    if !images.isEmpty { return try await MarkdownHTMLExport.render(source: source, captures: images) }
                    if let targetID = request.workspaceFigureTargetID {
                        guard let figure = self.currentWorkspaceFigure(targetID) else { throw CancellationError() }
                        return try await operations.renderHTMLIncludingFigure(source, figure.target.blockIndex,
                                                                               figure.target.leaf, figure.image)
                    }
                    return try await operations.renderHTML(source)
                }, write: operations.writeHTML)
            case .pdf:
                await renderAndWriteExport(request, to: destination, render: {
                    let images = try await captures()
                    if !images.isEmpty { return try await MarkdownPDFExport.render(source: source, captures: images) }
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
                    let images = try await captures()
                    if !images.isEmpty { return try await MarkdownEPUBExport.render(source: source, metadata: details.metadata, cover: details.cover, captures: images) }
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
            fileNotice = request.failure(Self.exportRenderFailure(error, format: request.format, language: language))
            return
        }
        // Recheck authorization after rendering; a late native callback can still commit text.
        guard canFinishRendering(request, owner: owner) else { return }
        exportRequest?.phase = .writing
        do {
            try await write(payload, destination)
            // The writer may return after cancellation if it already published the file.
            let filename = destination.lastPathComponent
            let message = language.title("\(name)を書き出しました：「\(filename)」。原稿はそのままです。",
                                         "Exported \(name): “\(filename)”. The draft is unchanged.",
                                         "\(name)をかきだしました：「\(filename)」。げんこうはそのままです。")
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
        case .document(let id, let revision, let source):
            if let selected = tabs.selectedTab, selected.id == id, selected.document.revision == revision,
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
