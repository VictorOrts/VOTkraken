import Foundation

/// Typed git operations for one repository.
struct GitClient: Sendable {
    let root: URL
    /// Receives git's progress lines, e.g. "Receiving objects: 42% (420/1000)".
    var onProgress: (@Sendable (String) -> Void)?

    /// Resolves any folder inside a working tree to its repository root.
    static func open(_ folder: URL) async throws -> GitClient {
        let path = try await GitRunner.run(["rev-parse", "--show-toplevel"], in: folder)
        return GitClient(root: URL(fileURLWithPath: path.trimmedString, isDirectory: true))
    }

    static func clone(_ address: String, into parent: URL, name: String, options: CloneOptions = CloneOptions(),
                      onProgress: (@Sendable (String) -> Void)? = nil) async throws -> URL {
        try await GitRunner.run(["clone", "--progress"] + options.arguments + ["--", address, name], in: parent, onProgress: onProgress)
        return parent.appendingPathComponent(name, isDirectory: true)
    }

    @discardableResult
    private func git(_ arguments: String..., input: Data? = nil) async throws -> Data {
        try await GitRunner.run(arguments, in: root, input: input, onProgress: onProgress)
    }

    // MARK: Reading

    func status() async throws -> WorkingTreeStatus {
        GitParser.status(try await git("status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"))
    }

    func remotes() async throws -> [Remote] { GitParser.remotes(try await git("remote", "-v")) }

    func gitDirectory() async throws -> URL {
        URL(fileURLWithPath: try await git("rev-parse", "--absolute-git-dir").trimmedString, isDirectory: true)
    }

