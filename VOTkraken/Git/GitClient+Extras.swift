import Foundation

struct Worktree: Identifiable, Hashable, Sendable {
    let path: String
    let hash: String?
    /// `nil` when HEAD is detached.
    let branch: String?
    let isMain: Bool
    let isLocked: Bool
    /// The folder no longer exists.
    let isMissing: Bool
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
}

struct Submodule: Identifiable, Hashable, Sendable {
    enum State: Sendable { case current, notInitialized, differentCommit, conflicted }
    let path: String
    let hash: String
    let state: State
    var id: String { path }
}

struct LFSInfo: Equatable, Sendable {
    var isInstalled = false
    var patterns: [String] = []
    var files: [String] = []
}

enum CommitSearchScope: String, CaseIterable, Sendable {
    case message = "Mensaje", author = "Autor", file = "Archivo", content = "Contenido"
}

enum BisectMark: String, Sendable { case good, bad, skip }

/// Both versions of a file, for previews that are not text.
struct FileVersions: Equatable, Sendable {
    let old: Data?
    let new: Data?
}

extension GitParser {
    /// Parses `git worktree list --porcelain -z`. The main worktree always comes first.
    static func worktrees(_ data: Data) -> [Worktree] {
        var result: [Worktree] = [], current: [String] = []
        for field in data.fields(separatedBy: 0) {
            guard field.isEmpty else { current.append(field); continue }
            if let path = current.first?.dropping(prefix: "worktree ") {
                func value(_ key: String) -> String? { current.lazy.compactMap { $0.dropping(prefix: key + " ") }.first }
                func has(_ key: String) -> Bool { current.contains { $0 == key || $0.hasPrefix(key + " ") } }
                result.append(Worktree(path: path, hash: value("HEAD"), branch: value("branch")?.dropping(prefix: "refs/heads/"),
                                       isMain: result.isEmpty, isLocked: has("locked"), isMissing: has("prunable")))
            }
            current = []
        }
        return result
    }

    /// Parses `git submodule status`: a state character, the commit, the path and an optional description.
    static func submodules(_ data: Data) -> [Submodule] {
        data.fields(separatedBy: 0x0a).compactMap { line in
            guard let match = line.wholeMatch(of: /([ +\-U])([0-9a-f]{40,64}) (.+?)(?: \([^()]*\))?/) else { return nil }
            let state: Submodule.State = switch match.output.1 {
            case "-": .notInitialized
            case "+": .differentCommit
            case "U": .conflicted
            default: .current
            }
            return Submodule(path: String(match.output.3), hash: String(match.output.2), state: state)
        }
    }
}

extension GitClient {
    // MARK: Worktrees

    func worktrees() async throws -> [Worktree] {
        GitParser.worktrees(try await GitRunner.run(["worktree", "list", "--porcelain", "-z"], in: root))
    }

    /// Checks out an existing branch, or creates it from HEAD, in a new folder.
    func addWorktree(at folder: URL, branch: String, isNew: Bool) async throws {
        let arguments = isNew ? ["-b", branch, folder.path] : [folder.path, branch]
        try await GitRunner.run(["worktree", "add"] + arguments, in: root, onProgress: onProgress)
    }

    /// Git refuses when the worktree has uncommitted work. When its folder is missing, only forgets this one: `prune` would forget them all,
    /// and another may be in a disk that is not connected.
    func removeWorktree(_ worktree: Worktree) async throws {
        try await GitRunner.run(["worktree", "remove", worktree.path], in: root)
    }

    // MARK: Submodules

