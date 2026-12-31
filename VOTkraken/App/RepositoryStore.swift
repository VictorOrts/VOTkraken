import AppKit
import Observation

enum GraphSelection: Hashable {
    case wip
    case commit(String)
}

enum NamePrompt: Identifiable, Hashable {
    case branch(at: String?)
    case tag(at: String)
    case rename(Branch)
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
    case changes = "Cambios", graph = "Grafo", codemap = "Codemap", review = "Revisión", pullRequests = "Pull requests", issues = "Issues"

    var symbol: String {
        switch self {
        case .changes: "square.and.pencil"
        case .graph: "point.3.connected.trianglepath.dotted"
        case .codemap: "map"
        case .review: "text.magnifyingglass"
        case .pullRequests: "arrow.triangle.pull"
        case .issues: "smallcircle.filled.circle"
        }
    }
}

/// How the centre area presents the selected file.
enum FileMode: String, CaseIterable {
    case diff = "Diff", history = "Historial", blame = "Blame"
}

/// A branch dropped onto another one, waiting for the user to choose what to do.
struct BranchDrop: Hashable, Identifiable {
    let source: String
    let target: String
    var id: Self { self }
}

/// Everything that decides which commits the graph loads.
private struct LogRequest: Equatable {
    let head: String?
    let references: References
    let limit: Int
    let visibility: RefVisibility
}

/// Where HEAD and the local branches are.
struct HeadPosition: Equatable, Sendable {
    var hash: String?
    /// `nil` when HEAD is detached.
    var branch: String?
    /// The commit of each local branch.
    var tips: [String: String] = [:]
}

/// A change to HEAD that can be undone.
struct HeadChange {
    /// How to take HEAD back, named as `git reset` does.
    enum Way: String, Sendable {
        /// The files go back too, except what is not in any commit. Git refuses if it would touch that.
        case keep
        /// Only HEAD, so the content of a commit returns to the index.
        case soft
        /// Not the files, only what is staged.
        case mixed
    }

    let title: String
    let before: HeadPosition
    let after: HeadPosition
    let way: Way
    /// The result already came from a remote, as after a pull, so undoing it hides nothing published here.
    let cameFromRemote: Bool
    /// Where the branch switched to was, when the action also moved it: merging into a branch that was not the current one.
    var movedFrom: String?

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

    /// What fits next to a commit: its first label and, if that is a branch, also a tag, because versions matter.
    static func split(_ labels: [RefLabel]) -> (shown: [RefLabel], hidden: [RefLabel]) {
        guard let first = labels.first else { return ([], []) }
        let tag = first.isTag ? nil : labels.first(where: \.isTag)
        let shown = [first] + (tag.map { [$0] } ?? [])
        return (shown, labels.filter { !shown.contains($0) })
    }
}

@MainActor @Observable
final class RepositoryStore: Identifiable {
    let client: GitClient
    nonisolated var id: URL { client.root }
    nonisolated var name: String { client.root.lastPathComponent }

    var graph = GraphLayout()
    /// Every loaded commit, including those hidden inside folded merges.
    private(set) var commits: [Commit] = []
    var folding = MergeFolding()
    var foldedCounts: [String: Int] = [:]
    var foldOwners: [String: String] = [:]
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
    private(set) var stashUntracked: [FileChange] = []
    private(set) var signature = SignatureState.none
    private(set) var selectedFile: FileSelection?
    private(set) var diff: FileDiff?
    private(set) var fileMode = FileMode.diff
    /// The open file fills the window, with both versions face to face.
    var isComparing = false
    /// Choosing what to take from each version.
    var isMerging = false
    var reverted: RevertedChange?
    /// Two trees fill the window until they are closed; their files open on top.
    var folders: FolderComparison?
    var isReadingFolders = false
    /// The past of a file, on top of everything else.
    var ink: InkTarget?
    /// The options that produced `diff`.
    private(set) var diffOptions = DiffOptions()
    private(set) var history: [FileHistoryEntry]?
    private(set) var blame: [BlameLine]?

