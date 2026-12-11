import CoreGraphics
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI

struct MarkdownPreviewView: View {
    @Environment(\.hazakuraTheme) private var theme
    private let onClose: () -> Void
    @State private var phase = Phase.loading
    @State private var revealRejected = false
    @State private var isClosing = false

    private let title: String
    private let source: String
    private let readingResume: MarkdownReadingResume
    private let initialTextSize: MarkdownReaderTextSize
    private let preservesSoftBreaks: Bool
    private let language: WorkspaceMenuLanguage
    private let isCurrent: () -> Bool
    private let workspaceFigureIndex: (() -> Int?)?
    private let workspaceImage: ((Int, LocalMarkdownImageReference.Leaf) -> CGImage?)?
    private let onOpenLink: ((URL) -> Void)?
    private let rememberReadingBlock: (Int, MarkdownReadingAnchor?) -> Void
    private let reveal: (MarkdownPreview.HeadingLocation) -> Bool

    private enum Phase {
        case loading
        case rendered(blocks: [MarkdownPreview.Block], outline: MarkdownPreviewOutline,
                      resume: MarkdownReadingResume.Resolution)
        case plainSource
        case unavailable(MarkdownPreview.Limit)
        case cancelled
    }

    init(
        title: String, source: String, readingResume: MarkdownReadingResume, initialTextSize: MarkdownReaderTextSize,
        preservesSoftBreaks: Bool = true,
        language: WorkspaceMenuLanguage, isCurrent: @escaping () -> Bool, onClose: @escaping () -> Void,
        workspaceFigureIndex: (() -> Int?)? = nil,
        workspaceImage: ((Int, LocalMarkdownImageReference.Leaf) -> CGImage?)? = nil,
        onOpenLink: ((URL) -> Void)? = nil,
        rememberReadingBlock: @escaping (Int, MarkdownReadingAnchor?) -> Void,
        reveal: @escaping (MarkdownPreview.HeadingLocation) -> Bool
    ) {
        self.title = title
        self.source = source
        self.readingResume = readingResume
        self.initialTextSize = initialTextSize
        self.preservesSoftBreaks = preservesSoftBreaks
        self.language = language
        self.onClose = onClose
        self.isCurrent = isCurrent
        self.workspaceFigureIndex = workspaceFigureIndex
        self.workspaceImage = workspaceImage
        self.onOpenLink = onOpenLink
        self.rememberReadingBlock = rememberReadingBlock
        self.reveal = reveal
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if usesUnifiedReadingBar {
                // Rendered reading pane supplies its own unified slim top bar.
            } else {
                HStack {
                    header
                    Spacer()
                    closeButton
                }
                .padding(.horizontal, 20)
                .padding(.top, 26)
                .padding(.bottom, 12)
                Divider()
            }
            if revealRejected {
                revealWarning
                    .padding(.horizontal, 20)
                    .padding(.top, 8)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.windowBackground)
        .onExitCommand(perform: close)
        // Each reader presentation owns one immutable snapshot and its render task.
        .task(priority: .userInitiated) { await render() }
    }

    private var usesUnifiedReadingBar: Bool {
        guard case .rendered(let blocks, _, _) = phase else { return false }
        return Self.showsUnifiedReadingBar(forRenderedBlocks: blocks)
    }

