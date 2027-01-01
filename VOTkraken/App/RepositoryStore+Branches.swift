import Foundation
import Synchronization

/// Branches, moving commits, worktrees and bisect.
extension RepositoryStore {
    // MARK: Branches

    /// Merges or rebases after dropping one branch onto another.
    func complete(_ drop: BranchDrop, rebasing: Bool, mode: MergeMode = .preferred) async {
        guard rebasing else { return await merge(drop.source, into: drop.target, mode: mode) }
        let source = references.ref(drop.source), target = references.ref(drop.target)
        guard await confirmsConflicts(in: { try await $0.firstConflict(picking: $0.commitsToRebase(source, onto: target), onto: target) },
                                      then: { await self.completeUnchecked(drop) }) else { return }
        await completeUnchecked(drop)
    }

    private func completeUnchecked(_ drop: BranchDrop) async {
        let current = status.branch, target = references.ref(drop.target)
        await perform("Rebase", undo: .keep) { client in
            if current != drop.source { try await client.switchTo(branch: drop.source) }
            try await client.rebase(onto: target)
        }
    }

    func prepareInteractiveRebase(from commit: Commit, splitting: Bool = false) async {
        do {
            commitToSplit = splitting ? commit.hash : nil
            rebaseSteps = try await client.rebaseSteps(from: commit.hash)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func rebaseInteractively(_ steps: [RebaseStep], originalFirst: Commit) async {
        await perform(tr("Rebase interactivo"), undo: .keep) {
            try await $0.rebaseInteractively(steps, originalFirst: originalFirst)
        }
    }

    func checkout(_ branch: Branch) async {
        guard !branch.isCurrent else { return }
        await perform(tr("Cambiando a \(branch.name)"), undo: .keep) { try await $0.switchTo(branch: branch.name) }
    }

    func checkout(_ remote: RemoteBranch) async {
        if let local = references.branches.first(where: { $0.name == remote.name }) {
            await checkout(local)
        } else {
            await perform(tr("Cambiando a \(remote.name)"), undo: .keep) { try await $0.switchTracking(remote) }
        }
    }

    /// Prefers a local branch at the commit; otherwise detaches HEAD.
    func checkout(commit hash: String) async {
        if let branch = references.branches.first(where: { $0.hash == hash }) {
            await checkout(branch)
        } else {
            await perform(tr("Checkout"), undo: .keep) { try await $0.switchDetached(hash) }
        }
    }

    func create(_ prompt: NamePrompt, named name: String, message: String = "") async {
        switch prompt {
        case .branch(let start): await perform(tr("Creando rama"), undo: .keep) { try await $0.createBranch(name, at: start) }
        case .tag(let hash): await perform(tr("Creando etiqueta")) { try await $0.createTag(name, at: hash, message: message) }
        case .rename(let branch):
            await perform(tr("Renombrando rama")) { try await $0.renameBranch(branch.name, to: name) }
        }
    }

    func confirmDelete(_ branch: Branch) {
        confirmation = Confirmation(
            title: tr("¿Eliminar la rama «\(branch.name)»?"),
            message: tr("Solo se elimina la rama local. Los commits sin fusionar dejarán de verse en el grafo."),
            button: tr("Eliminar")
        ) { await self.perform(tr("Eliminando rama")) { try await $0.deleteBranch(branch.name) } }
    }

    func showMessage(of tag: Tag) async {
        do {
            guard let message = try await client.message(of: tag) else {
                commandOutput = CommandOutput(title: tag.name, text: tr("Esta etiqueta no tiene mensaje: solo es un nombre para su commit."))
                return
            }
            let date = message.date?.formatted(date: .long, time: .shortened) ?? ""
            commandOutput = CommandOutput(title: tag.name, text: "\(message.author) · \(date)\n\n\(message.text)")
        } catch { errorMessage = error.localizedDescription }
    }

    func confirmDelete(_ tag: Tag) {
        confirmation = Confirmation(title: tr("¿Eliminar la etiqueta «\(tag.name)»?"),
                                    message: tr("Solo se elimina la etiqueta local."), button: tr("Eliminar")) {
            await self.perform(tr("Eliminando etiqueta")) { try await $0.deleteTag(tag.name) }
        }
    }

    /// Merges into the current branch, or into `target` after switching to it.
    func merge(_ ref: String, into target: String? = nil, mode: MergeMode = .preferred) async {
        let current = status.branch, name = references.ref(ref)
        let succeeded = await perform(tr("Fusionando \(ref)"), undo: .keep) { client in
            if let target, target != current { try await client.switchTo(branch: target) }
            try await client.merge(name, mode: mode)
        }
        // Also with conflicts: git keeps no trace of a squash, so the text would be lost.
        guard mode == .squash, succeeded || status.hasConflicts,
              let message = try? await client.squashMessage(name) else { return }
        if commitMessage.isEmpty { commitMessage = message }
        // Not only the screen: the panel would keep showing the old commit until something else refreshed it.
        await setWorkspace(.changes)
    }

    func rebase(onto ref: String) async {
        let name = references.ref(ref)
        let run: @MainActor @Sendable () async -> Void = { _ = await self.perform(tr("Rebase sobre \(ref)"), undo: .keep) { try await $0.rebase(onto: name) } }
        guard await confirmsConflicts(in: { try await $0.firstConflict(picking: $0.commitsToRebase("HEAD", onto: name), onto: name) },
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
        let run: @MainActor @Sendable () async -> Void = { _ = await self.perform("Cherry-pick", undo: .keep) { try await $0.cherryPick(hashes) } }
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
    func revert(_ hash: String) async { await perform(tr("Revirtiendo commit"), undo: .keep) { try await $0.revert(hash) } }

    func confirmRevertMerge(_ commit: Commit) {
        confirmation = Confirmation(title: tr("¿Revertir esta fusión?"),
                                    message: tr("Un commit nuevo quita lo que trajo la otra rama. Git la seguirá dando por fusionada: para volver a traer esos cambios tendrás que revertir ese commit."),
                                    button: tr("Revertir")) {
            await self.perform(tr("Revirtiendo commit"), undo: .keep) { try await $0.revertMerge(commit.hash) }
        }
    }

    func reset(to commit: Commit, mode: ResetMode) async {
        guard mode == .hard else {
            await perform(tr("Reset"), undo: mode == .soft ? .soft : .mixed) { try await $0.reset(to: commit.hash, mode: mode) }
            return
        }
        confirmHardReset(to: commit)
    }

    func continueOperation() async {
        guard let operation else { return }
        await perform(tr("Continuando \(operation.rawValue)")) { try await $0.continueOperation(operation) }
    }

    /// A merge has no commits to leave out.
    var canSkipCommit: Bool { [.rebase, .cherryPick, .revert].contains(operation) }

    /// What the commit brought was already there, and git refuses to go on with nothing to commit.
    var isCommitEmpty: Bool { [.cherryPick, .revert].contains(operation) && status.staged.isEmpty && !status.hasConflicts }

    func skipCommit() async {
        guard let operation, canSkipCommit else { return }
        let run: @MainActor @Sendable () async -> Void = {
            _ = await self.perform(tr("Omitiendo commit")) { try await $0.skipCommit(operation) }
        }
        guard !status.isClean else { return await run() }
        confirmation = Confirmation(title: tr("¿Omitir este commit?"),
                                    message: tr("Sus cambios no se aplicarán y se perderá lo que hayas resuelto en él. Se sigue con el siguiente, si lo hay."),
                                    button: tr("Omitir commit"), action: run)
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
        // It installs its hooks, which the user has just asked for.
        await RepositoryTrust().acceptingNew(in: client) {
            await perform(tr("Configurando LFS")) { try await $0.trackWithLFS(pattern) }
        }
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
        guard await perform(title, { client in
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
        await perform(tr("Terminando bisect")) { try await $0.resetBisect() }
        bisectCulprit = nil
    }
    func apply(_ stash: Stash) async { await perform(tr("Aplicando stash")) { try await $0.applyStash(stash) } }
    func pop(_ stash: Stash) async { await perform(tr("Recuperando stash")) { try await $0.popStash(stash) } }

    func confirmDrop(_ stash: Stash) {
        confirmation = Confirmation(title: tr("¿Eliminar este stash?"),
                                    message: tr("«\(stash.message)» se podrá recuperar durante \(DiscardedChanges.days) días en Repositorio > Recuperar trabajo…"),
                                    button: tr("Eliminar")) {
            await self.perform(tr("Eliminando stash")) { try await $0.dropStash(stash) }
        }
    }
}
