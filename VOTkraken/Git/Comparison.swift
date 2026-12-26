import Foundation

/// Two whole versions of a file, line by line, and what differs between them.
struct Comparison: Equatable, Sendable {
    enum Kind: Sendable { case added, removed, changed, moved }

    struct Line: Equatable, Sendable {
        let id: DiffLine.ID
        let text: String
        /// The block it belongs to, or nothing when both versions have it.
        var block: Int?
        /// Characters that differ from the line in front of it.
        var changes: [Range<Int>] = []
        /// Where the same line is in the other version, when it only changed its place.
        var movedTo: Int?
    }

    struct Block: Identifiable, Equatable, Sendable {
        let id: Int
        var left: Range<Int>
        var right: Range<Int>
        var kind: Kind
    }

    /// Lines that only changed their place.
    struct Move: Equatable, Sendable {
        let left: Range<Int>
        let right: Range<Int>
    }

    private(set) var left: [Line] = []
    private(set) var right: [Line] = []
    private(set) var blocks: [Block] = []
    private(set) var moves: [Move] = []

    /// Needs a diff with the whole file as context.
    init(_ diff: FileDiff) {
        for line in diff.hunks.lazy.flatMap(\.lines) {
            switch line.kind {
            case .note: continue
            case .context:
                left.append(Line(id: line.id, text: line.text))
                right.append(Line(id: line.id, text: line.text))
            case .added, .removed:
                if blocks.last.map({ $0.left.upperBound == left.count && $0.right.upperBound == right.count }) != true {
                    blocks.append(Block(id: blocks.count, left: left.count..<left.count, right: right.count..<right.count, kind: .changed))
                }
                let new = Line(id: line.id, text: line.text, block: blocks.count - 1)
                if line.kind == .added { right.append(new) } else { left.append(new) }
                blocks[blocks.count - 1].left = blocks[blocks.count - 1].left.lowerBound..<left.count
                blocks[blocks.count - 1].right = blocks[blocks.count - 1].right.lowerBound..<right.count
            }
        }
        findMoves()
        for index in blocks.indices { describe(index) }
    }

    /// Git takes the lines that only differ in spaces from the new version; the left has its own.
    mutating func showOwnSpaces(of old: Data) {
        var texts = String(decoding: old, as: UTF8.self).split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
        if texts.last?.isEmpty == true { texts.removeLast() }
        guard texts.count == left.count else { return }
        for (index, text) in texts.enumerated() where left[index].block == nil {
            left[index] = Line(id: left[index].id, text: String(text))
        }
    }

    func lines(of block: Block) -> Set<DiffLine.ID> { Set(left[block.left].map(\.id) + right[block.right].map(\.id)) }

    func count(_ kind: Kind) -> Int { blocks.count { $0.kind == kind } }

    private mutating func describe(_ index: Int) {
        let block = blocks[index]
        let lines = left[block.left] + right[block.right]
        if lines.contains(where: { $0.movedTo != nil }), lines.allSatisfy({ $0.movedTo != nil || $0.text.allSatisfy(\.isWhitespace) }) {
            blocks[index].kind = .moved
        } else if block.left.isEmpty {
            blocks[index].kind = .added
        } else if block.right.isEmpty {
            blocks[index].kind = .removed
        }
        // In a rewrite of thousands of lines, comparing words says nothing and takes long.
        guard lines.count < 2000 else { return }
        for (old, new) in zip(block.left, block.right) where left[old].movedTo == nil && right[new].movedTo == nil {
            guard let changes = WordDiff.changes(left[old].text, right[new].text) else { continue }
            left[old].changes = changes.old
            right[new].changes = changes.new
        }
    }

    /// Looks for removed lines that appear, in the same order, in another place. As in git, a run needs
    /// 20 letters or digits, because loose braces and short lines are everywhere.
    private mutating func findMoves() {
        func key(_ line: Line) -> String { line.text.trimmingCharacters(in: .whitespaces) }
        var places: [String: [Int]] = [:]
        for (index, line) in right.enumerated() where line.block != nil {
            let key = key(line)
            if !key.isEmpty { places[key, default: []].append(index) }
        }
        guard !places.isEmpty else { return }
        var old = 0
        while old < left.count {
            guard left[old].block != nil, let candidates = places[key(left[old])] else { old += 1; continue }
            var best = (start: 0, length: 0, letters: 0)
            for start in candidates.prefix(64) where right[start].movedTo == nil && right[start].block != left[old].block {
                var length = 0, letters = 0
                while old + length < left.count, start + length < right.count,
                      left[old + length].block == left[old].block, right[start + length].block == right[start].block,
                      right[start + length].movedTo == nil {
                    let text = key(left[old + length])
                    guard text == key(right[start + length]) else { break }
                    letters += text.count { $0.isLetter || $0.isNumber }
                    length += 1
                }
                if letters > best.letters { best = (start, length, letters) }
            }
            guard best.letters >= 20 else { old += 1; continue }
            for offset in 0..<best.length {
                left[old + offset].movedTo = best.start + offset
                right[best.start + offset].movedTo = old + offset
            }
            moves.append(Move(left: old..<old + best.length, right: best.start..<best.start + best.length))
            old += best.length
        }
    }
}

/// What to take from each block when joining both versions. Taking both puts the left one first.
struct MergeChoice: Equatable, Sendable {
    var left = false
    var right = true

