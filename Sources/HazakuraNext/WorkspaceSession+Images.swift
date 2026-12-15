import AppKit
import Foundation
import HazakuraNextCore
import HazakuraNextEditor

extension WorkspaceSession {
    fileprivate struct ImageInsertionTarget {
        let documentID: UUID
        let revision: UInt64
        let edit: ExplicitEditTarget
        weak var association: SelectedOpenAccess?
    }

    struct WorkspaceImageTarget {
        let id = UUID()
        let revision: MarkdownPreviewRevision
        let blockIndex: Int
        let leaf: LocalMarkdownImageReference.Leaf
        weak var association: SelectedOpenAccess?
    }

    struct ImagePreviewRequest: Identifiable {
        let id = UUID()
        let language: WorkspaceMenuLanguage
        fileprivate var insertion: ImageInsertionTarget? = nil
        var workspaceImage: WorkspaceImageTarget? = nil
        var isInsertion: Bool { insertion != nil }
        var isWorkspaceImage: Bool { workspaceImage != nil }
    }

    struct InsertedWorkspaceImage {
        let revision: MarkdownPreviewRevision
        let leaf: LocalMarkdownImageReference.Leaf
        weak var association: SelectedOpenAccess?
        let image: CGImage
    }

    struct ImagePreviewReport: Identifiable {
        let id: UUID
        let language: WorkspaceMenuLanguage
        let name: String
        let image: CGImage
    }
    func mediaBase(for id: UUID) -> URL? {
        selectedOriginalAccess[id]?.url ?? openedPaths[id].map { URL(filePath: $0) }
    }

    /// A workspace selection grants access to its own image references while its scope is held.
    func imageOptions(for reference: ManuscriptImages.Reference, document: UUID) -> WritingOptions {
        var options = writingOptions
        if case .local(let image) = reference, let root = sidebarRootAccess?.url,
           let manuscript = mediaBase(for: document) {
            let directory = root.path(percentEncoded: false)
            let prefix = directory.hasSuffix("/") ? directory : directory + "/"
            if manuscript.path(percentEncoded: false).utf8.starts(with: prefix.utf8),
               image.path(percentEncoded: false).utf8.starts(with: prefix.utf8) {
                options.allowExternalFiles = true
            }
        }
        return options
    }

    private func workspaceImageAssociation(for revision: MarkdownPreviewRevision) -> SelectedOpenAccess? {
        guard markdownPreviewRevision == revision, paneComparisonReport == nil,
              let tab = tabs.selectedTab, !tab.isReadOnly, tab.originalSaveBaseline != nil,
              let association = selectedOriginalAccess[revision.documentID],
              ["md", "markdown"].contains(association.url.pathExtension.lowercased()) else { return nil }
        return association
    }

    func canOfferWorkspaceImage(for revision: MarkdownPreviewRevision) -> Bool {
        window != nil && canOfferMarkdownPaneAction(for: revision) && workspaceImageAssociation(for: revision) != nil
    }

    func requestWorkspaceImage(_ leaf: LocalMarkdownImageReference.Leaf, blockIndex: Int, for revision: MarkdownPreviewRevision) {
        guard canOfferWorkspaceImage(for: revision), canChangeTab,
              let window, window.isKeyWindow, window.isVisible,
              let association = workspaceImageAssociation(for: revision), (0..<2_000).contains(blockIndex) else { return }
        let target = WorkspaceImageTarget(revision: revision, blockIndex: blockIndex, leaf: leaf, association: association)
        imagePreviewNotice = nil
        if let inserted = insertedWorkspaceImage, canReuseInsertedWorkspaceImage(leaf, for: revision) {
            insertedWorkspaceImage = nil
            displayedWorkspaceImage = (target, inserted.image)
        } else {
            insertedWorkspaceImage = nil
            imagePreviewRequest = ImagePreviewRequest(language: savedMenuLanguage, workspaceImage: target)
        }
    }

    func canReuseInsertedWorkspaceImage(_ leaf: LocalMarkdownImageReference.Leaf, for revision: MarkdownPreviewRevision) -> Bool {
        guard let inserted = insertedWorkspaceImage, inserted.revision == revision, inserted.leaf == leaf else { return false }
        return matchesInsertedWorkspaceImage(inserted)
    }

