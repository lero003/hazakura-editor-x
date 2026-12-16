import Foundation
import libxml2

/// Parses manuscript markup without a base URL. Only text and presentation elements
/// are serialized. Image destinations are returned separately for the host's access checks.
package struct HTMLPreviewFragment: Sendable, Equatable {
    package static let defaultByteLimit = 512 * 1024
    package static let htmlDocumentByteLimit = 2 * 1_024 * 1_024
    package static let defaultNodeLimit = 4_096
    package static let htmlDocumentNodeLimit = 32_768
    package static let defaultMaxDepth = 48
    package static let htmlDocumentMaxDepth = 64
    package static let defaultImageLimit = 16
    package static let htmlDocumentImageLimit = 64

    package enum Part: Sendable, Equatable {
        case markup(String)
        case imageSource(URL)
    }
    package private(set) var parts: [Part] = []
    private var markup = ""
    private var remainingNodes: Int
    private let maxDepth: Int
    private let imageLimit: Int
    private var imageCount = 0

    static let elements: Set<String> = [
        "a", "abbr", "address", "article", "aside", "b", "bdi", "bdo", "blockquote", "br", "caption",
        "center", "cite", "code", "col", "colgroup", "dd", "del", "details", "dfn", "div", "dl", "dt",
        "em", "figcaption", "figure", "footer", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hr",
        "i", "img", "ins", "kbd", "li", "main", "mark", "ol", "p", "pre", "q", "rb", "rp", "rt", "ruby",
        "s", "samp", "section", "small", "span", "strong", "sub", "summary", "sup", "table", "tbody",
        "td", "tfoot", "th", "thead", "time", "tr", "u", "ul", "var", "wbr"
    ]

    package init?(
        _ source: String,
        byteLimit: Int = defaultByteLimit,
        nodeLimit: Int = defaultNodeLimit,
        maxDepth: Int = defaultMaxDepth,
        imageLimit: Int = defaultImageLimit
    ) {
        guard let parser = Parser(byteLimit: byteLimit),
              parser.append(source),
              let fragment = parser.finish(nodeLimit: nodeLimit, maxDepth: maxDepth, imageLimit: imageLimit) else { return nil }
        self = fragment
    }

    /// Keep the HTML parser's open-element stack across blank lines in Markdown,
    /// so a details, list or table can contain multiple Markdown blocks.
    final class Parser {
        private let context: htmlParserCtxtPtr
        private let byteLimit: Int
        private var byteCount = 0
        private var acceptingInput = true

        init?(byteLimit: Int = HTMLPreviewFragment.defaultByteLimit) {
            guard let context = htmlCreatePushParserCtxt(nil, nil, nil, 0, nil, XML_CHAR_ENCODING_UTF8) else { return nil }
            self.context = context
            self.byteLimit = byteLimit
            // The editor has already decoded the file. A meta charset must
            // never reinterpret the UTF-8 bytes supplied by Swift.
            let flags = HTML_PARSE_NONET.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue
                | HTML_PARSE_IGNORE_ENC.rawValue
            htmlCtxtUseOptions(context, Int32(flags))
        }

        deinit {
            xmlFreeDoc(context.pointee.myDoc)
            htmlFreeParserCtxt(context)
        }

        func append(_ markup: String) -> Bool {
            let count = markup.utf8.count
            guard acceptingInput, !Task.isCancelled, count <= byteLimit - byteCount,
                  let size = Int32(exactly: count), !markup.utf8.contains(0) else {
                acceptingInput = false
                return false
            }
            byteCount += count
            let status = htmlParseChunk(context, markup, size, 0)
            acceptingInput = usable(status) && context.pointee.instate != XML_PARSER_EOF
            return acceptingInput
        }

        // The system HTML parser also reports HTML5 tags (including ruby)
        // and literal ampersands as diagnostics. A partial DOM alone is never
        // evidence that parsing continued through the end of the manuscript.
        private func usable(_ status: Int32) -> Bool {
            guard context.pointee.disableSAX == 0, context.pointee.lastError.level != XML_ERR_FATAL else { return false }
            switch status {
            case 0, Int32(XML_HTML_UNKNOWN_TAG.rawValue), Int32(XML_ERR_NAME_REQUIRED.rawValue),
                 Int32(XML_ERR_ENTITYREF_SEMICOL_MISSING.rawValue): return true
            default: return false
            }
        }

        var hasOpenContainer: Bool {
            guard let name = context.pointee.name else { return false }
            return !["html", "head", "body"].contains(String(cString: name))
        }

        func finish(
            nodeLimit: Int = HTMLPreviewFragment.defaultNodeLimit,
            maxDepth: Int = HTMLPreviewFragment.defaultMaxDepth,
            imageLimit: Int = HTMLPreviewFragment.defaultImageLimit
        ) -> HTMLPreviewFragment? {
            withBody { HTMLPreviewFragment(body: $0, nodeLimit: nodeLimit, maxDepth: maxDepth, imageLimit: imageLimit) }
        }

        /// The parser owns the document. Both the pane and the static text
        /// projection inspect only the body, while the parser is still alive.
        func withBody<Result>(_ project: (HTMLBodyNodes) -> Result?) -> Result? {
            guard acceptingInput, !Task.isCancelled else { return nil }
            acceptingInput = false
            let status = htmlParseChunk(context, nil, 0, 1)
            guard usable(status), context.pointee.instate == XML_PARSER_EOF,
                  xmlByteConsumed(context) == byteCount, let doc = context.pointee.myDoc else { return nil }
            defer { withExtendedLifetime(self) {} }
            // Consuming every byte doesn't imply that every paragraph is in
            // the first body. libxml2 can leave siblings of both body and html.
            // Check both levels before any renderer sees a partial document.
            var root: xmlNodePtr?
            var node = doc.pointee.children
            while let child = node {
                guard !Task.isCancelled else { return nil }
                node = child.pointee.next
                if child.pointee.type == XML_DTD_NODE || Self.isTrivia(child) { continue }
                guard root == nil, child.pointee.type == XML_ELEMENT_NODE,
                      String(cString: child.pointee.name) == "html" else { return nil }
                root = child
            }
            var head: xmlNodePtr?
            var body: xmlNodePtr?
            node = root?.pointee.children
            while let child = node {
                guard !Task.isCancelled else { return nil }
                node = child.pointee.next
                if Self.isTrivia(child) { continue }
                guard child.pointee.type == XML_ELEMENT_NODE else { return nil }
                switch String(cString: child.pointee.name) {
                case "head" where body == nil && head == nil: head = child
                case "body" where body == nil: body = child
                default: return nil
                }
            }
            // With omitted head/body tags, libxml2 can put an initial HTML5
            // section in head. Recover flow elements in source order without
            // descending into metadata, scripts, styles or templates.
            var leading: xmlNodePtr?
            node = head?.pointee.children
            while let child = node {
                guard !Task.isCancelled else { return nil }
                node = child.pointee.next
                if Self.isTrivia(child) { continue }
                guard child.pointee.type == XML_ELEMENT_NODE else { return nil }
                let tag = String(cString: child.pointee.name)
                if HTMLPreviewFragment.elements.contains(tag)
                    || (HTMLBodyNodes.voidElements.contains(tag) && child.pointee.children != nil) {
                    leading = child
                    break
                }
            }
            return project(HTMLBodyNodes(leading, followedBy: body?.pointee.children))
        }

        private static func isTrivia(_ node: xmlNodePtr) -> Bool {
            switch node.pointee.type {
            case XML_COMMENT_NODE, XML_PI_NODE: true
            case XML_TEXT_NODE: xmlIsBlankNode(node) != 0
            default: false
            }
        }
    }

    private init?(body: HTMLBodyNodes, nodeLimit: Int, maxDepth: Int, imageLimit: Int) {
        self.remainingNodes = nodeLimit
        self.maxDepth = maxDepth
        self.imageLimit = imageLimit
        guard append(body, depth: 0) else { return nil }
        if !markup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(.markup(markup)) }
        markup = ""
    }

    // Keep character references already decoded by the HTML parser. Never
    // expand unresolved entities or return only part of a mixed attribute.
    static func textAttribute(_ name: String, on node: xmlNodePtr) -> String? {
        guard let attr = xmlHasProp(node, name) else { return nil }
        guard let text = attr.pointee.children else { return "" }
        guard text.pointee.type == XML_TEXT_NODE, text.pointee.next == nil,
              let value = text.pointee.content else { return nil }
        return String(cString: value)
    }

    private mutating func append(_ nodes: HTMLBodyNodes, depth: Int) -> Bool {
        guard depth <= maxDepth else { return false }
        for (current, tag, children) in nodes {
            guard remainingNodes > 0, !Task.isCancelled else { return false }
            remainingNodes -= 1
            if current.pointee.type == XML_TEXT_NODE, let content = current.pointee.content {
                markup += Self.escaped(String(cString: content))
                continue
            }
            guard let tag, Self.elements.contains(tag) else { continue }
            markup += "<" + tag
            func attribute(_ name: String) -> String? {
                Self.textAttribute(name, on: current)
            }
            for key in ["alt", "title", "lang", "dir", "align", "scope"] {
                if let value = attribute(key) { markup += " " + key + "=\"" + Self.escaped(value) + "\"" }
            }
            for key in ["width", "height", "rowspan", "colspan", "start", "value"] {
                if let raw = attribute(key), let value = Int(raw), (1...4096).contains(value) {
                    markup += " \(key)=\"\(value)\""
                }
            }
            if tag == "details", attribute("open") != nil { markup += " open" }
            if tag == "img", imageCount < imageLimit, let src = attribute("src"), !src.isEmpty,
               src.utf8.count <= 4096, let url = URL(string: src) {
                parts.append(.markup(markup))
                parts.append(.imageSource(url))
                markup = ""
                imageCount += 1
            }
            markup += ">"
            if !HTMLBodyNodes.voidElements.contains(tag) {
                guard append(children, depth: depth + 1) else { return false }
                markup += "</" + tag + ">"
            }
        }
        return true
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
