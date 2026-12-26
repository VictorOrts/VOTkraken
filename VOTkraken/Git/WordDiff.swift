import Foundation

/// Finds which words changed between two versions of a line. Ranges count characters.
enum WordDiff {
    static func changes(_ old: String, _ new: String) -> (old: [Range<Int>], new: [Range<Int>])? {
        guard old != new, old.utf8.count < 600, new.utf8.count < 600 else { return nil }
        let a = tokens(old), b = tokens(new)
        guard !a.isEmpty, !b.isEmpty else { return nil }
        let difference = b.difference(from: a)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        // Lines with little in common are replacements; marking everything would only add noise.
        func meaningful(_ tokens: [Substring], without skipped: Set<Int>) -> Int {
            tokens.enumerated().reduce(0) {
                $0 + (skipped.contains($1.offset) || $1.element.allSatisfy(\.isWhitespace) ? 0 : $1.element.count)
            }
        }
        let common = meaningful(a, without: removed)
        let longest = max(meaningful(a, without: []), meaningful(b, without: []))
        guard longest > 0, Double(common) / Double(longest) >= 0.35 else { return nil }
        return (ranges(a, removed), ranges(b, inserted))
    }

    /// Words, runs of spaces, and single symbols.
    private static func tokens(_ text: String) -> [Substring] {
        var result: [Substring] = [], start = text.startIndex
        func kind(_ character: Character) -> Int {
            character.isLetter || character.isNumber || character == "_" ? 0 : character.isWhitespace ? 1 : 2
        }
        while start < text.endIndex {
            let first = kind(text[start])
            var end = text.index(after: start)
            while first != 2, end < text.endIndex, kind(text[end]) == first { end = text.index(after: end) }
            result.append(text[start..<end])
            start = end
        }
        return result
    }

    private static func ranges(_ tokens: [Substring], _ chosen: Set<Int>) -> [Range<Int>] {
        var result: [Range<Int>] = [], position = 0
        for (index, token) in tokens.enumerated() {
            let range = position..<(position + token.count)
            position = range.upperBound
            guard chosen.contains(index) else { continue }
            if let last = result.last, last.upperBound == range.lowerBound {
                result[result.count - 1] = last.lowerBound..<range.upperBound
            } else {
                result.append(range)
            }
        }
        return result
    }
}