    /// Shared by all worktrees: branches, tags and configuration live here.
    func commonDirectory() async throws -> URL {
        let path = try await git("rev-parse", "--path-format=absolute", "--git-common-dir").trimmedString
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// The message git prepared for the merge in progress, without its comments.
    func mergeMessage() async -> String? {
        guard let folder = try? await gitDirectory(),
              let text = try? String(contentsOf: folder.appendingPathComponent("MERGE_MSG"), encoding: .utf8) else { return nil }
        return text.split(separator: "\n", omittingEmptySubsequences: false).filter { !$0.hasPrefix("#") }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func history(of path: String, at hash: String?) async throws -> [FileHistoryEntry] {
        let arguments = ["log", "--follow", "-z", "-n", "500", "-m", "--first-parent", "--name-status",
                         "--format=%x1e\(GitParser.logFormat)"] + (hash.map { [$0] } ?? []) + ["--", path]
        return GitParser.fileHistory(try await GitRunner.run(arguments, in: root))
    }

    /// Without a commit, blames the working tree so uncommitted lines show up too.
    func blame(_ path: String, at hash: String?) async throws -> [BlameLine] {
        let arguments = ["blame", "--porcelain"] + (hash.map { [$0] } ?? []) + ["--", path]
        return GitParser.blame(try await GitRunner.run(arguments, in: root))
    }

    func references(remotes: [String]) async throws -> References {
        GitParser.references(try await referenceData(), remotes: remotes)
    }

    /// Read apart because only its interpretation depends on the remotes.
    func referenceData() async throws -> Data {
        try await git("for-each-ref", "--format=\(GitParser.refFormat)", "refs/heads", "refs/remotes", "refs/tags")
    }

    func log(includeHead: Bool, limit: Int, visibility: RefVisibility = RefVisibility()) async throws -> [Commit] {
        var arguments = ["log", "-z", "--date-order", "--format=\(GitParser.logFormat)", "-n", "\(limit)"]
        if visibility.solo.isEmpty {
            for (option, prefix) in [("--branches", "refs/heads/"), ("--remotes", "refs/remotes/"), ("--tags", "refs/tags/")] {
                // Each --exclude applies only to the next ref option.
                arguments += visibility.hidden.sorted().compactMap { $0.dropping(prefix: prefix).map { "--exclude=\($0)" } }
                arguments.append(option)
            }
            if includeHead { arguments.append("HEAD") }
        } else {
            arguments += visibility.solo.sorted()
        }
        arguments.append("--")
        return GitParser.commits(try await GitRunner.run(arguments, in: root))
    }

    func stashes() async throws -> [Stash] {
        GitParser.stashes(try await git("stash", "list", "-z", "--format=%H%x1f%gs"))
    }

    func detail(_ hash: String) async throws -> CommitDetail {
        async let text = git("show", "-s", "--format=\(GitParser.logFormat)%x00%B", hash)
        async let files = git("show", "-m", "--first-parent", "--format=", "--name-status", "-M", "-z", hash)
        let parts = try await text.split(separator: 0, maxSplits: 1, omittingEmptySubsequences: false)
        guard let commit = GitParser.commits(Data(parts[0])).first else {
            throw GitError(command: "git show", message: tr("No se pudo leer el commit \(hash)"))
        }
        return try await CommitDetail(commit: commit, message: parts.count > 1 ? Data(parts[1]).trimmedString : commit.subject,
                                      files: GitParser.nameStatus(files))
    }

    func pendingOperation() async throws -> PendingOperation? {
        let path = try await gitDirectory().path
        let markers: [(String, PendingOperation)] = [
            ("rebase-merge", .rebase), ("rebase-apply", .rebase), ("MERGE_HEAD", .merge),
            ("CHERRY_PICK_HEAD", .cherryPick), ("REVERT_HEAD", .revert), ("BISECT_START", .bisect),
        ]
        return markers.first { FileManager.default.fileExists(atPath: "\(path)/\($0.0)") }?.1
    }

    func diff(_ selection: FileSelection, options diffOptions: DiffOptions = DiffOptions()) async throws -> FileDiff {
        let options = ["--no-color", "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/", "-M",
                       "-U\(diffOptions.contextLines)"] + (diffOptions.ignoresWhitespace ? ["-w"] : [])
        let file = selection.file
        var codes: Set<Int32> = [0]
        let arguments: [String]
        switch selection.source {
        case .unstaged where file.kind == .untracked:
            codes = [0, 1] // --no-index reports "files differ" through the exit code.
            arguments = ["diff", "--no-index"] + options + ["--", "/dev/null", file.path]
        case .unstaged where file.kind == .conflicted:
            arguments = ["diff", "--ours"] + options + ["--", file.path]
        case .unstaged:
            arguments = ["diff"] + options + ["--"] + file.allPaths
        case .staged:
            arguments = ["diff", "--cached"] + options + ["--"] + file.allPaths
        case .files(let left, let right):
            codes = [0, 1]
            arguments = ["diff", "--no-index"] + options + ["--", left.path, right.path]
        case .range(let base, let head):
            arguments = ["diff"] + options + [base, head, "--"] + file.allPaths
        case .commit(let hash):
            arguments = ["show", "-m", "--first-parent", "--format="] + options + [hash, "--"] + file.allPaths
        }
        let data = try await GitRunner.run(arguments, in: root, acceptedCodes: codes, outputLimit: FileDiff.sizeLimit)
        return data.count < FileDiff.sizeLimit ? FileDiff(data) : .tooLarge
    }

    // MARK: Comparing

    func resolve(_ ref: String) async throws -> String {
        try await git("rev-parse", "--verify", "--end-of-options", "\(ref)^{commit}").trimmedString
    }

    func mergeBase(_ a: String, _ b: String) async throws -> String { try await git("merge-base", a, b).trimmedString }

    func changedFiles(from base: String, to head: String) async throws -> [FileChange] {
        GitParser.nameStatus(try await git("diff", "--name-status", "-M", "-z", base, head))
    }

    /// Files that would conflict when merging the two commits. Touches neither the index nor the working tree.
    func conflictingFiles(_ ours: String, _ theirs: String) async throws -> [String] {
        let output = try await GitRunner.run(
            ["merge-tree", "--write-tree", "--name-only", "--no-messages", "-z", ours, theirs],
            in: root, acceptedCodes: [0, 1])
        return output.fields(separatedBy: 0).dropFirst().filter { !$0.isEmpty }
    }

    /// Downloads a pull request, including those from forks, without creating a branch.
    /// `address` is where the branch lives when it is not in `remote`.
    func fetchPullRequest(_ number: Int, ref: String, address: String?, base: String, from remote: String) async throws {
        try await GitRunner.run(["fetch", "--progress", "--no-tags", address ?? remote, "+\(ref):refs/votkraken/pr/\(number)"],
                                in: root, onProgress: onProgress)
        try await git("fetch", "--progress", remote, "+refs/heads/\(base):refs/remotes/\(remote)/\(base)")
    }

    // MARK: Codemap

    /// Tracked files and new ones that are not ignored.
    func projectFiles() async throws -> [String] {
        try await git("ls-files", "-z", "--cached", "--others", "--exclude-standard").fields(separatedBy: 0).filter { !$0.isEmpty }
    }

    func fileActivity(days: Int) async throws -> [String: Int] {
        guard try await status().headHash != nil else { return [:] }
        let output = try await git("log", "--no-merges", "--format=", "--name-only", "-z", "-n", "5000", "--since=\(days).days")
        return output.fields(separatedBy: 0).reduce(into: [:]) { counts, path in
            if !path.isEmpty { counts[path, default: 0] += 1 }
        }
    }

    // MARK: Staging

    func stage(_ files: [FileChange]) async throws {
        try await onPaths(["add", "-A"], files.flatMap(\.allPaths))
    }

    func unstage(_ files: [FileChange], hasHead: Bool) async throws {
        let command = hasHead ? ["restore", "--staged"] : ["rm", "--cached", "-q", "-f"]
        try await onPaths(command, files.flatMap(\.allPaths))
    }

    /// Paths go through stdin: thousands of them do not fit in a command line.
    private func onPaths(_ command: [String], _ paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        try await GitRunner.run(command + ["--pathspec-from-file=-", "--pathspec-file-nul"], in: root,
                                input: Data(paths.joined(separator: "\0").utf8))
    }

    /// Restores tracked files from the index and moves untracked files to the Trash.
    func discard(_ file: FileChange) async throws {
        if file.kind == .untracked {
            try FileManager.default.trashItem(at: root.appendingPathComponent(file.path), resultingItemURL: nil)
        } else {
            try await git("restore", "--", file.path)
        }
    }

    func applyToIndex(_ patch: Data, reverse: Bool) async throws {
        let arguments = ["apply", "--cached", "--whitespace=nowarn"] + (reverse ? ["--reverse"] : []) + ["-"]
        try await GitRunner.run(arguments, in: root, input: patch)
    }

    /// Undoes part of an unstaged diff in the working tree.
    func discardFromWorkingTree(_ patch: Data) async throws {
        try await git("apply", "--reverse", "--whitespace=nowarn", "-", input: patch)
    }

    // MARK: Conflicts

    /// Resolves the whole file with one side of the merge and stages it.
    func resolve(_ file: FileChange, using side: ConflictSide) async throws {
        // "DU": deleted by us. "UD": deleted by them. Taking that side means removing the file.
        let code = Array(file.conflictCode ?? "UU")
        if code[side == .ours ? 0 : 1] == "D" {
            try await git("rm", "-q", "-f", "--", file.path)
        } else {
            try await git("checkout", side == .ours ? "--ours" : "--theirs", "--", file.path)
            try await git("add", "--", file.path)
        }
    }

    func readFile(_ path: String) throws -> Data { try Data(contentsOf: url(path)) }

    /// Files outside the repository have the whole path.
    func url(_ path: String) -> URL { path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appendingPathComponent(path) }

    /// In place, to keep the file's permissions. Never through a symbolic link of the repository, which may lead to any file of the user.
    func overwrite(_ path: String, with data: Data) throws {
        let file = url(path)
        if !path.hasPrefix("/") {
            let folder = file.deletingLastPathComponent().resolvingSymlinksInPath().path, top = root.resolvingSymlinksInPath().path
            guard folder == top || folder.hasPrefix(top + "/") else { throw Self.linkError(path) }
        }
        let descriptor = Darwin.open(file.path, O_WRONLY | O_NOFOLLOW)
        guard descriptor >= 0 else {
            throw errno == ELOOP ? Self.linkError(path) : POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: data)
        try handle.close()
    }

    private static func linkError(_ path: String) -> GitError {
        GitError(command: "", message: tr("«\(path)» pasa por un enlace simbólico, así que no se escribe en él."))
    }

    func writeResolved(_ data: Data, to path: String) async throws {
        try overwrite(path, with: data)
        try await git("add", "--", path)
    }

    func commit(message: String, amend: Bool) async throws {
        try await GitRunner.run(["commit", "-F", "-"] + (amend ? ["--amend"] : []),
                                in: root, input: Data(message.utf8))
    }

    // MARK: Branches and history

    func switchTo(branch: String) async throws { try await git("switch", branch) }
    func switchTracking(_ branch: RemoteBranch) async throws { try await git("switch", "--track", branch.fullName) }
    func switchDetached(_ hash: String) async throws { try await git("switch", "--detach", hash) }

    func createBranch(_ name: String, at start: String?) async throws {
        try await GitRunner.run(["switch", "-c", name] + (start.map { [$0] } ?? []), in: root)
    }

    func deleteBranch(_ name: String) async throws { try await git("branch", "-D", "--", name) }
    func createTag(_ name: String, at hash: String) async throws { try await git("tag", "--", name, hash) }
    func renameBranch(_ name: String, to newName: String) async throws {
        try await git("branch", "-m", "--", name, newName)
    }

    /// Moves the current branch without touching uncommitted work; git refuses if it would.
    func moveHead(to hash: String, keepingIndex: Bool) async throws {
        try await git("reset", keepingIndex ? "--soft" : "--keep", hash)
    }

    /// Moves a branch that is not checked out. Git refuses if it is no longer at `current`.
    func moveBranch(_ name: String, to hash: String, from current: String) async throws {
        try await git("update-ref", "-m", "votkraken: undo", "refs/heads/\(name)", hash, current)
    }

    /// Commits from HEAD back to `hash`, oldest first. Fails when a merge makes the range non-linear.
    func rebaseSteps(from hash: String) async throws -> [RebaseStep] {
        let isRoot = try await git("rev-list", "--parents", "-n", "1", hash).trimmedString.split(separator: " ").count == 1
        let revisions = isRoot ? "HEAD" : "\(hash)^..HEAD"
        let commits = GitParser.commits(try await git("log", "-z", "--topo-order", "--reverse",
                                                      "--format=\(GitParser.logFormat)", revisions))
        let messages = try await git("log", "-z", "--topo-order", "--reverse", "--format=%B", revisions)
            .fields(separatedBy: 0)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard commits.first?.hash == hash, messages.count >= commits.count,
              commits.allSatisfy({ $0.parents.count <= 1 }) else {
            throw GitError(command: "git rebase -i",
                           message: tr("El rebase interactivo necesita un tramo lineal de la rama actual, sin merges."))
        }
        return zip(commits, messages).map { RebaseStep(commit: $0, message: $1) }
    }

    func rebaseInteractively(_ steps: [RebaseStep], originalFirst: Commit) async throws {
        // Files live in the git directory because a rebase stopped by a conflict reads them later.
        let folder = try await gitDirectory().appendingPathComponent("votkraken-rebase", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        // The list replaces the one git writes, so the branches along the way have to be in it.
        let branches = Self.updateRefs.isEmpty ? [:] : try await branchesByCommit()
        var todo = "", waiting: [String] = []
        for (index, step) in steps.enumerated() {
            // They point to the joined commit, not to its first half.
            if step.action != .squash, step.action != .fixup { todo += waiting.joined(); waiting = [] }
            defer { if step.carriesRefs { waiting += (branches[step.origin] ?? []).map { "update-ref \($0)\n" } } }
            guard step.action == .reword else {
                todo += "\(step.action.rawValue) \(step.commit.hash)\n"
                continue
            }
            let file = folder.appendingPathComponent("message-\(index)")
            try Data(step.message.utf8).write(to: file)
            todo += "pick \(step.commit.hash)\nexec git commit --amend -F \(Self.shellQuoted(file.path))\n"
        }
        todo += waiting.joined()
        let todoFile = folder.appendingPathComponent("todo")
        try Data(todo.utf8).write(to: todoFile)
        let base = originalFirst.parents.first ?? "--root"
        try await GitRunner.run(["rebase", "-i", "--no-autosquash"] + Self.updateRefs + [base], in: root,
                                extraEnvironment: ["GIT_SEQUENCE_EDITOR": "cp \(Self.shellQuoted(todoFile.path))"],
                                onProgress: onProgress)
    }

    /// Local branches that are not checked out anywhere, by the commit they point to.
    private func branchesByCommit() async throws -> [String: [String]] {
        let lines = try await git("for-each-ref", "--format=%(objectname)%00%(refname)%00%(worktreepath)", "refs/heads").fields(separatedBy: 0x0a)
        return lines.reduce(into: [:]) { result, line in
            let fields = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            if fields.count == 3, fields[2].isEmpty { result[fields[0], default: []].append(fields[1]) }
        }
    }

    private static func shellQuoted(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    func deleteTag(_ name: String) async throws { try await git("tag", "-d", "--", name) }
    /// A squash leaves the changes staged; the commit is up to the user.
    func merge(_ ref: String, mode: MergeMode = .configured) async throws {
        try await GitRunner.run(["merge"] + mode.arguments + [ref], in: root)
    }

    /// Proposed text for the commit that joins everything `ref` adds to HEAD, or `nil` when it adds nothing.
    func squashMessage(_ ref: String) async throws -> String? {
        let messages = try await run("log", "-z", "-n", "50", "--reverse", "--no-merges", "--format=%B", "HEAD..\(ref)", "--").fields(separatedBy: 0)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard messages.count > 1 else { return messages.first }
        return tr("Fusiona \(ref)") + "\n\n" + messages.map { "- " + $0.prefix { $0 != "\n" } }.joined(separator: "\n")
    }
    func rebase(onto ref: String) async throws { try await GitRunner.run(["rebase"] + Self.updateRefs + [ref], in: root, onProgress: onProgress) }

    static let updateRefsKey = "rebaseUpdateRefs"
    /// Moves the other local branches that point to commits being rewritten.
    private static var updateRefs: [String] { UserDefaults.standard.bool(forKey: updateRefsKey) ? ["--update-refs"] : [] }

    func cherryPick(_ hash: String) async throws { try await git("cherry-pick", hash) }
    func revert(_ hash: String) async throws { try await git("revert", "--no-edit", hash) }
    func reset(to hash: String, mode: ResetMode) async throws { try await git("reset", "--\(mode.rawValue)", hash) }

    func continueOperation(_ operation: PendingOperation) async throws {
        try await git(operation.rawValue, "--continue")
    }

    func abortOperation(_ operation: PendingOperation) async throws {
        try await git(operation.rawValue, "--abort")
    }

    // MARK: Remotes

    func fetch() async throws { try await git("fetch", "--progress", "--all", "--prune") }

    /// With `autostash`, uncommitted changes are set aside and brought back afterwards.
    func pull(_ mode: PullMode, autostash: Bool = false) async throws {
        let options = switch mode {
        case .merge: ["--no-rebase", "--ff", "--no-edit"]
        case .fastForwardOnly: ["--ff-only"]
        case .rebase: ["--rebase"]
        }
        try await GitRunner.run(["pull", "--progress"] + options + (autostash ? ["--autostash"] : []), in: root, onProgress: onProgress)
    }

    func push() async throws { try await git("push", "--progress") }

    /// Overwrites the remote branch only if it has nothing that this one never had. The lease alone would accept
    /// other people's commits as soon as a fetch, even an automatic one, brings them.
    func forcePush() async throws { try await git("push", "--progress", "--force-with-lease", "--force-if-includes") }
    func push(_ tag: Tag, to remote: String) async throws {
        try await git("push", "--progress", remote, "refs/tags/\(tag.name)")
    }
    func delete(_ branch: RemoteBranch) async throws {
        try await git("push", branch.remote, ":refs/heads/\(branch.name)")
    }
    func addRemote(_ remote: Remote) async throws {
        try await git("remote", "add", "--", remote.name, remote.address)
    }
    func updateRemote(_ remote: Remote) async throws {
        try await git("remote", "set-url", "--", remote.name, remote.address)
    }
    func removeRemote(_ name: String) async throws { try await git("remote", "remove", name) }
    func push(branch: String, settingUpstreamOn remote: String) async throws {
        try await git("push", "--progress", "-u", remote, branch)
    }

    // MARK: Stash

    func stash(message: String = "") async throws {
        let name = message.isEmpty ? [] : ["-m", message]
        try await GitRunner.run(["stash", "push", "--include-untracked"] + name, in: root)
    }
    func applyStash(_ stash: Stash) async throws { try await git("stash", "apply", stash.hash) }

    func popStash(_ stash: Stash) async throws {
        try await verify(stash)
        try await git("stash", "pop", stash.ref)
    }

    func dropStash(_ stash: Stash) async throws {
        try await verify(stash)
        try await git("stash", "drop", stash.ref)
    }

    /// Stash positions shift when another tool edits the list; never act on the wrong one.
    private func verify(_ stash: Stash) async throws {
        guard try await git("rev-parse", stash.ref).trimmedString == stash.hash else {
            throw GitError(command: "git stash", message: tr("La lista de stashes ha cambiado. Actualiza y repite la acción."))
        }
    }
}
