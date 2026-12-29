import Foundation

/// A position HEAD has been at.
struct ReflogEntry: Identifiable, Hashable, Sendable {
    let index: Int
    let hash: String
    let date: Date
    /// What moved HEAD there, e.g. "commit: Corrige el login".
    let action: String
    let subject: String
    /// No branch, remote or tag leads to it, so it will eventually be deleted.
    let isLost: Bool
    var id: Int { index }
}

struct DiffOptions: Equatable, Sendable {
    var ignoresWhitespace = false
    var contextLines = 3
    /// Effectively the whole file.
    static let wholeFile = 1_000_000
}

struct StaleBranch: Identifiable, Hashable, Sendable {
    enum Reason: Sendable { case merged, squashed, upstreamGone }
    let name: String
    let reason: Reason
    var id: String { name }
}

struct GitIdentity: Equatable, Sendable {
    var name = ""
    var email = ""
    var signsCommits = false
}

enum SignatureState: Equatable, Sendable {
    case none, good(String), bad, unverified

    /// `code` is git's `%G?`.
    init(code: String, signer: String, isSigned: Bool) {
        self = switch code {
        case "G", "U": .good(signer)
        case "B", "R": .bad
        default: isSigned ? .unverified : .none
        }
    }
}

extension GitParser {
    /// Parses `git log -g -z --date=unix --format=%H%x1f%gd%x1f%gs%x1f%s`.
    static func reflog(_ data: Data, lost: Set<String>) -> [ReflogEntry] {
        data.split(separator: 0).enumerated().compactMap { index, record in
            let f = Data(record).fields(separatedBy: 0x1f)
            guard f.count >= 4, let time = f[1].firstMatch(of: /@\{(\d+)/).flatMap({ TimeInterval($0.output.1) }) else { return nil }
            return ReflogEntry(index: index, hash: f[0], date: Date(timeIntervalSince1970: time), action: f[2],
                               subject: f[3...].joined(separator: " "), isLost: lost.contains(f[0]))
        }
    }
}

extension GitClient {
    @discardableResult
    func run(_ arguments: String..., input: Data? = nil, codes: Set<Int32> = [0]) async throws -> Data {
        try await GitRunner.run(arguments, in: root, input: input, acceptedCodes: codes, onProgress: onProgress)
    }

    func config(_ arguments: String...) async -> String? {
        try? await GitRunner.run(["config"] + arguments, in: root).trimmedString
    }

    // MARK: Recovering work

    func reflog(limit: Int = 500) async throws -> [ReflogEntry] {
        guard try await status().headHash != nil else { return [] }
        async let entries = run("log", "-g", "-z", "--date=unix", "--format=%H%x1f%gd%x1f%gs%x1f%s", "-n", "\(limit)", "HEAD", "--")
        async let lost = run("rev-list", "--reflog", "--not", "--branches", "--remotes", "--tags", "HEAD")
        return try await GitParser.reflog(entries, lost: Set(lost.fields(separatedBy: 0x0a)))
    }

    func isOnRemote(_ hash: String) async throws -> Bool {
        try await !run("for-each-ref", "--count=1", "--contains=\(hash)", "--format=%(refname)", "refs/remotes").isEmpty
    }

    /// Untracked files travel in a third parent that `git show` leaves out.
    func untrackedFiles(inStash commit: Commit) async throws -> [FileChange] {
        guard commit.parents.count == 3 else { return [] }
        return try await run("ls-tree", "-r", "-z", "--name-only", commit.parents[2]).fields(separatedBy: 0)
            .filter { !$0.isEmpty }.map { FileChange(path: $0, kind: .added) }
    }

    // MARK: Staging checks

    private func risks(of file: FileChange) -> [StagingRisk] {
        guard file.kind != .deleted else { return [] }
        var risks = [StagingRisk.forName(file.path)].compactMap { $0 }
        let url = root.appendingPathComponent(file.path)
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return risks }
        if size > StagingRisk.sizeLimit {
            risks.append(StagingRisk(path: file.path, reason: tr("pesa \(size.formatted(.byteCount(style: .file)))")))
        } else if file.kind == .untracked, let data = try? Data(contentsOf: url),
                  let reason = StagingRisk.secret(in: data) {
            risks.append(StagingRisk(path: file.path, reason: reason))
        }
        return risks
    }

