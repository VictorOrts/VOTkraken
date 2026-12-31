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
        // Without a branch, HEAD is in none of them. In an empty repository there is no HEAD.
        let origin = ["--branches", "--remotes", "--tags"] + ((try? await resolve("HEAD")).map { [$0] } ?? [])
        let filter: String
        switch scope {
        case .message: filter = "--grep=\(text)"
        case .author: filter = "--author=\(text)"
        case .content:
            // Follows renames, as `git log` does: moving a file does not add what it says.
            return try await searchChanges(["-s", "-M", "-S\(text)"], from: origin, limit: limit) { output, _ in
                output.fields(separatedBy: 0x0a).filter { !$0.isEmpty }
            }
        case .file:
            return try await searchChanges(["-c", "--always", "--name-only", "-z"], from: origin, limit: limit) { output, commits in
                Self.commits(commits, touching: text, in: output)
            }
        }
        let arguments = ["log", "--date-order", "--format=%H", "-n", "\(limit)", "-i", "-F", filter] + origin + ["--"]
        return try await GitRunner.run(arguments, in: root).fields(separatedBy: 0x0a).filter { !$0.isEmpty }
    }

    /// Looks inside every commit, newest first. A single git takes minutes in a long history, so several share it out.
    private func searchChanges(_ options: [String], from origin: [String], limit: Int,
                               _ matches: @escaping @Sendable (_ output: Data, _ commits: [String]) -> [String]) async throws -> [String] {
        let all = try await GitRunner.run(["rev-list", "--date-order"] + origin + ["--"], in: root)
            .fields(separatedBy: 0x0a).filter { !$0.isEmpty }
        let size = 2000, starts = Array(stride(from: 0, to: all.count, by: size))
        // Half of the processor: the rest of the Mac goes on working.
        let workers = max(ProcessInfo.processInfo.activeProcessorCount / 2, 2)
        return try await withThrowingTaskGroup(of: (Int, [String]).self) { group in
            func add(_ index: Int) {
                guard starts.indices.contains(index) else { return }
                let commits = Array(all[starts[index]..<min(starts[index] + size, all.count)])
                group.addTask {
                    let output = try await GitRunner.run(["diff-tree", "--stdin", "-r", "--root"] + options, in: root,
                                                         input: Data(commits.joined(separator: "\n").utf8 + [0x0a]))
                    return (index, matches(output, commits))
                }
            }
            for index in 0..<workers { add(index) }
            var next = workers, done: [Int: [String]] = [:], found: [String] = [], position = 0
            while let (index, hashes) = try await group.next() {
                done[index] = hashes
                while let ready = done.removeValue(forKey: position) {
                    found += ready
                    position += 1
                }
                if found.count >= limit { group.cancelAll(); break }
                add(next)
                next += 1
            }
            return Array(found.prefix(limit))
        }
    }

    /// Reads `git diff-tree --stdin --always --name-only -z`: each commit, in the order they were given, and its files.
    static func commits(_ commits: [String], touching text: String, in output: Data) -> [String] {
        func lowercase(_ byte: UInt8) -> UInt8 { (0x41...0x5a).contains(byte) ? byte + 32 : byte }
        let bytes = output.map(lowercase), wanted = text.utf8.map(lowercase)
        guard !wanted.isEmpty else { return [] }
        var result: [String] = [], next = 0, isFound = false
        bytes.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var start = 0
            while start < buffer.count {
                let end = memchr(base + start, 0, buffer.count - start).map { base.distance(to: UnsafeRawPointer($0)) } ?? buffer.count
                let record = UnsafeRawBufferPointer(start: base + start, count: end - start)
                if next < commits.count, record.elementsEqual(commits[next].utf8) {
                    next += 1
                    isFound = false
                } else if !isFound, next > 0, memmem(base + start, end - start, wanted, wanted.count) != nil {
                    result.append(commits[next - 1])
                    isFound = true
                }
                start = end + 1
            }
        }
        return result
    }

    /// Makes git's own index of the commits, or brings it up to date. It only adds a file inside `.git/objects`, the same one
    /// that `git gc` leaves, and git goes on without it if it is missing.
    func indexHistory() async {
        guard let folder = try? await commonDirectory().appendingPathComponent("objects/info"),
              await config("--type=bool", "--get", "core.commitGraph") != "false" else { return }
        let dates = ["commit-graph", "commit-graphs/commit-graph-chain"].compactMap {
            try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent($0).path)[.modificationDate] as? Date
        }
        // Commits newer than the index are read the slow way, but they are few.
        if let last = dates.max(), last.timeIntervalSinceNow > -7 * 24 * 3600 { return }
        _ = try? await GitRunner.run(["commit-graph", "write", "--reachable", "--split", "--no-progress"], in: root)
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
