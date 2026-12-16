import libxml2

/// A read-only view of libxml2's HTML tree, shared by the pane and the text
/// projection. The parser owns every pointer for the duration of withBody.
struct HTMLBodyNodes: Sequence, IteratorProtocol {
    static let voidElements: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link",
        "meta", "param", "source", "track", "wbr"
    ]
    private static let rubyParts: Set<String> = ["rb", "rp", "rt"]

    private var pending: [xmlNodePtr] = []
    private var end: xmlNodePtr?

    init(_ first: xmlNodePtr?, followedBy rest: xmlNodePtr? = nil) {
        if let rest { pending.append(rest) }
        if let first { pending.append(first) }
    }

    // Older parsers put following markup inside void elements. Traverse
    // those children as siblings, without opening excluded subtrees.
    private mutating func advance(_ node: xmlNodePtr, tag: String?) {
        if let next = node.pointee.next { pending.append(next) }
        if let tag, Self.voidElements.contains(tag), let child = node.pointee.children {
            pending.append(child)
        }
    }

    private static func tag(of node: xmlNodePtr) -> String? {
        node.pointee.type == XML_ELEMENT_NODE ? String(cString: node.pointee.name) : nil
    }

    mutating func next() -> (node: xmlNodePtr, tag: String?, children: Self)? {
        guard let node = pending.last, node != end else { return nil }
        pending.removeLast()
        let tag = Self.tag(of: node)
        advance(node, tag: tag)
        guard let tag, !Self.voidElements.contains(tag) else { return (node, tag, Self(nil)) }

        var children = Self(node.pointee.children)
        if Self.rubyParts.contains(tag) {
            // Find the next ruby part in logical sibling order, including
            // parts after a wbr. Transfer its remaining siblings exactly once.
            var cursor = children
            while let part = cursor.pending.last {
                let name = Self.tag(of: part)
                if let name, Self.rubyParts.contains(name) {
                    children.end = part
                    pending.append(contentsOf: cursor.pending)
                    break
                }
                cursor.pending.removeLast()
                cursor.advance(part, tag: name)
            }
        }
        return (node, tag, children)
    }
}
