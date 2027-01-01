import AppKit
import Foundation
import Synchronization

enum RepositorySheet: Hashable, Identifiable {
    case stash, lfs, reflog, cleanup, identity, gitFlow, statistics, stack, worktree, remote, publish, partial
    /// Of a version, or of what has been done since the last one.
    case notes(of: Tag?)
    /// Any two files; one of them may be known already.
    case compare(with: URL?)
    case compareFolders
    var id: Self { self }
}

struct CommandOutput: Identifiable {
    let id = UUID()
    let title: String
    let text: String
}

/// A commit dropped onto another one, waiting for the user to choose what to do.
struct CommitDrop: Hashable, Identifiable {
    static let prefix = "commit:"
    let source: String
    let target: String
    var id: Self { self }
}

struct FragmentRequest: Identifiable, Hashable {
    let path: String
    let lines: ClosedRange<Int>
    let hash: String
    var id: Self { self }
}

extension RepositoryStore {
    // MARK: Selecting several commits

    /// From newest to oldest, as in the graph.
    var selectedCommits: [Commit] {
        multiSelection.isEmpty ? [] : graph.rows.lazy.map(\.commit).filter { self.multiSelection.contains($0.hash) }
    }

    /// The first ⌘-click also keeps the commit that was already selected.
    func toggleInSelection(_ hash: String, keepingCurrent: Bool = false) {
        if keepingCurrent, multiSelection.isEmpty, case .commit(let current) = selection, current != hash,
           graph.rows.contains(where: { $0.id == current }) {
            multiSelection = [current]
        }
        multiSelection.formSymmetricDifference([hash])
    }

    func extendSelection(to hash: String) {
        guard case .commit(let current) = selection,
              let a = graph.rows.firstIndex(where: { $0.id == current }),
              let b = graph.rows.firstIndex(where: { $0.id == hash }) else { return }
        multiSelection = Set(graph.rows[min(a, b)...max(a, b)].filter { !$0.commit.isWIP }.map(\.id))
    }

    func cherryPickSelected() async {
        let commits = Array(selectedCommits.reversed())
        multiSelection = []
        await cherryPick(commits)
    }

    func revertSelected() async {
        let hashes = selectedCommits.map(\.hash)
        multiSelection = []
        await perform(tr("Revirtiendo \(hashes.count) commits"), undo: .keep) { try await $0.revert(hashes) }
    }

    func compareSelected() async {
        let commits = selectedCommits
        guard commits.count == 2 else { return }
        multiSelection = []
        await startReview(base: commits[1].hash, head: commits[0].hash, isDirect: true)
    }

    /// Adds the new remote and pushes the current branch, if it has commits.
    func connect(to address: String, on kind: ForgeKind) async {
        let name = remotes.contains { $0.name == "origin" } ? kind.rawValue.lowercased() : "origin"
        let branch = status.headHash == nil ? nil : currentBranch?.name
        await perform(tr("Publicando en \(kind.rawValue)")) {
            try await $0.addRemote(Remote(name: name, address: address))
            if let branch { try await $0.push(branch: branch, settingUpstreamOn: name) }
        }
    }

    func setFolders(_ folders: [String]?) async {
        await perform(tr("Cambiando las carpetas")) { try await $0.setFolders(folders) }
    }

    func fetchWholeHistory() async {
        await perform(tr("Descargando la historia")) { try await $0.fetchWholeHistory() }
    }

    // MARK: Older commits

    func addStaged(to commit: Commit) async {
        let run: @MainActor @Sendable () async -> Void = {
            _ = await self.perform(tr("Añadiendo al commit"), undo: .keep) { try await $0.addStaged(to: commit.hash) }
        }
        guard (try? await client.isPublished(commit.hash)) == true else { return await run() }
        confirmation = Confirmation(
            title: tr("¿Cambiar un commit que ya se envió?"),
            message: tr("«\(commit.subject)» ya está en el remoto. Al añadirle cambios se reescriben él y los posteriores, y tendrás que hacer force push."),
            button: tr("Añadir"), action: run)
    }

    func cherryPickWithoutCommit(_ commit: Commit) async {
        if await perform("Cherry-pick", { try await $0.cherryPickWithoutCommit(commit.hash) }) { await setWorkspace(.changes) }
    }

    func exportZip(of ref: String, named name: String) async {
        let base = "\(self.name)-\(name.replacingOccurrences(of: "/", with: "-"))"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = base + ".zip"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        await perform(tr("Exportando \(url.lastPathComponent)")) { try await $0.archive(ref, to: url, prefix: base) }
    }

