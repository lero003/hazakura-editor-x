import libxml2

/// A read-only view of libxml2's HTML tree, shared by the pane and the text
/// projection. The parser owns every pointer for the duration of withBody.
struct HTMLBodyNodes: Sequence, IteratorProtocol {
    static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link",
        "meta", "param", "source", "track", "wbr"
    ]
    private static let rubyParts: Set<String> = ["rb", "rp", "rt"]

    private var current: xmlNodePtr?
    private var end: xmlNodePtr?
    private var resume: [xmlNodePtr] = []

    init(_ first: xmlNodePtr?, followedBy rest: xmlNodePtr? = nil) {
        current = first
        if let rest { resume.append(rest) }
    }

    mutating func next() -> (node: xmlNodePtr, tag: String?, children: Self)? {
        if current == end { current = nil }
        guard let node = current ?? resume.popLast() else { return nil }
        current = node.pointee.next
        guard node.pointee.type == XML_ELEMENT_NODE else { return (node, nil, Self(nil)) }
        let tag = String(cString: node.pointee.name)
        var children = Self(node.pointee.children)

        // Older HTML parsers can nest the remainder of a paragraph under
        // <wbr> or <embed>. Only void elements get this treatment. In
        // particular, never promote the contents of scripts or templates.
        var following: xmlNodePtr?
        if Self.voidElements.contains(tag) {
            following = children.current
        } else if Self.rubyParts.contains(tag) {
            // An omitted end tag closes at the next ruby part. Keep the
            // fallback punctuation in rp and the reading in its own rt.
            var child = children.current
            while let part = child {
                if part.pointee.type == XML_ELEMENT_NODE,
                   Self.rubyParts.contains(String(cString: part.pointee.name)) {
                    following = part
                    break
                }
                child = part.pointee.next
            }
        }
        if let following {
            children.end = following
            if let current, current != end { resume.append(current) }
            current = following
        }
        return (node, tag, children)
    }
}
