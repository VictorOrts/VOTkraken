import Foundation
import Observation

enum GraphSelection: Hashable {
    case wip
    case commit(String)
}

enum NamePrompt: Identifiable, Hashable {
    case branch(at: String?)
    case tag(at: String)
    var id: Self { self }
}

struct Confirmation {
    let title: String
    let message: String
    let button: String
    let action: @MainActor () async -> Void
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
    private(set) var remotes: [String] = []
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

    /// Description of the running command, or `nil` when idle.
    private(set) var activity: String?
    var errorMessage: String?
    var prompt: NamePrompt?
    var confirmation: Confirmation?
    var commitMessage = ""
    var isAmending = false

    private var limit = 1500
    private var refreshGeneration = 0

    init(client: GitClient) {
        self.client = client
    }

    var currentBranch: Branch? { references.branches.first(where: \.isCurrent) }
    var isBusy: Bool { activity != nil }

    var canCommit: Bool {
        !isBusy && !status.hasConflicts && (operation == nil || operation == .merge)
            && !commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (!status.staged.isEmpty || isAmending || operation == .merge)
    }

    // MARK: Loading

    func refresh() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        do {
            async let statusTask = client.status()
            async let remotesTask = client.remotes()
            async let stashesTask = client.stashes()
            async let operationTask = client.pendingOperation()
            let status = try await statusTask
            let remotes = try await remotesTask
            async let referencesTask = client.references(remotes: remotes)
            let commits = try await client.log(includeHead: status.headHash != nil, limit: limit)
            let graph = await Self.layout(commits, status: status)
            let (references, stashes, operation) = try await (referencesTask, stashesTask, operationTask)

            // A newer refresh started meanwhile; its result wins.
            guard generation == refreshGeneration else { return }
            self.status = status
            self.remotes = remotes
            self.references = references
            self.stashes = stashes
            self.operation = operation
            self.graph = graph
            canLoadMore = commits.count == limit
            labels = Self.labels(references)
            hasLoaded = true
            await reconcileSelection()
        } catch {
            guard generation == refreshGeneration else { return }
            hasLoaded = true
            errorMessage = error.localizedDescription
        }
    }

    func loadMore() async {
        limit += 1500
        await refresh()
    }

    private nonisolated static func layout(_ commits: [Commit], status: WorkingTreeStatus) async -> GraphLayout {
        guard !status.isClean else { return GraphLayout(commits) }
        let wip = Commit(hash: Commit.wipHash, parents: status.headHash.map { [$0] } ?? [],
                         author: "", email: "", date: .now, subject: "")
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
        guard selection == .wip, let current = selectedFile else { return }
        let files = current.source == .staged ? status.staged : status.unstaged
        if let file = files.first(where: { $0.path == current.file.path }) {
            await show(FileSelection(file: file, source: current.source))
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
        if selectedFile != file {
            selectedFile = file
            diff = nil
        }
        do {
            let loaded = try await client.diff(file)
            if selectedFile == file { diff = loaded }
        } catch {
            if selectedFile == file {
                closeDiff()
                errorMessage = error.localizedDescription
            }
        }
    }

    func closeDiff() {
        selectedFile = nil
        diff = nil
    }

    // MARK: Actions

    /// Runs one mutating command at a time, then reloads even on failure (a failed merge leaves conflicts).
    @discardableResult
    private func perform(_ title: String, _ work: (GitClient) async throws -> Void) async -> Bool {
        guard activity == nil else { return false }
        activity = title
        var succeeded = true
        do {
            try await work(client)
        } catch {
            succeeded = false
            errorMessage = error.localizedDescription
        }
        await refresh()
        activity = nil
        return succeeded
    }

    func stage(_ files: [FileChange]) async {
        await perform("Preparando archivos") { try await $0.stage(files) }
    }

    func unstage(_ files: [FileChange]) async {
        let hasHead = status.headHash != nil
        await perform("Quitando archivos") { try await $0.unstage(files, hasHead: hasHead) }
    }

    func toggleStaging(of hunk: DiffHunk) async {
        guard let diff, let source = selectedFile?.source else { return }
        await perform("Aplicando fragmento") {
            try await $0.applyToIndex(diff.patch(for: hunk), reverse: source == .staged)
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

    func commit() async {
        guard canCommit else { return }
        let message = commitMessage, amend = isAmending
        if await perform("Creando commit", { try await $0.commit(message: message, amend: amend) }) {
            commitMessage = ""
            isAmending = false
        }
    }

    func setAmending(_ amending: Bool) async {
        isAmending = amending
        guard amending, commitMessage.isEmpty, let head = status.headHash,
              let detail = try? await client.detail(head), isAmending, commitMessage.isEmpty else { return }
        commitMessage = detail.message
    }

    func fetch() async { await perform("Fetch") { try await $0.fetch() } }
    func pull(_ mode: PullMode) async { await perform("Pull") { try await $0.pull(mode) } }

    func push() async {
        guard let branch = currentBranch else {
            errorMessage = "No hay ninguna rama activa para enviar."
            return
        }
        if branch.upstream != nil && !branch.upstreamGone {
            await perform("Push") { try await $0.push() }
        } else if let remote = remotes.contains("origin") ? "origin" : remotes.first {
            await perform("Push") { try await $0.push(branch: branch.name, settingUpstreamOn: remote) }
        } else {
            errorMessage = "Este repositorio no tiene ningún remoto."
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

    func stash() async { await perform("Guardando stash") { try await $0.stash() } }
    func apply(_ stash: Stash) async { await perform("Aplicando stash") { try await $0.applyStash(stash) } }
    func pop(_ stash: Stash) async { await perform("Recuperando stash") { try await $0.popStash(stash) } }

    func confirmDrop(_ stash: Stash) {
        confirmation = Confirmation(title: "¿Eliminar este stash?", message: stash.message, button: "Eliminar") {
            await self.perform("Eliminando stash") { try await $0.dropStash(stash) }
        }
    }
}
