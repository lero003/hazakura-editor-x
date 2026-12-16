import HazakuraNextCore
import SwiftUI

@MainActor
struct WorkspaceLiveMarkdownPreview {
    struct PresentationID: Hashable {
        let pane: UUID
        let document: UUID
    }

    let revision: WorkspaceSession.MarkdownPreviewRevision
    let preservesSoftBreaks: Bool
    let isHTMLDocument: Bool
    let result: MarkdownPreview.Result
    let selection: PreviewTextSelection

    init(revision: WorkspaceSession.MarkdownPreviewRevision, preservesSoftBreaks: Bool,
         isHTMLDocument: Bool, result: MarkdownPreview.Result) {
        self.revision = revision
        self.preservesSoftBreaks = preservesSoftBreaks
        self.isHTMLDocument = isHTMLDocument
        self.result = result
        selection = PreviewTextSelection(result)
    }

    static func presentationID(for revision: WorkspaceSession.MarkdownPreviewRevision) -> PresentationID {
        PresentationID(pane: revision.presentationID, document: revision.documentID)
    }

    static func load(for revision: WorkspaceSession.MarkdownPreviewRevision, in session: WorkspaceSession,
                     preservesSoftBreaks: Bool = false) async -> Self? {
        await load(for: revision, in: session, preservesSoftBreaks: preservesSoftBreaks,
                   wait: { try await Task.sleep(for: .milliseconds(300)) })
    }

    static func load(
        for revision: WorkspaceSession.MarkdownPreviewRevision, in session: WorkspaceSession,
        preservesSoftBreaks: Bool = false,
        wait: @MainActor () async throws -> Void,
        render: (@MainActor (String) async throws -> MarkdownPreview.Result)? = nil
    ) async -> Self? {
        guard !Task.isCancelled, session.canRenderLiveMarkdownPreview(for: revision) else { return nil }
        let snapshot: WorkspaceSession.MarkdownPreviewSnapshot
        do {
            try await wait()
            guard !Task.isCancelled, let captured = session.captureLiveMarkdownPreview(for: revision) else { return nil }
            snapshot = captured
        } catch {
            return nil
        }
        let result: MarkdownPreview.Result
        do {
            if let render { result = try await render(snapshot.source) }
            else {
                result = try await snapshot.renderForPane(preservesSoftBreaks: preservesSoftBreaks,
                                                          sharedParse: session.liveMarkdownParse)
            }
        } catch is CancellationError {
            return nil
        } catch {
            result = .unavailable(.parseFailed)
        }
        guard !Task.isCancelled, session.canRenderLiveMarkdownPreview(for: revision) else { return nil }
        return Self(revision: revision, preservesSoftBreaks: preservesSoftBreaks,
                    isHTMLDocument: snapshot.isHTMLDocument, result: result)
    }
}

struct WorkspaceLiveMarkdownPane: View {
    let revision: WorkspaceSession.MarkdownPreviewRevision
    let session: WorkspaceSession
    let language: WorkspaceMenuLanguage
    let textSize: CGFloat
    let preservesSoftBreaks: Bool
    @Environment(\.hazakuraTheme) private var theme
    @State private var output: WorkspaceLiveMarkdownPreview?

    private struct RenderKey: Equatable {
        let revision: WorkspaceSession.MarkdownPreviewRevision
        let mayRender: Bool
        let preservesSoftBreaks: Bool
    }

