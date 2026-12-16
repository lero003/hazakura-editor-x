import Foundation
import libxml2

/// A static reading copy of the pane's allowed body elements. Only text and
/// fixed presentation hints reach the Markdown serializers. There is no base
/// URL, link destination, executable markup, or implicit image request.
struct HTMLDocumentProjection {
    private struct Style {
        var emphasis = false
        var strong = false
        var code = false
        var preformatted = false
        var strike = false
    }
    private static let boundaries: Set<String> = [
        "address", "article", "aside", "blockquote", "caption", "center", "dd", "details", "div", "dl", "dt",
        "figcaption", "figure", "footer", "header", "li", "main", "ol", "p", "section", "summary", "table",
        "tbody", "tfoot", "thead", "tr", "ul"
    ]

    private let blockLimit: Int
    private var nodesLeft: Int
    private var blocks: [MarkdownPreview.Block] = []
    private var runs: [MarkdownPreview.Run] = []
    private var kind = MarkdownPreview.Block.Kind.paragraph
    private var pendingSpace = false
    private var pendingReadings: [Style] = []
    private var hasText = false
    private var failure: MarkdownPreview.Limit?

    init(blockLimit: Int, nodeLimit: Int) {
        self.blockLimit = blockLimit
        nodesLeft = nodeLimit
    }

    mutating func render(_ body: xmlNodePtr?) -> MarkdownPreview.Result {
        visit(body, style: Style(), depth: 0)
        flush()
        if let failure { return .unavailable(failure) }
        guard hasText else { return .unavailable(.parseFailed) }
        return .rendered(blocks)
    }

    private mutating func flush() {
        guard pendingReadings.isEmpty else { return }
        pendingSpace = false
        guard !runs.isEmpty || kind == .thematicBreak else { return }
        guard blocks.count < blockLimit else { failure = .tooManyBlocks; return }
        blocks.append(.staticText(kind, runs: runs))
        runs = []
    }

    private mutating func emit(_ text: String, _ style: Style) {
        guard !text.isEmpty, pendingReadings.isEmpty else { return }
        guard runs.count < MarkdownPreview.runsPerBlockLimit else { failure = .tooComplex; return }
        runs.append(.staticText(text, emphasis: style.emphasis, strong: style.strong,
                                code: style.code, strikethrough: style.strike))
    }

    private var followsText: Bool {
        !runs.isEmpty && runs.last?.text != "\t" && runs.last?.text != "\n"
    }

    // Each outer table row is one text block. Paragraphs or nested lists in
    // a cell can separate words, but only sibling cells may advance a column.
    private mutating func separateBlocks(inCell: Bool) {
        if inCell {
            pendingSpace = followsText
        } else {
            flush()
        }
    }

    private mutating func append(_ text: String, _ style: Style) {
        let visible = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let beginsReading = !pendingReadings.isEmpty
        if beginsReading {
            // Wait until an allowed descendant supplies text. Generated
            // punctuation must never turn an empty reading into a manuscript.
            guard visible else { return }
            let openings = pendingReadings
            pendingReadings.removeAll()
            for opening in openings {
                emit(pendingSpace ? " （" : "（", opening)
                pendingSpace = false
            }
        }
        if visible { hasText = true }
        if style.preformatted {
            emit(pendingSpace ? " " + text : text, style)
            pendingSpace = false
            return
        }
        // Collapse HTML whitespace across inline element boundaries. Keep
        // non-breaking and ideographic spaces as authored.
        let continuesText = !beginsReading && followsText
        var normalized = ""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 9, 10, 12, 13, 32:
                pendingSpace = !normalized.isEmpty || continuesText
            default:
                if pendingSpace { normalized += " "; pendingSpace = false }
                normalized.unicodeScalars.append(scalar)
            }
        }
        emit(normalized, style)
    }

    private mutating func visit(_ first: xmlNodePtr?, style: Style, depth: Int, inCell: Bool = false) {
        guard depth <= HTMLPreviewFragment.htmlDocumentMaxDepth else { failure = .tooComplex; return }
        var node = first
        var sawCell = false
        while let current = node, failure == nil {
            guard nodesLeft > 0, !Task.isCancelled else { failure = .tooComplex; return }
            nodesLeft -= 1
            node = current.pointee.next
            if current.pointee.type == XML_TEXT_NODE, let content = current.pointee.content {
                append(String(cString: content), style)
                continue
            }
            guard current.pointee.type == XML_ELEMENT_NODE else { continue }
            let tag = String(cString: current.pointee.name)
            guard HTMLPreviewFragment.elements.contains(tag) else { continue }
            var nested = style
            let prior = kind
            let heading = ["h1", "h2", "h3", "h4", "h5", "h6"].firstIndex(of: tag)
            let boundary = heading != nil || tag == "pre" || tag == "hr" || Self.boundaries.contains(tag)
            let cell = tag == "td" || tag == "th"
            if boundary { separateBlocks(inCell: inCell) }
            if let heading {
                if inCell { nested.strong = true } else { kind = .heading(level: heading + 1) }
            }
            switch tag {
            case "pre":
                nested.preformatted = true
                if inCell { nested.code = true } else { kind = .codeBlock }
            case "hr":
                if !inCell { kind = .thematicBreak }
            case "br":
                if pendingReadings.isEmpty { pendingSpace = false; emit("\n", style) }
            case "b", "strong": nested.strong = true
            case "i", "em": nested.emphasis = true
            case "code", "kbd", "samp": nested.code = true
            case "s", "del": nested.strike = true
            case "td", "th":
                pendingSpace = inCell && followsText
                if sawCell && !inCell { emit("\t", style) }
                sawCell = true
                if tag == "th" { nested.strong = true }
            case "img":
                if let alt = HTMLPreviewFragment.textAttribute("alt", on: current) { append(alt, style) }
            case "rt": pendingReadings.append(style)
            case "rp": continue
            default: break
            }
            if let child = current.pointee.children {
                visit(child, style: nested, depth: depth + 1, inCell: inCell || cell)
            }
            if tag == "rt", pendingReadings.popLast() == nil {
                pendingSpace = false
                emit("）", style)
            }
            if boundary { separateBlocks(inCell: inCell) }
            kind = prior
        }
    }
}
