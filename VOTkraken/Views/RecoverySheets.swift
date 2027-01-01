import SwiftUI

/// Commits that no branch leads to, and changes that were never in a commit.
struct RecoverySheet: View {
    let store: RepositoryStore
    @State private var showsDiscarded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Recuperar trabajo").font(.title2.bold())
                Spacer()
                Picker("Qué recuperar", selection: $showsDiscarded) {
                    Text("Commits").tag(false)
                    Text("Cambios descartados").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if showsDiscarded { DiscardedList(store: store) } else { ReflogList(store: store) }
        }
        .padding(20)
        .frame(width: 640, height: 480)
    }
}

private struct DiscardedList: View {
    private enum Copy: Identifiable {
        case file(DiscardedChange), stash(DroppedStash)

        var id: String {
            switch self {
            case .file(let change): change.id.uuidString
            case .stash(let stash): stash.id
            }
        }
        var date: Date {
            switch self {
            case .file(let change): change.date
            case .stash(let stash): stash.date
            }
        }
        var file: DiscardedChange? { if case .file(let change) = self { change } else { nil } }
    }

    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var copies: [Copy]?
    @State private var selected: Copy.ID?

    var body: some View {
        let copy = copies?.first { $0.id == selected }
        VStack(alignment: .leading, spacing: 12) {
            Text("Copias de lo que has descartado, sustituido o eliminado desde la app. Se borran solas a los \(DiscardedChanges.days) días.")
                .foregroundStyle(.secondary)
            List(copies ?? [], selection: $selected) { copy in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        switch copy {
                        case .file(let change):
                            Text(verbatim: change.fileName).lineLimit(1)
                            Text(verbatim: change.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                        case .stash(let stash):
                            Text(verbatim: stash.message).lineLimit(1)
                            Text("Stash eliminado").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if let change = copy.file {
                        Text(verbatim: change.size.formatted(.byteCount(style: .file))).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(copy.date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
                .accessibilityElement(children: .combine)
            }
            .listWell()
            .overlay {
                if copies == nil { ProgressView() } else if copies?.isEmpty == true {
                    ContentUnavailableView("No hay cambios descartados", systemImage: "checkmark.circle")
                }
            }
            HStack {
                Button("Borrar copia", role: .destructive) {
                    guard let copy else { return }
                    Task {
                        switch copy {
                        case .file(let change): await store.forget([change])
                        case .stash(let stash): await store.forget(stash)
                        }
                        await load()
                    }
                }
                .disabled(copy == nil)
                Spacer()
                Button("Cerrar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Comparar") {
                    guard let change = copy?.file else { return }
                    dismiss()
                    Task { await store.compare(change) }
                }
                .disabled(copy?.file.map { !FileManager.default.fileExists(atPath: store.client.url($0.path).path) } ?? true)
                .help("Compara la copia con tu archivo para recuperar solo una parte")
                Button("Recuperar") {
                    guard let copy else { return }
                    dismiss()
                    Task {
                        switch copy {
                        case .file(let change): await store.recover(change)
                        case .stash(let stash): await store.recover(stash)
                        }
                    }
                }
                .mainButton()
                .disabled(copy == nil || store.isBusy)
            }
        }
        .task { await load() }
    }

    private func load() async {
        let files = await store.discardedChanges().map(Copy.file), stashes = await store.droppedStashes().map(Copy.stash)
        copies = (files + stashes).sorted { $0.date > $1.date }
    }
}

private struct ReflogList: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [ReflogEntry]?
    @State private var onlyLost = true
    @State private var selected: Int?

    private var shown: [ReflogEntry] {
        guard onlyLost else { return entries ?? [] }
        // The same lost commit can appear many times.
        var seen: Set<String> = []
        return (entries ?? []).filter { $0.isLost && seen.insert($0.hash).inserted }
    }

    var body: some View {
        let shown = shown
        let entry = shown.first { $0.id == selected }
        VStack(alignment: .leading, spacing: 12) {
            Text("Todo por lo que ha pasado HEAD. Los commits perdidos ya no están en ninguna rama; git los borra al cabo de semanas.")
                .foregroundStyle(.secondary)
            Toggle("Solo commits perdidos", isOn: $onlyLost)
            List(shown, selection: $selected) { entry in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.subject).lineLimit(1)
                        Text(entry.action).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if entry.isLost { Text("Perdido").font(.caption).foregroundStyle(Theme.warning) }
                    Text(entry.date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                    Text(entry.hash.prefix(7)).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
            .listWell()
            .overlay {
                if entries == nil { ProgressView() } else if shown.isEmpty {
                    ContentUnavailableView("No hay commits perdidos", systemImage: "checkmark.circle")
                }
            }
            HStack {
                Spacer()
                Button("Cerrar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Ver") {
                    dismiss()
                    if let entry { Task { await store.showInGraph(entry.hash) } }
                }
                .disabled(entry == nil)
                Button("Crear rama aquí…") {
                    dismiss()
                    guard let entry else { return }
                    // Two sheets cannot swap in the same update.
                    Task { try? await Task.sleep(for: .milliseconds(400)); store.prompt = .branch(at: entry.hash) }
                }
                .mainButton()
                .disabled(entry == nil)
            }
        }
        .task {
            do { entries = try await store.client.reflog() } catch { entries = []; store.errorMessage = error.localizedDescription; dismiss() }
        }
    }
}

struct CleanupSheet: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var branches: [StaleBranch]?
    @State private var failure: String?
    @State private var chosen: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Limpiar ramas").font(.title2.bold())
            Text("Ramas locales que ya no parecen necesarias. Las del remoto no se tocan.").foregroundStyle(.secondary)
            List(branches ?? []) { branch in
                Toggle(isOn: Binding(
                    get: { chosen.contains(branch.name) },
                    set: { if $0 { chosen.insert(branch.name) } else { chosen.remove(branch.name) } }
                )) {
                    HStack {
                        Text(branch.name).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        switch branch.reason {
                        case .merged: Text("Fusionada").foregroundStyle(Theme.added)
                        case .squashed: Text("Fusionada con squash o rebase").foregroundStyle(Theme.added)
                        case .upstreamGone: Text("Borrada del remoto; puede tener commits sin fusionar").foregroundStyle(Theme.warning)
                        }
                    }
                    .font(.callout)
                }
            }
            .listWell()
            .overlay {
                if let failure {
                    ContentUnavailableView("No se pudieron revisar las ramas", systemImage: "exclamationmark.triangle", description: Text(failure))
                } else if branches == nil { ProgressView() } else if branches?.isEmpty == true {
                    ContentUnavailableView("Nada que limpiar", systemImage: "checkmark.circle")
                }
            }
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Eliminar \(chosen.count) ramas", role: .destructive) {
                    dismiss()
                    Task { await store.deleteBranches(chosen.sorted()) }
                }
                .buttonStyle(.borderedProminent).tint(Theme.destructive)
                .disabled(chosen.isEmpty || store.isBusy)
            }
        }
        .padding(20)
        .frame(width: 560, height: 420)
        .task {
            do {
                let found = try await store.client.staleBranches(mergedInto: store.references.defaultBranch, references: store.references)
                branches = found
                chosen = Set(found.filter { $0.reason != .upstreamGone }.map(\.name))
            } catch is CancellationError {
            } catch { failure = error.localizedDescription }
        }
    }
}

