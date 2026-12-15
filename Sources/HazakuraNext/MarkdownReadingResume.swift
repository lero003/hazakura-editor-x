import HazakuraNextCore

/// A resume request frozen with the single-document reader snapshot.
enum MarkdownReadingResume: Equatable {
    case start
    case sameRevision(Int)
    case sourceOffset(Int)

    var needsSourceOffsets: Bool {
        if case .sourceOffset = self { return true }
        return false
    }

    static func block(at offset: Int, in blocks: [MarkdownPreview.Block]) -> Int? {
        guard offset >= 0 else { return nil }
        var nearest: (offset: Int, index: Int)?
        for (index, block) in blocks.enumerated() {
            guard !block.isHiddenInWorkspacePane, let start = block.paneSourceOffset,
                  start <= offset, start > (nearest?.offset ?? -1) else { continue }
            nearest = (start, index)
        }
        return nearest?.index
    }
    case changedRevision(MarkdownReadingAnchor?)

    enum Resolution: Equatable {
        case start
        case block(Int)
        case unavailable

        var blockIndex: Int? {
            if case .block(let index) = self { return index }
            return nil
        }
    }

    /// Always resolve against the entire projection, not a chapter or page.
    func resolve(in blocks: [MarkdownPreview.Block]) -> Resolution {
        switch self {
        case .start:
            return .start
        case .sourceOffset(let offset):
            return Self.block(at: offset, in: blocks).map(Resolution.block) ?? .start
        case .sameRevision(let index):
            return blocks.indices.contains(index) ? .block(index) : .start
        case .changedRevision(let anchor):
            guard let index = anchor?.resolve(in: blocks) else { return .unavailable }
            return .block(index)
        }
    }
}
