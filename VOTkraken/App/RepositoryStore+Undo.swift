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
}
