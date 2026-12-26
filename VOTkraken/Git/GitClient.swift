import Foundation

/// Typed git operations for one repository.
struct GitClient: Sendable {
    let root: URL

    /// Resolves any folder inside a working tree to its repository root.
    static func open(_ folder: URL) async throws -> GitClient {
        let path = try await GitRunner.run(["rev-parse", "--show-toplevel"], in: folder)
        return GitClient(root: URL(fileURLWithPath: path.trimmedString, isDirectory: true))
    }

    static func initialize(_ folder: URL) async throws {
        try await GitRunner.run(["init"], in: folder)
    }

    static func clone(_ address: String, into parent: URL, name: String) async throws -> URL {
        try await GitRunner.run(["clone", "--", address, name], in: parent)
        return parent.appendingPathComponent(name, isDirectory: true)
    }

    @discardableResult
    private func git(_ arguments: String..., input: Data? = nil) async throws -> Data {
        try await GitRunner.run(arguments, in: root, input: input)
    }

    // MARK: Reading

    func status() async throws -> WorkingTreeStatus {
        GitParser.status(try await git("status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"))
    }

    func remotes() async throws -> [String] {
        try await git("remote").fields(separatedBy: 0x0a).filter { !$0.isEmpty }
    }

    func references(remotes: [String]) async throws -> References {
        let data = try await git("for-each-ref", "--format=\(GitParser.refFormat)",
                                 "refs/heads", "refs/remotes", "refs/tags")
        return GitParser.references(data, remotes: remotes)
    }

    func log(includeHead: Bool, limit: Int) async throws -> [Commit] {
        var arguments = ["log", "-z", "--date-order", "--format=\(GitParser.logFormat)", "-n", "\(limit)",
                         "--branches", "--remotes", "--tags"]
        if includeHead { arguments.append("HEAD") }
        arguments.append("--")
        return GitParser.commits(try await GitRunner.run(arguments, in: root))
    }

    func stashes() async throws -> [Stash] {
        GitParser.stashes(try await git("stash", "list", "-z", "--format=%H%x1f%gs"))
    }

    func detail(_ hash: String) async throws -> CommitDetail {
        async let info = git("show", "-s", "-z", "--format=\(GitParser.logFormat)", hash)
        async let message = git("show", "-s", "--format=%B", hash)
        async let files = git("show", "-m", "--first-parent", "--format=", "--name-status", "-M", "-z", hash)
        guard let commit = GitParser.commits(try await info).first else {
            throw GitError(command: "git show", message: "No se pudo leer el commit \(hash)")
        }
        return try await CommitDetail(commit: commit, message: message.trimmedString,
                                      files: GitParser.nameStatus(files))
    }

    func pendingOperation() async throws -> PendingOperation? {
        let path = try await git("rev-parse", "--absolute-git-dir").trimmedString
        let markers: [(String, PendingOperation)] = [
            ("rebase-merge", .rebase), ("rebase-apply", .rebase), ("MERGE_HEAD", .merge),
            ("CHERRY_PICK_HEAD", .cherryPick), ("REVERT_HEAD", .revert),
        ]
        return markers.first { FileManager.default.fileExists(atPath: "\(path)/\($0.0)") }?.1
    }

    func diff(_ selection: FileSelection) async throws -> FileDiff {
        let options = ["--no-color", "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/", "-M"]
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
        case .commit(let hash):
            arguments = ["show", "-m", "--first-parent", "--format="] + options + [hash, "--"] + file.allPaths
        }
        return FileDiff(try await GitRunner.run(arguments, in: root, acceptedCodes: codes))
    }

    // MARK: Staging

    func stage(_ files: [FileChange]) async throws {
        try await GitRunner.run(["add", "-A", "--"] + files.flatMap(\.allPaths), in: root)
    }

    func unstage(_ files: [FileChange], hasHead: Bool) async throws {
        let command = hasHead ? ["restore", "--staged", "--"] : ["rm", "--cached", "-q", "-f", "--"]
        try await GitRunner.run(command + files.flatMap(\.allPaths), in: root)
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
    func deleteTag(_ name: String) async throws { try await git("tag", "-d", "--", name) }
    func merge(_ ref: String) async throws { try await git("merge", "--no-edit", ref) }
    func rebase(onto ref: String) async throws { try await git("rebase", ref) }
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

    func fetch() async throws { try await git("fetch", "--all", "--prune") }

    func pull(_ mode: PullMode) async throws {
        switch mode {
        case .merge: try await git("pull", "--no-rebase", "--ff", "--no-edit")
        case .fastForwardOnly: try await git("pull", "--ff-only")
        case .rebase: try await git("pull", "--rebase")
        }
    }

    func push() async throws { try await git("push") }
    func push(branch: String, settingUpstreamOn remote: String) async throws {
        try await git("push", "-u", remote, branch)
    }

    // MARK: Stash

    func stash() async throws { try await git("stash", "push", "--include-untracked") }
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
            throw GitError(command: "git stash", message: "La lista de stashes ha cambiado. Actualiza y repite la acción.")
        }
    }
}
