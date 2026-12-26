import Foundation
import Observation
import Synchronization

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

/// A change to HEAD that can be undone.
private struct HeadChange {
    let title: String
    let before: WorkingTreeStatus
    let after: WorkingTreeStatus
    /// Commits are undone softly, so their content returns to the index.
    let isCommit: Bool
    /// The result already came from a remote, as after a pull, so undoing it hides nothing published here.
    let cameFromRemote: Bool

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

    private(set) var graph = GraphLayout()
    /// Every loaded commit, including those hidden inside folded merges.
    private(set) var commits: [Commit] = []
    private(set) var folding = MergeFolding()
    private(set) var foldedCounts: [String: Int] = [:]
    private var foldOwners: [String: String] = [:]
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
    private(set) var isWritingMessage = false
    /// What the user had before the model wrote over it.
    private(set) var replacedMessage: String?
    private var writing: Task<Void, Never>?
    private var acceptedRisks: Set<StagingRisk> = []
    var isAmending = false
    var showsPalette = false
    var sheet: RepositorySheet?
    var commandOutput: CommandOutput?
    var multiSelection: Set<String> = []
    var pins: Set<String>

    private(set) var worktrees: [Worktree] = []
    private(set) var submodules: [Submodule] = []

    /// Commits that match the current search, or `nil` when not searching.
    private(set) var searchMatches: Set<String>?
    /// The matches on screen, from top to bottom.
    private(set) var searchResults: [String] = []
    private(set) var searchPosition = 0

    private(set) var bisectMessage: String?
    private(set) var bisectCulprit: String?

    var conversation: Conversation?
    var mergeState: MergeState?
    var issues: [Issue]?
    var issuesError: String?
    var issueQuery = ItemQuery()
    var hasMoreIssues = false
    var pullQuery = ItemQuery()
    var hasMorePulls = false
    /// What can be chosen when editing; `nil` until needed.
    var knownLabels: [String]?
    var knownPeople: [PullRequest.User]?

    private(set) var workspace = Workspace.graph
    private(set) var visibility: RefVisibility
    /// Files that would conflict if the current branch were merged with the default one.
    private(set) var predictedConflicts: [String] = []
    private var conflictCheck: [String] = []

    private(set) var codemap: Codemap?
    private(set) var isBuildingCodemap = false
    private(set) var codemapNotes: [String: String] = [:]
    private(set) var codemapGuides = CodemapGuides()
    /// Lives here so the map is as the user left it when they come back.
    var codemapState = CodemapState()
    @ObservationIgnored private var codemapDate = Date.distantPast

    var review: ReviewTarget?
    private(set) var reviewFiles: [FileChange] = []
    var draft = ReviewDraft()
    private var gitDirectory: URL?

    var pullRequests: [PullRequest]?
    var checks: [Int: [CheckRun]] = [:]
    var pullRequestError: String?

    private var undoStack: [HeadChange] = []
    private var redoStack: [HeadChange] = []

    private var runningTask: Task<Void, Error>?
    private var watcher: RepositoryWatcher?
    private var autoRefresh: Task<Void, Never>?
    private var needsAutoRefresh = false
    /// Changed files not looked at yet; `nil` when there are too many to check.
    private var changedPaths: Set<String>? = []
    private(set) var isLoadingMore = false
    private var limit = 1500
    private var refreshGeneration = 0
    /// What the loaded commits were read with. Commits never change, so the same references give the same list.
    private var loadedLog: LogRequest?
    // Moving fast through the graph or the files must not leave git working for what is no longer on screen.
    private var detailTask: Task<CommitDetail, any Error>?
    private var diffTask: Task<FileDiff, any Error>?
    /// Where the open file is in its list.
    private var filePosition = 0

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
                let paths = changedPaths
                changedPaths = []
                if !isBusy, await matters(paths) { await refresh(reportingErrors: false) }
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
            async let statusTask = client.status()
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

    // MARK: Folding merges

    private func show(_ graph: GraphLayout, _ folded: MergeFolding.Result) {
        if foldedCounts != folded.counts { foldedCounts = folded.counts }
        foldOwners = folded.owners
        guard self.graph != graph else { return }
        self.graph = graph
        updateSearchResults()
    }

    /// Search looks inside folded merges, so it shows everything.
    private func layoutAgain() async {
        let loaded = commits, folded = (searchMatches == nil ? folding : MergeFolding()).apply(to: loaded, head: status.headHash)
        let graph = await Self.layout(folded.commits, status: status)
        if commits == loaded { show(graph, folded) }
    }

