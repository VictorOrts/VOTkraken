import Foundation

// Lo que Tentáculo hace fuera de la pantalla. La explicación general está al principio de Views/ComparisonView.swift.
//
// Hay dos formas de cambiar algo:
//
//   Por bloques    `toggleStaging` y `revert` hacen un parche con las líneas del bloque y git lo aplica.
//   Entero         `save` sustituye el archivo por el resultado de combinar.
//
// Lo que cambia tu archivo guarda antes una copia en `reverted`, para el aviso «Deshacer el cambio». Solo se guarda la
// última y en memoria: se pierde al hacer otro cambio, al descartar el aviso o al cerrar la app.
/// What a file was before the comparator changed it, kept so it can be put back.
struct RevertedChange: Equatable, Sendable {
    let path: String
    let before: Data
    let after: Data
}

/// Two versions of a file face to face, filling the window.
extension RepositoryStore {
    /// Abre Tentáculo. Si mientras se leía el archivo se eligió otro, no se abre.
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

    /// Pasa al archivo anterior (-1) o al siguiente (+1).
    func compareNext(_ offset: Int) async {
        let files = filesToCompare
        guard let selectedFile, let index = files.firstIndex(of: selectedFile), files.indices.contains(index + offset) else { return }
        await compare(files[index + offset])
    }

    /// Stages the block, or takes it out of what is staged.
    /// Tu archivo no se toca, solo lo preparado para el commit. Hay un único `hunk` porque el diff es del archivo entero.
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
        guard await perform(tr("Descartando fragmento"), { try await $0.discardFromWorkingTree(patch) }),
              let after = try? client.readFile(path) else { return }
        reverted = RevertedChange(path: path, before: before, after: after)
    }

    /// `right` is what the file on the right had when it was read.
    ///
    /// Si la derecha es tu archivo, se guarda directamente. Si es otra cosa (lo preparado o un commit), se pregunta
    /// antes, porque se sustituiría un archivo distinto del que se ve.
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

    /// Escribe el archivo y guarda cómo era. Lo vuelve a leer justo antes de escribir: si otro programa lo ha cambiado,
    /// no guarda nada y avisa. `expected` es `nil` cuando no hay una versión leída con la que comparar.
    private func write(_ data: Data, to path: String, expecting expected: Data?) async {
        guard let before = try? client.readFile(path) else {
            errorMessage = tr("El archivo ya no está en tu carpeta.")
            return
        }
        guard before != data else { return isMerging = false }
        guard await perform(tr("Guardando el resultado"), { client in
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

    /// Deja el archivo como estaba, pero solo si nadie lo ha tocado después.
    func undoRevert() async {
        guard let change = reverted else { return }
        reverted = nil
        await perform(tr("Recuperando el cambio")) { client in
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

    /// Compara dos archivos cualesquiera, estén o no en el repositorio.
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

    /// Vuelve a donde se estaba: a la comparación de carpetas, a la ventana normal o al diff del archivo.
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
