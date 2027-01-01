import Foundation

/// Typed git operations for one repository.
struct GitClient: Sendable {
    let root: URL
    /// Receives git's progress lines, e.g. "Receiving objects: 42% (420/1000)".
    var onProgress: (@Sendable (String) -> Void)?

    /// Resolves any folder inside a working tree to its repository root.
    static func open(_ folder: URL) async throws -> GitClient {
        let path = try await GitRunner.run(["rev-parse", "--show-toplevel"], in: folder)
        return GitClient(root: URL(fileURLWithPath: path.firstLine, isDirectory: true))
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

    /// After a clone or a checkout git does not trust the dates of the files, and reads them all again every time until
    /// somebody lets it write down that they have not changed. With `savingChecks` it may: once is enough. The rest of
    /// the times it does not, because the lock would get in the way of a command in a terminal.
    func status(savingChecks: Bool = false) async throws -> WorkingTreeStatus {
        GitParser.status(try await GitRunner.run(["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"], in: root,
                                                 extraEnvironment: savingChecks ? ["GIT_OPTIONAL_LOCKS": "1"] : [:]))
    }

    /// Branch and whether there are changes. New folders count as one, which is quicker in big repositories.
    func quickStatus() async throws -> WorkingTreeStatus {
        GitParser.status(try await git("status", "--porcelain=v2", "--branch", "-z", "--untracked-files=normal"))
    }

    func remotes() async throws -> [Remote] { GitParser.remotes(try await git("remote", "-v")) }

    func gitDirectory() async throws -> URL {
        URL(fileURLWithPath: try await git("rev-parse", "--absolute-git-dir").firstLine, isDirectory: true)
    }

    /// Shared by all worktrees: branches, tags and configuration live here.
    func commonDirectory() async throws -> URL {
        let path = try await git("rev-parse", "--path-format=absolute", "--git-common-dir").firstLine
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
    /// The commits that only changed the format, which many projects list in a file, do not count as authors unless asked.
    func blame(_ path: String, at hash: String?, countingFormatting: Bool = false) async throws -> [BlameLine] {
        func lines(_ options: [String]) async throws -> [BlameLine] {
            GitParser.blame(try await GitRunner.run(["blame", "--porcelain"] + options + (hash.map { [$0] } ?? []) + ["--", path], in: root))
        }
        // Since 2.98 git reads the list on its own, and an empty name makes it forget every one.
        let none = ["--ignore-revs-file="], list = root.appendingPathComponent(".git-blame-ignore-revs")
        if countingFormatting { return try await lines(none) }
        // Never through a link, which may lead to any file of the user.
        guard let isRegular = try? list.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile else { return try await lines([]) }
        guard isRegular else { return try await lines(none) }
        do { return try await lines(["--ignore-revs-file=" + list.path]) } catch is GitError {
            // Git refuses a list with a mistake.
            return try await lines(none)
        }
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
        if let found = markers.first(where: { FileManager.default.fileExists(atPath: "\(path)/\($0.0)") }) { return found.1 }
        // Of several commits, the one with conflicts may have been committed apart. The rest are still waiting.
        let waiting = try? String(contentsOfFile: path + "/sequencer/todo", encoding: .utf8)
        return waiting.flatMap { $0.hasPrefix("pick ") ? .cherryPick : $0.hasPrefix("revert ") ? .revert : nil }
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

    /// Where HEAD and the local branches are right now, without waiting for a refresh.
    func position() async throws -> HeadPosition {
        async let branches = git("for-each-ref", "--format=%(HEAD)%(objectname) %(refname:lstrip=2)", "refs/heads")
        async let head = GitRunner.run(["rev-parse", "--verify", "--quiet", "HEAD"], in: root, acceptedCodes: [0, 1]).trimmedString
        var position = try await HeadPosition(hash: head.isEmpty ? nil : head)
        for line in try await branches.fields(separatedBy: 0x0a) where !line.isEmpty {
            let parts = line.dropFirst().split(separator: " ", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            position.tips[parts[1]] = parts[0]
            if line.hasPrefix("*") { position.branch = parts[1] }
        }
        return position
    }

    // MARK: Comparing

    func resolve(_ ref: String) async throws -> String {
        try await git("rev-parse", "--verify", "--end-of-options", "\(ref)^{commit}").trimmedString
    }

    func mergeBase(_ a: String, _ b: String) async throws -> String { try await git("merge-base", a, b).trimmedString }

    /// Where a pull request starts. Once merged, all of it is already in the base, and comparing them shows nothing.
    /// `known` is where the base was, according to the service.
    func start(of head: String, in base: String, known: String) async throws -> String {
        let fork = try await mergeBase(base, head)
        guard fork == head else { return fork }
        let merges = try await git("rev-list", "--merges", "--parents", "--topo-order", "--reverse", "--ancestry-path", "\(head)..\(base)", "--")
        for line in merges.fields(separatedBy: 0x0a) {
            let hashes = line.split(separator: " ").map(String.init)
            if hashes.count > 2, hashes[2...].contains(head) { return try await mergeBase(hashes[1], head) }
        }
        // Without a merge commit nothing in the history tells it.
        if !known.isEmpty, let old = try? await resolve(known), let start = try? await mergeBase(old, head) { return start }
        return fork
    }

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
        try await GitRunner.run(["fetch", "--progress", "--no-tags", "--", address ?? remote, "+\(ref):refs/votkraken/pr/\(number)"],
                                in: root, onProgress: onProgress)
        try await git("fetch", "--progress", "--", remote, "+refs/heads/\(base):refs/remotes/\(remote)/\(base)")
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
        // "DU": deleted by us. "UD": deleted by them. "AU" and "UA": only one side has it, after two different renames.
        // Taking the side that does not have it means removing the file.
        let code = Array(file.conflictCode ?? "UU")
        let (chosen, other) = side == .ours ? (code[0], code[1]) : (code[1], code[0])
        if chosen == "D" || (chosen == "U" && other == "A") {
            try await git("rm", "-q", "-f", "--", file.path)
        } else {
            try await git("checkout", side == .ours ? "--ours" : "--theirs", "--", file.path)
            try await git("add", "--", file.path)
        }
    }

    /// Brings the markers back, and forgets the resolution git had kept for this conflict.
    func reopenConflict(_ path: String) async throws {
        // It fails when there was none.
        _ = try? await git("rerere", "forget", "--", path)
        try await git("checkout", "--merge", "--", path)
    }

    func readFile(_ path: String) throws -> Data { try Data(contentsOf: url(path)) }

    /// Files outside the repository have the whole path.
    func url(_ path: String) -> URL { path.hasPrefix("/") ? URL(fileURLWithPath: path) : root.appendingPathComponent(path) }

    /// All or nothing: with the disk full, the file stays as it was. Keeps its permissions.
    /// Never through a symbolic link of the repository, which may lead to any file of the user.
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
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        // Another name of the same file would be left with the old contents.
        if info.st_nlink == 1, try replace(file, keepingDetailsOf: descriptor, mode: info.st_mode & 0o7777, with: data) { return }
        let before = try readFile(path)
        do { try Self.write(data, to: handle) } catch {
            try? Self.write(before, to: handle)
            throw error
        }
        try handle.close()
    }

    /// Writes a new file next to it and puts it in its place. Returns false when the folder takes no new files.
    private func replace(_ file: URL, keepingDetailsOf original: Int32, mode: mode_t, with data: Data) throws -> Bool {
        let new = file.deletingLastPathComponent().appendingPathComponent(".votkraken-\(UUID().uuidString)")
        let descriptor = Darwin.open(new.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else {
            if [EACCES, EPERM].contains(errno) { return false }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            // Some network disks keep nothing but the permissions.
            if fcopyfile(original, descriptor, nil, copyfile_flags_t(COPYFILE_METADATA)) != 0 { fchmod(descriptor, mode) }
            try Self.write(data, to: handle)
            // On disk before it takes the place of the other, or a power cut could leave neither.
            try handle.synchronize()
            try handle.close()
            guard rename(new.path, file.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(new.path)
            throw error
        }
        return true
    }

    private static func write(_ data: Data, to handle: FileHandle) throws {
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: data)
    }

    static func linkError(_ path: String) -> GitError {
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
    func switchTracking(_ branch: RemoteBranch) async throws { try await git("switch", "-c", branch.name, "--track", branch.fullRef) }
    func switchDetached(_ hash: String) async throws { try await git("switch", "--detach", hash) }

    func createBranch(_ name: String, at start: String?) async throws {
        try await GitRunner.run(["switch", "-c", name] + (start.map { [$0] } ?? []), in: root)
    }

    func deleteBranch(_ name: String) async throws { try await git("branch", "-D", "--", name) }
    /// With a message, the tag also keeps who made it and when.
    func createTag(_ name: String, at hash: String, message: String = "") async throws {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard message.isEmpty else {
            // By default git would take the headings of the notes, "## New", for comments.
            try await GitRunner.run(["tag", "-a", "--cleanup=whitespace", "-F", "-", "--", name, hash], in: root, input: Data(message.utf8))
            return
        }
        // A signed tag needs a message, and git would ask for it in an editor.
        let isSigned = await config("--type=bool", "--get", "tag.gpgsign") == "true"
        try await GitRunner.run(["tag"] + (isSigned ? ["-m", name] : []) + ["--", name, hash], in: root)
    }
    func renameBranch(_ name: String, to newName: String) async throws {
        try await git("branch", "-m", "--", name, newName)
    }

    /// Moves the current branch without touching uncommitted work; git refuses if it would.
    func moveHead(to hash: String, _ way: HeadChange.Way) async throws {
        try await git("reset", "--\(way.rawValue)", hash)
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

    /// With `autostash`, uncommitted changes are set aside and brought back afterwards.
    func rebaseInteractively(_ steps: [RebaseStep], originalFirst: Commit, autostash: Bool = false) async throws {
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
            todo += "pick \(step.commit.hash)\nexec git commit --amend --allow-empty -F \(Self.shellQuoted(file.path))\n"
        }
        todo += waiting.joined()
        let todoFile = folder.appendingPathComponent("todo")
        try Data(todo.utf8).write(to: todoFile)
        let base = originalFirst.parents.first ?? "--root"
        try await GitRunner.run(["rebase", "-i", "--no-autosquash"] + (autostash ? ["--autostash"] : []) + Self.updateRefs + [base], in: root,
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
        // With the whole name, git would write it as such in the message.
        let title = ref.dropping(prefix: "refs/heads/").map { "Merge branch '\($0)'" }
            ?? ref.dropping(prefix: "refs/remotes/").map { "Merge remote-tracking branch '\($0)'" }
        let message = mode == .squash ? nil : title.map { ["-m", $0] }
        try await GitRunner.run(["merge"] + mode.arguments + (message ?? []) + [ref], in: root)
    }

    /// Proposed text for the commit that joins everything `ref` adds to HEAD, or `nil` when it adds nothing.
    func squashMessage(_ ref: String) async throws -> String? {
        let messages = try await run("log", "-z", "-n", "50", "--reverse", "--no-merges", "--format=%B", "HEAD..\(ref)", "--").fields(separatedBy: 0)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard messages.count > 1 else { return messages.first }
        let name = ref.dropping(prefix: "refs/heads/") ?? ref.dropping(prefix: "refs/remotes/") ?? ref
        return tr("Fusiona \(name)") + "\n\n" + messages.map { "- " + $0.prefix { !$0.isNewline } }.joined(separator: "\n")
    }
    func rebase(onto ref: String) async throws { try await GitRunner.run(["rebase"] + Self.updateRefs + [ref], in: root, onProgress: onProgress) }

    static let updateRefsKey = "rebaseUpdateRefs"
    /// Moves the other local branches that point to commits being rewritten.
    private static var updateRefs: [String] { UserDefaults.standard.bool(forKey: updateRefsKey) ? ["--update-refs"] : [] }

    func cherryPick(_ hash: String) async throws { try await git("cherry-pick", hash) }
    func revert(_ hash: String) async throws { try await git("revert", "--no-edit", hash) }
    /// Takes out what the other branch brought.
    func revertMerge(_ hash: String) async throws { try await git("revert", "--no-edit", "-m", "1", hash) }
    func reset(to hash: String, mode: ResetMode) async throws { try await git("reset", "--\(mode.rawValue)", hash) }

    func continueOperation(_ operation: PendingOperation) async throws {
        try await git(operation.rawValue, "--continue")
    }

    /// Leaves out the commit it stopped at and goes on with the rest.
    func skipCommit(_ operation: PendingOperation) async throws {
        try await git(operation.rawValue, "--skip")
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

    /// Where pushing a branch goes: usually the one it follows, unless another remote is set for pushing.
    /// `nil` when it follows none, a local one, or one with another name: a branch made from `origin/main` follows it,
    /// and pushing there would publish the work in `main`. Git only does that when `push.default` says so.
    func pushDestination(of branch: String) async throws -> (remote: String, ref: String)? {
        let format = ["push:remotename", "push:remoteref", "upstream:remotename", "upstream:remoteref"].map { "%(\($0))" }.joined(separator: "%00")
        let f = try await git("for-each-ref", "--count=1", "--format=\(format)", "refs/heads/\(branch)").firstLine
            .split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        guard f.count == 4 else { return nil }
        let remote = f[0].isEmpty ? f[2] : f[0]
        guard !remote.isEmpty, remote != "." else { return nil }
        if !f[1].isEmpty { return (remote, f[1]) }
        let own = "refs/heads/\(branch)"
        guard remote == f[2], !f[3].isEmpty, f[3] != own else { return (remote, own) }
        return switch await config("--get", "push.default")?.lowercased() {
        case "upstream", "tracking": (remote, f[3])
        case "current": (remote, own)
        default: nil
        }
    }

    /// Only this branch, or the current one. Without saying which, git may push all of them, depending on `push.default`.
    private func pushOne(_ branch: String?, _ options: [String] = []) async throws {
        let current = try await git("rev-parse", "--symbolic-full-name", "HEAD").trimmedString.dropping(prefix: "refs/heads/")
        guard let name = branch ?? current, let destination = try await pushDestination(of: name) else {
            // Refuses, and explains why better than we would.
            try await GitRunner.run(["-c", "push.default=simple", "push", "--progress"] + options, in: root, onProgress: onProgress)
            return
        }
        try await GitRunner.run(["push", "--progress"] + options + ["--", destination.remote, "refs/heads/\(name):\(destination.ref)"],
                                in: root, onProgress: onProgress)
    }

    func push(_ branch: String? = nil) async throws { try await pushOne(branch) }

    /// Overwrites the remote branch only if it has nothing that this one never had. The lease alone would accept
    /// other people's commits as soon as a fetch, even an automatic one, brings them.
    func forcePush(_ branch: String? = nil) async throws { try await pushOne(branch, ["--force-with-lease", "--force-if-includes"]) }

    func push(_ tag: Tag, to remote: String) async throws {
        try await git("push", "--progress", "--", remote, "refs/tags/\(tag.name)")
    }
    func delete(_ branch: RemoteBranch) async throws {
        try await git("push", "--", branch.remote, ":refs/heads/\(branch.name)")
    }
    func addRemote(_ remote: Remote) async throws {
        try await git("remote", "add", "--", remote.name, remote.address)
    }
    func updateRemote(_ remote: Remote) async throws {
        try await git("remote", "set-url", "--", remote.name, remote.address)
    }
    func removeRemote(_ name: String) async throws { try await git("remote", "remove", "--", name) }
    func push(branch: String, settingUpstreamOn remote: String) async throws {
        // The whole name, because a tag may have the same one.
        try await git("push", "--progress", "-u", "--", remote, "refs/heads/\(branch):refs/heads/\(branch)")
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
        let kept = try await keep(stash)
        do { try await git("stash", "drop", stash.ref) } catch {
            try? await forget(kept)
            throw error
        }
    }

    /// Stash positions shift when another tool edits the list; never act on the wrong one.
    private func verify(_ stash: Stash) async throws {
        guard try await git("rev-parse", stash.ref).trimmedString == stash.hash else {
            throw GitError(command: "git stash", message: tr("La lista de stashes ha cambiado. Actualiza y repite la acción."))
        }
    }
}