    func toggleFold(_ hash: String) async {
        folding.toggle(hash)
        await layoutAgain()
    }

    func setFoldsAllMerges(_ folds: Bool) async {
        folding = MergeFolding(foldsAll: folds)
        await layoutAgain()
    }

    /// Opens the merges that hide a commit.
    private func unfold(toShow hash: String) async {
        for _ in 0..<50 {
            guard let owner = foldOwners[hash] else { return }
            await toggleFold(owner)
        }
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

    // MARK: Search

    func search(_ text: String, scope: CommitSearchScope) async {
        guard !text.isEmpty else {
            guard searchMatches != nil else { return }
            searchMatches = nil
            searchResults = []
            if folding.isActive { await layoutAgain() }
            return
        }
        // Wait for a pause in typing.
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        do {
            var matches = Set(try await client.search(text, scope: scope))
            if scope == .message {
                let prefix = text.lowercased()
                matches.formUnion(graph.rows.lazy.map(\.commit).filter {
                    $0.hash.hasPrefix(prefix) || $0.subject.localizedStandardContains(text)
                }.map(\.hash))
            }
            guard !Task.isCancelled else { return }
            searchMatches = matches
            if folding.isActive { await layoutAgain() }
            updateSearchResults()
            if let first = searchResults.first { await select(.commit(first)) }
        } catch is CancellationError {
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func updateSearchResults() {
        guard let searchMatches else { return }
        searchResults = graph.rows.map(\.id).filter(searchMatches.contains)
        searchPosition = 0
    }

    func moveSearch(by offset: Int) async {
        guard !searchResults.isEmpty else { return }
        searchPosition = (searchPosition + offset + searchResults.count) % searchResults.count
        await select(.commit(searchResults[searchPosition]))
    }

    func loadMore() async {
        guard !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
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
        if workspace == .changes {
            if selection != .wip { await select(.wip) }
        } else if selection == nil || (selection == .wip && status.isClean) {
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
            // Reviewing changes one after another: staging a file opens the next one.
            if workspace == .changes, !files.isEmpty {
                await show(FileSelection(file: files[min(filePosition, files.count - 1)], source: current.source))
            }
        }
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

    private func reloadDiff(reportingErrors: Bool) async {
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
        case .changes:
            await select(.wip)
            if let file = status.unstaged.first(where: { $0.kind == .conflicted }) ?? status.unstaged.first { await show(FileSelection(file: file, source: .unstaged)) }
            else if let file = status.staged.first { await show(FileSelection(file: file, source: .staged)) }
        case .graph:
            if selection == .wip, let head = status.headHash { await select(.commit(head)) }
        case .codemap:
            // The previous map stays on screen while a newer one is made.
            if codemap == nil || codemapDate.timeIntervalSinceNow < -30 { await buildCodemap() }
        case .review: break
        case .pullRequests: if pullRequests == nil { await loadPullRequests() }
        case .issues: if issues == nil { await loadIssues() }
        }
    }

    func setWorkspaceOnly(_ workspace: Workspace) { self.workspace = workspace }

    func showInGraph(_ hash: String) async {
        setWorkspaceOnly(.graph)
        await select(.commit(hash))
    }

    func buildCodemap() async {
        guard !isBuildingCodemap else { return }
        isBuildingCodemap = true
        defer { isBuildingCodemap = false }
        do {
            let directory = try await client.gitDirectory()
            codemapNotes = CodemapNotes.load(directory)
            codemapGuides = CodemapGuides.load(directory)
            codemap = try await Codemap.build(client)
            codemapDate = .now
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func editCodemapGuides(_ change: (inout CodemapGuides) -> Void) async {
        change(&codemapGuides)
        do {
            try codemapGuides.save(in: try await client.gitDirectory())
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

    /// Compares with the point where the branches split, or with `base` itself when direct.
    func startReview(base: String, head: String, pullRequest: PullRequest? = nil, isDirect: Bool = false) async {
        do {
            let headHash = try await client.resolve(head)
            let mergeBase = try await isDirect ? client.resolve(base) : client.mergeBase(base, headHash)
            let files = try await client.changedFiles(from: mergeBase, to: headHash)
            let directory = try await client.gitDirectory()
            func short(_ name: String) -> String { name.count >= 40 && name.allSatisfy(\.isHexDigit) ? String(name.prefix(7)) : name }
            let title = isDirect ? "\(short(base)) → \(short(head))" : head
            let target = ReviewTarget(title: pullRequest.map { "#\($0.number) \($0.title)" } ?? title,
                                      baseName: short(base), headName: pullRequest?.head.ref ?? short(head),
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
            conversation = nil
            mergeState = nil
            workspace = .review
            if pullRequest != nil { await loadConversation() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func endReview() {
        closeDiff()
        review = nil
        reviewFiles = []
        draft = ReviewDraft()
        conversation = nil
        mergeState = nil
    }

    func addComment(_ body: String, path: String, line: Int, side: ReviewComment.Side, otherLine: Int? = nil) {
        draft.comments.append(ReviewComment(path: path, line: line, side: side, body: body, otherLine: otherLine))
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

    func saveDraft() {
        guard let review, let gitDirectory else { return }
        do {
            try ReviewStorage.save(draft, key: review.key, in: gitDirectory)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Actions

    /// Runs one mutating command at a time, then reloads even on failure (a failed merge leaves conflicts).
    @discardableResult
    func perform(_ title: String, isCommit: Bool = false, recordsUndo: Bool = true,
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
        await refresh()
        if !succeeded, status.hasConflicts, !before.hasConflicts || before.headHash != status.headHash {
            // Not an error but the next step: the conflicts say more than git's message.
            await setWorkspace(.changes)
        } else if let failure {
            errorMessage = failure
        }
        if recordsUndo, operationBefore == nil, operation == nil, before.headHash != nil,
           before.headHash != status.headHash || before.branch != status.branch {
            undoStack.append(HeadChange(title: title, before: before, after: status, isCommit: isCommit,
                                         cameFromRemote: references.remoteBranches.contains { $0.hash == status.headHash }))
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
        if !change.switchedBranch, !change.cameFromRemote, let hash = change.after.headHash,
           (try? await client.isOnRemote(hash)) == true {
            confirmation = Confirmation(
                title: tr("¿Deshacer «\(change.title)»?"),
                message: tr("Ese commit ya está en el remoto. Aquí se deshace, pero para quitarlo de allí hará falta un force push."),
                button: tr("Deshacer")
            ) { await self.undo(change) }
            return
        }
        await undo(change)
    }

    private func undo(_ change: HeadChange) async {
        guard undoTitle != nil else { return }
        if await move(to: change.before, change, title: tr("Deshaciendo")) {
            undoStack.removeLast()
            redoStack.append(change)
        }
    }

    func redo() async {
        guard !isBusy, redoTitle != nil, let change = redoStack.last else { return }
        if await move(to: change.after, change, title: tr("Rehaciendo")) {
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

    /// Asks first when something looks like a secret or is too big for GitHub.
    func stage(_ files: [FileChange]) async {
        guard !isBusy else { return }
        let risks = await client.stagingRisks(files).filter { !acceptedRisks.contains($0) }
        guard !risks.isEmpty else { await stageUnchecked(files); return }
        let list = risks.prefix(8).map { "• \($0.path): \($0.reason)" } + (risks.count > 8 ? [tr("y \(risks.count - 8) más")] : [])
        confirmation = Confirmation(title: tr("¿Preparar igualmente?"), message: list.joined(separator: "\n"), button: tr("Preparar")) {
            self.acceptedRisks.formUnion(risks.filter { !$0.isConflict })
            await self.stageUnchecked(files)
        }
    }

    private func stageUnchecked(_ files: [FileChange]) async {
        await perform(tr("Preparando archivos")) { try await $0.stage(files) }
    }

    func unstage(_ files: [FileChange]) async {
        let hasHead = status.headHash != nil
        await perform(tr("Quitando archivos")) { try await $0.unstage(files, hasHead: hasHead) }
    }

    /// Stages or unstages a hunk, or only some of its lines.
    func toggleStaging(of hunk: DiffHunk, lines: Set<DiffLine.ID> = []) async {
        guard let diff, let source = selectedFile?.source else { return }
        let reverse = source == .staged
        let patch = lines.isEmpty ? diff.patch(for: hunk) : diff.patch(for: hunk, lines: lines, reverse: reverse)
        await perform(tr("Aplicando fragmento")) { try await $0.applyToIndex(patch, reverse: reverse) }
    }

    func confirmDiscard(_ hunk: DiffHunk) {
        guard let patch = diff?.patch(for: hunk) else { return }
        confirmation = Confirmation(title: tr("¿Descartar este fragmento?"),
                                    message: tr("Los cambios se perderán. No se puede deshacer."), button: tr("Descartar")) {
            await self.perform(tr("Descartando fragmento")) { try await $0.discardFromWorkingTree(patch) }
        }
    }

    func resolve(_ file: FileChange, using side: ConflictSide) async {
        await perform(tr("Resolviendo conflicto")) { try await $0.resolve(file, using: side) }
    }

    func save(_ conflict: ConflictFile, to path: String) async {
        guard let data = conflict.resolved else { return }
        await perform(tr("Guardando resolución")) { client in
            guard try client.readFile(path) == conflict.original else {
                throw GitError(command: "", message: tr("El archivo ha cambiado en disco. Vuelve a abrirlo antes de guardar."))
            }
            try await client.writeResolved(data, to: path)
        }
    }

    func confirmDiscard(_ file: FileChange) {
        let isUntracked = file.kind == .untracked
        confirmation = Confirmation(
            title: tr("¿Descartar «\(file.fileName)»?"),
            message: isUntracked ? tr("El archivo irá a la Papelera.")
                : tr("Los cambios sin preparar se perderán. No se puede deshacer."),
            button: isUntracked ? tr("Mover a la Papelera") : tr("Descartar")
        ) { await self.perform(tr("Descartando cambios")) { try await $0.discard(file) } }
    }

    /// Amending rewrites a commit that may already be on the remote, where a plain push would be rejected.
    var canPushAfterCommit: Bool { !remotes.isEmpty && status.branch != nil && !isAmending }

    func commit(pushing: Bool = false) async {
        guard canCommit else { return }
        let shouldPush = pushing && canPushAfterCommit
        let message = commitMessage, amend = isAmending
        if await perform(tr("Creando commit"), isCommit: true, { try await $0.commit(message: message, amend: amend) }) {
            commitMessage = ""
            replacedMessage = nil
            isAmending = false
            if shouldPush { await push() }
        }
    }

    var canWriteMessage: Bool { !isBusy && !status.hasConflicts && (!status.staged.isEmpty || isAmending) }

    /// Proposes a message for what is staged. Only fills in the text: committing is up to the user.
    func writeMessage() {
        guard canWriteMessage, !isWritingMessage else { return }
        isWritingMessage = true
        let before = commitMessage, amending = isAmending
        writing = Task {
            defer { isWritingMessage = false }
            do {
                let patch = try await client.patchToCommit(amending: amending)
                let recent = try await client.recentMessages()
                let context = await Task.detached { CommitContext(patch: patch, recentMessages: recent) }.value
                let message = try await CommitWriter.message(for: context)
                // Whoever kept typing or committed meanwhile does not want the text replaced.
                guard !Task.isCancelled, !message.isEmpty, commitMessage == before, isAmending == amending else { return }
                commitMessage = message
                replacedMessage = before.isEmpty ? nil : before
            } catch {
                if !Task.isCancelled { errorMessage = tr("No se pudo escribir el mensaje: \(error.localizedDescription)") }
            }
        }
    }

    func cancelWriting() { writing?.cancel() }

    func restoreMessage() {
        guard let replacedMessage else { return }
        commitMessage = replacedMessage
        self.replacedMessage = nil
    }

    func setAmending(_ amending: Bool) async {
        isAmending = amending
        guard amending, commitMessage.isEmpty, let head = status.headHash,
              let detail = try? await client.detail(head), isAmending, commitMessage.isEmpty else { return }
        commitMessage = detail.message
    }

    func fetch() async { await perform(tr("Fetch")) { try await $0.fetch() } }
    /// Background fetch: stays silent when offline.
    func autoFetch() async {
        guard !isBusy, !remotes.isEmpty else { return }
        try? await client.fetch()
        if !isBusy { await refresh(reportingErrors: false) }
    }

    func pull(_ mode: PullMode = .preferred) async { 
        let autostash = UserDefaults.standard.bool(forKey: "pullAutostash")
        await perform(tr("Pull")) { try await $0.pull(mode, autostash: autostash) }
    }

    func push() async {
        guard let branch = currentBranch else {
            errorMessage = tr("No hay ninguna rama activa para enviar.")
            return
        }
        if branch.upstream != nil && !branch.upstreamGone {
            await perform(tr("Push")) { try await $0.push() }
        } else if let remote = preferredRemote {
            await perform(tr("Push")) { try await $0.push(branch: branch.name, settingUpstreamOn: remote) }
        } else {
            errorMessage = tr("Este repositorio no tiene ningún remoto.")
        }
    }

    var preferredRemote: String? { (remotes.first { $0.name == "origin" } ?? remotes.first)?.name }

    func confirmForcePush() {
        guard let branch = currentBranch, let upstream = branch.upstream else {
            errorMessage = tr("La rama actual todavía no existe en ningún remoto. Usa Push.")
            return
        }
        confirmation = Confirmation(
            title: tr("¿Forzar el push a «\(upstream)»?"),
            message: tr("Reescribe la historia remota. Git lo rechazará si alguien envió commits que aún no has visto."),
            button: tr("Forzar push")
        ) { await self.perform(tr("Force push")) { try await $0.forcePush() } }
    }

    func push(_ tag: Tag) async {
        guard let remote = preferredRemote else {
            errorMessage = tr("Este repositorio no tiene ningún remoto.")
            return
        }
        await perform(tr("Enviando \(tag.name)")) { try await $0.push(tag, to: remote) }
    }

    func confirmDelete(_ branch: RemoteBranch) {
        confirmation = Confirmation(title: tr("¿Eliminar «\(branch.name)» de \(branch.remote)?"),
                                    message: tr("La rama desaparecerá del servidor para todo el equipo."),
                                    button: tr("Eliminar del remoto")) {
            await self.perform(tr("Eliminando rama remota")) { try await $0.delete(branch) }
        }
    }

    func saveRemote(_ remote: Remote, isNew: Bool) async {
        await perform(isNew ? tr("Añadiendo remoto") : tr("Actualizando remoto")) {
            if isNew { try await $0.addRemote(remote) } else { try await $0.updateRemote(remote) }
        }
    }

    func confirmDelete(_ remote: Remote) {
        confirmation = Confirmation(title: tr("¿Quitar el remoto «\(remote.name)»?"),
                                    message: tr("Se quitan sus ramas de este repositorio. El servidor no cambia."),
                                    button: tr("Quitar")) {
            await self.perform(tr("Quitando remoto")) { try await $0.removeRemote(remote.name) }
        }
    }

    // MARK: Branches

    /// Merges or rebases after dropping one branch onto another.
    func complete(_ drop: BranchDrop, rebasing: Bool, mode: MergeMode = .preferred) async {
        if rebasing {
            guard await confirmsConflicts(in: { try await $0.firstConflict(picking: $0.commitsToRebase(drop.source, onto: drop.target), onto: drop.target) },
                                          then: { await self.completeUnchecked(drop) }) else { return }
        }
        if rebasing { return await completeUnchecked(drop) }
        await merge(drop.source, into: drop.target, mode: mode)
    }

    private func completeUnchecked(_ drop: BranchDrop) async {
        let current = status.branch
        await perform("Rebase") { client in
            if current != drop.source { try await client.switchTo(branch: drop.source) }
            try await client.rebase(onto: drop.target)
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
        await perform(tr("Rebase interactivo")) {
            try await $0.rebaseInteractively(steps, originalFirst: originalFirst)
        }
    }

    func checkout(_ branch: Branch) async {
        guard !branch.isCurrent else { return }
        await perform(tr("Cambiando a \(branch.name)")) { try await $0.switchTo(branch: branch.name) }
    }

    func checkout(_ remote: RemoteBranch) async {
        if let local = references.branches.first(where: { $0.name == remote.name }) {
            await checkout(local)
        } else {
            await perform(tr("Cambiando a \(remote.name)")) { try await $0.switchTracking(remote) }
        }
    }

    /// Prefers a local branch at the commit; otherwise detaches HEAD.
    func checkout(commit hash: String) async {
        if let branch = references.branches.first(where: { $0.hash == hash }) {
            await checkout(branch)
        } else {
            await perform(tr("Checkout")) { try await $0.switchDetached(hash) }
        }
    }

    func create(_ prompt: NamePrompt, named name: String) async {
        switch prompt {
        case .branch(let start): await perform(tr("Creando rama")) { try await $0.createBranch(name, at: start) }
        case .tag(let hash): await perform(tr("Creando etiqueta")) { try await $0.createTag(name, at: hash) }
        case .rename(let branch):
            await perform(tr("Renombrando rama"), recordsUndo: false) { try await $0.renameBranch(branch.name, to: name) }
        }
    }

    func confirmDelete(_ branch: Branch) {
        confirmation = Confirmation(
            title: tr("¿Eliminar la rama «\(branch.name)»?"),
            message: tr("Solo se elimina la rama local. Los commits sin fusionar dejarán de verse en el grafo."),
            button: tr("Eliminar")
        ) { await self.perform(tr("Eliminando rama")) { try await $0.deleteBranch(branch.name) } }
    }

    func confirmDelete(_ tag: Tag) {
        confirmation = Confirmation(title: tr("¿Eliminar la etiqueta «\(tag.name)»?"),
                                    message: tr("Solo se elimina la etiqueta local."), button: tr("Eliminar")) {
            await self.perform(tr("Eliminando etiqueta")) { try await $0.deleteTag(tag.name) }
        }
    }

    /// Merges into the current branch, or into `target` after switching to it.
    func merge(_ ref: String, into target: String? = nil, mode: MergeMode = .preferred) async {
        let current = status.branch
        let succeeded = await perform(tr("Fusionando \(ref)")) { client in
            if let target, target != current { try await client.switchTo(branch: target) }
            try await client.merge(ref, mode: mode)
        }
        // Also with conflicts: git keeps no trace of a squash, so the text would be lost.
        guard mode == .squash, succeeded || status.hasConflicts,
              let message = try? await client.squashMessage(ref) else { return }
        if commitMessage.isEmpty { commitMessage = message }
        workspace = .changes
    }

    func rebase(onto ref: String) async {
        let run: @MainActor @Sendable () async -> Void = { _ = await self.perform(tr("Rebase sobre \(ref)")) { try await $0.rebase(onto: ref) } }
        guard await confirmsConflicts(in: { try await $0.firstConflict(picking: $0.commitsToRebase("HEAD", onto: ref), onto: ref) },
                                      then: run) else { return }
        await run()
    }

    func cherryPick(_ hash: String) async {
        guard let commit = commits.first(where: { $0.hash == hash }) else { return }
        await cherryPick([commit])
    }

    /// Oldest first.
    func cherryPick(_ commits: [Commit]) async {
        let hashes = commits.map(\.hash)
        let run: @MainActor @Sendable () async -> Void = { _ = await self.perform("Cherry-pick") { try await $0.cherryPick(hashes) } }
        guard await confirmsConflicts(in: { try await $0.firstConflict(picking: commits, onto: "HEAD") }, then: run) else { return }
        await run()
    }

    /// Returns true to go on. When there would be conflicts, asks and lets the answer run `then`.
    private func confirmsConflicts(in check: (GitClient) async throws -> PickConflict?,
                                   then run: @escaping @MainActor () async -> Void) async -> Bool {
        // The check is a courtesy: if it fails, git itself will say what is wrong.
        guard !isBusy, let conflict = try? await check(client) else { return true }
        confirmation = Confirmation(
            title: tr("Habrá conflictos. ¿Continuar?"),
            message: tr("En «\(conflict.commit.subject)» (\(conflict.commit.shortHash)):\n")
                + conflict.files.prefix(8).map { "• " + $0 }.joined(separator: "\n"),
            button: tr("Continuar"), action: run)
        return false
    }

    // MARK: Moving commits

    /// Rewrites the current branch with one commit in another place, or joined to another.
    func complete(_ drop: CommitDrop, _ place: CommitDropPlace) async {
        do {
            let positions = [drop.source, drop.target].compactMap { hash in commits.firstIndex { $0.hash == hash } }
            guard positions.count == 2, let oldest = positions.max() else { return }
            let steps = try await client.rebaseSteps(from: commits[oldest].hash)
            let known = Set(steps.map(\.id))
            guard known.contains(drop.source), known.contains(drop.target) else {
                errorMessage = tr("Solo se pueden mover commits de la rama actual.")
                return
            }
            guard let moved = RebaseStep.moving(drop.source, place, drop.target, in: steps) else { return }
            await rebaseInteractively(moved, originalFirst: steps[0].commit)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
    func revert(_ hash: String) async { await perform(tr("Revirtiendo commit")) { try await $0.revert(hash) } }

    func reset(to commit: Commit, mode: ResetMode) async {
        guard mode == .hard else {
            await perform(tr("Reset")) { try await $0.reset(to: commit.hash, mode: mode) }
            return
        }
        confirmation = Confirmation(
            title: tr("¿Reset hard a \(commit.shortHash)?"),
            message: tr("Se perderán todos los cambios sin commit de archivos con seguimiento. No se puede deshacer."),
            button: tr("Reset hard")
        ) { await self.perform(tr("Reset")) { try await $0.reset(to: commit.hash, mode: .hard) } }
    }

    func continueOperation() async {
        guard let operation else { return }
        await perform(tr("Continuando \(operation.rawValue)")) { try await $0.continueOperation(operation) }
    }

    func confirmAbortOperation() {
        guard let operation else { return }
        confirmation = Confirmation(title: tr("¿Abortar \(operation.rawValue)?"),
                                    message: tr("Se perderán las resoluciones de conflictos hechas hasta ahora."),
                                    button: tr("Abortar")) {
            await self.perform(tr("Abortando")) { try await $0.abortOperation(operation) }
        }
    }

    /// Stashes everything unless given a selection.
    func stash(named name: String = "", files: [FileChange]? = nil) async {
        await perform(tr("Guardando stash")) {
            if let files { try await $0.stash(files, message: name) } else { try await $0.stash(message: name) }
        }
    }

    // MARK: Worktrees, submodules and LFS

    func addWorktree(at folder: URL, branch: String, isNew: Bool) async -> Bool {
        await perform(tr("Creando worktree")) { try await $0.addWorktree(at: folder, branch: branch, isNew: isNew) }
    }

    func confirmRemove(_ worktree: Worktree) {
        confirmation = Confirmation(
            title: tr("¿Quitar el worktree «\(worktree.name)»?"),
            message: worktree.isMissing ? tr("La carpeta ya no existe; solo se limpia el registro.")
                : tr("Se borra la carpeta \(worktree.path). La rama se conserva. Git se niega si hay cambios sin commit."),
            button: tr("Quitar")
        ) { await self.perform(tr("Quitando worktree")) { try await $0.removeWorktree(worktree) } }
    }

    func updateSubmodules(_ path: String? = nil) async {
        await perform(tr("Actualizando submódulos")) { try await $0.updateSubmodules(path) }
    }

    func trackWithLFS(_ pattern: String) async {
        await perform(tr("Configurando LFS")) { try await $0.trackWithLFS(pattern) }
    }

    func pullLFS() async { await perform(tr("Descargando LFS")) { try await $0.pullLFS() } }

    // MARK: Bisect

    func startBisect(good: String) async {
        bisectCulprit = nil
        await runBisect(tr("Iniciando bisect")) { try await $0.startBisect(bad: "HEAD", good: good) }
    }

    func markBisect(_ mark: BisectMark) async { await runBisect(tr("Bisect")) { try await $0.bisect(mark) } }

    private func runBisect(_ title: String, _ step: @escaping @Sendable (GitClient) async throws -> String) async {
        let output = Mutex("")
        guard await perform(title, recordsUndo: false, { client in
            let text = try await step(client)
            output.withLock { $0 = text }
        }) else { return }
        let text = output.withLock { $0 }
        if let match = text.firstMatch(of: /([0-9a-f]{40,64}) is the first bad commit/) {
            bisectCulprit = String(match.output.1)
            bisectMessage = tr("Encontrado: \(match.output.1.prefix(7)) es el primer commit que falla.")
            await showInGraph(String(match.output.1))
        } else if let match = text.firstMatch(of: /(\d+) revisions? left to test after this \(roughly (\d+) steps?\)/) {
            bisectMessage = tr("Prueba esta versión. Quedan unos \(match.output.2) pasos.")
        } else {
            bisectMessage = text.split(separator: "\n").first.map(String.init)
        }
    }

    func finishBisect() async {
        await perform(tr("Terminando bisect"), recordsUndo: false) { try await $0.resetBisect() }
        bisectCulprit = nil
    }
    func apply(_ stash: Stash) async { await perform(tr("Aplicando stash")) { try await $0.applyStash(stash) } }
    func pop(_ stash: Stash) async { await perform(tr("Recuperando stash")) { try await $0.popStash(stash) } }

    func confirmDrop(_ stash: Stash) {
        confirmation = Confirmation(title: tr("¿Eliminar este stash?"), message: stash.message, button: tr("Eliminar")) {
            await self.perform(tr("Eliminando stash")) { try await $0.dropStash(stash) }
        }
    }
}
