import Foundation
import Observation

enum GraphSelection: Hashable {
    case wip
    case commit(String)
}

enum NamePrompt: Identifiable, Hashable {
    case branch(at: String?)
    case tag(at: String)
    case rename(Branch)
    case stash
    var id: Self { self }
}

struct Confirmation {
    let title: String
    let message: String
    let button: String
    let action: @MainActor () async -> Void
}

/// The main sections of a repository.
enum Workspace: String, CaseIterable {
    case graph = "Grafo", codemap = "Codemap", review = "Revisión", pullRequests = "Pull requests"
}

/// How the centre area presents the selected file.
enum FileMode: String, CaseIterable {
    case diff = "Diff", history = "Historial", blame = "Blame"
}

/// A branch dropped onto another one, waiting for the user to choose what to do.
struct BranchDrop: Hashable {
    let source: String
    let target: String
}

/// A change to HEAD that can be undone.
private struct HeadChange {
    let title: String
    let before: WorkingTreeStatus
    let after: WorkingTreeStatus
    /// Commits are undone softly, so their content returns to the index.
    let isCommit: Bool

    var switchedBranch: Bool { before.branch != after.branch }
}

/// A branch or tag chip next to a commit. A local branch and its remote twin share one chip.
struct RefLabel: Identifiable, Hashable {
    let name: String
    var isTag = false
    var isLocal = false
    var isRemote = false
    var isCurrent = false
    var id: String { (isTag ? "tag:" : "branch:") + name }
}

@MainActor @Observable
final class RepositoryStore: Identifiable {
    let client: GitClient
    nonisolated var id: URL { client.root }
    nonisolated var name: String { client.root.lastPathComponent }

    private(set) var graph = GraphLayout()
    private(set) var references = References()
    private(set) var remotes: [Remote] = []
    private(set) var stashes: [Stash] = []
    private(set) var status = WorkingTreeStatus()
    private(set) var operation: PendingOperation?
    private(set) var labels: [String: [RefLabel]] = [:]
    private(set) var canLoadMore = false
    private(set) var hasLoaded = false

    private(set) var selection: GraphSelection?
    private(set) var detail: CommitDetail?
    private(set) var selectedFile: FileSelection?
    private(set) var diff: FileDiff?
    private(set) var fileMode = FileMode.diff
    private(set) var history: [FileHistoryEntry]?
    private(set) var blame: [BlameLine]?

    /// Description of the running command, or `nil` when idle.
    private(set) var activity: String?
    /// Last progress line printed by git.
    private(set) var progress: String?
    var errorMessage: String?
    var rebaseSteps: [RebaseStep]?
    var branchDrop: BranchDrop?
    var prompt: NamePrompt?
    var confirmation: Confirmation?
    var commitMessage = ""
    var isAmending = false
    var showsPalette = false

    private(set) var workspace = Workspace.graph
    private(set) var visibility: RefVisibility
    /// Files that would conflict if the current branch were merged with the default one.
    private(set) var predictedConflicts: [String] = []
    private var conflictCheck: [String] = []

    private(set) var codemap: Codemap?
    private(set) var isBuildingCodemap = false
    private(set) var codemapNotes: [String: String] = [:]

    private(set) var review: ReviewTarget?
    private(set) var reviewFiles: [FileChange] = []
    private(set) var draft = ReviewDraft()
    private var gitDirectory: URL?

    private(set) var pullRequests: [PullRequest]?
    private(set) var checks: [Int: [CheckRun]] = [:]
    private(set) var pullRequestError: String?

    private var undoStack: [HeadChange] = []
    private var redoStack: [HeadChange] = []

    private var runningTask: Task<Void, Error>?
    private var watcher: RepositoryWatcher?
    private var autoRefresh: Task<Void, Never>?
    private var needsAutoRefresh = false
    private var limit = 1500
    private var refreshGeneration = 0

