import Foundation

/// Hides the commits that only a folded merge brought in.
struct MergeFolding: Equatable, Sendable {
    /// Folds every merge except `exceptions`, or only `exceptions`.
    var foldsAll = false
    var exceptions: Set<String> = []

    var isActive: Bool { foldsAll || !exceptions.isEmpty }
    func isFolded(_ hash: String) -> Bool { foldsAll != exceptions.contains(hash) }
    mutating func toggle(_ hash: String) { exceptions.formSymmetricDifference([hash]) }

    struct Result: Equatable, Sendable {
        var commits: [Commit]
        /// How many commits each folded merge hides.
        var counts: [String: Int] = [:]
        /// The merge that hides each commit.
        var owners: [String: String] = [:]
    }

    /// Expects children before their parents, as the graph does.
    func apply(to commits: [Commit], head: String?) -> Result {
        guard isActive else { return Result(commits: commits) }
        let withChildren = Set(commits.flatMap(\.parents))
        var reached: Set<String> = Set(commits.lazy.map(\.hash).filter { !withChildren.contains($0) })
        if let head { reached.insert(head) }
        var result = Result(commits: [])
        for commit in commits {
            if reached.contains(commit.hash) {
                guard commit.parents.count > 1, isFolded(commit.hash) else {
                    reached.formUnion(commit.parents)
                    result.commits.append(commit)
                    continue
                }
                reached.insert(commit.parents[0])
                for parent in commit.parents.dropFirst() where result.owners[parent] == nil { result.owners[parent] = commit.hash }
                result.commits.append(Commit(hash: commit.hash, parents: [commit.parents[0]], author: commit.author,
                                             email: commit.email, date: commit.date, subject: commit.subject))
            } else if let owner = result.owners[commit.hash] {
                result.counts[owner, default: 0] += 1
                for parent in commit.parents where result.owners[parent] == nil { result.owners[parent] = owner }
            }
        }
        for commit in result.commits { result.owners[commit.hash] = nil }
        return result
    }
}
