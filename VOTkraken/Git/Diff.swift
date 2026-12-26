import Foundation

struct DiffLine: Identifiable, Sendable {
    enum Kind: Sendable { case context, added, removed, note }
    /// Unique across the whole diff; a lazy stack drops rows whose IDs repeat between hunks.
    fileprivate(set) var id = 0
    let kind: Kind
    let text: String
    let oldNumber: Int?
    let newNumber: Int?

    fileprivate init(kind: Kind, text: String, oldNumber: Int?, newNumber: Int?) {
        self.kind = kind
        self.text = text
        self.oldNumber = oldNumber
        self.newNumber = newNumber
    }
}

struct DiffHunk: Identifiable, Sendable {
    let id: Int
    let header: String
    var lines: [DiffLine] = []
    /// Exact bytes, so partial staging preserves CRLF and any text encoding.
    fileprivate(set) var raw = Data()
}

struct FileDiff: Sendable {
    private(set) var hunks: [DiffHunk] = []
    private(set) var isBinary = false
    private var header = Data()
    private var lineCount = 0

    var additions: Int { count(.added) }
    var deletions: Int { count(.removed) }

    private func count(_ kind: DiffLine.Kind) -> Int {
        hunks.reduce(0) { $0 + $1.lines.count { $0.kind == kind } }
    }

    /// A standalone patch containing a single hunk, suitable for `git apply`.
    func patch(for hunk: DiffHunk) -> Data { header + hunk.raw }

    init(_ data: Data) {
        var old = 0, new = 0
        // Lines left in the current hunk. Counting avoids mistaking content for headers.
        var oldLeft = 0, newLeft = 0
        var lines = data.split(separator: 0x0a, omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }

        for bytes in lines {
            let text = String(decoding: bytes, as: UTF8.self)
            let inHunk = oldLeft > 0 || newLeft > 0
            if !inHunk, text.hasPrefix("@@ "), let range = Self.hunkRange(text) {
                (old, oldLeft, new, newLeft) = range
                hunks.append(DiffHunk(id: hunks.count, header: text))
            } else if inHunk || (!hunks.isEmpty && text.hasPrefix("\\")) {
                let content = Self.displayText(bytes.dropFirst())
                switch bytes.first {
                case UInt8(ascii: "+"):
                    append(DiffLine(kind: .added, text: content, oldNumber: nil, newNumber: new))
                    new += 1; newLeft -= 1
                case UInt8(ascii: "-"):
                    append(DiffLine(kind: .removed, text: content, oldNumber: old, newNumber: nil))
                    old += 1; oldLeft -= 1
                case UInt8(ascii: "\\"):
                    append(DiffLine(kind: .note, text: "Sin salto de línea al final", oldNumber: nil, newNumber: nil))
                default:
                    append(DiffLine(kind: .context, text: content, oldNumber: old, newNumber: new))
                    old += 1; new += 1; oldLeft -= 1; newLeft -= 1
                }
            } else {
                if text.hasPrefix("Binary files ") { isBinary = true }
                // `diff --ours` prints this before the real header of a conflicted file.
                if !text.hasPrefix("* Unmerged path") { header += bytes + [0x0a] }
                continue
            }
            hunks[hunks.count - 1].raw += bytes + [0x0a]
        }
    }

    private mutating func append(_ line: DiffLine) {
        var line = line
        line.id = lineCount
        lineCount += 1
        hunks[hunks.count - 1].lines.append(line)
    }

    private static func displayText(_ bytes: Data.SubSequence) -> String {
        let trimmed = bytes.last == 0x0d ? bytes.dropLast() : bytes
        return String(decoding: trimmed, as: UTF8.self)
    }

    /// `@@ -12,3 +14,5 @@` → (12, 3, 14, 5)
    private static func hunkRange(_ header: String) -> (Int, Int, Int, Int)? {
        let parts = header.split(separator: " ")
        guard parts.count >= 3 else { return nil }
        func parse(_ part: Substring) -> (Int, Int)? {
            let n = part.dropFirst().split(separator: ",").compactMap { Int($0) }
            guard let start = n.first else { return nil }
            return (start, n.count > 1 ? n[1] : 1)
        }
        guard let a = parse(parts[1]), let b = parse(parts[2]) else { return nil }
        return (a.0, a.1, b.0, b.1)
    }
}
