import Foundation

/// Undoing and redoing what git did.
extension RepositoryStore {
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

    private func isAt(_ state: HeadPosition) -> Bool {
        operation == nil && status.headHash == state.hash && status.branch == state.branch
    }

    func undo() async {
        guard !isBusy, undoTitle != nil, let change = undoStack.last else { return }
        if !change.switchedBranch || change.movedFrom != nil, !change.cameFromRemote, let hash = change.after.hash,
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
        if await move(change, isUndoing: true, title: tr("Deshaciendo")) {
            undoStack.removeLast()
            redoStack.append(change)
        }
    }

    func redo() async {
        guard !isBusy, redoTitle != nil, let change = redoStack.last else { return }
        if await move(change, isUndoing: false, title: tr("Rehaciendo")) {
            redoStack.removeLast()
            undoStack.append(change)
        }
    }

    private func move(_ change: HeadChange, isUndoing: Bool, title: String) async -> Bool {
        let state = isUndoing ? change.before : change.after, expected = isUndoing ? change.after : change.before
        guard let hash = state.hash else { return false }
        let way = change.way, switched = change.switchedBranch
        return await perform(title) { client in
            // The screen may not know yet about a commit made outside, and it would be lost.
            let now = try await client.position()
            guard now.hash == expected.hash, now.branch == expected.branch else {
                throw GitError(command: "", message: tr("La rama «\(now.branch ?? "HEAD")» ha cambiado desde entonces, así que se queda como está."))
            }
            if !switched {
                try await client.moveHead(to: hash, way)
            } else if let branch = state.branch {
                try await client.switchTo(branch: branch)
            } else {
                try await client.switchDetached(hash)
            }
            // The action also moved the branch it switched to.
            guard switched, let old = change.movedFrom, let branch = change.after.branch, let new = change.after.hash else { return }
            if isUndoing {
                try await client.moveBranch(branch, to: old, from: new)
            } else if try await client.resolve("HEAD") == old {
                try await client.moveHead(to: new, .keep)
            } else {
                throw GitError(command: "", message: tr("La rama «\(branch)» ha cambiado desde entonces, así que se queda como está."))
            }
        }
    }
}