    func confirmDeleteEverywhere(_ tag: Tag) {
        guard let remote = preferredRemote else { return confirmDelete(tag) }
        confirmation = Confirmation(title: tr("¿Eliminar la etiqueta «\(tag.name)» también de \(remote)?"),
                                    message: tr("Desaparece para todos los que usan el repositorio. En GitHub, una release publicada con ella vuelve a ser un borrador."),
                                    button: tr("Eliminar")) {
            await self.perform(tr("Eliminando etiqueta")) {
                // First the remote one: if it fails, nothing has changed.
                try await $0.deleteRemoteTag(tag.name, from: remote)
                try await $0.deleteTag(tag.name)
            }
        }
    }

    // MARK: Files

    func ignore(_ pattern: String) async {
        await perform(tr("Editando .gitignore")) { try $0.ignore(pattern) }
    }

    func confirmRestore(_ path: String, from hash: String) {
        confirmation = Confirmation(title: tr("¿Restaurar «\((path as NSString).lastPathComponent)»?"),
                                    message: canKeep(path)
                                        ? tr("El archivo vuelve a como estaba en \(hash.prefix(7)). El contenido que tiene ahora se puede recuperar en Repositorio > Recuperar trabajo…")
                                        : tr("El archivo vuelve a como estaba en \(hash.prefix(7)). Se pierden sus cambios sin commit."),
                                    button: tr("Restaurar")) {
            await self.discard(path, tr("Restaurando archivo")) { try await $0.restore(path, from: hash) }
        }
    }

    /// Does not block the repository: the tool may stay open for a long time.
    func openDiffTool(_ selection: FileSelection) async {
        let tool = UserDefaults.standard.string(forKey: ExternalApp.diffToolKey) ?? ExternalApp.ownDiffTool
        guard tool != ExternalApp.ownDiffTool, selection.file.kind != .untracked else { return await compare(selection) }
        do { try await client.openDiffTool(selection, tool: tool) } catch { errorMessage = error.localizedDescription }
    }

    /// Shows a file as it was in a commit, with who wrote each line.
    func showFile(_ path: String, at hash: String) async {
        await show(FileSelection(file: FileChange(path: path, kind: .modified), source: .commit(hash)))
        await setFileMode(.blame)
    }

    // MARK: Patches

    func copyPatch(of hashes: [String]) async {
        do {
            ExternalApp.copy(String(decoding: try await client.patch(of: hashes), as: UTF8.self))
        } catch { errorMessage = error.localizedDescription }
    }

    func savePatch(of hashes: [String], suggestedName: String) async {
        do {
            let patch = try await client.patch(of: hashes)
            let panel = NSSavePanel()
            panel.nameFieldStringValue = suggestedName + ".patch"
            if panel.runModal() == .OK, let url = panel.url { try patch.write(to: url) }
        } catch { errorMessage = error.localizedDescription }
    }

    func applyPatch(fromClipboard: Bool) async {
        do {
            let patch: Data
            if fromClipboard {
                guard let text = NSPasteboard.general.string(forType: .string), text.contains("diff --git ") else {
                    errorMessage = tr("El portapapeles no contiene un parche de git.")
                    return
                }
                patch = Data((text.last?.isNewline == true ? text : text + "\n").utf8)
            } else {
                let panel = NSOpenPanel()
                guard panel.runModal() == .OK, let url = panel.url else { return }
                patch = try Data(contentsOf: url)
            }
            await perform(tr("Aplicando parche")) { try await $0.apply(patch) }
        } catch { errorMessage = error.localizedDescription }
    }

    // MARK: Web and scripts

    var webRemote: WebRemote? {
        (remotes.first { $0.name == preferredRemote }).flatMap { WebRemote(address: ForgeRepository(address: $0.address)?.webURL.absoluteString ?? $0.address) }
    }

    func run(_ command: CustomCommand) async {
        var hash = status.headHash ?? ""
        if case .commit(let selected) = selection { hash = selected }
        let variables = ["BRANCH": status.branch ?? "", "SHA": hash, "REPO": client.root.path]
        let output = Mutex("")
        let script = command.script
        if await perform(command.name, { client in
            let text = try await client.runScript(script, variables: variables)
            output.withLock { $0 = text }
        }) {
            let text = output.withLock { $0 }.trimmingCharacters(in: .whitespacesAndNewlines)
            commandOutput = CommandOutput(title: command.name, text: text.isEmpty ? tr("Terminado sin salida.") : text)
        }
    }

    // MARK: Branches

    func togglePin(_ ref: String) {
        pins.formSymmetricDifference([ref])
        UserDefaults.standard.set(pins.isEmpty ? nil : pins.sorted(), forKey: "pins:" + client.root.path)
    }

    func deleteBranches(_ names: [String]) async {
        await perform(tr("Eliminando ramas")) { try await $0.deleteBranches(names) }
    }

    func setIdentity(_ identity: GitIdentity) async {
        await perform(tr("Guardando identidad")) { try await $0.setIdentity(identity) }
    }
}
