import Foundation

/// What a file was before the comparator changed it, kept so it can be put back.
struct RevertedChange: Equatable, Sendable {
    let path: String
    let before: Data
    let after: Data
}

/// Two versions of a file face to face, filling the window.
extension RepositoryStore {
    func compare(_ selection: FileSelection) async {
        if selectedFile != selection { await show(selection) }
        isComparing = selectedFile == selection
    }

    /// The files next to the open one, to go through them without leaving.
    var filesToCompare: [FileSelection] {
        guard let source = selectedFile?.source else { return [] }
        if let folders { return folders.entries.filter { $0.kind != nil }.map(folders.selection) }
        let files: [FileChange] = switch source {
        case .unstaged: status.unstaged
        case .staged: status.staged
        case .commit(let hash): detail?.commit.hash == hash ? detail?.files ?? [] : []
        case .range: reviewFiles
        case .files: []
        }
        return files.filter { !$0.isDeleteConflict }.map { FileSelection(file: $0, source: source) }
    }

    func compareNext(_ offset: Int) async {
        let files = filesToCompare
        guard let selectedFile, let index = files.firstIndex(of: selectedFile), files.indices.contains(index + offset) else { return }
        await compare(files[index + offset])
    }

    /// Stages the block, or takes it out of what is staged.
    func toggleStaging(_ lines: Set<DiffLine.ID>, of diff: FileDiff) async {
        guard let hunk = diff.hunks.first, let source = selectedFile?.source else { return }
        let reverse = source == .staged, patch = diff.patch(for: hunk, lines: lines, reverse: reverse)
        await perform(tr("Aplicando fragmento")) { try await $0.applyToIndex(patch, reverse: reverse) }
    }

    /// Puts the lines of the left in the user's file. Git refuses if the file changed since it was read.
    func revert(_ lines: Set<DiffLine.ID>, of diff: FileDiff) async {
        guard let hunk = diff.hunks.first, let path = selectedFile?.file.path, let before = try? client.readFile(path) else { return }
        let patch = diff.patch(for: hunk, lines: lines, reverse: true)
        // Not one of git's changes, so its undo knows nothing about it.
        guard await perform(tr("Descartando fragmento"), recordsUndo: false, { try await $0.discardFromWorkingTree(patch) }),
              let after = try? client.readFile(path) else { return }
        reverted = RevertedChange(path: path, before: before, after: after)
    }

    /// `right` is what the file on the right had when it was read.
    func save(_ data: Data, over right: Data) async {
        guard let selection = selectedFile else { return }
        let path = selection.file.path
        switch selection.source {
        case .unstaged, .files: await write(data, to: path, expecting: right)
        case .staged, .commit, .range:
            // The other side is not the user's file, which may have more changes.
            confirmation = Confirmation(title: tr("¿Guardar el resultado en «\(selection.file.fileName)»?"),
                                        message: tr("Sustituye todo el contenido de tu archivo. Podrás recuperarlo mientras siga el aviso."), button: tr("Guardar")) {
                await self.write(data, to: path, expecting: nil)
            }
        }
    }

    private func write(_ data: Data, to path: String, expecting expected: Data?) async {
        guard let before = try? client.readFile(path) else {
            errorMessage = tr("El archivo ya no está en tu carpeta.")
            return
        }
        guard before != data else { return isMerging = false }
        guard await perform(tr("Guardando el resultado"), recordsUndo: false, { client in
            let now = try client.readFile(path)
            guard now == before, expected == nil || now == expected else {
                throw GitError(command: "", message: tr("El archivo ha cambiado en disco. Vuelve a abrirlo antes de guardar."))
            }
            try client.overwrite(path, with: data)
        }) else { return }
        reverted = RevertedChange(path: path, before: before, after: data)
        isMerging = false
        await reloadFiles()
    }

    func undoRevert() async {
        guard let change = reverted else { return }
        reverted = nil
        await perform(tr("Recuperando el cambio"), recordsUndo: false) { client in
            guard try client.readFile(change.path) == change.after else {
                throw GitError(command: "", message: tr("El archivo ha cambiado desde entonces, así que no se ha tocado."))
            }
            try client.overwrite(change.path, with: change.before)
        }
        await reloadFiles()
    }

    /// Files outside the repository do not change its state, so nothing else reads them again.
    private func reloadFiles() async {
        if case .files = selectedFile?.source { await reloadDiff(reportingErrors: true) }
    }

    func compare(_ left: URL, with right: URL) async {
        await compare(FileSelection(file: FileChange(path: right.path, kind: .modified), source: .files(left: left, right: right)))
    }

    /// Back to the file, if it has a place of its own in the window.
    func openInk(_ selection: FileSelection) {
        switch selection.source {
        case .unstaged, .staged: ink = InkTarget(path: selection.file.path, hash: nil)
        case .commit(let hash), .range(_, let hash): ink = InkTarget(path: selection.file.path, hash: hash)
        case .files: break // Without a history of its own.
        }
    }

    func closeComparison() {
        if folders != nil {
            closeDiff()
            // What was saved from the comparator may have made them equal.
            Task { await reloadFolders() }
        } else if case .files = selectedFile?.source {
            closeDiff()
        } else {
            isComparing = false
        }
    }
}
