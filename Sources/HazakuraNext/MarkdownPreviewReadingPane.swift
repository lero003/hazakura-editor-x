import CoreGraphics
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI

struct MarkdownPreviewReadingPane: View {
    @Environment(\.hazakuraTheme) private var theme
    let title: String
    let blocks: [MarkdownPreview.Block]
    let outline: MarkdownPreviewOutline
    let language: WorkspaceMenuLanguage
    let workspaceFigureIndex: (() -> Int?)?
    let workspaceImage: ((Int, LocalMarkdownImageReference.Leaf) -> CGImage?)?
    let onOpenLink: ((URL) -> Void)?
    let onClose: () -> Void
    let rememberReadingBlock: (Int) -> Void
    let readerIsCurrent: () -> Bool
    let reveal: (Int) -> Void
    @State private var showsOutline = false
    @State private var readingBlock: Int
    @State private var pageJumpID = UUID()
    @State private var prefersSpread = false
    @State private var textSize: MarkdownReaderTextSize
    @State private var showsTypographyPopover = false
    @State private var showsSearch = false
    @State private var searchQuery = ""
    @State private var searchRequest: MarkdownReaderSearch.Request?
    @State private var searchResult: MarkdownReaderSearch.OccurrenceResult?
    @State private var searchSelection = 0
    @FocusState private var searchFieldFocused: Bool
    @State private var isReturningHover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        title: String,
        blocks: [MarkdownPreview.Block], outline: MarkdownPreviewOutline,
        readingBlockIndex: Int?, initialTextSize: MarkdownReaderTextSize, language: WorkspaceMenuLanguage,
        workspaceFigureIndex: (() -> Int?)?,
        workspaceImage: ((Int, LocalMarkdownImageReference.Leaf) -> CGImage?)?,
        onOpenLink: ((URL) -> Void)?,
        onClose: @escaping () -> Void,
        rememberReadingBlock: @escaping (Int) -> Void,
        readerIsCurrent: @escaping () -> Bool, reveal: @escaping (Int) -> Void
    ) {
        self.title = title
        self.blocks = blocks
        self.outline = outline
        self.language = language
        self.workspaceFigureIndex = workspaceFigureIndex
        self.workspaceImage = workspaceImage
        self.onOpenLink = onOpenLink
        self.onClose = onClose
        self.rememberReadingBlock = rememberReadingBlock
        self.readerIsCurrent = readerIsCurrent
        self.reveal = reveal
        _textSize = State(initialValue: initialTextSize)
        if let readingBlockIndex, blocks.indices.contains(readingBlockIndex) {
            _readingBlock = State(initialValue: readingBlockIndex)
        } else {
            _readingBlock = State(initialValue: blocks.startIndex)
        }
    }

    private func toggleSearch() {
        showsSearch.toggle()
        if !showsSearch {
            searchFieldFocused = false
            searchQuery = ""
            clearSearchResult()
        }
    }

    private func closeSearch() {
        guard showsSearch else { return }
        showsSearch = false
        searchFieldFocused = false
        searchQuery = ""
        clearSearchResult()
    }

    private func jump(to blockIndex: Int) {
        guard readerIsCurrent(), blocks.indices.contains(blockIndex) else { return }
        pageJumpID = UUID()
        recordReadingBlock(blockIndex)
    }

    private func recordReadingBlock(_ blockIndex: Int) {
        guard readerIsCurrent() else { return }
        readingBlock = blockIndex
        rememberReadingBlock(blockIndex)
    }

    private var activeMatch: MarkdownReaderSearch.Occurrence? {
        guard case .matches(let matches) = searchResult, matches.indices.contains(searchSelection) else { return nil }
        return matches[searchSelection]
    }

    private func submitSearch() {
        clearSearchResult()
        searchRequest = MarkdownReaderSearch.Request(query: searchQuery)
    }

    private func clearSearchResult() {
        searchRequest = nil
        searchResult = nil
        searchSelection = 0
    }

    private func moveSearchSelection(by step: Int) {
        guard case .matches(let matches) = searchResult else { return }
        let next = searchSelection + step
        guard matches.indices.contains(next) else { return }
        searchSelection = next
        jump(to: matches[next].block)
    }

    var body: some View {
        let submitted = searchRequest
        let displayedSize = textSize
        VStack(alignment: .leading, spacing: 10) {
            readingTopBar
            if showsSearch {
                searchControls
                    .padding(.horizontal, 16)
            }
            HStack(alignment: .top, spacing: 14) {
                if showsOutline {
                    outlineList { entry in jump(to: entry.id) }
                        .frame(width: 240)
                        .background(theme.paper, in: .rect(cornerRadius: 11))
                        .overlay {
                            RoundedRectangle(cornerRadius: 11)
                                .strokeBorder(theme.borderStrong.opacity(0.6), lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                        .shadow(color: .black.opacity(0.06), radius: 8, y: 3)
                }
                MarkdownReaderPagePane(
                    blocks: blocks, readingBlock: readingBlock, jumpID: pageJumpID, activeSearchBlock: activeMatch?.block,
                    activeMatch: activeMatch,
                    isCurrent: { textSize == displayedSize && readerIsCurrent() },
                    jump: jump(to:), reveal: { reveal($0.utf16Offset) },
                    revealParagraph: { index in
                        guard readerIsCurrent(), blocks.indices.contains(index),
                              let offset = blocks[index].paneSourceOffset else { return }
                        recordReadingBlock(index)
                        reveal(offset)
                    },
                    textSize: displayedSize, language: language,
                    workspaceFigureIndex: workspaceFigureIndex, workspaceImage: workspaceImage,
                    prefersSpread: $prefersSpread,
                    showsFooterSpreadToggle: false,
                    onOpenLink: onOpenLink,
                    onToggleSearch: {
                        if !showsSearch { showsSearch = true }
                        searchFieldFocused = true
                    },
                    onClose: {
                        if showsSearch { closeSearch() } else { onClose() }
                    },
                    onEscapeInTextField: closeSearch
                )
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
        }
        .task(id: submitted?.id) {
            guard let submitted, submitted.isActive(searchRequest, readerIsCurrent: readerIsCurrent) else { return }
            guard let result = try? await MarkdownReaderSearch.occurrences(submitted.query, in: blocks),
                  submitted.isActive(searchRequest, readerIsCurrent: readerIsCurrent) else { return }
            searchResult = result
            if case .matches(let matches) = result, let first = matches.first { jump(to: first.block) }
        }
    }

    private var searchText: String { language.title("本文を検索", "Search Text", "ほんぶんをけんさく") }

    private var readingTopBar: some View {
        let outlineLabel = showsOutline ? language.title("目次を隠す", "Hide Contents", "もくじをかくす")
                                        : language.title("目次を表示", "Show Contents", "もくじをひょうじ")
        let searchLabel = showsSearch ? language.title("検索を閉じる", "Close Search", "けんさくをとじる") : searchText
        return HStack(spacing: 12) {
            Button(action: onClose) {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.backward")
                        .font(.system(size: 11, weight: .semibold))
                    Text(language.title("編集に戻る", "Return to Editor", "へんしゅうにもどる"))
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(isReturningHover ? theme.accentStrong : theme.text)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(isReturningHover ? theme.accentSoft.opacity(0.7) : theme.surface, in: .capsule)
                .overlay {
                    Capsule()
                        .strokeBorder(isReturningHover ? theme.accent.opacity(0.35) : theme.border, lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .onHover { isReturningHover = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isReturningHover)
            .keyboardShortcut(.cancelAction)

            HStack(spacing: 7) {
                Image(systemName: "book.pages")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.accent)
                    .accessibilityHidden(true)
                Text(verbatim: title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
            }

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                if !outline.entries.isEmpty {
                    HazakuraIconButton(systemImage: "list.bullet.indent", label: outlineLabel, isOn: showsOutline) {
                        showsOutline.toggle()
                    }
                }
                HazakuraIconButton(systemImage: "magnifyingglass", label: searchLabel,
                                   help: searchLabel + " (⌘F)", isOn: showsSearch) {
                    toggleSearch()
                }
                HazakuraIconButton(systemImage: "textformat.size",
                                   label: language.title("表示設定", "Display Settings", "ひょうじせってい"),
                                   isOn: showsTypographyPopover) {
                    showsTypographyPopover.toggle()
                }
                .popover(isPresented: $showsTypographyPopover, arrowEdge: .bottom) {
                    VStack(alignment: .leading, spacing: 12) {
                        HazakuraSectionLabel(title: language.title("表示設定", "Display Settings", "ひょうじせってい"))
                        MarkdownReaderTextSizePicker(language: language, selection: Binding(
                            get: { textSize }, set: { if readerIsCurrent() { textSize = $0 } }
                        ))
                        Rectangle().fill(theme.border).frame(height: 1)
                        Toggle(language.title("見開き表示", "Two-Page Spread", "みひらきひょうじ"),
                               isOn: Binding(get: { prefersSpread }, set: { enabled in
                                   guard readerIsCurrent() else { return }
                                   prefersSpread = enabled
                               }))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    .padding(14)
                    .frame(minWidth: 230)
                    .background(theme.paper)
                    .foregroundStyle(theme.text)
                    .environment(\.hazakuraTheme, theme)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .workspaceToolSurface()
        }
        .padding(.leading, 82)
        .padding(.trailing, 16)
        .padding(.top, 10)
        .padding(.bottom, 9)
        .background(.thinMaterial)
        .background(theme.chrome.opacity(0.62))
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme.border).frame(height: 1)
                .allowsHitTesting(false)
        }
    }

    private var searchControls: some View {
        let label = language.title("プレビュー本文の検索", "Search Preview Text", "ぷれびゅーほんぶんのけんさく")
        return VStack(alignment: .leading, spacing: 6) {
            searchInput
            searchStatus
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(theme.chrome.opacity(0.82), in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(theme.borderStrong.opacity(0.65), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .font(.callout)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    private var searchInput: some View {
        let label = language.title("検索", "Search", "けんさく")
        let hint = language.title(
            "開いた原稿の表示テキストを、章をまたいで検索します。",
            "Searches the displayed text of the open manuscript across chapters.",
            "ひらいたげんこうのひょうじされたもじを、しょうをまたいでけんさくします。"
        )
        return HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(searchFieldFocused ? theme.accent : theme.mutedText)
                    .accessibilityHidden(true)
                TextField(searchText, text: Binding(get: { searchQuery }, set: { query in
                    guard !searchQuery.utf8.elementsEqual(query.utf8) else { return }
                    searchQuery = query
                    clearSearchResult()
                }))
                .textFieldStyle(.plain)
                .font(.system(size: 12.5))
                .foregroundStyle(theme.text)
                .focused($searchFieldFocused)
                .onAppear { searchFieldFocused = true }
                .onSubmit {
                    if searchResult != nil { moveSearchSelection(by: 1) }
                    else { submitSearch() }
                }
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                        clearSearchResult()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.mutedText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(language.title("検索語を消す", "Clear Search", "けんさくごをけす"))
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(theme.paper, in: .rect(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(searchFieldFocused ? theme.borderStrong : theme.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            Button(label, action: submitSearch)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(searchRequest != nil && searchResult == nil)
                .accessibilityHint(hint)
            HazakuraIconButton(
                systemImage: "xmark",
                label: language.title("検索を閉じる", "Close Search", "けんさくをとじる"),
                action: closeSearch
            )
        }
    }

    @ViewBuilder
    private var searchStatus: some View {
        switch searchResult {
        case .emptyQuery:
            Text(language.title("検索する語句を入力してください。", "Enter a search term.", "けんさくすることばをいれてください。"))
                .font(.system(size: 11.5))
                .foregroundStyle(theme.mutedText)
        case .queryTooLong:
            let limit = MarkdownReaderSearch.queryByteLimit
            Text(language.title(
                "検索語句が長すぎます（UTF-8で\(limit)バイトまで）。",
                "The search term is too long (limit: \(limit) UTF-8 bytes).",
                "けんさくすることばがながすぎます（UTF-8で\(limit)ばいとまで）。"
            ))
            .font(.system(size: 11.5))
            .foregroundStyle(theme.warning)
        case .matches(let matches) where matches.isEmpty:
            Text(language.title("一致する箇所はありません。", "No matches.", "いっちするところはありません。"))
                .font(.system(size: 11.5))
                .foregroundStyle(theme.mutedText)
        case .matches(let matches):
            matchNavigation(total: matches.count)
        case nil:
            if searchRequest != nil {
                ProgressView(language.title("検索中…", "Searching…", "けんさくちゅう…"))
                    .controlSize(.small)
            }
        }
    }

    private func matchNavigation(total: Int) -> some View {
        let number = searchSelection + 1
        let previous = language.title("前の一致へ", "Previous Match", "まえのいっちへ")
        let next = language.title("次の一致へ", "Next Match", "つぎのいっちへ")
        let count = language.title("一致した箇所：\(number) / \(total)", "Match \(number) of \(total)", "いっちしたところ：\(number) / \(total)")
        return HStack(spacing: 6) {
            Text(count)
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(theme.text)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(theme.accentSoft.opacity(0.6), in: .capsule)
            HazakuraIconButton(systemImage: "chevron.up", label: previous, isDisabled: searchSelection == 0) {
                moveSearchSelection(by: -1)
            }
            HazakuraIconButton(systemImage: "chevron.down", label: next, isDisabled: number >= total) {
                moveSearchSelection(by: 1)
            }
        }
    }

    private var emptyHeading: String {
        language.title("（見出しの本文なし）", "(No heading text)", "（みだしのほんぶんなし）")
    }

    private var activeOutlineID: Int? {
        outline.entries.last(where: { $0.id <= readingBlock })?.id
    }

    private func outlineList(_ jump: @escaping (MarkdownPreviewOutline.Entry) -> Void) -> some View {
        let label = language.title("目次", "Table of Contents", "もくじ")
        let activeID = activeOutlineID
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                HazakuraSectionLabel(title: label)
                Text(verbatim: "\(outline.entries.count)")
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(theme.mutedText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(theme.navigation, in: .capsule)
                Spacer(minLength: 4)
                HazakuraIconButton(
                    systemImage: "xmark",
                    label: language.title("目次を隠す", "Hide Contents", "もくじをかくす")
                ) {
                    showsOutline = false
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            Rectangle().fill(theme.border).frame(height: 1)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(outline.entries.enumerated(), id: \.element.id) { item in
                        outlineButton(item.element, number: item.offset + 1,
                                      isCurrentSection: item.element.id == activeID, jump: jump)
                    }
                }
                .padding(8)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    private func outlineButton(_ entry: MarkdownPreviewOutline.Entry, number: Int,
                               isCurrentSection: Bool,
                               jump: @escaping (MarkdownPreviewOutline.Entry) -> Void) -> some View {
        let hint = language.title(
            "プレビュー本文の見出しに移動します。", "Jumps to this heading in the preview.", "ぷれびゅーほんぶんのみだしにいどうします。"
        )
        return Button {
            jump(entry)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: entry.title.isEmpty ? emptyHeading : entry.title)
                    .font(.system(size: entry.level == 1 ? 12.5 : 12,
                                  weight: isCurrentSection || entry.level == 1 ? .semibold : .regular))
                    .foregroundStyle(isCurrentSection ? theme.accentStrong : (entry.level <= 2 ? theme.text : theme.mutedText))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                if let line = entry.sourceLine {
                    Text(verbatim: "L\(line)")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(theme.faintText)
                }
            }
            .padding(.leading, CGFloat(max(0, entry.level - 1)) * 10 + 8)
            .padding(.trailing, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isCurrentSection ? theme.accentSoft : .clear, in: .rect(cornerRadius: 6))
            .overlay(alignment: .leading) {
                if isCurrentSection {
                    Capsule()
                        .fill(theme.accent)
                        .frame(width: 2.5)
                        .padding(.vertical, 4)
                        .padding(.leading, 2)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(outlineLabel(entry, number: number))
        .accessibilityHint(hint)
    }

    private func outlineLabel(_ entry: MarkdownPreviewOutline.Entry, number: Int) -> Text {
        let title = entry.title.isEmpty ? language.title("見出しの本文なし", "No heading text", "みだしのほんぶんなし") : entry.title
        let level = entry.level
        let description = if let line = entry.sourceLine {
            language.title(
                "見出し \(number)、レベル \(level)、\(title)、原文 \(line) 行目",
                "Heading \(number), level \(level), \(title), source line \(line)",
                "みだし \(number)、れべる \(level)、\(title)、げんぶん \(line) ぎょうめ"
            )
        } else {
            language.title("見出し \(number)、レベル \(level)、\(title)", "Heading \(number), level \(level), \(title)",
                           "みだし \(number)、れべる \(level)、\(title)")
        }
        return Text(verbatim: description)
    }

}
