import SwiftUI

/// Branches built one on top of another, with a pull request each.
struct StackSheet: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [RepositoryStore.StackEntry]?
    @State private var isWorking = false
    @State private var failure: String?
    @AppStorage(GitClient.updateRefsKey) private var updateRefs = false

    private var pending: Int { (entries ?? []).count { $0.pull == nil || $0.pull?.base.ref != $0.base } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ramas apiladas").font(.title2.bold())
            Text("Cada rama parte de la anterior y su pull request apunta a ella. Así se revisan cambios grandes por partes.")
                .foregroundStyle(.secondary)
            if let entries {
                if entries.isEmpty {
                    ContentUnavailableView("Sin ramas apiladas", systemImage: "square.stack.3d.up",
                                           description: Text("Crea una rama, haz commits y crea otra rama encima. Hace falta un remoto de GitHub, GitLab o Bitbucket."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    list(entries)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let failure { Text(failure).foregroundStyle(Theme.removed).textSelection(.enabled) }
            Toggle("Mantener la pila al hacer rebase (--update-refs)", isOn: $updateRefs)
            HStack {
                Button("Nueva rama encima…") {
                    dismiss()
                    // Two sheets cannot swap in the same update.
                    Task { try? await Task.sleep(for: .milliseconds(400)); store.prompt = .branch(at: nil) }
                }
                Spacer()
                Button("Cerrar") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Enviar ramas") {
                    run { await store.pushStack(entries ?? []); return store.errorMessage == nil }
                }
                .disabled(entries?.allSatisfy(\.isPushed) != false)
                Button("Crear y ordenar las pull requests") { run { await store.syncStack(entries ?? []) } }
                    .mainButton()
                    .disabled(pending == 0 || entries?.allSatisfy(\.isPushed) != true || store.pullRequests == nil)
                    .help("Primero hay que enviar las ramas")
            }
            .disabled(isWorking || store.isBusy)
        }
        .padding(20).frame(width: 640, height: 480)
        .task {
            // A filtered list could hide a pull request that already exists.
            if store.pullRequests == nil || store.pullQuery != ItemQuery() { await store.loadPullRequests(ItemQuery()) }
            failure = store.pullRequestError
            entries = await store.stack()
        }
    }

    private func run(_ work: @escaping () async -> Bool) {
        isWorking = true
        failure = nil
        Task {
            if await !work() { failure = store.takeError() }
            entries = await store.stack()
            isWorking = false
        }
    }

    private func list(_ entries: [RepositoryStore.StackEntry]) -> some View {
        List {
            // The top of the stack goes first, as in the graph.
            ForEach(entries.reversed()) { entry in
                HStack {
                    Image(systemName: "square.stack.3d.up").foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.branch.name).fontWeight(entry.branch.isCurrent ? .bold : .regular)
                        Text("sobre \(entry.base) · \(entry.subject)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if !entry.isPushed { Text("Sin enviar").font(.caption).foregroundStyle(Theme.warning) }
                    if let pull = entry.pull {
                        if pull.base.ref != entry.base { Text("Apunta a \(pull.base.ref)").font(.caption).foregroundStyle(Theme.warning) }
                        Link("#\(String(pull.number))", destination: pull.htmlUrl)
                    } else {
                        Text("Sin pull request").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 3)
            }
        }
        .listWell()
    }
}
