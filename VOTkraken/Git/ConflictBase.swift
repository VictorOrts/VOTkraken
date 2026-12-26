import Foundation

/// The file as it was before both branches changed it, and which part of it each conflict comes from.
struct ConflictBase: Equatable, Sendable {
    let lines: [String]
    /// One for each conflict. Empty when both branches added something where there was nothing.
    let ranges: [Range<Int>]

    /// Finds, in the original, what lies between the last line that is still there before a range and the first one after it.
    static func original(of range: Range<Int>, in diff: FileDiff, count: Int) -> Range<Int> {
        // What is equal has a number in both versions; an empty diff means that everything is.
        guard !diff.hunks.isEmpty else { return range.clamped(to: 0..<count) }
        var start = 0, end = count
        for line in diff.hunks.lazy.flatMap(\.lines) where line.kind == .context {
            guard let old = line.oldNumber, let new = line.newNumber else { continue }
            if new <= range.lowerBound {
                start = old
            } else if new > range.upperBound {
                end = old - 1
                break
            }
        }
        return min(start, end)..<max(start, end)
    }
}

extension GitClient {
    /// `nil` when the file did not exist before, as when both branches created it.
    func conflictBase(of path: String, _ comparison: Comparison) async throws -> ConflictBase? {
        guard let base = try? await run("cat-file", "blob", ":1:\(path)") else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("votkraken-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func write(_ lines: [String], _ name: String) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: url)
            return url
        }
        var lines = String(decoding: base, as: UTF8.self).split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }.map(String.init)
        if lines.last?.isEmpty == true { lines.removeLast() }
        let original = try write(lines, "original")
        let left = try write(comparison.left.map(\.text), "left"), right = try write(comparison.right.map(\.text), "right")
        func changes(to file: URL) async throws -> FileDiff {
            try await diff(FileSelection(file: FileChange(path: file.path, kind: .modified), source: .files(left: original, right: file)),
                           options: DiffOptions(contextLines: DiffOptions.wholeFile))
        }
        async let ours = changes(to: left), theirs = changes(to: right)
        let both = try await (ours, theirs), count = lines.count
        return ConflictBase(lines: lines, ranges: comparison.blocks.map { block in
            let a = ConflictBase.original(of: block.left, in: both.0, count: count), b = ConflictBase.original(of: block.right, in: both.1, count: count)
            // Each side may have found more than its part when git joined a change next to it.
            let shared = a.clamped(to: b)
            return shared.isEmpty && !(a.isEmpty || b.isEmpty) ? min(a.lowerBound, b.lowerBound)..<max(a.upperBound, b.upperBound) : shared
        })
    }
}
