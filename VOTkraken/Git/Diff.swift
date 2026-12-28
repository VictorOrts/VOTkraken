import Foundation

struct DiffLine: Identifiable, Equatable, Sendable {
    enum Kind: Sendable { case context, added, removed, note }
    /// Unique across the whole diff; a lazy stack drops rows whose IDs repeat between hunks.
    fileprivate(set) var id = 0
    let kind: Kind
    let text: String
    let oldNumber: Int?
    let newNumber: Int?
    /// The line exactly as git printed it, without the final LF.
    fileprivate(set) var raw = Data()
    /// Characters that differ from the line this one replaces.
    fileprivate(set) var changes: [Range<Int>] = []

    fileprivate init(kind: Kind, text: String, oldNumber: Int?, newNumber: Int?) {
        self.kind = kind
        self.text = text
        self.oldNumber = oldNumber
        self.newNumber = newNumber
    }
}

struct DiffHunk: Identifiable, Equatable, Sendable {
    /// Negative, so it never matches a line when scrolling to it.
    let id: Int
    let header: String
    var lines: [DiffLine] = []
    /// Exact bytes, so partial staging preserves CRLF and any text encoding.
    fileprivate(set) var raw = Data()

    fileprivate mutating func markChangedWords() {
        // Whole-file rewrites gain nothing from this and would be slow.
        guard let first = lines.first?.id, lines.count < 2000 else { return }
        for pair in DiffPair.pairs(lines) {
            guard let left = pair.left, let right = pair.right, left.id != right.id,
                  let changes = WordDiff.changes(left.text, right.text) else { continue }
            lines[left.id - first].changes = changes.old
            lines[right.id - first].changes = changes.new
        }
    }
}

struct FileDiff: Equatable, Sendable {
    private(set) var hunks: [DiffHunk] = []
    private(set) var isBinary = false
    /// Not even read: showing it would take gigabytes.
    private(set) var isTooLarge = false
    static let sizeLimit = 40_000_000
    static var tooLarge: FileDiff {
        var diff = FileDiff(Data())
        diff.isTooLarge = true
        return diff
    }
    private var header = Data()
    private var lineCount = 0
    var lineTotal: Int { lineCount }

    var additions: Int { count(.added) }
    var deletions: Int { count(.removed) }

    private func count(_ kind: DiffLine.Kind) -> Int {
        hunks.reduce(0) { $0 + $1.lines.count { $0.kind == kind } }
    }

    /// A standalone patch containing a single hunk, suitable for `git apply`.
    func patch(for hunk: DiffHunk) -> Data { header + hunk.raw }

    /// A patch with only the chosen lines. Skipped changes must match the side the patch is applied to:
    /// the old one when applying forwards, the new one when reversing.
    func patch(for hunk: DiffHunk, lines selected: Set<DiffLine.ID>, reverse: Bool) -> Data {
        struct Row {
            let kind: DiffLine.Kind
            let content: Data
            /// What git says after a line without a line break.
            var note: Data?
        }
        var rows: [Row] = [], keptPrevious = true
        for line in hunk.lines {
            switch line.kind {
            case .note:
                if keptPrevious, !rows.isEmpty { rows[rows.count - 1].note = line.raw }
                continue
            case .added, .removed:
                let isSelected = selected.contains(line.id)
                keptPrevious = isSelected || (line.kind == .added) == reverse
                if keptPrevious { rows.append(Row(kind: isSelected ? line.kind : .context, content: line.raw.dropFirst())) }
            case .context:
                keptPrevious = true
                rows.append(Row(kind: .context, content: line.raw.dropFirst()))
            }
        }

        // The side that comes out. Only its last line may lack a line break; git would join any other with the next one.
        let result = reverse ? DiffLine.Kind.removed : .added
        let last = rows.lastIndex { $0.kind == .context || $0.kind == result }
        var body = Data(), old = 0, new = 0
        func write(_ kind: DiffLine.Kind, _ content: Data, _ note: Data?) {
            if kind != .added { old += 1 }
            if kind != .removed { new += 1 }
            body += [UInt8(ascii: kind == .added ? "+" : kind == .removed ? "-" : " ")] + content + [0x0a]
            if let note { body += note + [0x0a] }
        }
        for (index, row) in rows.enumerated() {
            guard row.note != nil, index != last, row.kind == .context || row.kind == result else {
                write(row.kind, row.content, row.note)
                continue
            }
            // The same line on both sides, now with its line break on the one that comes out.
            if row.kind == .context, !reverse { write(.removed, row.content, row.note) }
            write(result, row.content, nil)
            if row.kind == .context, reverse { write(.added, row.content, row.note) }
        }
        let start = Self.hunkRange(hunk.header) ?? (1, 0, 1, 0)
        return header + Data("@@ -\(start.0),\(old) +\(start.2),\(new) @@\n".utf8) + body
    }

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
                hunks.append(DiffHunk(id: -1 - hunks.count, header: text))
                hunks[hunks.count - 1].raw = bytes + [0x0a]
                continue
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
                    append(DiffLine(kind: .note, text: tr("Sin salto de línea al final"), oldNumber: nil, newNumber: nil))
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
            hunks[hunks.count - 1].lines[hunks[hunks.count - 1].lines.count - 1].raw = Data(bytes)
        }
        for index in hunks.indices { hunks[index].markChangedWords() }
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

/// One row of the side-by-side view.
struct DiffPair: Identifiable, Sendable {
    let id: Int
    let left: DiffLine?
    let right: DiffLine?

    /// Aligns each run of removed lines with the run of added lines that follows it.
    static func pairs(_ lines: [DiffLine]) -> [DiffPair] {
        var result: [DiffPair] = [], removed: [DiffLine] = [], added: [DiffLine] = []
        func flush() {
            for index in 0..<max(removed.count, added.count) {
                let left = index < removed.count ? removed[index] : nil
                let right = index < added.count ? added[index] : nil
                result.append(DiffPair(id: (left ?? right)!.id, left: left, right: right))
            }
            removed = []; added = []
        }
        for line in lines {
            switch line.kind {
            case .removed:
                if !added.isEmpty { flush() }
                removed.append(line)
            case .added: added.append(line)
            case .note: continue
            case .context:
                flush()
                result.append(DiffPair(id: line.id, left: line, right: line))
            }
        }
        flush()
        return result
    }
}
