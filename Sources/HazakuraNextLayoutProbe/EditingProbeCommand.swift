import Darwin
import Foundation

/// An opt-in, one-trial-per-process measurement; no caller-supplied text or files.
enum EditingProbeCommand {
    enum Profile: String, CaseIterable, Sendable {
        case smallShort = "256k-short"
        case smallJapanese = "256k-japanese"
        case singleJapanese = "256k-japanese-single-line"
        case nearLimitJapanese = "1023k-japanese-single-line"
        case smallSingleLine = "256k-single-line"
        case limitShort = "2m-short"
        case limitJapanese = "2m-japanese"
        case limitSingleLine = "2m-single-line"
        case twoMiBJapaneseParagraphs = "2m-japanese-paragraphs"
        case fiveMiBJapaneseParagraphs = "5m-japanese-paragraphs"
        case tenMiBJapaneseParagraphs = "10m-japanese-paragraphs"

        func makeSource() -> String {
            let size: Int
            switch self {
            case .smallShort, .smallJapanese, .singleJapanese, .smallSingleLine: size = 256 * 1024
            case .nearLimitJapanese: size = 1023 * 1024 // Allow room for the full typing sequence.
            case .limitShort, .limitJapanese, .limitSingleLine, .twoMiBJapaneseParagraphs: size = 2 * 1024 * 1024
            case .fiveMiBJapaneseParagraphs: size = 5 * 1024 * 1024
            case .tenMiBJapaneseParagraphs: size = 10 * 1024 * 1024
            }
            let line: String
            switch self {
            case .smallShort, .limitShort:
                line = "name=synthetic-document; mode=edit; enabled=true; value=0123456\n"
            case .smallJapanese, .limitJapanese, .singleJapanese, .nearLimitJapanese:
                line = "春の川辺で、風に揺れる桜の花びらを見送りました。\n"
                if self == .singleJapanese || self == .nearLimitJapanese {
                    return String(repeating: String(line.dropLast()) + " ", count: size / line.utf8.count)
                        + String(repeating: "x", count: size % line.utf8.count)
                }
            case .smallSingleLine, .limitSingleLine:
                return String(repeating: "x", count: size)
            case .twoMiBJapaneseParagraphs, .fiveMiBJapaneseParagraphs, .tenMiBJapaneseParagraphs:
                return Self.makeJapaneseParagraphs(byteCount: size)
            }
            let width = line.utf8.count
            // Leave at least one byte on the last line, even for an exact multiple.
            let fullLines = (size - 1) / width
            return String(repeating: line, count: fullLines) + String(repeating: "x", count: size - fullLines * width)
        }

        private static func makeJapaneseParagraphs(byteCount: Int) -> String {
            let start = "朝の川辺を歩いていると、水面を渡る風が草の葉を揺らし、遠くの橋から通学の足音が聞こえてきました。岸辺では"
            let end = "羽の鳥が静かに羽を休めています。"
            let paragraph = start + "10" + end
            let widerParagraph = start + "十" + end
            let lineWidth = paragraph.utf8.count + 1
            // Count the omitted final LF, then use the one-byte-wider spelling to absorb the remainder.
            let (lineCount, widerLineCount) = (byteCount + 1).quotientAndRemainder(dividingBy: lineWidth)
            return String(repeating: paragraph + "\n", count: lineCount - widerLineCount - 1)
                + String(repeating: widerParagraph + "\n", count: widerLineCount)
                + paragraph
        }
    }

    enum Position: String, CaseIterable, Sendable {
        case start, middle, end
    }

    struct Typing: Encodable {
        let profile: String
        let position: String
        let sourceUTF8Bytes: Int
        let insertAndLayoutMicroseconds: [Int64]

        static func request(_ arguments: [String]) -> (Profile, Position)? {
            guard arguments.count == 3, arguments[0] == "--measure-typing",
                  let profile = Profile(rawValue: arguments[1]), profile != .limitSingleLine,
                  let position = Position(rawValue: arguments[2]) else { return nil }
            return (profile, position)
        }

        @MainActor
        static func measure(_ profile: Profile, at position: Position) throws -> String? {
            let source = profile.makeSource()
            guard let samples = TextKitViewportTrial.measureTyping(source: source, at: position) else { return nil }
            let result = Self(profile: profile.rawValue, position: position.rawValue, sourceUTF8Bytes: source.utf8.count,
                              insertAndLayoutMicroseconds: samples)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return String(decoding: try encoder.encode(result), as: UTF8.self)
        }
    }

    struct ResizeStep: Encodable {
        let width: Int
        let setContentSizeMicroseconds: Int64
        let layoutSubtreeMicroseconds: Int64
        let viewportMicroseconds: Int64
        var total: Int64 { setContentSizeMicroseconds + layoutSubtreeMicroseconds + viewportMicroseconds }
    }

    struct Sample: Encodable {
        let initialLayoutMicroseconds: Int64
        let editAndLayoutMicroseconds: Int64
        let resizeAndLayoutMicroseconds: Int64
        let resizeSteps: [ResizeStep]?
    }

    struct Report: Encodable {
        let profile: String
        let sourceUTF8Bytes: Int
        let lineCount: Int
        let longestLineUTF8Bytes: Int
        let sample: Sample
        /// Darwin ru_maxrss is in bytes; includes process startup and fixture handling.
        let peakResidentBytes: Int

        func jsonLine() throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return String(decoding: try encoder.encode(self), as: UTF8.self)
        }
    }

    static func profile(for arguments: [String]) -> Profile? {
        guard arguments.count == 2, arguments[0] == "--measure-editing" else { return nil }
        return Profile(rawValue: arguments[1])
    }

    static func resizeProfile(for arguments: [String]) -> Profile? {
        guard arguments.count == 2, arguments[0] == "--measure-resize",
              let profile = Profile(rawValue: arguments[1]),
              profile == .smallJapanese || profile == .singleJapanese else { return nil }
        return profile
    }

    @MainActor
    static func measure(_ profile: Profile, repeatedResize: Bool = false) -> Report? {
        let source = profile.makeSource()
        guard let sample = TextKitViewportTrial.measureEditing(source: source, repeatedResize: repeatedResize) else { return nil }
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        guard let longest = lines.map({ $0.utf8.count }).max() else { return nil }
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0, usage.ru_maxrss > 0 else { return nil }
        return Report(profile: profile.rawValue, sourceUTF8Bytes: source.utf8.count,
                      lineCount: lines.count, longestLineUTF8Bytes: longest,
                      sample: sample, peakResidentBytes: usage.ru_maxrss)
    }
}