    func submodules() async throws -> [Submodule] {
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent(".gitmodules").path) else { return [] }
        return GitParser.submodules(try await GitRunner.run(["submodule", "status"], in: root))
    }

    /// Without a path, updates all of them.
    func updateSubmodules(_ path: String? = nil) async throws {
        try await GitRunner.run(["submodule", "update", "--init", "--recursive"] + (path.map { ["--", $0] } ?? []),
                                in: root, onProgress: onProgress)
    }

    // MARK: Git LFS

    func lfsInfo() async -> LFSInfo {
        guard (try? await GitRunner.run(["lfs", "version"], in: root)) != nil else { return LFSInfo() }
        let tracked = (try? await GitRunner.run(["lfs", "track"], in: root)) ?? Data()
        let files = (try? await GitRunner.run(["lfs", "ls-files", "-n"], in: root)) ?? Data()
        return LFSInfo(
            isInstalled: true,
            // "    *.psd (.gitattributes)"
            patterns: tracked.fields(separatedBy: 0x0a).filter { $0.hasPrefix("    ") }
                .map { $0.trimmingCharacters(in: .whitespaces).replacing(/\ \([^()]*\)$/, with: "") },
            files: files.fields(separatedBy: 0x0a).filter { !$0.isEmpty }
        )
    }

    func trackWithLFS(_ pattern: String) async throws {
        try await GitRunner.run(["lfs", "install", "--local"], in: root)
        try await GitRunner.run(["lfs", "track", pattern], in: root)
        try await GitRunner.run(["add", "--", ".gitattributes"], in: root)
    }

    func pullLFS() async throws { try await GitRunner.run(["lfs", "pull"], in: root, onProgress: onProgress) }

    // MARK: Partial stash

    func stash(_ files: [FileChange], message: String) async throws {
        // Paths travel through stdin with explicit magic: `stash` breaks under --literal-pathspecs.
        let paths = files.flatMap(\.allPaths).map { ":(top,literal)\($0)" }.joined(separator: "\0")
        let name = message.isEmpty ? [] : ["-m", message]
        try await GitRunner.run(["stash", "push", "--include-untracked", "--pathspec-from-file=-", "--pathspec-file-nul"] + name,
                                in: root, input: Data(paths.utf8))
    }

    // MARK: Search

    /// Commits reachable from any branch, remote or tag, newest first.
    func search(_ text: String, scope: CommitSearchScope, limit: Int = 1000) async throws -> [String] {
        let filter: [String] = switch scope {
        case .message: ["-i", "-F", "--grep=\(text)"]
        case .author: ["-i", "-F", "--author=\(text)"]
        case .content: ["-S\(text)"]
        case .file: []
        }
        var arguments = ["log", "--date-order", "--format=%H", "-n", "\(limit)", "--branches", "--remotes", "--tags"] + filter
        // No "--" on purpose: it would switch the runner to literal paths and disable the wildcards.
        if scope == .file {
            let escaped = text.replacing(/[\\*?\[\]]/) { "\\\($0.output)" }
            arguments += ["--full-history", ":(top,icase,glob)**/*\(escaped)*", ":(top,icase,glob)**/*\(escaped)*/**"]
        }
        return try await GitRunner.run(arguments, in: root).fields(separatedBy: 0x0a).filter { !$0.isEmpty }
    }

    // MARK: Bisect

    func startBisect(bad: String, good: String) async throws -> String {
        try await GitRunner.run(["bisect", "start", bad, good], in: root).trimmedString
    }

    /// Returns git's message: how many steps remain or which commit is to blame.
    func bisect(_ mark: BisectMark) async throws -> String {
        try await GitRunner.run(["bisect", mark.rawValue], in: root).trimmedString
    }

    func resetBisect() async throws { try await GitRunner.run(["bisect", "reset"], in: root) }

    // MARK: File contents

    func versions(of selection: FileSelection) async -> FileVersions {
        let file = selection.file, oldPath = file.originalPath ?? file.path
        // --filters turns LFS pointers into the real file when LFS is installed.
        func blob(_ revision: String, _ path: String) async -> Data? {
            try? await GitRunner.run(["cat-file", "--filters", "\(revision):\(path)"], in: root)
        }
        switch selection.source {
        case .unstaged:
            async let old = blob("", file.path)
            return await FileVersions(old: old, new: try? readFile(file.path))
        case .staged:
            async let old = blob("HEAD", oldPath)
            async let new = blob("", file.path)
            return await FileVersions(old: old, new: new)
        case .commit(let hash):
            async let old = blob("\(hash)^", oldPath)
            async let new = blob(hash, file.path)
            return await FileVersions(old: old, new: new)
        case .files(let left, let right):
            return FileVersions(old: try? Data(contentsOf: left), new: try? Data(contentsOf: right))
        case .range(let base, let head):
            async let old = blob(base, oldPath)
            async let new = blob(head, file.path)
            return await FileVersions(old: old, new: new)
        }
    }
}
