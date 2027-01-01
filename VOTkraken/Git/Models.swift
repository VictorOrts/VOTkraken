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

    /// Each author once, as "Name <email>", in the order of the commits.
    /// A loop and not a lazy `filter`: that one may ask about the same commit twice, and the second time it is already seen.
    static func authors(of commits: some Sequence<Commit>, limit: Int) -> [String] {
        var seen: Set<String> = [], authors: [String] = []
        for commit in commits where !commit.isWIP {
            if authors.count == limit { break }
            if seen.insert(commit.email).inserted { authors.append("\(commit.author) <\(commit.email)>") }
        }
        return authors
    }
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

    /// Newest version first ("v1.10", "v1.9", "v1.9-beta"), then the tags that are not versions, by name.
    static func newestFirst(_ tags: [Tag]) -> [Tag] {
        // Read once per tag: some repositories have thousands.
        tags.map { ($0, Version($0.name)) }.sorted { a, b in
            switch (a.1, b.1) {
            case (let first?, let second?) where first != second: second < first
            case (_?, nil): true
            case (nil, _?): false
            default: a.0.name.localizedStandardCompare(b.0.name) == .orderedAscending
            }
        }
        .map(\.0)
    }

    private struct Version: Comparable {
        let numbers: [Int]
        let suffix: String

        /// With at most one word in front, as in "v1.0", "app-1.0" or "release/1.0".
        init?(_ name: String) {
            var rest = name.drop { $0.isASCII && $0.isLetter }
            if let first = rest.first, "-_/".contains(first), rest.startIndex > name.startIndex { rest = rest.dropFirst() }
            let digits = rest.prefix { ("0"..."9").contains($0) || $0 == "." }
            guard digits.first != ".", !digits.isEmpty else { return nil }
            var numbers = digits.split(separator: ".").map { Int($0) ?? .max }
            while numbers.count > 1, numbers.last == 0 { numbers.removeLast() }
            self.numbers = numbers
            suffix = String(rest.dropFirst(digits.count).drop { "-+_".contains($0) })
        }

        static func < (a: Version, b: Version) -> Bool {
            if a.numbers != b.numbers { return a.numbers.lexicographicallyPrecedes(b.numbers) }
            // A beta comes before the version it announces.
            if a.suffix.isEmpty || b.suffix.isEmpty { return !a.suffix.isEmpty && b.suffix.isEmpty }
            return a.suffix.localizedStandardCompare(b.suffix) == .orderedAscending
        }
    }
}

struct Stash: Identifiable, Hashable, Sendable {
    let index: Int
    let hash: String
    let message: String
    var ref: String { "stash@{\(index)}" }
    var id: String { hash }
}

struct Remote: Identifiable, Hashable, Sendable {
    let name: String
    let address: String
    var id: String { name }
}

struct FileHistoryEntry: Identifiable, Hashable, Sendable {
    let commit: Commit
    /// The file as it was named in that commit.
    let file: FileChange
    var id: String { commit.hash }
}

struct BlameLine: Identifiable, Hashable, Sendable {
    let number: Int
    let hash: String
    let author: String
    let date: Date
    let summary: String
    let text: String
    var id: Int { number }
    var isUncommitted: Bool { hash.allSatisfy { $0 == "0" } }
}

struct RebaseStep: Identifiable, Hashable, Sendable {
    enum Action: String, CaseIterable, Sendable {
        case pick, reword, squash, fixup, drop

        var title: String {
            switch self {
            case .pick: tr("Conservar (pick)")
            case .reword: tr("Cambiar el mensaje (reword)")
            case .squash: tr("Unir al anterior (squash)")
            case .fixup: tr("Unir sin su mensaje (fixup)")
            case .drop: tr("Eliminar (drop)")
            }
        }
    }
    let commit: Commit
    var action: Action = .pick
    var message: String
    /// The commit of the branch it comes from; the halves of a split one share it.
    var origin: String
    /// Whether the branches that pointed to the original go with it.
    var carriesRefs = true
    var id: String { commit.hash }

    init(commit: Commit, action: Action = .pick, message: String, origin: String? = nil, carriesRefs: Bool = true) {
        (self.commit, self.action, self.message, self.carriesRefs) = (commit, action, message, carriesRefs)
        self.origin = origin ?? commit.hash
    }
}

/// Which branches and tags the graph shows, by full ref name.
struct RefVisibility: Codable, Equatable, Sendable {
    var hidden: Set<String> = []
    /// When not empty, only these are shown.
    var solo: Set<String> = []
    var isActive: Bool { !hidden.isEmpty || !solo.isEmpty }
}