    /// Description of the running command, or `nil` when idle.
    private(set) var activity: String?
    /// Last progress line printed by git.
    private(set) var progress: String?
    var errorMessage: String?
    var rebaseSteps: [RebaseStep]?
    /// The commit the workshop opens with, to split it.
    var commitToSplit: String?
    var branchDrop: BranchDrop?
    var commitDrop: CommitDrop?
    var fragment: FragmentRequest?
    var prompt: NamePrompt?
    var confirmation: Confirmation?
    /// Kept on disk so an unfinished message survives closing the app.
    var commitMessage: String {
        didSet {
            guard commitMessage != oldValue else { return }
            UserDefaults.standard.set(commitMessage.isEmpty ? nil : commitMessage, forKey: "draft:" + client.root.path)
        }
    }
    private var suggestedMessage: String?
    /// The message is being written by the model.
    var isWritingMessage = false
    /// What the user had before the model wrote over it.
    var replacedMessage: String?
    var writing: Task<Void, Never>?
    var acceptedRisks: Set<StagingRisk> = []
    var isAmending = false
    var showsPalette = false
    var sheet: RepositorySheet?
    var commandOutput: CommandOutput?
    var multiSelection: Set<String> = []
    var pins: Set<String>

    private(set) var worktrees: [Worktree] = []
    private(set) var submodules: [Submodule] = []

    /// Commits that match the current search, or `nil` when not searching.
    var searchMatches: Set<String>?
    /// The matches on screen, from top to bottom.
    var searchResults: [String] = []
    var searchPosition = 0

    var bisectMessage: String?
    var bisectCulprit: String?

    var conversation: Conversation?
    var mergeState: MergeState?
    var issues: [Issue]?
    var issuesError: String?
    var issueQuery = ItemQuery()
    var hasMoreIssues = false
    var isLoadingIssues = false
    @ObservationIgnored var recentIssues = RecentPages<Issue>()
    var pullQuery = ItemQuery()
    var hasMorePulls = false
    var isLoadingPulls = false
    @ObservationIgnored var recentPulls = RecentPages<PullRequest>()
    /// For the tests, which must not reach the network or the user's keychain.
    @ObservationIgnored var testForge: (any Forge)?
    /// What can be chosen when editing; `nil` until needed.
    var knownLabels: [String]?
    var knownPeople: [PullRequest.User]?

    var workspace = Workspace.graph
    var visibility: RefVisibility
    /// Files that would conflict if the current branch were merged with the default one.
    private(set) var predictedConflicts: [String] = []
    private var conflictCheck: [String] = []

    var codemap: Codemap?
    var isBuildingCodemap = false
    var codemapNotes: [String: String] = [:]
    var codemapGuides = CodemapGuides()
    /// Lives here so the map is as the user left it when they come back.
    var codemapState = CodemapState()
    @ObservationIgnored var codemapDate = Date.distantPast

    var review: ReviewTarget?
    var reviewFiles: [FileChange] = []
    var draft = ReviewDraft()
    var gitDirectory: URL?

    var pullRequests: [PullRequest]?
    var checks: [Int: [CheckRun]] = [:]
    /// Asking for them failed, which is not the same as having none.
    var unreadChecks: Set<Int> = []
    var pullRequestError: String?
    var pendingMerge: PendingMerge?
    @ObservationIgnored var waiting: Task<Void, Never>?

    var undoStack: [HeadChange] = []
    var redoStack: [HeadChange] = []

