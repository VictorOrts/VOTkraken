import SwiftUI

struct SidebarView: View {
    let store: RepositoryStore
    @State private var editedRemote: RemoteEdit?
    @AppStorage("sidebar.remotes") private var showRemotes = false
    @AppStorage("sidebar.local") private var showLocal = true
    @AppStorage("sidebar.remote") private var showRemote = true
    @AppStorage("sidebar.tags") private var showTags = false
    @AppStorage("sidebar.stashes") private var showStashes = true

    var body: some View {
        List {
            Section("Local · \(store.references.branches.count)", isExpanded: $showLocal) {
                ForEach(store.references.branches) { branch in
                    row(ref: branch.fullRef, hash: branch.hash) { Task { await store.checkout(branch) } } label: { localLabel(branch) }
                        .contextMenu { menu(for: branch) }
                        .draggable(branch.name)
                        .dropDestination(for: String.self) { names, _ in
                            guard let source = names.first, source != branch.name,
                                  store.references.branches.contains(where: { $0.name == source }) else { return false }
                            store.branchDrop = BranchDrop(source: source, target: branch.name)
                            return true
                        }
                }
            }
            Section("Remoto · \(store.references.remoteBranches.count)", isExpanded: $showRemote) {
                ForEach(store.references.remoteBranches) { branch in
                    row(ref: branch.fullRef, hash: branch.hash) { Task { await store.checkout(branch) } } label: {
                        Label(branch.fullName, systemImage: "cloud").lineLimit(1).truncationMode(.middle)
                    }
                    .contextMenu {
                        Button("Checkout") { Task { await store.checkout(branch) } }
                        mergeButtons(branch.fullName)
                        visibilityButtons(branch.fullRef)
                        Divider()
                        Button("Eliminar del remoto…", role: .destructive) { store.confirmDelete(branch) }
                    }
                }
            }
            Section("Etiquetas · \(store.references.tags.count)", isExpanded: $showTags) {
                ForEach(store.references.tags) { tag in
                    row(ref: tag.fullRef, hash: tag.hash) { Task { await store.checkout(commit: tag.hash) } } label: {
                        Label(tag.name, systemImage: "tag").lineLimit(1)
                    }
                    .contextMenu {
                        visibilityButtons(tag.fullRef)
                        Button("Enviar al remoto") { Task { await store.push(tag) } }
                        Divider()
                        Button("Eliminar…", role: .destructive) { store.confirmDelete(tag) }
                    }
                }
            }
            Section("Stashes · \(store.stashes.count)", isExpanded: $showStashes) {
                ForEach(store.stashes) { stash in
                    row(ref: nil, hash: stash.hash) {} label: {
                        Label(stash.message, systemImage: "tray").lineLimit(1).help(stash.message)
                    }
                    .contextMenu {
                        Button("Aplicar") { Task { await store.apply(stash) } }
                        Button("Recuperar (pop)") { Task { await store.pop(stash) } }
                        Divider()
                        Button("Eliminar…", role: .destructive) { store.confirmDrop(stash) }
                    }
                }
            }
            Section("Remotos · \(store.remotes.count)", isExpanded: $showRemotes) {
                ForEach(store.remotes) { remote in
                    Label(remote.name, systemImage: "server.rack")
                        .help(remote.address)
                        .contextMenu {
                            Button("Cambiar URL…") { editedRemote = RemoteEdit(remote: remote) }
                            Button("Quitar…", role: .destructive) { store.confirmDelete(remote) }
                        }
                }
                Button("Añadir remoto…", systemImage: "plus") { editedRemote = RemoteEdit(remote: nil) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .listStyle(.sidebar)
        .disabled(store.isBusy)
        .sheet(item: $editedRemote) { RemoteSheet(store: store, edit: $0) }
    }

    private func row(ref: String?, hash: String, onDoubleClick: @escaping () -> Void,
                     @ViewBuilder label: () -> some View) -> some View {
        HStack(spacing: 4) {
            label()
            Spacer(minLength: 0)
            if let ref, store.visibility.solo.contains(ref) {
                Image(systemName: "scope").foregroundStyle(Theme.warning).help("Aislada en el grafo")
            } else if let ref, !store.isShown(ref) {
                Image(systemName: "eye.slash").foregroundStyle(.secondary).help("Oculta en el grafo")
            }
        }
            .opacity(ref.map(store.isShown) ?? true ? 1 : 0.5)
            .contentShape(.rect)
            .gesture(TapGesture(count: 2).onEnded(onDoubleClick))
            .simultaneousGesture(TapGesture().onEnded { Task { await store.showInGraph(hash) } })
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { Task { await store.showInGraph(hash) } }
    }

    private func localLabel(_ branch: Branch) -> some View {
        HStack(spacing: 6) {
            Label {
                Text(branch.name).fontWeight(branch.isCurrent ? .bold : .regular)
                    .lineLimit(1).truncationMode(.middle)
            } icon: {
                Image(systemName: branch.isCurrent ? "checkmark.circle.fill" : "arrow.triangle.branch")
            }
            .foregroundStyle(branch.isCurrent ? Theme.accent : .primary)
            Spacer(minLength: 0)
            Group {
                if branch.behind > 0 { Text("\(branch.behind)↓") }
                if branch.ahead > 0 { Text("\(branch.ahead)↑") }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func menu(for branch: Branch) -> some View {
        Button("Checkout") { Task { await store.checkout(branch) } }.disabled(branch.isCurrent)
        if !branch.isCurrent { mergeButtons(branch.name) }
        Button("Nueva rama aquí…") { store.prompt = .branch(at: branch.hash) }
        if !branch.isCurrent, let current = store.currentBranch {
            Button("Revisar frente a \(current.name)") {
                Task { await store.startReview(base: current.name, head: branch.name) }
            }
        }
        visibilityButtons(branch.fullRef)
        Button("Renombrar…") { store.prompt = .rename(branch) }
        Divider()
        Button("Eliminar…", role: .destructive) { store.confirmDelete(branch) }.disabled(branch.isCurrent)
    }

    @ViewBuilder
    private func visibilityButtons(_ ref: String) -> some View {
        Button(store.visibility.hidden.contains(ref) ? "Mostrar en el grafo" : "Ocultar del grafo") {
            Task { await store.toggleHidden(ref) }
        }
        Button(store.visibility.solo.contains(ref) ? "Dejar de aislar" : "Aislar en el grafo") {
            Task { await store.toggleSolo(ref) }
        }
    }

    @ViewBuilder
    private func mergeButtons(_ ref: String) -> some View {
        if let current = store.status.branch {
            Button("Fusionar \(ref) en \(current)") { Task { await store.merge(ref) } }
            Button("Rebase de \(current) sobre \(ref)") { Task { await store.rebase(onto: ref) } }
        }
    }
}

private struct RemoteEdit: Identifiable {
    /// `nil` to add a new one.
    let remote: Remote?
    var id: String { remote?.name ?? "" }
}

private struct RemoteSheet: View {
    let store: RepositoryStore
    let edit: RemoteEdit
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var address: String

    init(store: RepositoryStore, edit: RemoteEdit) {
        self.store = store
        self.edit = edit
        _name = State(initialValue: edit.remote?.name ?? (store.remotes.isEmpty ? "origin" : ""))
        _address = State(initialValue: edit.remote?.address ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(edit.remote == nil ? "Añadir remoto" : "Cambiar URL").font(.title3.bold())
            Form {
                TextField("Nombre", text: $name).disabled(edit.remote != nil)
                TextField("URL", text: $address)
            }
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Guardar") {
                    dismiss()
                    Task { await store.saveRemote(Remote(name: name, address: address), isNew: edit.remote == nil) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.isEmpty || address.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
