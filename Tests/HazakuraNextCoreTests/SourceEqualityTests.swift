import Foundation
import HazakuraNextCore
import Testing

struct SourceEqualityTests {
    @Test func largeSnapshotsStillCompareAllUnitsWhenLengthsAgree() throws {
        let text = String(repeating: "朝の川辺を歩く。\r\n", count: 32_768)
        let original = try Storage.foundation.snapshot(text)
        let suffixes = ["", "春", "👩‍💻", "か\u{3099}"]
        for suffix in suffixes {
            let next = try Storage.foundation.snapshot(text + suffix)
            #expect(SourceEquality.matches(original, next) == suffix.isEmpty)
        }
        let altered = try Storage.foundation.snapshot(text.dropLast() + "\n\n")
        #expect(altered.utf16.count == original.utf16.count)
        #expect(!SourceEquality.matches(original, altered))
    }

    enum Storage: CaseIterable {
        case swift, foundation

        func snapshot(_ source: String) throws -> String {
            switch self {
            case .swift:
                String(decoding: Array(source.utf8), as: UTF8.self)
            case .foundation:
                try #require(NSMutableString(string: source).copy() as? NSString) as String
            }
        }
    }

    @Test(arguments: Storage.allCases, Storage.allCases)
    func matchesTheUTF8ByteContract(_ leftStorage: Storage, _ rightStorage: Storage) throws {
        let prefix = String(repeating: "原稿👩‍💻\r\n", count: 200)
        let pairs = [
            ("", ""), ("", "🌸"),
            (prefix + "末", prefix + "末"), (prefix + "甲", prefix + "乙"),
            (prefix + "が", prefix + "か\u{3099}"), (prefix + "末\r\n", prefix + "末\n"),
            (prefix + "\u{FEFF}", prefix), (prefix + "\0甲", prefix + "\0乙"),
            (prefix + "😀", prefix + "😃"),
        ]
        for (left, right) in pairs {
            let lhs = try leftStorage.snapshot(left)
            let rhs = try rightStorage.snapshot(right)
            #expect(SourceEquality.matches(lhs, rhs) == left.utf8.elementsEqual(right.utf8))
        }
    }
}
