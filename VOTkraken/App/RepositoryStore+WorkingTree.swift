import Foundation

/// Staging, committing, and talking to the remotes.
extension RepositoryStore {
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

    var canToggleStaging: Bool { !isBusy && [.unstaged, .staged].contains(selectedFile?.source) }

    /// The file on screen, whole.
    func toggleStagingOfSelectedFile() async {
        guard canToggleStaging, let selectedFile else { return }
        if selectedFile.source == .staged { await unstage([selectedFile.file]) } else { await stage([selectedFile.file]) }
    }

    /// Stages or unstages a hunk, or only some of its lines.
    func toggleStaging(of hunk: DiffHunk, lines: Set<DiffLine.ID> = []) async {
        guard let diff, let source = selectedFile?.source else { return }
        let reverse = source == .staged
        let patch = lines.isEmpty ? diff.patch(for: hunk) : diff.patch(for: hunk, lines: lines, reverse: reverse)
        await perform(tr("Aplicando fragmento")) { try await $0.applyToIndex(patch, reverse: reverse) }
    }

    func confirmDiscard(_ hunk: DiffHunk) {
        guard let patch = diff?.patch(for: hunk), let path = selectedFile?.file.path else { return }
        confirmation = Confirmation(title: tr("¿Descartar este fragmento?"),
                                    message: discardMessage(path), button: tr("Descartar")) {
            await self.discard(path, tr("Descartando fragmento")) { try await $0.discardFromWorkingTree(patch) }
        }
    }

    func resolve(_ file: FileChange, using side: ConflictSide) async {
        await perform(tr("Resolviendo conflicto")) { try await $0.resolve(file, using: side) }
    }

    func save(_ conflict: ConflictFile, to path: String) async {
        if let data = conflict.resolved { await save(data, resolving: conflict, to: path) }
    }

    func save(_ data: Data, resolving conflict: ConflictFile, to path: String) async {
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
                : discardMessage(file.path),
            button: isUntracked ? tr("Mover a la Papelera") : tr("Descartar")
        ) { await self.discard(file.path, tr("Descartando cambios")) { try await $0.discard(file) } }
    }

    private func discardMessage(_ path: String) -> String {
        canPutBack(path) ? tr("Los cambios sin preparar se quitarán. Podrás recuperarlos mientras siga el aviso.")
            : tr("Los cambios sin preparar se perderán. No se puede deshacer.")
    }

    /// Neither links nor files too big to keep in memory.
    private func canPutBack(_ path: String) -> Bool {
        guard let details = try? FileManager.default.attributesOfItem(atPath: client.url(path).path) else { return false }
        return details[.type] as? FileAttributeType == .typeRegular && details[.size] as? Int ?? .max <= 50_000_000
    }

    /// Not one of git's changes, so its undo knows nothing about it: the window offers to put it back.
    func discard(_ path: String, _ title: String, _ work: @escaping @Sendable (GitClient) async throws -> Void) async {
        let before = canPutBack(path) ? try? client.readFile(path) : nil
        guard await perform(title, work), let before, let after = try? client.readFile(path), after != before else { return }
        reverted = RevertedChange(path: path, before: before, after: after)
    }

    /// Amending rewrites a commit that may already be on the remote, where a plain push would be rejected.
    var canPushAfterCommit: Bool { !remotes.isEmpty && status.branch != nil && !isAmending }

    func commit(pushing: Bool = false) async {
        guard canCommit else { return }
        let shouldPush = pushing && canPushAfterCommit
        let message = commitMessage, amend = isAmending
        if await perform(tr("Creando commit"), undo: .soft, { try await $0.commit(message: message, amend: amend) }) {
            // Hooks may take a while: what was written meanwhile is for the next commit.
            if commitMessage == message { commitMessage = "" }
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
        guard !isBusy, backgroundFetch == nil, !remotes.isEmpty else { return }
        let task = Task { [client] in _ = try? await client.fetch() }
        backgroundFetch = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        backgroundFetch = nil
        if !isBusy { await refresh(reportingErrors: false) }
    }

    func pull(_ mode: PullMode = .preferred) async { 
        let autostash = UserDefaults.standard.bool(forKey: "pullAutostash")
        await perform(tr("Pull"), undo: .keep) { try await $0.pull(mode, autostash: autostash) }
    }

    func push() async {
        guard let branch = currentBranch else {
            errorMessage = tr("No hay ninguna rama activa para enviar.")
            return
        }
        if branch.upstream != nil && !branch.upstreamGone {
            await perform(tr("Push")) { try await $0.push(branch.name) }
        } else if let remote = preferredRemote {
            await perform(tr("Push")) { try await $0.push(branch: branch.name, settingUpstreamOn: remote) }
        } else {
            errorMessage = tr("Este repositorio no tiene ningún remoto.")
        }
    }

    var preferredRemote: String? { (remotes.first { $0.name == "origin" } ?? remotes.first)?.name }

    func confirmForcePush() async {
        guard let branch = currentBranch, branch.upstream != nil, let destination = try? await client.pushDestination(of: branch.name) else {
            errorMessage = tr("La rama actual todavía no existe en ningún remoto. Usa Push.")
            return
        }
        let name = "\(destination.remote)/\(destination.ref.dropping(prefix: "refs/heads/") ?? destination.ref)"
        confirmation = Confirmation(
            title: tr("¿Forzar el push a «\(name)»?"),
            message: tr("Reescribe la historia remota. Git lo rechazará si allí hay commits que tu rama nunca ha tenido."),
            button: tr("Forzar push")
        ) { await self.perform(tr("Force push")) { try await $0.forcePush(branch.name) } }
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
}