    func matchesInsertedWorkspaceImage(_ inserted: InsertedWorkspaceImage) -> Bool {
        guard let association = inserted.association else { return false }
        return workspaceImageAssociation(for: inserted.revision) === association
    }

    func matchesWorkspaceImage(_ target: WorkspaceImageTarget) -> Bool {
        guard let association = target.association else { return false }
        return workspaceImageAssociation(for: target.revision) === association
    }

    func workspaceImage(for revision: MarkdownPreviewRevision, blockIndex: Int,
                        leaf: LocalMarkdownImageReference.Leaf) -> CGImage? {
        guard let displayed = displayedWorkspaceImage, displayed.target.revision == revision,
              displayed.target.blockIndex == blockIndex, displayed.target.leaf == leaf,
              matchesWorkspaceImage(displayed.target) else { return nil }
        return displayed.image
    }

    func discardWorkspaceImage() {
        insertedWorkspaceImage = nil
        displayedWorkspaceImage = nil
        if let request = imagePreviewRequest, request.isWorkspaceImage { dismissImagePreview(request.id) }
    }

    /// Geometry can track availability without holding a raster or authorizing its use.
    func workspaceImageIndexForMarkdownReader(_ previewID: UUID) -> Int? {
        currentWorkspaceReaderImage(previewID)?.target.blockIndex
    }

    func workspaceImageForMarkdownReader(_ previewID: UUID, blockIndex: Int,
                                         leaf: LocalMarkdownImageReference.Leaf) -> CGImage? {
        guard let displayed = currentWorkspaceReaderImage(previewID),
              displayed.target.blockIndex == blockIndex, displayed.target.leaf == leaf else { return nil }
        return displayed.image
    }

    private func currentWorkspaceReaderImage(_ previewID: UUID) -> (target: WorkspaceImageTarget, image: CGImage)? {
        guard window != nil, let snapshot = markdownPreview, snapshot.id == previewID,
              let targetID = snapshot.workspaceImageTargetID,
              let displayed = displayedWorkspaceImage, displayed.target.id == targetID,
              matchesWorkspaceImage(displayed.target) else { return nil }
        return displayed
    }

    var canOpenImagePreview: Bool { window != nil && canChangeTab }

    func requestImagePreview() {
        guard canOpenImagePreview else { return }
        imagePreviewNotice = nil
        imagePreviewRequest = ImagePreviewRequest(language: savedMenuLanguage)
    }

    var canRequestImageInsertion: Bool {
        guard supportsEditableOriginals, canOpenImagePreview, canEditSource,
              let window, window.isVisible, window.isKeyWindow,
              let editor = window.firstResponder as? NSTextView, editor.isEditable, !editor.isFieldEditor,
              editor.selectedRanges.count == 1, !hasUnconfirmedReviewedEdit,
              let tab = tabs.selectedTab, !tab.isReadOnly, tab.originalSaveBaseline != nil,
              unverifiedOriginalSaves[tab.id] == nil, let association = selectedOriginalAccess[tab.id] else { return false }
        return ["md", "markdown"].contains(association.url.pathExtension.lowercased())
    }

    func requestImageInsertion() {
        guard canRequestImageInsertion, let window, let tab = tabs.selectedTab,
              let association = selectedOriginalAccess[tab.id],
              let edit = TextKitEditor.captureExplicitEdit(in: window, documentID: tab.id),
              canRequestImageInsertion, self.window === window else { return }
        let insertion = ImageInsertionTarget(documentID: tab.id, revision: tab.document.revision, edit: edit,
                                             association: association)
        guard matchesImageInsertion(insertion, in: window) else { return }
        insertedWorkspaceImage = nil
        imagePreviewNotice = nil
        imagePreviewRequest = ImagePreviewRequest(language: savedMenuLanguage, insertion: insertion)
    }

