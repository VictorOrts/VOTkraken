import Foundation

/// The file whose past is on screen.
struct InkTarget: Hashable, Sendable {
    let path: String
    /// `nil` for the working tree, with what is not committed yet.
    let hash: String?
}

/// One stop in the life of a file.
struct InkMoment: Identifiable, Hashable, Sendable {
    /// `nil` for what is not committed yet.
    let commit: Commit?
    /// The name it had then.
    let path: String
    let isDeleted: Bool
    var id: String { commit?.hash ?? "" }
}

struct InkVersion: Equatable, Sendable {
    let lines: [BlameLine]
    /// The lines that were not in the previous moment.
    let fresh: Set<Int>
    let columns: Int

    /// Told apart by the commit each line comes from, so a merge also shows what it brought.
    init(_ lines: [BlameLine], previous: [BlameLine]?) {
        self.lines = lines
        let known = Set((previous ?? []).map(\.hash))
        fresh = previous == nil ? [] : Set(lines.lazy.filter { !known.contains($0.hash) }.map(\.number))
        columns = min(lines.lazy.map(\.text.count).max() ?? 0, 2000)
    }
}

extension GitClient {
    /// Oldest first.
    func inkMoments(of target: InkTarget) async throws -> [InkMoment] {
        var moments = try await history(of: target.path, at: target.hash).reversed().map {
            InkMoment(commit: $0.commit, path: $0.file.path, isDeleted: $0.file.kind == .deleted)
        }
        if target.hash == nil, !moments.isEmpty {
            let changed = try await run("status", "--porcelain", "-z", "--untracked-files=no", "--", target.path)
            if !changed.isEmpty { moments.append(InkMoment(commit: nil, path: target.path, isDeleted: (try? readFile(target.path)) == nil)) }
        }
        return moments
    }

    func inkLines(_ moment: InkMoment) async throws -> [BlameLine] {
        moment.isDeleted ? [] : try await blame(moment.path, at: moment.commit?.hash, countingFormatting: true)
    }
}
