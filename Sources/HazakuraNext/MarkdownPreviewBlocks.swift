import CoreGraphics
import HazakuraNextCore
import HazakuraNextEditor
import SwiftUI

struct MarkdownReaderWorkspaceFigure: View {
    let image: CGImage
    let fallback: String
    var isSearchResult = false

    var body: some View {
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        let scale = min(1, 320 / height)
        return labelledImage
            .resizable()
            .scaledToFit()
            .frame(maxWidth: width * scale, maxHeight: height * scale, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(isSearchResult ? [.isSelected] : [])
            .modifier(MarkdownReaderSearchHighlight(isSearchResult: isSearchResult))
    }

    private var labelledImage: Image {
        if let altText {
            Image(image, scale: 1, label: Text(verbatim: altText))
        } else {
            Image(decorative: image, scale: 1)
        }
    }

    private var altText: String? {
        // The projection preserves its text fallback for search and revocation. Strip only its image annotation.
        let prefix = "［画像："
        let scalars = fallback.unicodeScalars
        guard scalars.starts(with: prefix.unicodeScalars), scalars.last == "］" else { return nil }
        let alt = scalars.dropFirst(prefix.unicodeScalars.count).dropLast().filter { scalar in
            scalar != "\u{FFFC}" && !scalar.properties.isBidiControl &&
                (scalar.properties.isWhitespace || scalar.properties.generalCategory != .control)
        }
        let label = String(String.UnicodeScalarView(alt)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return label.isEmpty ? nil : label
    }
}

/// The whole text row, including actions whose height contributes to pagination.
struct MarkdownReaderBlockRow: View {
    let block: MarkdownPreview.Block
    let isSearchResult: Bool
    let reveal: ((MarkdownPreview.HeadingLocation) -> Void)?
    var revealParagraph: (() -> Void)? = nil
    var match: MarkdownReaderSearch.Occurrence? = nil
    var textSize: MarkdownReaderTextSize = .standard
    var availableWidth: CGFloat? = nil
    var onOpenLink: ((URL) -> Void)? = nil
    var language: WorkspaceMenuLanguage = .japanese
    @Environment(\.hazakuraTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    var body: some View {
        let action: (title: String, perform: () -> Void)?
        if let location = block.headingLocation, let reveal {
            action = (language.title("原文の\(location.line)行目へ", "Go to Source Line \(location.line)", "げんぶんの\(location.line)ぎょうめへ"),
                      { reveal(location) })
        } else if block.kind == .paragraph, block.paneSourceOffset != nil, let revealParagraph {
            action = (language.title("この段落の原文へ", "Go to Source Paragraph", "このだんらくのげんぶんへ"), revealParagraph)
        } else {
            action = nil
        }
        return MarkdownPreviewBlockView(block: block, textSize: textSize, paneWidth: availableWidth,
                                 onOpenLink: onOpenLink, language: language, readerMatch: match)
            .accessibilityAddTraits(isSearchResult ? [.isSelected] : [])
            .overlay(alignment: .topTrailing) {
                if let action, isHovering {
                    Button {
                        action.perform()
                    } label: {
                        Image(systemName: "pencil.line")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.mutedText)
                            .padding(5)
                            .background(theme.surface.opacity(0.92), in: .capsule)
                            .overlay { Capsule().strokeBorder(theme.border, lineWidth: 1) }
                    }
                    .buttonStyle(.plain)
                    .help(action.title)
                    .accessibilityLabel(action.title)
                }
            }
            .onHover { isHovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovering)
            .contextMenu {
                if let action {
                    Button(action.title, systemImage: "pencil.line", action: action.perform)
                }
            }
            .accessibilityActions {
                if let action { Button(action.title, action: action.perform) }
            }
            .modifier(MarkdownReaderSearchHighlight(isSearchResult: isSearchResult))
    }
}

struct MarkdownReaderSearchHighlight: ViewModifier {
    @Environment(\.hazakuraTheme) private var theme
    let isSearchResult: Bool

    func body(content: Content) -> some View {
        content.overlay {
            if isSearchResult {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(theme.accent, lineWidth: 2)
                    .padding(-4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

struct MarkdownPreviewAnnotations {
    let language: WorkspaceMenuLanguage

    var quote: String { language.title("引用", "Quote", "いんよう") }
    var divider: String { language.title("区切り線", "Divider", "くぎりせん") }
    var table: String { language.title("表", "Table", "ひょう") }
    var emptyCell: String { language.title("空欄", "Empty cell", "くうらん") }
    var markerSeparator: String { language.title("、", ", ", "、") }

    func listItem(_ marker: String) -> String {
        if marker == "•" { return language.title("箇条書きの項目", "Bullet item", "かじょうがきのこうもく") }
        return language.title("リスト項目：", "List item: ", "りすとこうもく：") + marker
    }

    func codeBlock(_ text: String) -> String {
        language.title("コードブロック：", "Code block: ", "こーどぶろっく：") + text
    }

    func unsupported(_ kind: MarkdownPreview.Unsupported) -> String {
        switch kind {
        case .table:
            language.title("この表は表示できません。", "This table cannot be displayed.", "このひょうはひょうじできません。")
        case .html:
            language.title("HTMLの表示には対応していません。", "HTML is not displayed.", "HTMLはひょうじしません。")
        case .other:
            language.title("このMarkdown記法には対応していません。", "This Markdown syntax is not supported.", "このMarkdownのかきかたにはたいおうしていません。")
        }
    }
}

struct MarkdownPreviewBlockSpacing {
    static func topSpacing(before block: MarkdownPreview.Block, previous: MarkdownPreview.Block?) -> CGFloat {
        guard let previous else { return 0 }
        if isSameList(block, previous) { return 5 }
        switch block.kind {
        case .heading(let level):
            return level <= 2 ? 24 : 18
        case .codeBlock, .table, .thematicBreak:
            return 16
        case .paragraph, .unsupported:
            if case .heading = previous.kind { return 8 }
            if previous.kind == .codeBlock || previous.kind == .table || previous.kind == .thematicBreak { return 16 }
            return 14
        }
    }

    private static func isSameList(_ block: MarkdownPreview.Block, _ previous: MarkdownPreview.Block) -> Bool {
        guard let currentID = listID(for: block), let previousID = listID(for: previous) else { return false }
        return currentID == previousID
    }

    private static func listID(for block: MarkdownPreview.Block) -> Int? {
        for container in block.containers.reversed() {
            if case .listItem(let item) = container { return item.listID }
        }
        return nil
    }
}

struct MarkdownPreviewBlockView: View {
    let block: MarkdownPreview.Block
    var textSize: MarkdownReaderTextSize = .standard
    var panePoints: CGFloat?
    var paneWidth: CGFloat?
    var onOpenLink: ((URL) -> Void)? = nil
    private var fonts: MarkdownBlockTypography { .init(points: panePoints ?? (textSize == .large ? 20 : 15)) }
    let language: WorkspaceMenuLanguage
    @Environment(\.hazakuraTheme) private var theme

    var readerMatch: MarkdownReaderSearch.Occurrence? = nil
    var find = PreviewFind()
    var blockIndex = 0
    @Environment(\.previewTextSelection) private var selection

    private var annotations: MarkdownPreviewAnnotations { .init(language: language) }
    private var isQuote: Bool {
        block.containers.contains {
            if case .quote = $0 { return true }
            return false
        }
    }
    private var isHeading: Bool {
        if case .heading = block.kind { return true }
        return false
    }

    var body: some View {
        if case .heading(let level) = block.kind {
            row
                .accessibilityHeading(accessibilityLevel(for: level))
                .accessibilityAddTraits(.isHeader)
        } else {
            row
        }
    }

    private var row: some View {
        let markers = containerMarkers
        return VStack(alignment: .leading, spacing: 4) {
            // Keep room for the body even for heavily nested items.
            if markers.count > 3 { markerText(markers) }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if !markers.isEmpty && markers.count <= 3 { markerText(markers) }
                content
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.leading, CGFloat(min(block.containers.count, 4)) * 12 + (isQuote ? 10 : 0))
        .padding(.horizontal, isQuote ? 12 : 0)
        .padding(.vertical, isQuote ? 8 : 0)
        .background(isQuote ? theme.accentSoft.opacity(0.42) : .clear, in: .rect(cornerRadius: 8))
        .overlay(alignment: .leading) {
            if isQuote {
                Capsule()
                    .fill(theme.accent)
                    .frame(width: 3)
                    .padding(.vertical, 6)
                    .padding(.leading, 3)
                    .accessibilityLabel(Text(verbatim: annotations.quote))
            }
        }
        .accessibilityElement(children: block.kind == .table ? .contain : .combine)
        .environment(\.openURL, OpenURLAction { url in
            onOpenLink?(url)
            return .handled
        })
    }

    private typealias ContainerMarker = (symbol: String, label: String)

    private var containerMarkers: [ContainerMarker] {
        // Keep the model's outside-to-inside order and each newly opened list marker.
        // The outermost quote renders with the left accent capsule bar; keep `│` for nested quotes only.
        var quoteCount = 0
        return block.containers.compactMap { container in
            switch container {
            case .quote:
                quoteCount += 1
                return quoteCount > 1 ? ("│", annotations.quote) : nil
            case .listItem(let item):
                return item.marker.map { marker in (marker, annotations.listItem(marker)) }
            }
        }
    }

    private func markerText(_ markers: [ContainerMarker]) -> some View {
        let symbols = Text(verbatim: markers.map(\.symbol).joined(separator: " "))
        return Group {
            if panePoints != nil || textSize == .large { symbols.font(fonts.bodyFont) } else { symbols }
        }
        .monospacedDigit()
        .foregroundStyle(theme.accent.opacity(0.9))
        .accessibilityLabel(Text(verbatim: markers.map(\.label).joined(separator: annotations.markerSeparator)))
    }

    @ViewBuilder
    private var content: some View {
        switch block.kind {
        case .heading(let level):
            VStack(alignment: .leading, spacing: level <= 2 ? 6 : 0) {
                prose(spacing: max(2, fonts.points * 0.14))
                if level == 1 {
                    LinearGradient(
                        colors: [theme.accent.opacity(0.45), theme.accent.opacity(0.05)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(height: 1.5)
                    .accessibilityHidden(true)
                } else if level == 2 {
                    Rectangle()
                        .fill(theme.border)
                        .frame(height: 1)
                        .accessibilityHidden(true)
                }
            }
        case .paragraph:
            prose(spacing: max(6, fonts.points * 0.45))
        case .codeBlock:
            let text = plainText
            MarkdownCodeBlockCard(
                text: text,
                font: fonts.codeFont,
                accessibilityText: annotations.codeBlock(text),
                copyLabel: language.title("コードをコピー", "Copy Code", "こーどをこぴー"),
                copiedLabel: language.title("コピーしました", "Copied", "こぴーしました"),
                highlightedText: find.count == 0 && readerMatch == nil ? nil : highlighted(AttributedString(text))
            )
        case .thematicBreak:
            LinearGradient(
                colors: [.clear, theme.borderStrong.opacity(0.75), .clear],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(height: 1)
            .padding(.vertical, 12)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(annotations.divider)
        case .table:
            if let table = block.table {
                MarkdownPreviewTableView(
                    table: table, points: fonts.calloutPoints,
                    viewport: paneWidth.map { max(1, $0 - CGFloat(min(block.containers.count, 4)) * 12 - (isQuote ? 30 : 0)) },
                    language: language, label: annotations.table,
                    readerMatch: readerMatch ?? find.tableMatch(in: blockIndex),
                    findScrollID: find.active?.block == blockIndex ? find.scrollID : nil
                ) { runs, isHeader, alignment, cell in
                    tableCell(runs, isHeader: isHeader, textAlignment: alignment, cell: cell)
                }
            } else {
                unsupportedContent(.table)
            }
        case .unsupported(let kind):
            unsupportedContent(kind)
        }
    }

    @ViewBuilder
    private func prose(spacing: CGFloat) -> some View {
        let text = styledText(block.runs, baseFont: baseFont)
        if let selection, block.isSelectableProse {
            PreviewProse(text: text, ink: theme.text, spacing: spacing, selection: selection,
                         index: blockIndex, openLink: onOpenLink)
        } else {
            Text(text)
                .lineSpacing(spacing)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(theme.text)
        }
    }

    private func tableCell(_ runs: [MarkdownPreview.Run], isHeader: Bool, textAlignment: TextAlignment, cell: Int) -> some View {
        Text(styledText(runs, baseFont: isHeader ? fonts.calloutFont.weight(.semibold) : fonts.calloutFont, cell: cell))
            .multilineTextAlignment(textAlignment)
            .lineSpacing(max(3, fonts.calloutPoints * 0.24))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .accessibilityLabel(Text(verbatim: runs.isEmpty ? annotations.emptyCell : runs.map(\.text).joined()))
            .accessibilityAddTraits(isHeader ? .isHeader : [])
    }

    private func unsupportedContent(_ kind: MarkdownPreview.Unsupported) -> some View {
        let symbolName: String = switch kind {
        case .table: "tablecells.badge.ellipsis"
        case .html: "chevron.left.forwardslash.chevron.right"
        case .other: "info.circle"
        }
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: symbolName)
                    .font(.system(size: max(11, fonts.calloutPoints - 1)))
                    .foregroundStyle(theme.mutedText)
                    .accessibilityHidden(true)
                Text(annotations.unsupported(kind))
                    .font(fonts.calloutFont.weight(.medium))
                    .foregroundStyle(theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !block.runs.isEmpty {
                Text(verbatim: plainText)
                    .font(fonts.calloutFont.monospaced())
                    .foregroundStyle(theme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.navigation, in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(theme.border, lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private var plainText: String { block.runs.map(\.text).joined() }

    private func accessibilityLevel(for level: Int) -> AccessibilityHeadingLevel {
        switch level {
        case 1: .h1
        case 2: .h2
        case 3: .h3
        case 4: .h4
        case 5: .h5
        default: .h6
        }
    }

    private var baseFont: Font {
        if case .heading(let level) = block.kind { return fonts.headingFont(level: level) }
        return fonts.bodyFont
    }

    private func styledText(_ runs: [MarkdownPreview.Run], baseFont: Font, cell: Int? = nil) -> AttributedString {
        let styled = runs.reduce(into: AttributedString()) { text, run in
            // Build from plain strings and allowlisted styles only, never parser attributes.
            var fragment = AttributedString(run.text)
            var font = baseFont
            if run.code {
                font = font.monospaced()
                fragment.swiftUI.foregroundColor = theme.editorCodeInk
                fragment.swiftUI.backgroundColor = theme.accentSoft.opacity(0.5)
            }
            if run.strong { font = font.bold() }
            if run.emphasis { font = font.italic() }
            fragment.swiftUI.font = font
            if run.strikethrough { fragment.swiftUI.strikethroughStyle = .single }
            if onOpenLink != nil, let destination = run.linkDestination {
                fragment.link = destination
                fragment.swiftUI.foregroundColor = theme.accent
                fragment.swiftUI.underlineStyle = .single
            }
            text.append(fragment)
        }
        return highlighted(styled, cell: cell)
    }

    private func highlighted(_ text: AttributedString, cell: Int? = nil) -> AttributedString {
        guard let readerMatch, readerMatch.cell == cell, let span = Range(readerMatch.range, in: text) else {
            return find.highlighted(text, block: blockIndex, cell: cell)
        }
        var highlighted = text
        highlighted[span].swiftUI.backgroundColor = Color.orange.opacity(0.65)
        return highlighted
    }
}

/// Intrinsic widths depend on cell contents and font size, not the current viewport.
