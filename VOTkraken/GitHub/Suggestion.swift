import Foundation

/// A change proposed inside a review comment, in a "suggestion" block.
struct Suggestion: Equatable, Sendable {
    /// Lines it replaces, counted in the version that was reviewed.
    let lines: ClosedRange<Int>
    let replacement: [String]

    init?(_ comment: PublishedComment) {
        guard comment.side != "LEFT", let line = comment.line, let body = comment.body?.replacingOccurrences(of: "\r\n", with: "\n") else { return nil }
        let rows = body.components(separatedBy: "\n")
        guard let start = rows.firstIndex(where: { $0.hasPrefix("```suggestion") }),
              let end = rows[(start + 1)...].firstIndex(where: { $0.hasPrefix("```") }) else { return nil }
        // GitLab writes the range as "suggestion:-1+2", around the commented line.
        if let match = rows[start].firstMatch(of: /suggestion:-(\d+)\+(\d+)/) {
            // Anyone can write these numbers, so they may be too big to read or to add.
            guard let before = Int(match.output.1), let after = Int(match.output.2), before < line,
                  case let (last, overflows) = line.addingReportingOverflow(after), !overflows else { return nil }
            lines = (line - before)...last
        } else {
            lines = min(comment.startLine ?? line, line)...line
        }
        guard lines.lowerBound >= 1 else { return nil }
        replacement = Array(rows[(start + 1)..<end])
    }

    /// Returns `nil` when the reviewed lines are no longer in the text, or appear in several places.
    func apply(to text: String, reviewed: String) -> String? {
        // Compared without the ending; written back with the one the file uses.
        let ending = text.contains("\r\n") ? "\r\n" : "\n"
        func rows(_ text: String) -> [String] { text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") }
        let old = rows(reviewed)
        var current = rows(text)
        guard lines.upperBound <= old.count else { return nil }
        let wanted = Array(old[(lines.lowerBound - 1)..<lines.upperBound])
        func matches(_ start: Int) -> Bool { start + wanted.count <= current.count && Array(current[start..<(start + wanted.count)]) == wanted }
        var start = lines.lowerBound - 1
        if !matches(start) {
            // An earlier suggestion may have moved the lines.
            let places = current.indices.filter(matches)
            guard places.count == 1 else { return nil }
            start = places[0]
        }
        current.replaceSubrange(start..<(start + wanted.count), with: replacement)
        return current.joined(separator: ending)
    }
}
