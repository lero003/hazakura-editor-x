import Foundation

/// A single committed TextKit splice, measured in UTF-16 code units.
package struct EditorTextChange: Equatable, Sendable {
    package let removed: NSRange
    package let insertedLength: Int

    package init(removed: NSRange, insertedLength: Int) {
        self.removed = removed
        self.insertedLength = insertedLength
    }

    /// Keep an existing selection attached to the same text. Replaced targets
    /// are dropped rather than guessing which occurrence the user meant.
    package func relocating(_ range: NSRange) -> NSRange? {
        if removed.upperBound <= range.location {
            return NSRange(location: range.location + insertedLength - removed.length, length: range.length)
        }
        if removed.location >= range.upperBound, removed.location != range.location { return range }
        return nil
    }
}