    init(client: GitClient) {
        self.client = client
        visibility = UserDefaults.standard.data(forKey: "visibility:" + client.root.path)
            .flatMap { try? JSONDecoder().decode(RefVisibility.self, from: $0) } ?? RefVisibility()
    }

    var currentBranch: Branch? { references.branches.first(where: \.isCurrent) }
    var isBusy: Bool { activity != nil }

    var canCommit: Bool {
        !isBusy && !status.hasConflicts && (operation == nil || operation == .merge)
            && !commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!status.staged.isEmpty || isAmending || operation == .merge)
    }

    // MARK: Loading

    func startWatching() async {
        guard watcher == nil else { return }
        // Linked worktrees keep their git directory elsewhere.
        let gitDirectory = try? await client.gitDirectory()
        let paths = Set([client.root.path, gitDirectory?.path].compactMap { $0 })
        watcher = RepositoryWatcher(paths: Array(paths)) { [weak self] in
            Task { @MainActor in self?.filesChanged() }
        }
    }

    func stopWatching() {
        watcher?.stop()
        watcher = nil
    }

    /// Coalesces bursts, such as a build writing thousands of files, into one refresh per second.
    private func filesChanged() {
        needsAutoRefresh = true
        guard autoRefresh == nil else { return }
        autoRefresh = Task {
            while needsAutoRefresh {
                needsAutoRefresh = false
                if !isBusy { await refresh(reportingErrors: false) }
                try? await Task.sleep(for: .seconds(1))
            }
            autoRefresh = nil
        }
    }

    func refresh(reportingErrors: Bool = true) async {
        refreshGeneration += 1
        let generation = refreshGeneration
        do {
            async let statusTask = client.status()
            async let remotesTask = client.remotes()
            async let stashesTask = client.stashes()
            async let operationTask = client.pendingOperation()
            let status = try await statusTask
            let remotes = try await remotesTask
            let references = try await client.references(remotes: remotes.map(\.name))
            // Forget refs that no longer exist; git would fail on them.
            let names = references.fullNames
            let visibility = RefVisibility(hidden: visibility.hidden.intersection(names),
                                           solo: visibility.solo.intersection(names))
            let commits = try await client.log(includeHead: status.headHash != nil, limit: limit, visibility: visibility)
            let graph = await Self.layout(commits, status: status)
            let (stashes, operation) = try await (stashesTask, operationTask)

            // A newer refresh started meanwhile; its result wins.
            guard generation == refreshGeneration else { return }
            // Assign only what changed: automatic refreshes are frequent and views redraw on every write.
            if self.status != status { self.status = status }
            if self.remotes != remotes { self.remotes = remotes }
            if self.references != references {
                self.references = references
                labels = Self.labels(references)
            }
            if self.stashes != stashes { self.stashes = stashes }
            if self.operation != operation { self.operation = operation }
            if self.graph != graph { self.graph = graph }
            canLoadMore = commits.count == limit
            hasLoaded = true
            await reconcileSelection()
            await predictConflicts()
        } catch {
            guard generation == refreshGeneration else { return }
            hasLoaded = true
            if reportingErrors { errorMessage = error.localizedDescription }
        }
    }

    /// Runs only when one of the two tips has moved.
    private func predictConflicts() async {
        guard let head = status.headHash, let target = references.defaultBranch, operation == nil,
              let other = references.branches.first(where: { $0.name == target })?.hash
                ?? references.remoteBranches.first(where: { $0.fullName == target })?.hash,
              other != head else {
            predictedConflicts = []
            conflictCheck = []
            return
        }
        guard conflictCheck != [head, other] else { return }
        conflictCheck = [head, other]
        let files = (try? await client.conflictingFiles(head, other)) ?? []
        if conflictCheck == [head, other] { predictedConflicts = files }
    }

    // MARK: Graph filters

    func toggleHidden(_ ref: String) async {
        visibility.hidden.formSymmetricDifference([ref])
        visibility.solo.remove(ref)
        await saveVisibility()
    }

    func toggleSolo(_ ref: String) async {
        visibility.solo.formSymmetricDifference([ref])
        visibility.hidden.remove(ref)
        await saveVisibility()
    }

    func showAllRefs() async {
        visibility = RefVisibility()
        await saveVisibility()
    }

    private func saveVisibility() async {
        UserDefaults.standard.set(try? JSONEncoder().encode(visibility), forKey: "visibility:" + client.root.path)
        await refresh()
    }

    func isShown(_ ref: String) -> Bool {
        visibility.solo.isEmpty ? !visibility.hidden.contains(ref) : visibility.solo.contains(ref)
    }

    func loadMore() async {
        limit += 1500
        await refresh()
    }

    private nonisolated static func layout(_ commits: [Commit], status: WorkingTreeStatus) async -> GraphLayout {
        guard !status.isClean else { return GraphLayout(commits) }
        // With branches filtered out, HEAD may not be on screen; do not draw a line to nowhere.
        let head = status.headHash.flatMap { hash in commits.contains { $0.hash == hash } ? hash : nil }
        let wip = Commit(hash: Commit.wipHash, parents: head.map { [$0] } ?? [],
                         author: "", email: "", date: .distantPast, subject: "")
        return GraphLayout([wip] + commits)
    }

    static func labels(_ references: References) -> [String: [RefLabel]] {
        var result: [String: [RefLabel]] = [:]
        for branch in references.branches {
            result[branch.hash, default: []].append(
                RefLabel(name: branch.name, isLocal: true, isCurrent: branch.isCurrent))
        }
        for branch in references.remoteBranches {
            if let index = result[branch.hash]?.firstIndex(where: { $0.isLocal && $0.name == branch.name }) {
                result[branch.hash]![index].isRemote = true
            } else {
                result[branch.hash, default: []].append(RefLabel(name: branch.fullName, isRemote: true))
            }
        }
        for tag in references.tags {
            result[tag.hash, default: []].append(RefLabel(name: tag.name, isTag: true))
        }
        return result.mapValues { labels in
            labels.filter(\.isCurrent) + labels.filter { !$0.isCurrent }
        }
    }

    /// Keeps the selection valid after the repository changes underneath it.
    private func reconcileSelection() async {
        if selection == nil || (selection == .wip && status.isClean) {
            if status.isClean, let head = status.headHash {
                await select(.commit(head))
            } else {
                await select(.wip)
            }
            return
        }
        guard selection == .wip, let current = selectedFile,
              current.source == .staged || current.source == .unstaged else { return }
        let files = current.source == .staged ? status.staged : status.unstaged
        if let file = files.first(where: { $0.path == current.file.path }) {
            let updated = FileSelection(file: file, source: current.source)
            if updated == current { await reloadDiff(reportingErrors: false) } else { await show(updated) }
        } else {
            closeDiff()
        }
    }

    // MARK: Selection

    func select(_ newSelection: GraphSelection) async {
        closeDiff()
        guard newSelection != selection || detail == nil else { return }
        selection = newSelection
        detail = nil
        guard case .commit(let hash) = newSelection else { return }
        do {
            let loaded = try await client.detail(hash)
            if selection == newSelection { detail = loaded }
        } catch {
            if selection == newSelection { errorMessage = error.localizedDescription }
        }
    }

    func moveSelection(by offset: Int) async {
        guard let selection, let index = graph.rows.firstIndex(where: { Self.selection(for: $0.commit) == selection })
        else { return }
        let target = index + offset
        if graph.rows.indices.contains(target) { await select(Self.selection(for: graph.rows[target].commit)) }
    }

    static func selection(for commit: Commit) -> GraphSelection {
        commit.isWIP ? .wip : .commit(commit.hash)
    }

    func show(_ file: FileSelection) async {
        selectedFile = file
        fileMode = .diff
        diff = nil
        history = nil
        blame = nil
        await reloadDiff(reportingErrors: true)
    }

    private func reloadDiff(reportingErrors: Bool) async {
        guard let file = selectedFile else { return }
        do {
            let loaded = try await client.diff(file)
            // Replacing an identical diff would clear the user's line selection.
            if selectedFile == file, diff != loaded { diff = loaded }
        } catch {
            if selectedFile == file, reportingErrors {
                closeDiff()
                errorMessage = error.localizedDescription
            }
        }
    }

    func setFileMode(_ mode: FileMode) async {
        guard let selection = selectedFile else { return }
        fileMode = mode
        var hash: String?
        switch selection.source {
        case .commit(let commit), .range(_, let commit): hash = commit
        case .staged, .unstaged: break
        }
        do {
            switch mode {
            case .diff: break
            case .history where history == nil:
                let loaded = try await client.history(of: selection.file.path, at: hash)
                if selectedFile == selection { history = loaded }
            case .blame where blame == nil:
                let loaded = try await client.blame(selection.file.path, at: hash)
                if selectedFile == selection { blame = loaded }
            default: break
            }
        } catch {
            guard selectedFile == selection else { return }
            fileMode = .diff
            errorMessage = error.localizedDescription
        }
    }

    /// Opens a commit from the history or blame views with the file already on screen.
    func open(_ entry: FileHistoryEntry) async {
        workspace = .graph
        await select(.commit(entry.commit.hash))
        await show(FileSelection(file: entry.file, source: .commit(entry.commit.hash)))
    }

    func closeDiff() {
        selectedFile = nil
        diff = nil
        history = nil
        blame = nil
    }

    // MARK: Workspaces

    func setWorkspace(_ workspace: Workspace) async {
        closeDiff()
        self.workspace = workspace
        switch workspace {
        case .graph: break
        case .codemap: if codemap == nil { await buildCodemap() }
        case .review: break
        case .pullRequests: if pullRequests == nil { await loadPullRequests() }
        }
    }

    func showInGraph(_ hash: String) async {
        workspace = .graph
        await select(.commit(hash))
    }

    func buildCodemap() async {
        guard !isBuildingCodemap else { return }
        isBuildingCodemap = true
        defer { isBuildingCodemap = false }
        do {
            codemapNotes = CodemapNotes.load(try await client.gitDirectory())
            codemap = try await Codemap.build(client)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func setCodemapNote(_ note: String, for path: String) async {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        codemapNotes[path] = text.isEmpty ? nil : text
        do {
            try CodemapNotes.save(codemapNotes, in: try await client.gitDirectory())
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Review

    func startReview(base: String, head: String, pullRequest: PullRequest? = nil) async {
        do {
            let headHash = try await client.resolve(head)
            let mergeBase = try await client.mergeBase(base, headHash)
            let files = try await client.changedFiles(from: mergeBase, to: headHash)
            let directory = try await client.gitDirectory()
            let target = ReviewTarget(title: pullRequest.map { "#\($0.number) \($0.title)" } ?? head,
                                      baseName: base, headName: pullRequest?.head.ref ?? head,
                                      mergeBase: mergeBase, headHash: headHash, pullRequest: pullRequest)
            var draft = ReviewStorage.load(directory)[target.key] ?? ReviewDraft()
            if draft.viewedHash != headHash {
                draft.viewed = []
                draft.viewedHash = headHash
            }
            closeDiff()
            gitDirectory = directory
            review = target
            reviewFiles = files
            self.draft = draft
            workspace = .review
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func endReview() {
        closeDiff()
        review = nil
        reviewFiles = []
        draft = ReviewDraft()
    }

    func addComment(_ body: String, path: String, line: Int, side: ReviewComment.Side) {
        draft.comments.append(ReviewComment(path: path, line: line, side: side, body: body))
        saveDraft()
    }

    func deleteComment(_ id: UUID) {
        draft.comments.removeAll { $0.id == id }
        saveDraft()
    }

    func toggleViewed(_ path: String) {
        draft.viewed.formSymmetricDifference([path])
        saveDraft()
    }

    private func saveDraft() {
        guard let review, let gitDirectory else { return }
        do {
            try ReviewStorage.save(draft, key: review.key, in: gitDirectory)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: GitHub

    var gitHubRemote: (remote: Remote, repository: GitHubRepository)? {
        // In forks, pull requests live in the upstream repository.
        let ordered = remotes.filter { $0.name == "upstream" } + remotes.filter { $0.name == "origin" } + remotes
        for remote in ordered {
            if let repository = GitHubRepository(address: remote.address) { return (remote, repository) }
        }
        return nil
    }

    private var gitHub: GitHubClient? {
        gitHubRemote.map { GitHubClient(repository: $0.repository, token: TokenStore.read()) }
    }

    func loadPullRequests() async {
        guard let gitHub else { return }
        pullRequestError = nil
        do {
            let loaded = try await gitHub.pullRequests()
            pullRequests = loaded
            checks = [:]
            await withTaskGroup(of: (Int, [CheckRun]?).self) { group in
                for pull in loaded.prefix(15) {
                    group.addTask { (pull.number, try? await gitHub.checks(for: pull.head.sha)) }
                }
                for await (number, runs) in group { checks[number] = runs }
            }
        } catch {
            pullRequestError = error.localizedDescription
        }
    }

    func review(_ pull: PullRequest) async {
        guard let remote = gitHubRemote?.remote.name else { return }
        if await perform("Descargando #\(pull.number)", recordsUndo: false, {
            try await $0.fetchPullRequest(pull.number, base: pull.base.ref, from: remote)
        }) {
            await startReview(base: "\(remote)/\(pull.base.ref)", head: "refs/votkraken/pr/\(pull.number)", pullRequest: pull)
        }
    }

    func submitReview(_ verdict: ReviewVerdict, body: String) async -> Bool {
        guard let gitHub, let review, let pull = review.pullRequest else { return false }
        do {
            try await gitHub.submitReview(pull.number, commit: review.headHash, verdict: verdict, body: body,
                                          comments: draft.comments)
            draft.comments = []
            saveDraft()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func createPullRequest(title: String, body: String, base: String, draft: Bool) async -> URL? {
        guard let gitHub, let branch = currentBranch else { return nil }
        do {
            let pull = try await gitHub.createPullRequest(title: title, body: body, head: branch.name, base: base, draft: draft)
            await loadPullRequests()
            return pull.htmlUrl
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    // MARK: Actions

    /// Runs one mutating command at a time, then reloads even on failure (a failed merge leaves conflicts).
    @discardableResult
    private func perform(_ title: String, isCommit: Bool = false, recordsUndo: Bool = true,
                         _ work: @escaping @Sendable (GitClient) async throws -> Void) async -> Bool {
        guard activity == nil else { return false }
        activity = title
        let before = status, operationBefore = operation
        var client = client
        client.onProgress = { [weak self] line in
            Task { @MainActor in if self?.activity != nil { self?.progress = line } }
        }
        let task = Task { [client] in try await work(client) }
        runningTask = task
        var succeeded = true
        do {
            try await task.value
        } catch is CancellationError {
            succeeded = false
        } catch {
            succeeded = false
            errorMessage = error.localizedDescription
        }
        runningTask = nil
        await refresh()
        if recordsUndo, operationBefore == nil, operation == nil, before.headHash != nil,
           before.headHash != status.headHash || before.branch != status.branch {
            undoStack.append(HeadChange(title: title, before: before, after: status, isCommit: isCommit))
            redoStack = []
        }
        activity = nil
        progress = nil
        return succeeded
    }

    func cancelActivity() { runningTask?.cancel() }

    // MARK: Undo

    /// Only offered while HEAD is exactly where the action left it, so outside work is never discarded.
    var undoTitle: String? {
        guard let last = undoStack.last, isAt(last.after) else { return nil }
        return last.title
    }

    var redoTitle: String? {
        guard let last = redoStack.last, isAt(last.before) else { return nil }
        return last.title
    }

    private func isAt(_ state: WorkingTreeStatus) -> Bool {
        operation == nil && status.headHash == state.headHash && status.branch == state.branch
    }

    func undo() async {
        guard !isBusy, undoTitle != nil, let change = undoStack.last else { return }
        if await move(to: change.before, change, title: "Deshaciendo") {
            undoStack.removeLast()
            redoStack.append(change)
        }
    }

    func redo() async {
        guard !isBusy, redoTitle != nil, let change = redoStack.last else { return }
        if await move(to: change.after, change, title: "Rehaciendo") {
            redoStack.removeLast()
            undoStack.append(change)
        }
    }

    private func move(to state: WorkingTreeStatus, _ change: HeadChange, title: String) async -> Bool {
        guard let hash = state.headHash else { return false }
        let soft = change.isCommit, switched = change.switchedBranch
        return await perform(title, recordsUndo: false) { client in
            if !switched {
                try await client.moveHead(to: hash, keepingIndex: soft)
            } else if let branch = state.branch {
                try await client.switchTo(branch: branch)
            } else {
                try await client.switchDetached(hash)
            }
        }
    }

    // MARK: Working tree

    func stage(_ files: [FileChange]) async {
        await perform("Preparando archivos") { try await $0.stage(files) }
    }

    func unstage(_ files: [FileChange]) async {
        let hasHead = status.headHash != nil
        await perform("Quitando archivos") { try await $0.unstage(files, hasHead: hasHead) }
    }

    /// Stages or unstages a hunk, or only some of its lines.
    func toggleStaging(of hunk: DiffHunk, lines: Set<DiffLine.ID> = []) async {
        guard let diff, let source = selectedFile?.source else { return }
        let reverse = source == .staged
        let patch = lines.isEmpty ? diff.patch(for: hunk) : diff.patch(for: hunk, lines: lines, reverse: reverse)
        await perform("Aplicando fragmento") { try await $0.applyToIndex(patch, reverse: reverse) }
    }

    func confirmDiscard(_ hunk: DiffHunk) {
        guard let patch = diff?.patch(for: hunk) else { return }
        confirmation = Confirmation(title: "¿Descartar este fragmento?",
                                    message: "Los cambios se perderán. No se puede deshacer.", button: "Descartar") {
            await self.perform("Descartando fragmento") { try await $0.discardFromWorkingTree(patch) }
        }
    }

    func resolve(_ file: FileChange, using side: ConflictSide) async {
        await perform("Resolviendo conflicto") { try await $0.resolve(file, using: side) }
    }

    func save(_ conflict: ConflictFile, to path: String) async {
        guard let data = conflict.resolved else { return }
        await perform("Guardando resolución") { client in
            guard try client.readFile(path) == conflict.original else {
                throw GitError(command: "", message: "El archivo ha cambiado en disco. Vuelve a abrirlo antes de guardar.")
            }
            try await client.writeResolved(data, to: path)
        }
    }

    func confirmDiscard(_ file: FileChange) {
        let isUntracked = file.kind == .untracked
        confirmation = Confirmation(
            title: "¿Descartar «\(file.fileName)»?",
            message: isUntracked ? "El archivo irá a la Papelera."
                : "Los cambios sin preparar se perderán. No se puede deshacer.",
            button: isUntracked ? "Mover a la Papelera" : "Descartar"
        ) { await self.perform("Descartando cambios") { try await $0.discard(file) } }
    }

    /// Amending rewrites a commit that may already be on the remote, where a plain push would be rejected.
    var canPushAfterCommit: Bool { !remotes.isEmpty && status.branch != nil && !isAmending }

    func commit(pushing: Bool = false) async {
        guard canCommit else { return }
        let shouldPush = pushing && canPushAfterCommit
        let message = commitMessage, amend = isAmending
        if await perform("Creando commit", isCommit: true, { try await $0.commit(message: message, amend: amend) }) {
            commitMessage = ""
            isAmending = false
            if shouldPush { await push() }
        }
    }

    func setAmending(_ amending: Bool) async {
        isAmending = amending
        guard amending, commitMessage.isEmpty, let head = status.headHash,
              let detail = try? await client.detail(head), isAmending, commitMessage.isEmpty else { return }
        commitMessage = detail.message
    }

    func fetch() async { await perform("Fetch") { try await $0.fetch() } }
    /// Background fetch: stays silent when offline.
    func autoFetch() async {
        guard !isBusy, !remotes.isEmpty else { return }
        try? await client.fetch()
        if !isBusy { await refresh(reportingErrors: false) }
    }

    func pull(_ mode: PullMode = .preferred) async { await perform("Pull") { try await $0.pull(mode) } }

    func push() async {
        guard let branch = currentBranch else {
            errorMessage = "No hay ninguna rama activa para enviar."
            return
        }
        if branch.upstream != nil && !branch.upstreamGone {
            await perform("Push") { try await $0.push() }
        } else if let remote = preferredRemote {
            await perform("Push") { try await $0.push(branch: branch.name, settingUpstreamOn: remote) }
        } else {
            errorMessage = "Este repositorio no tiene ningún remoto."
        }
    }

    var preferredRemote: String? { (remotes.first { $0.name == "origin" } ?? remotes.first)?.name }

    func confirmForcePush() {
        guard let branch = currentBranch, let upstream = branch.upstream else {
            errorMessage = "La rama actual todavía no existe en ningún remoto. Usa Push."
            return
        }
        confirmation = Confirmation(
            title: "¿Forzar el push a «\(upstream)»?",
            message: "Reescribe la historia remota. Git lo rechazará si alguien envió commits que aún no has visto.",
            button: "Forzar push"
        ) { await self.perform("Force push") { try await $0.forcePush() } }
    }

    func push(_ tag: Tag) async {
        guard let remote = preferredRemote else {
            errorMessage = "Este repositorio no tiene ningún remoto."
            return
        }
        await perform("Enviando \(tag.name)") { try await $0.push(tag, to: remote) }
    }

    func confirmDelete(_ branch: RemoteBranch) {
        confirmation = Confirmation(title: "¿Eliminar «\(branch.name)» de \(branch.remote)?",
                                    message: "La rama desaparecerá del servidor para todo el equipo.",
                                    button: "Eliminar del remoto") {
            await self.perform("Eliminando rama remota") { try await $0.delete(branch) }
        }
    }

    func saveRemote(_ remote: Remote, isNew: Bool) async {
        await perform(isNew ? "Añadiendo remoto" : "Actualizando remoto") {
            if isNew { try await $0.addRemote(remote) } else { try await $0.updateRemote(remote) }
        }
    }

    func confirmDelete(_ remote: Remote) {
        confirmation = Confirmation(title: "¿Quitar el remoto «\(remote.name)»?",
                                    message: "Se quitan sus ramas de este repositorio. El servidor no cambia.",
                                    button: "Quitar") {
            await self.perform("Quitando remoto") { try await $0.removeRemote(remote.name) }
        }
    }

    // MARK: Branches

    /// Merges or rebases after dropping one branch onto another.
    func complete(_ drop: BranchDrop, rebasing: Bool) async {
        let current = status.branch
        await perform(rebasing ? "Rebase" : "Fusionando \(drop.source)") { client in
            let destination = rebasing ? drop.source : drop.target
            if current != destination { try await client.switchTo(branch: destination) }
            if rebasing { try await client.rebase(onto: drop.target) } else { try await client.merge(drop.source) }
        }
    }

    func prepareInteractiveRebase(from commit: Commit) async {
        do {
            rebaseSteps = try await client.rebaseSteps(from: commit.hash)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func rebaseInteractively(_ steps: [RebaseStep], originalFirst: Commit) async {
        await perform("Rebase interactivo") {
            try await $0.rebaseInteractively(steps, originalFirst: originalFirst)
        }
    }

    func checkout(_ branch: Branch) async {
        guard !branch.isCurrent else { return }
        await perform("Cambiando a \(branch.name)") { try await $0.switchTo(branch: branch.name) }
    }

    func checkout(_ remote: RemoteBranch) async {
        if let local = references.branches.first(where: { $0.name == remote.name }) {
            await checkout(local)
        } else {
            await perform("Cambiando a \(remote.name)") { try await $0.switchTracking(remote) }
        }
    }

    /// Prefers a local branch at the commit; otherwise detaches HEAD.
    func checkout(commit hash: String) async {
        if let branch = references.branches.first(where: { $0.hash == hash }) {
            await checkout(branch)
        } else {
            await perform("Checkout") { try await $0.switchDetached(hash) }
        }
    }

    func create(_ prompt: NamePrompt, named name: String) async {
        switch prompt {
        case .branch(let start): await perform("Creando rama") { try await $0.createBranch(name, at: start) }
        case .tag(let hash): await perform("Creando etiqueta") { try await $0.createTag(name, at: hash) }
        case .stash: await stash(named: name)
        case .rename(let branch):
            await perform("Renombrando rama", recordsUndo: false) { try await $0.renameBranch(branch.name, to: name) }
        }
    }

    func confirmDelete(_ branch: Branch) {
        confirmation = Confirmation(
            title: "¿Eliminar la rama «\(branch.name)»?",
            message: "Solo se elimina la rama local. Los commits sin fusionar dejarán de verse en el grafo.",
            button: "Eliminar"
        ) { await self.perform("Eliminando rama") { try await $0.deleteBranch(branch.name) } }
    }

    func confirmDelete(_ tag: Tag) {
        confirmation = Confirmation(title: "¿Eliminar la etiqueta «\(tag.name)»?",
                                    message: "Solo se elimina la etiqueta local.", button: "Eliminar") {
            await self.perform("Eliminando etiqueta") { try await $0.deleteTag(tag.name) }
        }
    }

    func merge(_ ref: String) async { await perform("Fusionando \(ref)") { try await $0.merge(ref) } }
    func rebase(onto ref: String) async { await perform("Rebase sobre \(ref)") { try await $0.rebase(onto: ref) } }
    func cherryPick(_ hash: String) async { await perform("Cherry-pick") { try await $0.cherryPick(hash) } }
    func revert(_ hash: String) async { await perform("Revirtiendo commit") { try await $0.revert(hash) } }

    func reset(to commit: Commit, mode: ResetMode) async {
        guard mode == .hard else {
            await perform("Reset") { try await $0.reset(to: commit.hash, mode: mode) }
            return
        }
        confirmation = Confirmation(
            title: "¿Reset hard a \(commit.shortHash)?",
            message: "Se perderán todos los cambios sin commit de archivos con seguimiento. No se puede deshacer.",
            button: "Reset hard"
        ) { await self.perform("Reset") { try await $0.reset(to: commit.hash, mode: .hard) } }
    }

    func continueOperation() async {
        guard let operation else { return }
        await perform("Continuando \(operation.rawValue)") { try await $0.continueOperation(operation) }
    }

    func confirmAbortOperation() {
        guard let operation else { return }
        confirmation = Confirmation(title: "¿Abortar \(operation.rawValue)?",
                                    message: "Se perderán las resoluciones de conflictos hechas hasta ahora.",
                                    button: "Abortar") {
            await self.perform("Abortando") { try await $0.abortOperation(operation) }
        }
    }

    func stash(named name: String = "") async {
        await perform("Guardando stash") { try await $0.stash(message: name) }
    }
    func apply(_ stash: Stash) async { await perform("Aplicando stash") { try await $0.applyStash(stash) } }
    func pop(_ stash: Stash) async { await perform("Recuperando stash") { try await $0.popStash(stash) } }

    func confirmDrop(_ stash: Stash) {
        confirmation = Confirmation(title: "¿Eliminar este stash?", message: stash.message, button: "Eliminar") {
            await self.perform("Eliminando stash") { try await $0.dropStash(stash) }
        }
    }
}