    static func showsUnifiedReadingBar(forRenderedBlocks blocks: [MarkdownPreview.Block]) -> Bool {
        !blocks.isEmpty
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(language.title("読書モード", "Reader", "どくしょもーど"))
                .font(.caption)
            Text(verbatim: title)
                .font(.title2)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityAddTraits(.isHeader)
            if case .plainSource = phase {
                Text(language.title("長い原稿のため原文を表示しています。", "Showing plain text for this long manuscript.",
                                    "ながいげんこうのためげんぶんをひょうじしています。"))
                    .font(.callout)
            }
        }
    }

    private var closeButton: some View {
        Button(language.title("編集に戻る", "Return to Editor", "へんしゅうにもどる"), action: close)
            .keyboardShortcut(.cancelAction)
    }

    private var revealWarning: some View {
        let message = language.title(
            "原文の位置を確認できなかったため、移動していません。",
            "Could not verify the source location. No jump was made.",
            "げんぶんのばしょをかくにんできなかったため、いどうしていません。"
        )
        return Label(message, systemImage: "info.circle").font(.callout)
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            loadingNotice
        case .cancelled:
            notice(language.title("プレビューの作成を中止しました。", "Preview creation was canceled.", "ぷれびゅーをつくるのをちゅうししました。"))
        case .unavailable(let limit):
            notice(unavailableMessage(for: limit))
        case .plainSource:
            TextKitEditor(initialText: source, isReadOnly: true, canEdit: { false }, onChange: { _ in })
                .accessibilityLabel(language.title("原文（読み取り専用）", "Source (Read Only)", "げんぶん（よみとりせんよう）"))
        case .rendered(let blocks, let outline, let resume):
            renderedContent(blocks: blocks, outline: outline, resume: resume)
        }
    }

    private var loadingNotice: some View {
        let progress = language.title("プレビューを作成しています…", "Preparing preview…", "ぷれびゅーをつくっています…")
        let hint = language.title("「閉じる」または Esc キーで中止できます。", "Choose Close or press Esc to cancel.", "「とじる」または Esc きーでちゅうしできます。")
        return VStack(alignment: .leading, spacing: 6) {
            ProgressView(progress)
            Text(hint).foregroundStyle(.secondary)
        }
        .padding(12)
    }

    private func unavailableMessage(for limit: MarkdownPreview.Limit) -> String {
        switch limit {
        case .parseFailed:
            language.title(
                "Markdownを読み取れなかったため、プレビューを表示できません。原文は元の画面で確認できます。",
                "Could not parse the Markdown to display a preview. You can still read the source in the editor.",
                "Markdownをよみとれなかったため、ぷれびゅーをひょうじできません。げんぶんはもとのがめんでかくにんできます。"
            )
        case .inputTooLarge:
            language.title(
                "原稿の大きさが上限を超えたため、プレビューを表示できません。原文は元の画面で確認できます。",
                "The manuscript exceeds the preview size limit. You can still read the source in the editor.",
                "げんこうがおおきすぎるため、ぷれびゅーをひょうじできません。げんぶんはもとのがめんでかくにんできます。"
            )
        case .tooManyBlocks:
            language.title(
                "表示する項目数が上限を超えたため、プレビューを表示できません。原文は元の画面で確認できます。",
                "The manuscript has too many blocks to preview. You can still read the source in the editor.",
                "ひょうじするこうもくがおおすぎるため、ぷれびゅーをひょうじできません。げんぶんはもとのがめんでかくにんできます。"
            )
        case .tooComplex:
            language.title(
                "文書の構造が複雑すぎるため、プレビューを表示できません。原文は元の画面で確認できます。",
                "The manuscript structure is too complex to preview. You can still read the source in the editor.",
                "げんこうのつくりがふくざつすぎるため、ぷれびゅーをひょうじできません。げんぶんはもとのがめんでかくにんできます。"
            )
        }
    }

    @ViewBuilder
    private func renderedContent(blocks: [MarkdownPreview.Block], outline: MarkdownPreviewOutline,
                                 resume: MarkdownReadingResume.Resolution) -> some View {
        if resume == .unavailable {
            let message = language.title(
                "原稿が変わり、前の読書位置を特定できなかったため、先頭から表示します。",
                "The manuscript changed and your last reading position couldn’t be found. Showing it from the beginning.",
                "げんこうがかわり、まえによんでいたばしょがわからなかったため、はじめからひょうじします。"
            )
            Label(message, systemImage: "info.circle").font(.callout)
        }
        if blocks.isEmpty {
            notice(language.title("表示する本文がありません。", "There is no text to display.", "ひょうじするほんぶんがありません。"))
        } else {
            MarkdownPreviewReadingPane(
                title: title,
                blocks: blocks, outline: outline, readingBlockIndex: resume.blockIndex,
                initialTextSize: initialTextSize, language: language,
                workspaceFigureIndex: workspaceFigureIndex, workspaceImage: workspaceImage,
                onOpenLink: onOpenLink,
                onClose: close,
                rememberReadingBlock: { index in
                    rememberReadingBlock(index, MarkdownReadingAnchor.capture(blockIndex: index, in: blocks))
                },
                readerIsCurrent: { !isClosing && isCurrent() }
            ) { location in
                if reveal(location) { close() }
                else { revealRejected = true }
            }
        }
    }

    private func close() {
        isClosing = true
        if case .loading = phase { phase = .cancelled }
        onClose()
    }

    private func notice(_ message: String) -> some View {
        Text(message)
            .font(.callout)
            .padding(12)
    }

    private func render() async {
        guard !Task.isCancelled, !isClosing, isCurrent(), case .loading = phase else { return }
        let outcome: Phase
        do {
            let projection = try await MarkdownPreview.renderForReader(
                source, includesSiblingImages: workspaceImage != nil,
                preservesSoftBreaks: preservesSoftBreaks, includesLinkDestinations: onOpenLink != nil,
                includesSourceOffsets: readingResume.needsSourceOffsets
            )
            guard !Task.isCancelled, !isClosing, isCurrent() else { return }
            switch projection {
            case .rendered(let blocks):
                let outline = MarkdownPreviewOutline(blocks: blocks)
                outcome = .rendered(blocks: blocks, outline: outline,
                                    resume: readingResume.resolve(in: blocks))
            case .unavailable(let limit):
                switch limit {
                case .inputTooLarge, .tooManyBlocks, .tooComplex:
                    outcome = await Self.admitsPlainSource(source) ? .plainSource : .unavailable(limit)
                case .parseFailed:
                    outcome = .unavailable(limit)
                }
            }
        } catch is CancellationError {
            outcome = .cancelled
        } catch {
            outcome = .unavailable(.parseFailed)
        }
        // Dismissing the sheet cancels the task; also suppress publication during dismissal.
        guard !Task.isCancelled, !isClosing, isCurrent(), case .loading = phase else { return }
        phase = outcome
    }

    @concurrent
    private nonisolated static func admitsPlainSource(_ source: String) async -> Bool {
        let byteLimit = 16 * 1024 * 1024
        guard !Task.isCancelled, source.utf8.prefix(byteLimit + 1).count <= byteLimit else { return false }
        return EditorSourceAdmission.rejection(for: source) == nil
    }
}
