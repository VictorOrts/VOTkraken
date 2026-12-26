import Foundation

/// A commit that would stop a cherry-pick or a rebase.
struct PickConflict: Equatable, Sendable {
    let commit: Commit
    let files: [String]
}

/// One version of a piece of code.
struct FragmentVersion: Identifiable, Sendable {
    let commit: Commit
    let diff: FileDiff
    var id: String { commit.hash }
}

enum CommitDropPlace: Sendable { case above, below, squash }

extension RebaseStep {
    /// Moves a commit next to another one. `steps` go from oldest to newest, so "above" in the graph is "after" here.
    static func moving(_ hash: String, _ place: CommitDropPlace, _ target: String, in steps: [RebaseStep]) -> [RebaseStep]? {
        guard hash != target, let from = steps.firstIndex(where: { $0.id == hash }) else { return nil }
        var result = steps
        var step = result.remove(at: from)
        guard let index = result.firstIndex(where: { $0.id == target }) else { return nil }
        if place == .squash { step.action = .squash }
        result.insert(step, at: place == .below ? index : index + 1)
        return result == steps ? nil : result
    }
}

extension GitClient {
    /// Simulates applying the commits in order, oldest first, and returns the first one that conflicts.
    /// Only writes loose objects that git cleans up later; neither the index nor the files change.
    func firstConflict(picking commits: [Commit], onto base: String) async throws -> PickConflict? {
        try await simulate(picking: commits, onto: base).conflict
    }

    /// Also returns the commit it would end in.
    func simulate(picking commits: [Commit], onto base: String) async throws -> (conflict: PickConflict?, tip: String) {
        var tip = try await resolve(base)
        for commit in commits.prefix(100) {
            guard let parent = commit.parents.first else { return (nil, tip) }
            // Already in its place.
            if parent == tip { tip = commit.hash; continue }
            let output = try await GitRunner.run(
                ["merge-tree", "--write-tree", "--name-only", "--no-messages", "-z", "--merge-base=\(parent)", tip, commit.hash],
                in: root, acceptedCodes: [0, 1]).fields(separatedBy: 0)
            let files = output.dropFirst().filter { !$0.isEmpty }
            guard files.isEmpty, let tree = output.first else { return (PickConflict(commit: commit, files: files), tip) }
            tip = try await GitRunner.run(
                ["commit-tree", tree, "-p", tip, "-m", "votkraken"], in: root,
                extraEnvironment: ["GIT_AUTHOR_NAME": "votkraken", "GIT_AUTHOR_EMAIL": "votkraken@localhost",
                                   "GIT_COMMITTER_NAME": "votkraken", "GIT_COMMITTER_EMAIL": "votkraken@localhost"]
            ).trimmedString
        }
        return (nil, tip)
    }

    /// What a rebase onto `upstream` would replay, oldest first.
    func commitsToRebase(_ branch: String, onto upstream: String) async throws -> [Commit] {
        GitParser.commits(try await GitRunner.run(
            ["log", "-z", "--topo-order", "--reverse", "--no-merges", "--cherry-pick", "--right-only",
             "--format=\(GitParser.logFormat)", "\(upstream)...\(branch)", "--"], in: root))
    }

    /// How some lines came to be, newest first. Follows them through moves and renames.
    func fragmentHistory(_ path: String, lines: ClosedRange<Int>, at hash: String) async throws -> [FragmentVersion] {
        let output = try await GitRunner.run(
            ["log", "-n", "50", "--no-color", "--no-ext-diff", "--src-prefix=a/", "--dst-prefix=b/",
             "--format=%x1e\(GitParser.logFormat)", "-L\(lines.lowerBound),\(lines.upperBound):\(path)", hash], in: root)
        return output.split(separator: 0x1e).compactMap { record in
            let end = record.firstIndex(of: 0x0a) ?? record.endIndex
            guard let commit = GitParser.commits(Data(record[..<end])).first else { return nil }
            return FragmentVersion(commit: commit, diff: FileDiff(Data(record[end...])))
        }
    }
}