    func stagingRisks(_ files: [FileChange]) async -> [StagingRisk] {
        let unresolved = files.filter { $0.kind == .conflicted }.filter { file in
            (try? readFile(file.path)).map(ConflictFile.hasMarkers) == true
        }.map { StagingRisk(path: $0.path, reason: tr("tiene conflictos sin resolver"), isConflict: true) }
        // Several groups at a time, put together in the original order.
        var risks = await withTaskGroup(of: (Int, [StagingRisk]).self) { group in
            for start in stride(from: 0, to: files.count, by: 500) {
                group.addTask { (start, files[start..<min(start + 500, files.count)].flatMap(risks(of:))) }
            }
            return await group.reduce(into: []) { $0.append($1) }.sorted { $0.0 < $1.0 }.flatMap(\.1)
        }
        // In tracked files only the new lines matter.
        let tracked = files.filter { ![.untracked, .deleted, .conflicted].contains($0.kind) }.flatMap(\.allPaths)
        // In groups, because a command line has a maximum length.
        for start in stride(from: 0, to: tracked.count, by: 500) {
            guard let diff = try? await GitRunner.run(
                ["diff", "--no-color", "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/", "-U0", "--"] + tracked[start..<min(start + 500, tracked.count)],
                in: root, outputLimit: FileDiff.sizeLimit) else { continue }
            risks += StagingRisk.secrets(inPatch: diff)
        }
        return unresolved + risks
    }

    // MARK: Several commits

    /// Oldest first.
    func cherryPick(_ hashes: [String]) async throws {
        try await GitRunner.run(["cherry-pick"] + hashes, in: root)
    }

    /// Leaves the changes staged.
    func cherryPickWithoutCommit(_ hash: String) async throws {
        try await GitRunner.run(["cherry-pick", "--no-commit", hash], in: root)
    }

    /// Whether some remote branch already has the commit.
    func isPublished(_ hash: String) async throws -> Bool {
        try await !run("for-each-ref", "--contains=\(hash)", "--count=1", "--format=%(refname)", "refs/remotes").trimmedString.isEmpty
    }

    /// Joins what is staged to an older commit of the current branch. The rest of the changes wait apart.
    func addStaged(to hash: String) async throws {
        // Fails before touching anything when the range has merges.
        _ = try await rebaseSteps(from: hash)
        let head = try await run("rev-parse", "HEAD").trimmedString
        do { try await GitRunner.run(["commit", "--fixup=\(hash)"], in: root) } catch {
            // Cancelled at the last moment, the commit may be there.
            _ = try? await Self.evenIfCancelled { try await dropFixup(over: head) }
            throw error
        }
        do {
            // Moved by hand: `--autosquash` would also join every other `fixup!` the user is keeping for later.
            var steps = try await rebaseSteps(from: hash)
            var fixup = steps.removeLast()
            fixup.action = .fixup
            steps.insert(fixup, at: 1)
            try await rebaseInteractively(steps, originalFirst: steps[0].commit, autostash: true)
        } catch {
            // Back to how it was, with the changes still staged: resolving this halfway would rewrite every later commit.
            let isBack = try await Self.evenIfCancelled {
                _ = try? await GitRunner.run(["rebase", "--abort"], in: root)
                return try await dropFixup(over: head)
            }
            if error is CancellationError || !isBack { throw error }
            throw GitError(command: "git rebase", message: tr("Estos cambios chocan con los commits posteriores, así que no se han añadido. Siguen preparados."))
        }
    }

    /// Leaves its changes staged. Returns false when the last commit is not the one made over `head`.
    private func dropFixup(over head: String) async throws -> Bool {
        guard try await run("log", "-1", "--format=%P").trimmedString == head else { return false }
        try await GitRunner.run(["reset", "--soft", head], in: root)
        return true
    }