    private var runningTask: Task<Void, Error>?
    @ObservationIgnored var backgroundFetch: Task<Void, Never>?
    private var watcher: RepositoryWatcher?
    private var autoRefresh: Task<Void, Never>?
    private var needsAutoRefresh = false
    /// Changed files not looked at yet; `nil` when there are too many to check.
    private var changedPaths: Set<String>? = []
    var isLoadingMore = false
    var limit = 1500
    private var refreshGeneration = 0
    private var hasIndexedHistory = false
    /// What the loaded commits were read with. Commits never change, so the same references give the same list.
    private var loadedLog: LogRequest?
    // Moving fast through the graph or the files must not leave git working for what is no longer on screen.
    private var detailTask: Task<CommitDetail, any Error>?
    private var diffTask: Task<FileDiff, any Error>?
    /// Where the open file is in its list.
    var filePosition = 0

    init(client: GitClient) {
        self.client = client
        commitMessage = UserDefaults.standard.string(forKey: "draft:" + client.root.path) ?? ""
        pins = Set(UserDefaults.standard.stringArray(forKey: "pins:" + client.root.path) ?? [])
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
        let commonDirectory = try? await client.commonDirectory()
        let paths = Set([client.root.path, gitDirectory?.path, commonDirectory?.path].compactMap { $0 })
        watcher = RepositoryWatcher(paths: Array(paths)) { [weak self] changed in
            Task { @MainActor in self?.filesChanged(changed) }
        }
    }

    func stopWatching() {
        watcher?.stop()
        watcher = nil
    }

    /// Coalesces bursts, such as a build writing thousands of files, into one refresh per second.
    private func filesChanged(_ paths: Set<String>) {
        needsAutoRefresh = true
        changedPaths?.formUnion(paths)
        if changedPaths.map({ $0.count > 2000 }) == true { changedPaths = nil }
        guard autoRefresh == nil else { return }
        autoRefresh = Task {
            while needsAutoRefresh {
                needsAutoRefresh = false
                if isBusy {
                    // Looked at when it finishes: what changes after its own refresh would be lost.
                    needsAutoRefresh = true
                } else {
                    let paths = changedPaths
                    changedPaths = []
                    if await matters(paths) { await refresh(reportingErrors: false) }
                }
                try? await Task.sleep(for: .seconds(1))
            }
            autoRefresh = nil
        }
    }

    /// A build that only writes to ignored folders changes nothing we show.
    func matters(_ paths: Set<String>?) async -> Bool {
        guard let paths else { return true }
        let prefix = client.root.path + "/"
        var relative: [String] = []
        for path in paths {
            guard let inside = path.dropping(prefix: prefix), inside != ".git", !inside.hasPrefix(".git/") else { return true }
            relative.append(inside)
        }
        guard let ignored = try? await client.ignored(relative) else { return true }
        return ignored.count < relative.count
    }