    static let onlyLeft = MergeChoice(left: true, right: false)
}

extension Comparison {
    struct ResultLine: Identifiable, Equatable, Sendable {
        let id: DiffLine.ID
        let text: String
        let block: Int?
        let isLeft: Bool
    }

    /// The joined file as it is shown. Blocks without a choice stay as on the right.
    func result(_ choices: [Block.ID: MergeChoice]) -> [ResultLine] {
        var lines: [ResultLine] = [], next = 0
        func add(_ source: [Line], _ range: Range<Int>, isLeft: Bool) {
            lines += source[range].map { ResultLine(id: $0.id, text: $0.text, block: $0.block, isLeft: isLeft) }
        }
        for block in blocks {
            add(right, next..<block.right.lowerBound, isLeft: false)
            let choice = choices[block.id] ?? MergeChoice()
            if choice.left { add(left, block.left, isLeft: true) }
            if choice.right { add(right, block.right, isLeft: false) }
            next = block.right.upperBound
        }
        add(right, next..<right.count, isLeft: false)
        return lines
    }

    /// The same, with the exact bytes of each version.
    func merged(_ diff: FileDiff, _ choices: [Block.ID: MergeChoice]) -> Data {
        let kept = Set(result(choices).map(\.id))
        var data = Data(), keptPrevious = false, owesNewline = false
        for line in diff.hunks.lazy.flatMap(\.lines) {
            if line.kind == .note {
                if keptPrevious { owesNewline = true; data.removeLast() }
                continue
            }
            keptPrevious = kept.contains(line.id)
            guard keptPrevious else { continue }
            if owesNewline { data.append(0x0a); owesNewline = false }
            data += line.raw.dropFirst()
            data.append(0x0a)
        }
        return data
    }
}

/// Where each line goes on screen. Both versions share one scroll: what is equal moves together, and where they
/// differ in length the longer one sets the pace, so what follows is always face to face.
struct ComparisonLayout: Equatable, Sendable {
    static let lineHeight = 18.0

    private struct Segment: Equatable { let start, length, left, leftLength, right, rightLength: Double }
    private var segments: [Segment] = []
    private(set) var height = 0.0
    /// Where each block starts.
    private(set) var starts: [Double] = []
    private(set) var lengths: [Double] = []

    init(_ comparison: Comparison) {
        var left = 0, right = 0
        func add(_ leftCount: Int, _ rightCount: Int) {
            let length = Double(max(leftCount, rightCount)) * Self.lineHeight
            guard length > 0 else { return }
            segments.append(Segment(start: height, length: length,
                                    left: Double(left) * Self.lineHeight, leftLength: Double(leftCount) * Self.lineHeight,
                                    right: Double(right) * Self.lineHeight, rightLength: Double(rightCount) * Self.lineHeight))
            height += length
            left += leftCount
            right += rightCount
        }
        for block in comparison.blocks {
            add(block.left.lowerBound - left, block.right.lowerBound - right)
            starts.append(height)
            add(block.left.count, block.right.count)
            lengths.append(height - starts.last!)
        }
        add(comparison.left.count - left, comparison.right.count - right)
    }

    /// How far down each version is drawn when `position` is the point being read.
    func offsets(at position: Double) -> (left: Double, right: Double) {
        guard let last = segments.last, position > 0 else { return (0, 0) }
        var low = 0, high = segments.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if segments[middle].start <= position { low = middle } else { high = middle - 1 }
        }
        let segment = position >= height ? last : segments[low]
        let part = min((position - segment.start) / segment.length, 1), point = min(position, height)
        return (point - segment.left - part * segment.leftLength, point - segment.right - part * segment.rightLength)
    }

    /// The point being read: a bit above the middle of the screen, but the top at the start of the file and
    /// the bottom at its end, so there both versions are level.
    func reading(scroll: Double, visible: Double, total: Double) -> Double {
        let limit = total - visible
        guard limit > 0 else { return 0 }
        let y = min(max(scroll, 0), limit)
        if limit <= visible { return y * total / limit }
        return y + max(min(y, visible * 0.35), visible - (limit - y))
    }

    /// The opposite: where to scroll to read a point.
    func scroll(toRead position: Double, visible: Double, total: Double) -> Double {
        var low = 0.0, high = max(total - visible, 0)
        for _ in 0..<40 {
            let middle = (low + high) / 2
            if reading(scroll: middle, visible: visible, total: total) < position { low = middle } else { high = middle }
        }
        return high
    }

    /// The block being read, or the last one before it.
    func block(at position: Double) -> Int? { starts.lastIndex { $0 <= position + 1 } }
}

extension GitClient {
    func wholeDiff(_ selection: FileSelection, ignoresWhitespace: Bool) async throws -> (FileDiff, Comparison) {
        let diff = try await diff(selection, options: DiffOptions(ignoresWhitespace: ignoresWhitespace, contextLines: DiffOptions.wholeFile))
        let old = ignoresWhitespace && !diff.hunks.isEmpty ? await versions(of: selection).old : nil
        return (diff, await Task.detached {
            var comparison = Comparison(diff)
            if let old { comparison.showOwnSpaces(of: old) }
            return comparison
        }.value)
    }

    /// In place, to keep the file's permissions.
    func overwrite(_ path: String, with data: Data) throws {
        let handle = try FileHandle(forWritingTo: root.appendingPathComponent(path))
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: data)
        try handle.close()
    }
}