    private func matchesImageInsertion(_ target: ImageInsertionTarget, in owner: NSWindow) -> Bool {
        guard window === owner, target.edit.editor.window === owner, target.edit.editor.isEditable,
              !tabs.isComposing, target.edit.editor.selectedRanges.count == 1,
              target.edit.editor.selectedRange() == target.edit.range, !target.edit.editor.hasMarkedText(),
              canEditSource, !hasUnconfirmedReviewedEdit,
              let tab = tabs.selectedTab, tab.id == target.documentID,
              tab.document.revision == target.revision, !tab.isReadOnly, tab.originalSaveBaseline != nil,
              unverifiedOriginalSaves[tab.id] == nil, let association = target.association,
              selectedOriginalAccess[tab.id] === association else { return false }
        return SourceEquality.matches(tab.document.source, target.edit.source) &&
            SourceEquality.matches(target.edit.editor.string, target.edit.source)
    }

    func dismissImagePreview(_ id: UUID) {
        if imagePreviewRequest?.id == id { imagePreviewRequest = nil }
        if imagePreviewReport?.id == id { imagePreviewReport = queuedImageReports.isEmpty ? nil : queuedImageReports.removeFirst() }
    }

    func openImagePreview(
        _ id: UUID, select: () async throws -> SelectedOpenAccess?,
        read: ((URL) async throws -> LocalImagePreview)? = nil
    ) async {
        guard let owner = window, let request = imagePreviewRequest, request.id == id,
              activeImagePreviewID == nil else { return }
        let standalone = !request.isInsertion && !request.isWorkspaceImage
        let read = read ?? { url in
            if standalone { return try await LocalImagePreview.readDocument(from: url) }
            return try await LocalImagePreview.read(from: url)
        }
        activeImagePreviewID = id
        defer {
            activeImagePreviewID = nil
            imagePreviewReadingID = nil
            if imagePreviewRequest?.id == id { imagePreviewRequest = nil }
        }
        func canContinue() -> Bool {
            guard imagePreviewRequest?.id == id, window === owner, owner.attachedSheet == nil,
                  !tabs.isComposing, !hasNativeMarkedText, !Task.isCancelled else { return false }
            if let target = request.workspaceImage {
                return owner.isVisible && owner.isKeyWindow && matchesWorkspaceImage(target)
            }
            return true
        }
        do {
            guard canContinue(), let access = try await select(), canContinue() else { return }
            imagePreviewReadingID = id
            if let target = request.workspaceImage, let association = target.association {
                defer { withExtendedLifetime(access) {} }
                // Match only the URL supplied by the picker. Never derive a file URL from Markdown.
                guard try LocalMarkdownImageReference.matches(target.leaf, image: access.url, manuscript: association.url) else {
                    imagePreviewNotice = request.language.title("参照されている画像ファイルを選んでください。",
                        "Choose the referenced image file.", "さんしょうされているがぞうふぁいるをえらんでください。")
                    return
                }
                let preview = try await read(access.url)
                guard canContinue() else { return }
                displayedWorkspaceImage = (target, preview.image)
                return
            }
            guard !request.isWorkspaceImage else { return }
            // Borrow only the selected image's grant. Do not retain it in a preview or an edit.
            defer { withExtendedLifetime(access) {} }
            let reference: (source: String, leaf: LocalMarkdownImageReference.Leaf)?
            if let insertion = request.insertion {
                guard matchesImageInsertion(insertion, in: owner), let association = insertion.association else {
                    noticeImageInsertionChanged(request.language)
                    return
                }
                // Refuse an out-of-scope URL before even reading its image bytes.
                reference = try LocalMarkdownImageReference.insertion(image: access.url, manuscript: association.url)
            } else {
                reference = nil
            }
            let preview = try await read(access.url)
            guard canContinue() else { return }
            if let insertion = request.insertion, let reference {
                func targetIsCurrent() -> Bool {
                    canContinue() && owner.isVisible && owner.isKeyWindow && matchesImageInsertion(insertion, in: owner)
                }
                let editor = insertion.edit.editor
                guard targetIsCurrent(), owner.firstResponder === editor || owner.makeFirstResponder(editor),
                      targetIsCurrent() else {
                    if canContinue() { noticeImageInsertionChanged(request.language) }
                    return
                }
                var exceededLimit = false
                let presentationBeforeEdit = markdownPreviewRevision?.presentationID
                if TextKitEditor.applyExplicitEdit(insertion.edit, in: owner, documentID: insertion.documentID,
                                                    replacement: reference.source, onLimitExceeded: { rejection in
                    exceededLimit = true
                    reportNativeEditLimit(rejection, for: insertion.documentID)
                }, stillCurrent: { targetIsCurrent() }) {
                    // Reuse only in the pane and revision of this exact committed insertion.
                    if window === owner, let revision = markdownPreviewRevision, revision.documentID == insertion.documentID,
                       revision.revision == insertion.revision + 1, revision.presentationID == presentationBeforeEdit,
                       let association = insertion.association, workspaceImageAssociation(for: revision) === association {
                        displayedWorkspaceImage = nil
                        insertedWorkspaceImage = InsertedWorkspaceImage(revision: revision, leaf: reference.leaf,
                                                                        association: association, image: preview.image)
                    }
                } else if !exceededLimit, canContinue() {
                    noticeImageInsertionChanged(request.language)
                }
            } else {
                imagePreviewReport = ImagePreviewReport(id: id, language: request.language,
                                                        name: access.url.lastPathComponent, image: preview.image)
            }
        } catch is CancellationError {
            return
        } catch {
            guard canContinue() else { return }
            let language = request.language
            if standalone {
                imagePreviewNotice = Self.readFailure(error, language: language)
                return
            }
            let message: String
            switch error {
            case LocalMarkdownImageReference.ReferenceError.notSameDirectory:
                message = language.title("原稿と同じフォルダにある画像を選んでください。",
                                         "Choose an image in the same folder as the manuscript.",
                                         "げんこうとおなじふぉるだにあるがぞうをえらんでください。")
            case LocalMarkdownImageReference.ReferenceError.invalidSelection,
                 LocalMarkdownImageReference.ReferenceError.unsupportedManuscript:
                message = language.title("画像参照を作れませんでした。原稿と同じフォルダの画像を選び直してください。",
                                         "Could not create a reference. Choose an image in the manuscript’s folder.",
                                         "がぞうのさんしょうをつくれませんでした。げんこうとおなじふぉるだのがぞうをえらびなおしてください。")
            case LocalImagePreview.PreparationError.inputTooLarge, SelectedTextFile.ReadError.tooLarge:
                message = language.title("4 MiB以下の画像を選んでください。", "Choose an image up to 4 MiB.", "4 MiBいかのがぞうをえらんでください。")
            case LocalImagePreview.PreparationError.dimensionsTooLarge:
                message = language.title("各辺4,096ピクセル以下・合計1,200万画素以下の画像を選んでください。",
                                         "Choose an image of at most 4,096 pixels per side and 12 million pixels in total.",
                                         "かくへん4,096ぴくせるいか、ぜんぶで1,200まんがそいかのがぞうをえらんでください。")
            case LocalImagePreview.PreparationError.invalidImage, LocalImagePreview.PreparationError.unsupportedImage,
                 LocalMarkdownImageReference.ReferenceError.unsupportedImage:
                message = language.title("正常な静止PNGまたはJPEGを選んでください。", "Choose a valid still PNG or JPEG.",
                                         "せいじょうなPNGかJPEGのせいしがをえらんでください。")
            default:
                message = language.title("この画像を読み取れませんでした。Macに保存されたPNGまたはJPEGを選び直してください。",
                                         "This image could not be read. Choose a PNG or JPEG stored on this Mac.",
                                         "このがぞうをよみとれませんでした。MacにほぞんされたPNGかJPEGをえらびなおしてください。")
            }
            imagePreviewNotice = message
        }
    }

    private func noticeImageInsertionChanged(_ language: WorkspaceMenuLanguage) {
        imagePreviewNotice = language.title("原稿や選択範囲が変わったため、画像参照を挿入していません。",
                                            "The manuscript or selection changed. No image reference was inserted.",
                                            "げんこうやせんたくはんいがかわったため、がぞうのさんしょうをいれていません。")
    }

    var hasImagePreviewOperation: Bool {
        imagePreviewRequest != nil || activeImagePreviewID != nil || imagePreviewReport != nil
    }

    func invalidateWindowImages() {
        imagePreviewRequest = nil
        displayedWorkspaceImage = nil
        queuedImageReports.removeAll()
        imagePreviewReport = nil
        imagePreviewNotice = nil
    }
}