struct IdentitySheet: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var local = GitIdentity()
    @State private var effective = GitIdentity()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Identidad en \(store.name)").font(.title2.bold())
            Text("Autor de tus commits solo en este repositorio. Vacío usa la configuración general de git.").foregroundStyle(.secondary)
            Form {
                TextField("Nombre", text: $local.name, prompt: Text(effective.name))
                TextField("Correo", text: $local.email, prompt: Text(effective.email))
                Toggle("Firmar los commits", isOn: $local.signsCommits)
                    .help("Usa la clave GPG o SSH que tengas configurada en git (user.signingkey)")
            }
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Guardar") {
                    dismiss()
                    Task { await store.setIdentity(local) }
                }
                .keyboardShortcut(.defaultAction).tint(Theme.button)
            }
        }
        .padding(20)
        .frame(width: 460)
        .task {
            effective = await store.client.identity(isLocal: false)
            local = await store.client.identity(isLocal: true)
            local.signsCommits = effective.signsCommits
        }
    }
}

struct CommandOutputSheet: View {
    let output: CommandOutput
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(output.title).font(.title2.bold())
            ScrollView {
                Text(output.text).font(.body.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
            }
            .background(Theme.background, in: .rect(cornerRadius: 6))
            HStack {
                Button("Copiar") { ExternalApp.copy(output.text) }
                Spacer()
                Button("Cerrar") { dismiss() }.keyboardShortcut(.defaultAction).tint(Theme.button)
            }
        }
        .padding(20)
        .frame(width: 640, height: 420)
    }
}

/// Every file of the repository as it was in one commit.
struct FileTreePanel: View {
    let store: RepositoryStore
    let hash: String
    @State private var paths: [String]?
    @State private var failure: String?
    @State private var nodes: [PathNode] = []
    @State private var search = ""
    @State private var selected: String?

    var body: some View {
        VStack(spacing: 0) {
            TextField("Buscar archivo", text: $search).accessibilityLabel("Buscar archivo").textFieldStyle(.roundedBorder).padding(10)
            List(search.isEmpty ? nodes : matches, children: \.children, selection: $selected) { node in
                Label(node.name, systemImage: node.children == nil ? "doc" : "folder")
                    .lineLimit(1).truncationMode(.head).help(node.id)
                    .contextMenu {
                        if node.children == nil {
                            Button("Restaurar esta versión…") { store.confirmRestore(node.id, from: hash) }
                            Button("Copiar ruta") { ExternalApp.copy(node.id) }
                        }
                    }
            }
            .scrollContentBackground(.hidden)
            .overlay {
                if let failure {
                    ContentUnavailableView("No se pudieron leer los archivos", systemImage: "exclamationmark.triangle", description: Text(failure))
                } else if paths == nil { ProgressView() }
            }
        }
        .task(id: hash) {
            (failure, paths, nodes) = (nil, nil, [])
            do {
                let loaded = try await store.client.tree(at: hash)
                nodes = await Self.build(loaded)
                paths = loaded
            } catch is CancellationError {
            } catch { failure = error.localizedDescription }
        }
        .onChange(of: selected) { _, path in
            if let path, !path.hasSuffix("/") { Task { await store.showFile(path, at: hash) } }
        }
    }

    private var matches: [PathNode] {
        (paths ?? []).lazy.filter { $0.localizedStandardContains(search) }.prefix(300).map { PathNode(id: $0, name: $0) }
    }

    private nonisolated static func build(_ paths: [String]) async -> [PathNode] { PathNode.tree(paths) }
}