    func refresh(reportingErrors: Bool = true) async {
        refreshGeneration += 1
        let generation = refreshGeneration
        do {
            // Only when something was asked for: the watcher sees that git has written, and it would never end.
            let savesChecks = reportingErrors || !hasLoaded
            async let statusTask = client.status(savingChecks: savesChecks)
            async let remotesTask = client.remotes()
            async let stashesTask = client.stashes()
            async let operationTask = client.pendingOperation()
            async let worktreesTask = client.worktrees()
            async let submodulesTask = client.submodules()
            async let referencesTask = client.referenceData()
            let status = try await statusTask
            let limit = limit
            // Without hidden branches there is nothing to check first, so both are read at once.
            // Only the first time: later, commits read before the references could be older than them.
            let readsEarly = !hasLoaded && !visibility.isActive
            async let earlyLog = readsEarly ? client.log(includeHead: status.headHash != nil, limit: limit) : nil
            let remotes = try await remotesTask
            let references = try await GitParser.references(referencesTask, remotes: remotes.map(\.name))
            // Forget refs that no longer exist; git would fail on them.
            let names = references.fullNames
            let visibility = RefVisibility(hidden: visibility.hidden.intersection(names),
                                           solo: visibility.solo.intersection(names))
            let stashes = try await stashesTask
            let request = LogRequest(head: status.headHash, references: references, limit: limit, visibility: visibility)
            let commits: [Commit]
            if !reportingErrors, request == loadedLog {
                commits = self.commits
            } else if let early = try await earlyLog {
                commits = early
            } else {
                commits = try await client.log(includeHead: status.headHash != nil, limit: limit, visibility: visibility)
            }
            let folded = (searchMatches == nil ? folding : MergeFolding()).apply(to: commits, head: status.headHash)
            let graph = await Self.layout(folded.commits, status: status)
            let operation = try await operationTask
            // Secondary information: a broken submodule must not keep the graph from loading.
            let worktrees = (try? await worktreesTask) ?? []
            let submodules = (try? await submodulesTask) ?? []

            // A newer refresh started meanwhile; its result wins.
            guard generation == refreshGeneration else { return }
            // Assign only what changed: automatic refreshes are frequent and views redraw on every write.
            if self.status != status { self.status = status }
            if self.remotes != remotes { self.remotes = remotes }
            // Or a branch that is gone would go on hiding all the others in the sidebar.
            if self.visibility != visibility {
                self.visibility = visibility
                keepVisibility()
            }
            if self.references != references {
                self.references = references
                labels = Self.labels(references)
            }
            if self.stashes != stashes { self.stashes = stashes }
            if self.operation != operation {
                self.operation = operation
                if operation == .merge, commitMessage.isEmpty, let message = await client.mergeMessage() {
                    commitMessage = message
                    suggestedMessage = message
                } else if operation != .merge, let suggestedMessage {
                    // The merge was aborted; its message no longer applies.
                    if commitMessage == suggestedMessage { commitMessage = "" }
                    self.suggestedMessage = nil
                }
            }
            if self.worktrees != worktrees { self.worktrees = worktrees }
            if self.submodules != submodules { self.submodules = submodules }
            if operation != .bisect { bisectMessage = nil }
            var isGone = false
            if self.commits != commits {
                // After a rebase or an amend, the selected commit is no longer in the history.
                if case .commit(let hash) = selection {
                    isGone = self.commits.contains { $0.hash == hash } && !commits.contains { $0.hash == hash }
                }
                self.commits = commits
            }
            loadedLog = readsEarly ? nil : request
            show(graph, folded)
            canLoadMore = commits.count == limit
            hasLoaded = true
            indexHistory()
            if isGone, let head = status.headHash { await select(.commit(head)) }
            await reconcileSelection()
            await predictConflicts()
        } catch is CancellationError {
            // The tab was closed or changed before finishing; it loads again when it comes back.
        } catch {
            guard generation == refreshGeneration else { return }
            hasLoaded = true
            if reportingErrors { errorMessage = error.localizedDescription }
        }
    }