    var body: some View {
        let mayRender = session.canScheduleLiveMarkdownPreview(for: revision)
        let isCurrent = output?.revision == revision && session.markdownPreviewRevision == revision
        ZStack {
            if let output {
                // Keep the last typeset page visible while its replacement is prepared.
                WorkspaceMarkdownResultView(result: output.result, revision: output.revision, session: session,
                                            language: language, textSize: textSize, isHTMLDocument: output.isHTMLDocument)
                    .environment(\.previewTextSelection, output.selection)
                    .allowsHitTesting(isCurrent)
                    .accessibilityHidden(!isCurrent)
            }
            if output == nil {
                VStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(language.title("確定した原稿のプレビューを待っています…",
                                        "Waiting to preview the committed text…",
                                        "かくていしたげんこうのぷれびゅーをまっています…"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.faintText)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: RenderKey(revision: revision, mayRender: mayRender, preservesSoftBreaks: preservesSoftBreaks), priority: .userInitiated) {
            guard mayRender, output?.revision != revision || output?.preservesSoftBreaks != preservesSoftBreaks else { return }
            // A marked-text composition or a temporary AppKit lock can clear between the
            // view update and the load. Retry a few times instead of leaving the pane
            // waiting until some unrelated state changes.
            for attempt in 0..<3 {
                if attempt > 0 {
                    do { try await Task.sleep(for: .milliseconds(200 * attempt)) } catch { return }
                }
                guard !Task.isCancelled, output?.revision != revision || output?.preservesSoftBreaks != preservesSoftBreaks,
                      session.canRenderLiveMarkdownPreview(for: revision) else { continue }
                if let rendered = await WorkspaceLiveMarkdownPreview.load(for: revision, in: session, preservesSoftBreaks: preservesSoftBreaks) {
                    guard !Task.isCancelled, session.canRenderLiveMarkdownPreview(for: revision) else { return }
                    output = rendered
                    return
                }
            }
        }
    }
}

struct WorkspaceMarkdownPaneBody: View {
    let snapshot: WorkspaceSession.MarkdownPreviewSnapshot
    let revision: WorkspaceSession.MarkdownPreviewRevision
    let session: WorkspaceSession
    let language: WorkspaceMenuLanguage
    let textSize: CGFloat
    let preservesSoftBreaks: Bool
    @State private var output: WorkspaceLiveMarkdownPreview?

    var body: some View {
        Group {
            if let output {
                WorkspaceMarkdownResultView(result: output.result, revision: revision, session: session,
                                            language: language, textSize: textSize, isHTMLDocument: snapshot.isHTMLDocument)
                    .environment(\.previewTextSelection, output.selection)
            } else {
                ProgressView(language.title("プレビューを作成しています…", "Preparing preview…", "ぷれびゅーをつくっています…"))
            }
        }
        .task(id: preservesSoftBreaks, priority: .userInitiated) {
            let rendered: MarkdownPreview.Result
            do {
                guard !Task.isCancelled, session.markdownPreviewRevision == revision else { return }
                rendered = try await snapshot.renderForPane(preservesSoftBreaks: preservesSoftBreaks)
            } catch is CancellationError {
                return
            } catch {
                rendered = .unavailable(.parseFailed)
            }
            guard !Task.isCancelled, session.markdownPreviewRevision == revision else { return }
            output = WorkspaceLiveMarkdownPreview(revision: revision, preservesSoftBreaks: preservesSoftBreaks,
                                                  isHTMLDocument: snapshot.isHTMLDocument, result: rendered)
        }
    }
}

extension WorkspaceMenuLanguage {
    var openInReaderTitle: String {
        title("読書表示で開く", "Open in Reader", "どくしょひょうじでひらく")
    }
}

private extension MarkdownPreview.Block {
    var nativePaneTable: MarkdownPreview.Table? {
        isHiddenInWorkspacePane || paneHTML != nil ? nil : table
    }
}

private struct WorkspaceMarkdownResultView: View {
    let result: MarkdownPreview.Result
    let revision: WorkspaceSession.MarkdownPreviewRevision
    let session: WorkspaceSession
    let language: WorkspaceMenuLanguage
    let textSize: CGFloat
    var isHTMLDocument: Bool = false
    @Environment(\.hazakuraTheme) private var theme
    @Environment(\.previewTextSelection) private var selection
    @State private var visibleBlock: Int?
    @State private var find = PreviewFind()
    @State private var htmlFinder = HTMLPreviewFinder()
    private var visibleFind: PreviewFind {
        session.previewFindID == nil ? PreviewFind() : find
    }

    private var hasContent: Bool {
        guard case .rendered(let blocks) = result, !blocks.isEmpty else { return false }
        return !isHTMLDocument || (blocks.count == 1 && blocks[0].paneHTML != nil)
    }

    var body: some View {
        content
            .onChange(of: hasContent, initial: true) {
                session.recordPaneAvailability(hasContent, for: revision)
            }
            .onChange(of: revision) {
                session.recordPaneAvailability(hasContent, for: revision)
            }
            .onChange(of: selection.map(ObjectIdentifier.init)) {
                if session.previewSelectionCount?.revision == revision { session.previewSelectionCount = nil }
            }
            .onChange(of: session.previewFindID) { _, id in
                if id == nil { find = PreviewFind() }
            }
    }

    @ViewBuilder private var content: some View {
        switch result {
        case .rendered(let blocks) where blocks.isEmpty:
            previewMessage(language.title("表示する本文がありません。", "There is no text to display.",
                                          "ひょうじするほんぶんがありません。"),
                           symbol: "doc.text")
        case .rendered(let blocks) where isHTMLDocument && blocks.count == 1:
            if let html = blocks[0].paneHTML {
                VStack(spacing: 0) {
                    findBar(blocks, html: htmlFinder)
                    WorkspaceHTMLFragmentView(fragment: html, revision: revision, session: session,
                                              points: textSize, isFullDocument: true)
                        .environment(\.htmlPreviewFinder, htmlFinder)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                previewMessage(language.title("表示する本文がありません。", "There is no text to display.",
                                              "ひょうじするほんぶんがありません。"),
                               symbol: "doc.text")
            }
        case .rendered(let blocks):
            ScrollViewReader { proxy in
                renderedDocument(blocks)
                    .task(id: session.pendingPaneJump(for: revision)?.id) {
                        guard let jump = session.pendingPaneJump(for: revision) else { return }
                        // Wait for the new layout before scrolling. Consume once, never on user scroll.
                        await Task.yield()
                        guard !Task.isCancelled, session.pendingPaneJump(for: revision)?.id == jump.id else { return }
                        session.paneJump = nil
                        let index = MarkdownReadingResume.block(at: jump.offset, in: blocks)
                            ?? blocks.firstIndex { !$0.isHiddenInWorkspacePane }
                        if let index { proxy.scrollTo(index, anchor: .top) }
                    }
                    .onChange(of: visibleFind.scrollID) {
                        guard let target = visibleFind.active, blocks.indices.contains(target.block) else { return }
                        if let cell = target.cell, let table = blocks[target.block].table,
                           let columns = table.rows.first?.count, columns > 0 {
                            let row = cell / columns
                            let anchor = UnitPoint(x: 0.5, y: (CGFloat(row) + 0.5) / CGFloat(table.rows.count))
                            if table.usesPageScroll {
                                proxy.scrollTo(MarkdownTableColumnTarget(block: target.block, cell: cell), anchor: anchor)
                            } else {
                                proxy.scrollTo(target.block, anchor: anchor)
                            }
                        } else {
                            proxy.scrollTo(target.block, anchor: visibleFind.scrollAnchor)
                        }
                    }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                findBar(blocks)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if session.hasWorkspaceFigureForExport(for: revision) {
                    VStack(alignment: .leading, spacing: 5) {
                        figureExportButton(.html)
                        figureExportButton(.pdf)
                        figureExportButton(.epub)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.paper)
                    .overlay(alignment: .top) { Rectangle().fill(theme.border).frame(height: 1) }
                }
            }
        case .unavailable(.inputTooLarge), .unavailable(.tooManyBlocks), .unavailable(.tooComplex):
            previewMessage(language.title(
                "このペインのプレビュー上限を超えています。原文は編集ペインでも確認できます。",
                "This manuscript exceeds the side preview limit. You can still read the source in the editor.",
                "このぺいんのぷれびゅーのじょうげんをこえています。げんぶんはへんしゅうぺいんでもかくにんできます。"
            ), symbol: "exclamationmark.triangle", offersReader: true)
        case .unavailable(.parseFailed):
            previewMessage(language.title(
                "Markdownを読み取れませんでした。原文は編集ペインで確認できます。",
                "Could not parse the Markdown. You can still read the source in the editor.",
                "Markdownをよみとれませんでした。げんぶんはへんしゅうぺいんでかくにんできます。"
            ), symbol: "exclamationmark.triangle")
        }
    }

    @ViewBuilder
    private func findBar(_ blocks: [MarkdownPreview.Block], html: HTMLPreviewFinder? = nil) -> some View {
        if let id = session.previewFindID, revision == session.markdownPreviewRevision {
            PreviewFindBar(session: session, blocks: blocks, language: language, result: $find, html: html)
                .id(id)
        }
    }

    private func renderedDocument(_ blocks: [MarkdownPreview.Block]) -> some View {
        GeometryReader { geometry in
            let largestTable = blocks.lazy.compactMap(\.nativePaneTable).map(\.rows.count).max() ?? 0
            let hasTallTable = largestTable > 64
            let columnWidth = min(740, max(1, geometry.size.width - 52))
            let horizontalInset = max(26, (geometry.size.width - columnWidth) / 2)
            let tableViewport = max(1, geometry.size.width - 2 * horizontalInset)
            // Only very tall tables rely on the outer scroll view for horizontal scrolling
            // so normal tables stay self-contained without shifting surrounding prose.
            ScrollView(hasTallTable ? [.horizontal, .vertical] : .vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    blockRows(blocks, columnWidth: columnWidth, tableViewport: tableViewport)
                }
                .scrollTargetLayout()
                .padding(.horizontal, horizontalInset)
                .padding(.top, 26)
                .padding(.bottom, 48)
                .textSelection(.enabled)
                .overlay {
                    if let selection {
                        PreviewSelectionSurface(selection: selection, session: session, revision: revision, language: language) { index in
                            guard blocks.indices.contains(index) else { return }
                            session.editPreviewBlock(blocks[index], revision: revision)
                        }
                    }
                }
            }
            .overlay(alignment: .trailing) {
                if visibleFind.count > 0 { SearchMarkerStrip(markers: visibleFind.markers) }
            }
            .onScrollPhaseChange { _, phase in
                if phase == .interacting { session.previewWasLastActive = true }
            }
            // Reader only needs to know what is visible. A two-way scroll position
            // can keep requesting layout when an edit moves the tracked block.
            // Even a small visible slice counts for a table taller than the viewport.
            .onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.001) { visible in
                visibleBlock = visible.min()
            }
            .onChange(of: readingPosition(in: blocks.indices), initial: true) { _, position in
                guard session.markdownPreviewRevision == revision, session.paneComparisonReport == nil else { return }
                session.paneReadingPosition = position
            }
        }
    }

    private func blockRows(_ blocks: [MarkdownPreview.Block], columnWidth: CGFloat, tableViewport: CGFloat) -> some View {
        let visibleIndices = blocks.indices.filter { !blocks[$0].isHiddenInWorkspacePane }
        return ForEach(Array(visibleIndices.enumerated()), id: \.element) { offset, index in
            let previous = offset > 0 ? blocks[visibleIndices[offset - 1]] : nil
            let block = blocks[index]
            let isTable = block.nativePaneTable != nil
            let isTallTable = (block.nativePaneTable?.rows.count ?? 0) > 64
            WorkspaceMarkdownBlockRow(block: block, blockIndex: index, revision: revision,
                                      session: session, language: language, textSize: textSize,
                                      width: isTable ? tableViewport : columnWidth, find: visibleFind)
                .simultaneousGesture(TapGesture(count: 2).onEnded {
                    session.editPreviewBlock(block, revision: revision)
                })
                .id(index)
                .frame(width: isTallTable ? nil : columnWidth, alignment: .leading)
                .padding(.top, MarkdownPreviewBlockSpacing.topSpacing(before: block, previous: previous))
        }
    }

    private func readingPosition(in indices: Range<Int>) -> WorkspaceSession.MarkdownPaneReadingPosition? {
        guard let visibleBlock, indices.contains(visibleBlock) else { return nil }
        return .init(revision: revision, blockIndex: visibleBlock)
    }

    private func figureExportButton(_ format: WorkspaceSession.ExportFormat) -> some View {
        Button {
            session.requestWorkspaceFigureExport(format, for: revision)
        } label: {
            Text(language.title("図版を含めて\(format.name)を書き出す…", "Export \(format.name) with Figure…",
                                "ずはんをふくめて\(format.name)をかきだす…"))
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(!session.canExportWorkspaceFigure(for: revision))
    }

    private func previewMessage(_ text: String, symbol: String, offersReader: Bool = false) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(theme.faintText)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(theme.mutedText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 280)
                .fixedSize(horizontal: false, vertical: true)
            if offersReader {
                Button(language.openInReaderTitle) {
                    session.requestMarkdownPreview(fromPane: revision)
                }
                .buttonStyle(.bordered)
                .workspaceControlDisabled(!session.canOfferMarkdownPaneAction(for: revision))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }
}

private struct WorkspaceMarkdownBlockRow: View {
    let block: MarkdownPreview.Block
    let blockIndex: Int
    let revision: WorkspaceSession.MarkdownPreviewRevision
    let session: WorkspaceSession
    let language: WorkspaceMenuLanguage
    let textSize: CGFloat
    let width: CGFloat
    let find: PreviewFind

    var body: some View {
        let fallback = MarkdownPreviewBlockView(block: block, panePoints: textSize, paneWidth: width,
                                              onOpenLink: { url in session.openPreviewLink(url, from: revision.documentID) },
                                              language: language, find: find, blockIndex: blockIndex)
        if let html = block.paneHTML {
            WorkspaceHTMLFragmentView(fragment: html, revision: revision, session: session, points: textSize)
        } else if let run = block.runs.first, let destination = run.imageDestination,
           let reference = ManuscriptImages.Reference(destination, manuscript: session.mediaBase(for: revision.documentID)),
           run.siblingImage == nil || reference.permits(session.imageOptions(for: reference, document: revision.documentID)) {
            ManuscriptImageRow(session: session, revision: revision, reference: reference, alt: run.imageAlt ?? "")
                .id(reference)
                .id(revision.documentID)
                .id(session.manuscriptImages.previewGeneration)
        } else if block.runs.count == 1, let run = block.runs.first, let leaf = run.siblingImage {
            let image = session.workspaceImage(for: revision, blockIndex: blockIndex, leaf: leaf)
            let caption = Text(verbatim: run.text)
            let canReuseImage = session.canReuseInsertedWorkspaceImage(leaf, for: revision)
            let buttonTitle = canReuseImage
                ? language.title("確認済みの画像を表示", "Show Confirmed Image", "たしかめた がぞうを ひょうじ")
                : language.title(session.savedMenuLanguage.interfaceText("画像を選んで表示…"), "Choose Image to Show…", "がぞうをえらんでひょうじ…")
            let buttonHint = canReuseImage
                ? language.title(
                    "画像を選び直さずに表示します。",
                    "Show the image without choosing it again.",
                    "がぞうを えらびなおさずに ひょうじします。"
                )
                : language.title(
                    "原稿と同じフォルダにある参照先の画像を選びます。",
                    "Choose the referenced image in the same folder as the manuscript.",
                    "げんこうとおなじふぉるだにある、さんしょうさきのがぞうをえらびます。"
                )
            VStack(alignment: .leading, spacing: 6) {
                if let image {
                    Image(image, scale: 1, label: caption)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 320)
                }
                fallback.accessibilityHidden(image != nil)
                Button(buttonTitle) {
                    session.requestWorkspaceImage(leaf, blockIndex: blockIndex, for: revision)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!session.canOfferWorkspaceImage(for: revision))
                .accessibilityValue(caption)
                .accessibilityHint(Text(buttonHint))
            }
            .accessibilityElement(children: .contain)
        } else {
            fallback
        }
    }
}

private struct ManuscriptImageRow: View {
    let session: WorkspaceSession
    let revision: WorkspaceSession.MarkdownPreviewRevision
    let reference: ManuscriptImages.Reference
    let alt: String
    @State private var image: CGImage?
    @State private var failed = false
    @State private var selection = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let image {
                Image(image, scale: 1, label: Text(verbatim: alt)).resizable().scaledToFit().frame(maxHeight: 320)
            } else {
                Label(alt.isEmpty ? session.savedMenuLanguage.interfaceText("画像") : alt, systemImage: "photo").foregroundStyle(.secondary)
                if case .local = reference {
                    Button(session.savedMenuLanguage.interfaceText("画像を選んで表示…")) { selection = true }
                        .disabled(selection || !session.canOfferMarkdownPaneAction(for: revision))
                }
                if failed { Text(session.savedMenuLanguage.interfaceText("画像を読み込めませんでした。")).font(.caption) }
            }
        }
        .task(id: reference.permits(session.imageOptions(for: reference, document: revision.documentID))) {
            image = nil
            failed = false
            do {
                let result = try await session.manuscriptImages.read(reference, for: revision.documentID, options: session.imageOptions(for: reference, document: revision.documentID))
                if !Task.isCancelled { image = result }
            } catch { if !Task.isCancelled { failed = true } }
        }
        .task(id: selection) {
            guard selection, let window = session.window else { return }
            defer { selection = false }
            do {
                let result = try await session.manuscriptImages.choose(reference, for: revision.documentID, in: window)
                if !Task.isCancelled, let result { image = result; failed = false }
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

private extension WorkspaceSession.MarkdownPreviewSnapshot {
    func renderForPane(preservesSoftBreaks: Bool, sharedParse: MarkdownPreview.SharedParse? = nil) async throws -> MarkdownPreview.Result {
        try await MarkdownPreview.renderForWorkspacePreview(
            source, isHTMLDocument: isHTMLDocument,
            preservesSoftBreaks: preservesSoftBreaks, includesLinkDestinations: true, includesSourceOffsets: true,
            sharedParse: sharedParse
        )
    }
}