    /// For putting things back: in a cancelled task git would not even start.
    private static func evenIfCancelled<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await Task { try await work() }.value
    }

    /// Everything the commit contains, in a file.
    func archive(_ ref: String, to url: URL, prefix: String) async throws {
        try await GitRunner.run(["archive", "--format=zip", "--prefix=\(prefix)/", "-o", url.path, ref], in: root)
    }

    func deleteRemoteTag(_ name: String, from remote: String) async throws {
        try await GitRunner.run(["push", "--delete", "--", remote, "refs/tags/\(name)"], in: root, onProgress: onProgress)
    }

    /// Newest first.
    func revert(_ hashes: [String]) async throws {
        try await GitRunner.run(["revert", "--no-edit"] + hashes, in: root)
    }

    // MARK: Files

    func ignore(_ pattern: String) throws {
        let path = ".gitignore"
        // Creates it only if there is nothing at all there, not even a link that leads nowhere.
        let descriptor = Darwin.open(url(path).path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o644)
        if descriptor >= 0 { close(descriptor) }
        // An existing file that cannot be read must not be replaced.
        var data = try readFile(path)
        if let last = data.last, last != 0x0a { data.append(0x0a) }
        data += Data((pattern + "\n").utf8)
        try overwrite(path, with: data)
    }

    /// A `.gitignore` line that matches exactly this path.
    static func ignorePattern(for path: String) -> String {
        let escaped = path.replacing(/[\\*?\[]/) { "\\\($0.output)" }
        return "/" + (escaped.hasSuffix(" ") ? escaped.dropLast() + "\\ " : escaped)
    }

    /// Which of these paths, relative to the root, git ignores.
    func ignored(_ paths: [String]) async throws -> Set<String> {
        let output = try await run("check-ignore", "-z", "--stdin", input: Data(paths.joined(separator: "\0").utf8), codes: [0, 1])
        return Set(output.fields(separatedBy: 0).filter { !$0.isEmpty })
    }

    func tree(at hash: String) async throws -> [String] {
        try await run("ls-tree", "-r", "-z", "--name-only", hash).fields(separatedBy: 0).filter { !$0.isEmpty }
    }

    func restore(_ path: String, from hash: String) async throws {
        try await GitRunner.run(["restore", "--source=\(hash)", "--worktree", "--", path], in: root)
    }

    /// Opens a graphical tool and waits until it closes.
    func openDiffTool(_ selection: FileSelection, tool: String) async throws {
        let revisions: [String] = switch selection.source {
        case .unstaged: []
        case .staged: ["--cached"]
        // The first commit of all has nothing before it.
        case .commit(let hash): [try await parentOrNothing(of: hash), hash]
        case .range(let base, let head): [base, head]
        case .files: [] // Always compared inside the app.
        }
        let choice = tool.isEmpty ? [] : ["--tool=\(tool)"]
        try await GitRunner.run(["difftool", "--no-prompt"] + choice + revisions + ["--"] + selection.file.allPaths, in: root,
                                onProgress: { _ in }) // It stays open as long as the user wants.
    }

    // MARK: Patches

    /// Oldest first, ready for `git am` or `git apply`.
    func patch(of hashes: [String]) async throws -> Data {
        var result = Data()
        for hash in hashes { result += try await run("format-patch", "-1", "--stdout", hash) }
        return result
    }

    /// Leaves the changes uncommitted.
    func apply(_ patch: Data) async throws { _ = try await run("apply", "--whitespace=nowarn", "-", input: patch) }

    // MARK: Commit message

    func recentMessages() async throws -> [String] {
        guard try await status().headHash != nil else { return [] }
        var seen: Set<String> = []
        return try await run("log", "-z", "-n", "20", "--no-merges", "--format=%B", "HEAD", "--").fields(separatedBy: 0)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Everything the next commit will contain. When amending, that includes what the last commit already had.
    func patchToCommit(amending: Bool) async throws -> String {
        var arguments = ["diff", "--cached"] + Self.briefPatch
        if amending {
            let parent = try? await resolve("HEAD~1")
            if let parent { arguments.append(parent) } else {
                arguments.append(try await emptyTree())
            }
        }
        // A huge patch would only slow things down: a model reads a few thousand characters.
        return String(decoding: try await GitRunner.run(arguments, in: root, outputLimit: 4_000_000), as: UTF8.self)
    }

    private func parentOrNothing(of hash: String) async throws -> String {
        if let parent = try? await resolve("\(hash)^") { return parent }
        return try await emptyTree()
    }

    private func emptyTree() async throws -> String {
        try await run("hash-object", "-t", "tree", "--stdin", input: Data()).trimmedString
    }

    private static let briefPatch = ["--no-color", "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/", "-M", "-U0"]

    /// What a commit changes, or everything between two of them, with their messages, newest first.
    func change(from base: String?, to head: String) async throws -> (patch: String, messages: [String]) {
        let patch = base.map { ["diff"] + Self.briefPatch + [$0, head] }
            // A merge is told by what it brings to its first parent.
            ?? ["show", "--format=", "-m", "--first-parent"] + Self.briefPatch + [head]
        let log = base.map { ["log", "-z", "-n", "60", "--no-merges", "--format=%B", "\($0)..\(head)", "--"] }
            ?? ["log", "-z", "-n", "1", "--format=%B", head, "--"]
        async let text = GitRunner.run(patch, in: root, outputLimit: 4_000_000)
        async let messages = GitRunner.run(log, in: root).fields(separatedBy: 0)
        return try await (String(decoding: text, as: UTF8.self),
                          messages.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
    }

    func commitTemplate() async -> String? {
        guard let path = await config("--type=path", "commit.template"), !path.isEmpty else { return nil }
        let text = try? String(contentsOf: URL(fileURLWithPath: path, relativeTo: root), encoding: .utf8)
        return text?.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.hasPrefix("#") }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Identity

    /// The local values, or the effective ones when `isLocal` is false.
    func identity(isLocal: Bool) async -> GitIdentity {
        let scope = isLocal ? ["--local"] : []
        func value(_ key: String, _ type: [String] = []) async -> String {
            (try? await GitRunner.run(["config"] + scope + type + ["--get", key], in: root).trimmedString) ?? ""
        }
        return await GitIdentity(name: value("user.name"), email: value("user.email"),
                                 signsCommits: value("commit.gpgsign", ["--type=bool"]) == "true")
    }

    /// Empty values go back to the global configuration.
    func setIdentity(_ identity: GitIdentity) async throws {
        for (key, value) in [("user.name", identity.name), ("user.email", identity.email)] {
            if value.isEmpty {
                _ = try await run("config", "--local", "--unset-all", key, codes: [0, 5]) // 5: it was not set.
            } else {
                _ = try await run("config", "--local", key, value)
            }
        }
        // Written only when it changes, so that it keeps following the general settings.
        if await self.identity(isLocal: false).signsCommits != identity.signsCommits {
            _ = try await run("config", "--local", "commit.gpgsign", identity.signsCommits ? "true" : "false")
        }
    }

    func signature(of hash: String) async throws -> SignatureState {
        // Checking runs gpg or ssh-keygen, so only do it for signed commits.
        let header = String(decoding: try await run("cat-file", "commit", hash), as: UTF8.self).components(separatedBy: "\n\n")[0]
        guard header.contains("\ngpgsig") else { return .none }
        let f = try await run("log", "-1", "--format=%G?%x1f%GS", hash, "--").trimmedString.components(separatedBy: "\u{1f}")
        return SignatureState(code: f[0], signer: f.count > 1 ? f[1] : "", isSigned: true)
    }

    // MARK: Cleaning up

    /// Local branches whose work is already in `target`, or whose remote branch was deleted.
    func staleBranches(mergedInto target: String?, references: References) async throws -> [StaleBranch] {
        let used = Set(try await worktrees().compactMap(\.branch))
        let main = Set(["main", "master", "develop"] + [target.map { $0.components(separatedBy: "/").last ?? $0 }].compactMap { $0 })
        var merged: Set<String> = []
        // By its hash, in case a tag has the same name.
        var target = target
        if let name = target { target = try await resolve(references.ref(name)) }
        if let target {
            merged = Set(try await run("for-each-ref", "--merged=\(target)", "--format=%(refname:lstrip=2)", "refs/heads")
                .fields(separatedBy: 0x0a))
        }
        var stale: [StaleBranch] = []
        for branch in references.branches where !branch.isCurrent && !used.contains(branch.name) && !main.contains(branch.name) {
            if merged.contains(branch.name) {
                stale.append(StaleBranch(name: branch.name, reason: .merged))
            } else if let target, (try? await isSquashed(branch.fullRef, into: target)) == true {
                stale.append(StaleBranch(name: branch.name, reason: .squashed))
            } else if branch.upstreamGone {
                stale.append(StaleBranch(name: branch.name, reason: .upstreamGone))
            }
        }
        return stale
    }

    /// Whether `target` already has the changes of `branch` in other commits, as squash and rebase merges leave them.
    private func isSquashed(_ branch: String, into target: String) async throws -> Bool {
        let base = try await run("merge-base", target, branch).trimmedString
        // Rebased: every commit has its twin. A merge has none, and may bring work of its own, so then only the whole counts.
        let merges = try await run("rev-list", "--count", "--merges", "\(target)..\(branch)", "--").trimmedString
        if merges == "0", try await hasTwins(branch, in: target) { return true }
        // Squashed: a loose commit with all the changes together has one.
        let all = try await GitRunner.run(
            ["commit-tree", "\(branch)^{tree}", "-p", base, "-m", "votkraken"], in: root,
            extraEnvironment: ["GIT_AUTHOR_NAME": "votkraken", "GIT_AUTHOR_EMAIL": "votkraken@localhost",
                               "GIT_COMMITTER_NAME": "votkraken", "GIT_COMMITTER_EMAIL": "votkraken@localhost"]).trimmedString
        return try await hasTwins(all, in: target)
    }

    private func hasTwins(_ ref: String, in target: String) async throws -> Bool {
        let lines = try await run("cherry", target, ref).fields(separatedBy: 0x0a).filter { !$0.isEmpty }
        return !lines.isEmpty && lines.allSatisfy { $0.hasPrefix("-") }
    }

    func deleteBranches(_ names: [String]) async throws {
        try await GitRunner.run(["branch", "-D", "--"] + names, in: root)
    }

    // MARK: Custom commands

    /// Runs the user's own script with their login shell. Values travel as variables, never inside the script.
    func runScript(_ script: String, variables: [String: String]) async throws -> String {
        let output = try await GitRunner.run(["-l", "-c", script], in: root, extraEnvironment: variables,
                                             onProgress: onProgress, tool: URL(fileURLWithPath: "/bin/zsh"))
        return String(decoding: output, as: UTF8.self)
    }
}
