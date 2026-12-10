import Foundation

package enum ManuscriptSelection {
    private static let pairs: [Character: Character] = ["(": ")", "[": "]", "{": "}", "「": "」", "『": "』", "（": "）", "【": "】", "《": "》"]
    private static let closers = Set(pairs.values)

    /// Match nested pairs on the caret's physical line. Ignore incomplete and crossed pairs.
    private static func pairsOnLine(_ source: String, selection: NSRange) -> [(NSRange, NSRange)] {
        let text = source as NSString
        let line = ManuscriptLine(text, at: selection.location)
        guard line.contentEnd - line.start <= 16384 else { return [] }
        let body = text.substring(with: NSRange(location: line.start, length: line.contentEnd - line.start))
        var offset = line.start
        var stack: [(Character, NSRange)] = []
        var matches: [(NSRange, NSRange)] = []
        for c in body {
            let range = NSRange(location: offset, length: c.utf16.count)
            offset += range.length
            if let closer = pairs[c] { stack.append((closer, range)) }
            else if closers.contains(c) {
                if let (closer, left) = stack.popLast(), closer == c { matches.append((left, range)) }
                else { stack.removeAll() }
            }
        }
        return matches
    }

    package static func matchingBrackets(in source: String, at caret: Int) -> [NSRange] {
        let text = source as NSString
        guard caret >= 0 && caret <= text.length else { return [] }
        let asciiOrJapaneseBracket = "()[]{}「」『』（ ）【】《》".replacingOccurrences(of: " ", with: "").utf16
        guard (caret > 0 && asciiOrJapaneseBracket.contains(text.character(at: caret - 1))) ||
              (caret < text.length && asciiOrJapaneseBracket.contains(text.character(at: caret))) else { return [] }
        for (left, right) in pairsOnLine(source, selection: NSRange(location: caret, length: 0))
            where [left.location, left.upperBound, right.location, right.upperBound].contains(caret) {
            return [left, right]
        }
        return []
    }

    package static func expand(in source: String, selection: NSRange, word: NSRange) -> NSRange? {
        let text = source as NSString
        guard Range(selection, in: source) != nil else { return nil }
        func larger(_ candidate: NSRange) -> Bool {
            candidate.location <= selection.location && candidate.upperBound >= selection.upperBound && candidate.length > selection.length
        }
        if larger(word), Range(word, in: source) != nil { return word }
        for (left, right) in pairsOnLine(source, selection: selection) {
            let inside = NSRange(location: left.upperBound, length: right.location - left.upperBound)
            if larger(inside) { return inside }
        }
        let line = ManuscriptLine(text, at: selection.location)
        if selection.upperBound <= line.contentEnd {
            let range = NSRange(location: line.start, length: line.contentEnd - line.start)
            let stops = CharacterSet(charactersIn: "。！？!?．.")
            let before = text.rangeOfCharacter(from: stops, options: .backwards,
                                               range: NSRange(location: line.start, length: selection.location - line.start))
            let start = before.location == NSNotFound ? line.start : before.upperBound
            let after = text.rangeOfCharacter(from: stops, options: [], range: NSRange(location: start, length: line.contentEnd - start))
            let end = after.location == NSNotFound ? line.contentEnd : after.upperBound
            let sentence = NSRange(location: start, length: end - start)
            if larger(sentence), Range(sentence, in: source) != nil { return sentence }
            if larger(range) { return range }
        }
        if let outline = ManuscriptOutline(source), let section = outline.section(at: selection.location) {
            let start = outline.rows[section.lowerBound].line.start
            let range = NSRange(location: start, length: outline.rows[section.upperBound - 1].line.end - start)
            if larger(range) { return range }
        }
        let all = NSRange(location: 0, length: text.length)
        return larger(all) ? all : nil
    }
}