struct References: Equatable, Sendable {
    var branches: [Branch] = []
    var remoteBranches: [RemoteBranch] = []
    var tags: [Tag] = []
    /// What the server says is its main branch, such as "origin/trunk".
    var remoteHead: String?

    var fullNames: Set<String> {
        Set(branches.map(\.fullRef) + remoteBranches.map(\.fullRef) + tags.map(\.fullRef))
    }

    /// How to name it to git, which takes a tag before a branch, and a branch before a remote one, when they share the name.
    /// The whole name only in that case, because it ends up in the messages of the merges.
    func ref(_ name: String) -> String {
        let isTag = tags.contains { $0.name == name }
        if branches.contains(where: { $0.name == name }) { return isTag ? "refs/heads/\(name)" : name }
        return isTag && remoteBranches.contains { $0.fullName == name } ? "refs/remotes/\(name)" : name
    }

    /// The branch others are usually merged into.
    var defaultBranch: String? {
        if let remoteHead, remoteBranches.contains(where: { $0.fullName == remoteHead }) { return remoteHead }
        for name in ["main", "master", "develop"] {
            if let remote = remoteBranches.first(where: { $0.fullName == "origin/\(name)" }) { return remote.fullName }
            if branches.contains(where: { $0.name == name }) { return name }
        }
        return nil
    }
}

extension Branch { var fullRef: String { "refs/heads/\(name)" } }
extension RemoteBranch { var fullRef: String { "refs/remotes/\(fullName)" } }
extension Tag { var fullRef: String { "refs/tags/\(name)" } }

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
    /// Two letters from `git status` for unmerged files, e.g. "UU" or "DU".
    var conflictCode: String?

    var id: String { path }
    /// One side deleted the file, so there are no markers to resolve.
    var isDeleteConflict: Bool { conflictCode?.contains("D") == true }
    var fileName: String { (path as NSString).lastPathComponent }
    var directory: String { (path as NSString).deletingLastPathComponent }
    /// Both sides of a rename, so staging and diffing see the pair.
    var allPaths: [String] { [originalPath, path].compactMap { $0 } }
}

struct WorkingTreeStatus: Equatable, Sendable {
    /// `nil` when HEAD is detached.
    var branch: String?
    /// `nil` before the first commit.
    var headHash: String?
    /// Commits to push and to pull, as of the last fetch.
    var ahead = 0
    var behind = 0
    var staged: [FileChange] = []
    var unstaged: [FileChange] = []

    var isClean: Bool { staged.isEmpty && unstaged.isEmpty }
    var hasConflicts: Bool { unstaged.contains { $0.kind == .conflicted } }
    var changedFileCount: Int { Set((staged + unstaged).map(\.path)).count }
}

enum PendingOperation: String, Sendable {
    case merge, rebase
    case cherryPick = "cherry-pick"
    case revert, bisect
}

enum DiffSource: Hashable, Sendable {
    case unstaged, staged
    case commit(String)
    case range(base: String, head: String)
    /// Any two files, in the repository or not.
    case files(left: URL, right: URL)
}

struct FileSelection: Hashable, Sendable {
    let file: FileChange
    let source: DiffSource
}

enum ResetMode: String, CaseIterable, Sendable {
    case soft, mixed, hard
}

enum MergeMode: String, CaseIterable, Sendable {
    /// Whatever `merge.ff` says in the git configuration.
    case configured
    case fastForward, commit, squash

    static let defaultsKey = "mergeMode"
    static var preferred: MergeMode {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(MergeMode.init) ?? .configured
    }

    var title: String {
        switch self {
        case .configured: tr("Lo que diga la configuración de git")
        case .fastForward: tr("Fast-forward si se puede")
        case .commit: tr("Siempre con commit de merge")
        case .squash: tr("En un solo commit (squash)")
        }
    }

    var arguments: [String] {
        switch self {
        case .configured: ["--no-edit"]
        case .fastForward: ["--ff", "--no-edit"]
        case .commit: ["--no-ff", "--no-edit"]
        // Git rejects --squash when `merge.ff` is false unless --ff overrides it.
        case .squash: ["--ff", "--squash"]
        }
    }
}

enum PullMode: String, CaseIterable, Sendable {
    case merge, fastForwardOnly, rebase

    static let defaultsKey = "pullMode"
    static var preferred: PullMode {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(PullMode.init) ?? .merge
    }

    var title: String {
        switch self {
        case .merge: tr("Fast-forward o merge")
        case .fastForwardOnly: tr("Solo fast-forward")
        case .rebase: "Rebase"
        }
    }
}
