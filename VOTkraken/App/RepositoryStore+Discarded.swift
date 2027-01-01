import Foundation
import Synchronization

/// Throwing away what is not in any commit, and getting it back.
extension RepositoryStore {
    /// Neither links nor files too big to keep.
    func canKeep(_ path: String) -> Bool { DiscardedChanges.size(of: client.url(path)) != nil }

    func discardMessage(_ path: String) -> String {
        canKeep(path) ? tr("Los cambios sin preparar se quitarán. Quedará una copia \(DiscardedChanges.days) días en Repositorio > Recuperar trabajo…")
            : tr("Los cambios sin preparar se perderán. No se puede deshacer.")
    }

    /// Not one of git's changes, so its undo knows nothing about it: the window offers to put it back, and a copy stays for later.
    @discardableResult
    func discard(_ path: String, _ title: String, _ work: @escaping @Sendable (GitClient) async throws -> Void) async -> Bool {
        let before = canKeep(path) ? try? client.readFile(path) : nil
        let kept = Mutex<DiscardedChange?>(nil)
        let succeeded = await perform(title) { client in
            if before != nil {
                let copy = try await Self.copies([path], in: client).first
                kept.withLock { $0 = copy }
            }
            try await work(client)
        }
        let copy = kept.withLock { $0 }, after = try? client.readFile(path)
        // Nothing was lost: it is as it was, or in the Trash.
        if let copy, after == nil || after == before { await forget([copy]) }
        guard succeeded, let before, let after, after != before else { return succeeded }
        reverted = RevertedChange(path: path, before: before, after: after, copy: copy)
        return true
    }

    /// Without a copy nothing is thrown away, so a failure here stops the rest.
    private nonisolated static func copies(_ paths: [String], in client: GitClient) async throws -> [DiscardedChange] {
        let changes = try await client.discardedChanges()
        var made: [DiscardedChange] = []
        do {
            for path in paths { if let copy = try changes.keep(path) { made.append(copy) } }
        } catch {
            made.forEach(changes.forget)
            throw GitError(command: "", message: tr("No se pudo guardar una copia, así que no se ha quitado nada: \(error.localizedDescription)"))
        }
        return made
    }

    /// Tracked files with changes, and whether all of them fit in the copies.
    private var changedFilesToKeep: (paths: [String], fit: Bool) {
        let paths = Set((status.staged + status.unstaged).filter { $0.kind != .untracked }.map(\.path)).sorted()
            .filter { (try? FileManager.default.attributesOfItem(atPath: client.url($0).path)) != nil }
        let sizes = paths.compactMap { DiscardedChanges.size(of: client.url($0)) }
        return (paths, sizes.count == paths.count && sizes.reduce(0, +) <= DiscardedChanges.totalLimit)
    }

    func confirmHardReset(to commit: Commit) {
        let (paths, fit) = changedFilesToKeep
        confirmation = Confirmation(
            title: tr("¿Reset hard a \(commit.shortHash)?"),
            message: fit && !paths.isEmpty
                ? tr("Se quitarán todos los cambios sin commit de archivos con seguimiento. Quedará una copia de cada archivo, tal como está ahora, \(DiscardedChanges.days) días en Repositorio > Recuperar trabajo…")
                : tr("Se perderán todos los cambios sin commit de archivos con seguimiento. No se puede deshacer."),
            button: tr("Reset hard")
        ) {
            let kept = Mutex<[DiscardedChange]>([])
            let succeeded = await self.perform(tr("Reset"), undo: .keep) { client in
                if fit {
                    let copies = try await Self.copies(paths, in: client)
                    kept.withLock { $0 = copies }
                }
                try await client.reset(to: commit.hash, mode: .hard)
            }
            if !succeeded { await self.forget(kept.withLock { $0 }) }
        }
    }

    // MARK: Getting it back

    func discardedChanges() async -> [DiscardedChange] {
        guard let changes = try? await client.discardedChanges() else { return [] }
        changes.clean()
        return changes.all()
    }

    func droppedStashes() async -> [DroppedStash] { (try? await client.droppedStashes()) ?? [] }

    func forget(_ stash: DroppedStash) async {
        do { try await client.forget(stash) } catch { errorMessage = error.localizedDescription }
    }

    func recover(_ stash: DroppedStash) async { await perform(tr("Recuperando stash")) { try await $0.recover(stash) } }

    func forget(_ copies: [DiscardedChange]) async {
        guard !copies.isEmpty, let changes = try? await client.discardedChanges() else { return }
        copies.forEach(changes.forget)
    }

    /// What the file has now is kept too, so this can also be undone.
    func recover(_ change: DiscardedChange) async {
        do {
            let data = try Data(contentsOf: try await client.discardedChanges().contents(of: change))
            // Also a link that leads nowhere.
            guard (try? FileManager.default.attributesOfItem(atPath: client.url(change.path).path)) != nil else {
                await perform(tr("Recuperando el cambio")) { try $0.create(change.path, with: data) }
                return
            }
            if try client.readFile(change.path) == data {
                errorMessage = tr("«\(change.fileName)» ya tiene ese contenido.")
                return
            }
            await discard(change.path, tr("Recuperando el cambio")) { try $0.overwrite(change.path, with: data) }
        } catch { errorMessage = error.localizedDescription }
    }

    /// The copy on the left and the file on the right, to take only some parts.
    func compare(_ change: DiscardedChange) async {
        guard let changes = try? await client.discardedChanges() else { return }
        await compare(changes.contents(of: change), with: client.url(change.path))
    }
}