    /// Reading a long history takes git ten times less with an index of its commits, which it does not make when cloning.
    private func indexHistory() {
        guard canLoadMore, !hasIndexedHistory else { return }
        hasIndexedHistory = true
        Task(priority: .utility) { [client] in await client.indexHistory() }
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

    // MARK: Selection

    func select(_ newSelection: GraphSelection) async {
        closeDiff()
        multiSelection = []
        if workspace == .changes, newSelection != .wip { workspace = .graph }
        guard newSelection != selection || detail == nil else { return }
        if case .commit(let hash) = newSelection { await unfold(toShow: hash) }
        selection = newSelection
        detailTask?.cancel()
        detail = nil
        stashUntracked = []
        signature = .none
        guard case .commit(let hash) = newSelection else { return }
        do {
            let task = Task { [client] in try await client.detail(hash) }
            detailTask = task
            let loaded = try await task.value
            guard selection == newSelection else { return }
            detail = loaded
            if stashes.contains(where: { $0.hash == hash }) {
                let files = try await client.untrackedFiles(inStash: loaded.commit)
                if selection == newSelection { stashUntracked = files }
            }
            let checked = (try? await client.signature(of: hash)) ?? .none
            if selection == newSelection { signature = checked }
        } catch is CancellationError {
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
        if file.source == .staged || file.source == .unstaged {
            filePosition = (file.source == .staged ? status.staged : status.unstaged).firstIndex { $0.path == file.file.path } ?? 0
        }
        fileMode = .diff
        diff = nil
        history = nil
        blame = nil
        await reloadDiff(reportingErrors: true)
    }

    func reloadDiff(reportingErrors: Bool) async {
        guard let file = selectedFile else { return }
        do {
            let options = diffOptions
            diffTask?.cancel()
            let task = Task { [client] in try await client.diff(file, options: options) }
            diffTask = task
            let loaded = try await task.value
            guard options == diffOptions else { return }
            // Replacing an identical diff would clear the user's line selection.
            if selectedFile == file, diff != loaded { diff = loaded }
        } catch is CancellationError {
        } catch {
            if selectedFile == file, reportingErrors {
                closeDiff()
                errorMessage = error.localizedDescription
            }
        }
    }

    func setDiffOptions(_ options: DiffOptions) async {
        guard options != diffOptions else { return }
        diffOptions = options
        diff = nil // Its fragments no longer match what git would accept.
        await reloadDiff(reportingErrors: true)
    }

    func setFileMode(_ mode: FileMode) async {
        guard let selection = selectedFile else { return }
        fileMode = mode
        var hash: String?
        switch selection.source {
        case .commit(let commit), .range(_, let commit): hash = commit
        case .staged, .unstaged: break
        case .files: return // Without a history of its own.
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
        diffTask?.cancel()
        ink = nil
        selectedFile = nil
        isComparing = false
        isMerging = false
        diff = nil
        history = nil
        blame = nil
    }

    // MARK: Actions

    /// Runs one mutating command at a time, then reloads even on failure (a failed merge leaves conflicts).
    /// `undo` says how to take back what moves HEAD. Without it nothing is offered to undo: a commit made
    /// in a terminal during a long push is not part of the push.
    @discardableResult
    func perform(_ title: String, undo: HeadChange.Way? = nil,
                 _ work: @escaping @Sendable (GitClient) async throws -> Void) async -> Bool {
        guard activity == nil else {
            NSSound.beep()
            return false
        }
        activity = title
        // Two fetches at once stumble over each other, and the one the user asks for goes first.
        backgroundFetch?.cancel()
        await backgroundFetch?.value
        let before = status, operationBefore = operation
        // Read now: what is on screen may be older than the last commit made in a terminal.
        let start = undo == nil ? nil : try? await self.client.position()
        var client = client
        client.onProgress = { [weak self] line in
            Task { @MainActor in if self?.activity != nil { self?.progress = GitProgress.text(line) } }
        }
        let task = Task { [client] in try await work(client) }
        runningTask = task
        var succeeded = true, failure: String?
        do {
            try await task.value
        } catch is CancellationError {
            succeeded = false
        } catch {
            succeeded = false
            failure = error.localizedDescription
        }
        runningTask = nil
        let end = undo == nil ? nil : try? await self.client.position()
        await refresh()
        if !succeeded, status.hasConflicts, !before.hasConflicts || before.headHash != status.headHash {
            // Not an error but the next step: the conflicts say more than git's message.
            await setWorkspace(.changes)
        } else if let failure {
            errorMessage = failure
        }
        if let undo, let start, let end, operationBefore == nil, operation == nil, start.hash != nil,
           start.hash != end.hash || start.branch != end.branch {
            let target = start.branch == end.branch ? nil : end.branch.flatMap { start.tips[$0] }
            undoStack.append(HeadChange(title: title, before: start, after: end, way: undo,
                                         cameFromRemote: references.remoteBranches.contains { $0.hash == end.hash },
                                         movedFrom: target == end.hash ? nil : target))
            redoStack = []
        }
        activity = nil
        progress = nil
        return succeeded
    }

    /// Lets a sheet show the error itself, because an alert cannot open on top of it.
    func takeError() -> String? {
        defer { errorMessage = nil }
        return errorMessage
    }

    func cancelActivity() { runningTask?.cancel() }

}
