import Darwin
import Foundation

/// Exact source equality, without Swift String's canonical-equivalence comparison.
package enum SourceEquality {
    package static func matches(_ lhs: String, _ rhs: String) -> Bool {
        if let matched = lhs.utf8.withContiguousStorageIfAvailable({ left in
            rhs.utf8.withContiguousStorageIfAvailable { right -> Bool in
                guard left.count == right.count else { return false }
                if left.isEmpty { return true }
                guard let a = left.baseAddress, let b = right.baseAddress else { return false }
                return memcmp(a, b, left.count) == 0
            }
        }) ?? nil {
            return matched
        }
        // AppKit's segmented storage may scan the entire common prefix in
        // isEqual(to:) even when a single character was appended at EOF.
        // Different UTF-16 lengths prove inequality; equal lengths never prove equality.
        guard lhs.utf16.count == rhs.utf16.count else { return false }
        // AppKit can provide a bridged NSString. NSString.isEqual(to:) compares literal
        // UTF-16 code units without canonical equivalence, matching UTF-8 byte equality
        // for valid Swift strings without copying into UTF-8 or looping in Swift.
        return (lhs as NSString).isEqual(to: rhs)
    }
}
