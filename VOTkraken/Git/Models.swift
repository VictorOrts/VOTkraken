import Foundation

struct Commit: Identifiable, Hashable, Sendable {
    let hash: String
    let parents: [String]
    let author: String
    let email: String
    let date: Date
    let subject: String

    var id: String { hash }
    var shortHash: String { String(hash.prefix(7)) }

    /// Pseudo commit used to draw uncommitted changes on top of the graph.
    static let wipHash = "WIP"
    var isWIP: Bool { hash == Self.wipHash }
}

struct CommitDetail: Sendable {
    let commit: Commit
    let message: String
    let files: [FileChange]
}

struct Branch: Identifiable, Hashable, Sendable {
    let name: String
    let hash: String
    let isCurrent: Bool
    let upstream: String?
    let ahead: Int
    let behind: Int
    let upstreamGone: Bool
    var id: String { name }
}

struct RemoteBranch: Identifiable, Hashable, Sendable {
    let remote: String
    let name: String
    let hash: String
    var fullName: String { "\(remote)/\(name)" }
    var id: String { fullName }
}

struct Tag: Identifiable, Hashable, Sendable {
    let name: String
    let hash: String
    var id: String { name }
}

struct Stash: Identifiable, Hashable, Sendable {
    let index: Int
    let hash: String
    let message: String
    var ref: String { "stash@{\(index)}" }
    var id: String { hash }
}

struct References: Sendable {
    var branches: [Branch] = []
    var remoteBranches: [RemoteBranch] = []
    var tags: [Tag] = []
}

enum ChangeKind: String, Sendable {
    case added = "A", modified = "M", deleted = "D", renamed = "R", copied = "C"
    case typeChanged = "T", untracked = "?", conflicted = "U"

    init(code: Character) {
        self = ChangeKind(rawValue: String(code)) ?? .modified
    }
}

struct FileChange: Identifiable, Hashable, Sendable {
    let path: String
    var originalPath: String?
    let kind: ChangeKind

    var id: String { path }
    var fileName: String { (path as NSString).lastPathComponent }
    var directory: String { (path as NSString).deletingLastPathComponent }
    /// Both sides of a rename, so staging and diffing see the pair.
    var allPaths: [String] { [originalPath, path].compactMap { $0 } }
}

struct WorkingTreeStatus: Sendable {
    /// `nil` when HEAD is detached.
    var branch: String?
    /// `nil` before the first commit.
    var headHash: String?
    var staged: [FileChange] = []
    var unstaged: [FileChange] = []

    var isClean: Bool { staged.isEmpty && unstaged.isEmpty }
    var hasConflicts: Bool { unstaged.contains { $0.kind == .conflicted } }
    var changedFileCount: Int { Set((staged + unstaged).map(\.path)).count }
}

enum PendingOperation: String, Sendable {
    case merge, rebase
    case cherryPick = "cherry-pick"
    case revert
}

enum DiffSource: Hashable, Sendable {
    case unstaged, staged
    case commit(String)
}

struct FileSelection: Hashable, Sendable {
    let file: FileChange
    let source: DiffSource
}

enum ResetMode: String, CaseIterable, Sendable {
    case soft, mixed, hard
}

enum PullMode: Sendable {
    case merge, fastForwardOnly, rebase
}
