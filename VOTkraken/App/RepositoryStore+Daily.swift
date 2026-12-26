import AppKit
import Foundation
import Synchronization

enum RepositorySheet: String, Identifiable {
    case stash, lfs, reflog, cleanup, identity, gitFlow, statistics, stack, worktree, remote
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
        await perform(tr("Revirtiendo \(hashes.count) commits")) { try await $0.revert(hashes) }
    }

    func compareSelected() async {
        let commits = selectedCommits
        guard commits.count == 2 else { return }
        multiSelection = []
        await startReview(base: commits[1].hash, head: commits[0].hash, isDirect: true)
    }

    // MARK: Files

    func ignore(_ pattern: String) async {
        await perform(tr("Editando .gitignore"), recordsUndo: false) { try $0.ignore(pattern) }
    }

    func confirmRestore(_ path: String, from hash: String) {
        confirmation = Confirmation(title: tr("¿Restaurar «\((path as NSString).lastPathComponent)»?"),
                                    message: tr("El archivo vuelve a como estaba en \(hash.prefix(7)). Se pierden sus cambios sin commit."),
                                    button: tr("Restaurar")) {
            await self.perform(tr("Restaurando archivo"), recordsUndo: false) { try await $0.restore(path, from: hash) }
        }
    }

    /// Does not block the repository: the tool may stay open for a long time.
    func openDiffTool(_ selection: FileSelection) async {
        let tool = UserDefaults.standard.string(forKey: ExternalApp.diffToolKey) ?? "opendiff"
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
                patch = Data((text.hasSuffix("\n") ? text : text + "\n").utf8)
            } else {
                let panel = NSOpenPanel()
                guard panel.runModal() == .OK, let url = panel.url else { return }
                patch = try Data(contentsOf: url)
            }
            await perform(tr("Aplicando parche"), recordsUndo: false) { try await $0.apply(patch) }
        } catch { errorMessage = error.localizedDescription }
    }

    // MARK: Web and scripts

    var webRemote: WebRemote? {
        (remotes.first { $0.name == preferredRemote }).flatMap { WebRemote(address: $0.address) }
    }

    func run(_ command: CustomCommand) async {
        var hash = status.headHash ?? ""
        if case .commit(let selected) = selection { hash = selected }
        let variables = ["BRANCH": status.branch ?? "", "SHA": hash, "REPO": client.root.path]
        let output = Mutex("")
        let script = command.script
        if await perform(command.name, recordsUndo: false, { client in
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
        await perform(tr("Eliminando ramas"), recordsUndo: false) { try await $0.deleteBranches(names) }
    }

    func setIdentity(_ identity: GitIdentity) async {
        await perform(tr("Guardando identidad"), recordsUndo: false) { try await $0.setIdentity(identity) }
    }
}
