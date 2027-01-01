import SwiftUI

struct SidebarView: View {
    let store: RepositoryStore
    @Environment(AppModel.self) private var app
    @State private var editedRemote: RemoteEdit?
    @AppStorage("sidebar.worktrees") private var showWorktrees = true
    @AppStorage("sidebar.submodules") private var showSubmodules = true
    @AppStorage("sidebar.local") private var showLocal = true
    @AppStorage("sidebar.remote") private var showRemote = true
    @AppStorage("sidebar.tags") private var showTags = false
    @AppStorage("sidebar.stashes") private var showStashes = true

    @AppStorage("sidebar.pins") private var showPins = true
    @State private var filter = ""
    @State private var collapsed: Set<String> = []

    var body: some View {
        List {
            Section { navigation }
            Section {
                TextField("Filtrar ramas y etiquetas", text: $filter).accessibilityLabel("Filtrar ramas y etiquetas").textFieldStyle(.roundedBorder)
            }
            Group { references }.disabled(store.isBusy)
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Theme.sidebar)
        .sheet(item: $editedRemote) { RemoteSheet(store: store, edit: $0).sheetStyle() }
    }

    @ViewBuilder
    private var navigation: some View {
        ForEach(Workspace.allCases, id: \.self) { section in
            navigationRow(tr(title: section.rawValue), section.symbol, section.color, isActive: store.workspace == section, badge: badge(section)) {
                await store.setWorkspace(section)
            }
        }
    }

    private func badge(_ section: Workspace) -> Int {
        switch section {
        case .changes: store.status.changedFileCount
        case .pullRequests: store.pullRequests?.count ?? 0
        case .issues: store.issues?.count ?? 0
        case .graph, .codemap, .review: 0
        }
    }

    private func navigationRow(_ title: String, _ symbol: String, _ color: Color, isActive: Bool, badge: Int,
                               action: @escaping () async -> Void) -> some View {
        Button { Task { await action() } } label: {
            TintedLabel(title, symbol, color)
                .fontWeight(isActive ? .semibold : .regular)
                .foregroundStyle(isActive ? color : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .badge(badge)
        .listRowBackground(highlight(isActive ? color : nil))
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func highlight(_ color: Color?) -> some View {
        RoundedRectangle(cornerRadius: 7).fill(color?.opacity(0.18) ?? .clear).padding(.horizontal, 10).padding(.vertical, 1)
    }

    /// What has been found must be seen, also in a closed section.
    private func opened(_ section: Binding<Bool>) -> Binding<Bool> { filter.isEmpty ? section : .constant(true) }

    private func matches(_ name: String) -> Bool { filter.isEmpty || name.localizedStandardContains(filter) }

    /// Folders by slashes, or a flat list while filtering.
    private func nodes(_ names: [String]) -> [PathNode] {
        filter.isEmpty ? PathNode.tree(names) : names.filter(matches).map { PathNode(id: $0, name: $0) }
    }

    private func branchRow(_ branch: Branch, title: String) -> some View {
        row(ref: branch.fullRef, hash: branch.hash) { Task { await store.checkout(branch) } } label: { localLabel(branch, title: title) }
            .contextMenu { menu(for: branch) }
            .draggable(branch.name)
            .dropDestination(for: String.self) { names, _ in
                guard let source = names.first, source != branch.name,
                      store.references.branches.contains(where: { $0.name == source }) else { return false }
                store.branchDrop = BranchDrop(source: source, target: branch.name)
                return true
            }
    }

    private func remoteRow(_ branch: RemoteBranch, title: String) -> some View {
        row(ref: branch.fullRef, hash: branch.hash) { Task { await store.checkout(branch) } } label: {
            TintedLabel(title, "cloud", Theme.blue).lineLimit(1).truncationMode(.middle).help(branch.fullName)
        }
        .contextMenu {
            Button("Checkout") { Task { await store.checkout(branch) } }
            mergeButtons(branch.fullName)
            visibilityButtons(branch.fullRef)
            pinButton(branch.fullRef)
            Divider()
            Button("Eliminar del remoto…", role: .destructive) { store.confirmDelete(branch) }
        }
    }

    private func pinButton(_ ref: String) -> some View {
        Button(store.pins.contains(ref) ? "Dejar de fijar" : "Fijar arriba") { store.togglePin(ref) }
    }

    @ViewBuilder
    private var references: some View {
            let local = Dictionary(store.references.branches.map { ($0.name, $0) }) { first, _ in first }
            let remote = Dictionary(store.references.remoteBranches.map { ($0.fullName, $0) }) { first, _ in first }
            let pinned = store.references.branches.filter { store.pins.contains($0.fullRef) }
            let pinnedRemote = store.references.remoteBranches.filter { store.pins.contains($0.fullRef) }
            if filter.isEmpty, !pinned.isEmpty || !pinnedRemote.isEmpty {
                Section("Fijadas · \(pinned.count + pinnedRemote.count)", isExpanded: $showPins) {
                    ForEach(pinned) { branchRow($0, title: $0.name) }
                    ForEach(pinnedRemote) { remoteRow($0, title: $0.fullName) }
                }
            }
            Section("Local · \(local.count)", isExpanded: opened($showLocal)) {
                RefTree(nodes: nodes(store.references.branches.map(\.name)), prefix: "local:", collapsed: $collapsed) { node in
                    if let branch = local[node.id] { branchRow(branch, title: node.name) }
                }
            }
            Section("Remotos · \(remote.count)", isExpanded: opened($showRemote)) { remotes(remote) }
            if !store.references.tags.isEmpty {
            Section("Etiquetas · \(store.references.tags.count)", isExpanded: opened($showTags)) {
                ForEach(store.references.tags.filter { matches($0.name) }) { tag in
                    row(ref: tag.fullRef, hash: tag.hash) { Task { await store.checkout(commit: tag.hash) } } label: {
                        TintedLabel(tag.name, "tag", Theme.yellow).lineLimit(1)
                    }
                    .contextMenu {
                        visibilityButtons(tag.fullRef)
                        Button("Enviar al remoto") { Task { await store.push(tag) } }
                        Button("Ver mensaje") { Task { await store.showMessage(of: tag) } }
                        Button("Notas de la versión…") { store.sheet = .notes(of: tag) }
                        Button("Exportar como .zip…") { Task { await store.exportZip(of: tag.fullRef, named: tag.name) } }
                        Divider()
                        Button("Eliminar…", role: .destructive) { store.confirmDelete(tag) }
                        if !store.remotes.isEmpty {
                            Button("Eliminar también del remoto…", role: .destructive) { store.confirmDeleteEverywhere(tag) }
                        }
                    }
                }
            }
            }
            if !store.stashes.isEmpty {
            Section("Stashes · \(store.stashes.count)", isExpanded: $showStashes) {
                ForEach(store.stashes) { stash in
                    row(ref: nil, hash: stash.hash) {} label: {
                        TintedLabel(stash.message, "tray", Theme.violet).lineLimit(1).help(stash.message)
                    }
                    .contextMenu {
                        Button("Ver contenido") { Task { await store.showInGraph(stash.hash) } }
                        Button("Aplicar") { Task { await store.apply(stash) } }
                        Button("Recuperar (pop)") { Task { await store.pop(stash) } }
                        Divider()
                        Button("Eliminar…", role: .destructive) { store.confirmDrop(stash) }
                    }
                }
            }
            }
            // The first one is the repository itself.
            if store.worktrees.count > 1 {
            Section("Worktrees · \(store.worktrees.count)", isExpanded: $showWorktrees) {
                ForEach(store.worktrees) { worktree in worktreeRow(worktree) }
                Button("Nuevo worktree…", systemImage: "plus") { store.sheet = .worktree }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .disabled(store.status.headHash == nil)
            }
            }
            if !store.submodules.isEmpty {
                Section("Submódulos · \(store.submodules.count)", isExpanded: $showSubmodules) {
                    ForEach(store.submodules) { submodule in submoduleRow(submodule) }
                    Button("Actualizar todos", systemImage: "arrow.down.circle") { Task { await store.updateSubmodules() } }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
    }

    /// Each server with its branches inside.
    @ViewBuilder
    private func remotes(_ branches: [String: RemoteBranch]) -> some View {
        let tree = nodes(store.references.remoteBranches.map(\.fullName))
        let servers = Set(filter.isEmpty ? store.remotes.map { $0.name + "/" } : [])
        if filter.isEmpty {
            ForEach(store.remotes) { remote in
                let key = "remote:\(remote.name)/"
                DisclosureGroup(isExpanded: Binding(
                    get: { !collapsed.contains(key) },
                    set: { if $0 { collapsed.remove(key) } else { collapsed.insert(key) } }
                )) {
                    refs(tree.first { $0.id == remote.name + "/" }?.children ?? [], branches)
                } label: {
                    TintedLabel(remote.name, "server.rack", Theme.blue).help(remote.address)
                        .contextMenu {
                            Button("Cambiar URL…") { editedRemote = RemoteEdit(remote: remote) }
                            Button("Quitar…", role: .destructive) { store.confirmDelete(remote) }
                        }
                }
            }
        }
        refs(tree.filter { !servers.contains($0.id) }, branches)
        if filter.isEmpty {
            Button("Añadir remoto…", systemImage: "plus") { editedRemote = RemoteEdit(remote: nil) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            if store.remotes.isEmpty {
                Button("Publicar en GitHub o GitLab…", systemImage: "icloud.and.arrow.up") { store.sheet = .publish }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func refs(_ nodes: [PathNode], _ branches: [String: RemoteBranch]) -> some View {
        RefTree(nodes: nodes, prefix: "remote:", collapsed: $collapsed) { node in
            if let branch = branches[node.id] { remoteRow(branch, title: node.name) }
        }
    }

    private func row(ref: String?, hash: String, onDoubleClick: @escaping () -> Void,
                     @ViewBuilder label: () -> some View) -> some View {
        HStack(spacing: 4) {
            label()
            Spacer(minLength: 0)
            if let ref, store.visibility.solo.contains(ref) {
                Image(systemName: "scope").foregroundStyle(Theme.warning).help("Aislada en el grafo").accessibilityLabel("Aislada en el grafo")
            } else if let ref, !store.isShown(ref) {
                Image(systemName: "eye.slash").foregroundStyle(.secondary).help("Oculta en el grafo").accessibilityLabel("Oculta en el grafo")
            }
        }
            .opacity(ref.map(store.isShown) ?? true ? 1 : 0.5)
            .contentShape(.rect)
            .gesture(TapGesture(count: 2).onEnded(onDoubleClick))
            .simultaneousGesture(TapGesture().onEnded { Task { await store.showInGraph(hash) } })
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { Task { await store.showInGraph(hash) } }
    }

    private func worktreeRow(_ worktree: Worktree) -> some View {
        let isCurrent = worktree.path == store.id.path
        return HStack {
            TintedLabel(worktree.branch ?? worktree.name, worktree.isMissing ? "folder.badge.questionmark" : "folder", Theme.orange)
                .lineLimit(1).truncationMode(.middle)
                .fontWeight(isCurrent ? .bold : .regular)
            Spacer(minLength: 0)
            if worktree.isLocked { Image(systemName: "lock").foregroundStyle(.secondary).help("Bloqueado").accessibilityLabel("Bloqueado") }
        }
        .contentShape(.rect)
        .help(worktree.path)
        .onTapGesture(count: 2) { open(worktree.path) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { if !worktree.isMissing { open(worktree.path) } }
        .contextMenu {
            Button("Abrir en una pestaña") { open(worktree.path) }.disabled(isCurrent || worktree.isMissing)
            Button("Mostrar en Finder") { reveal(worktree.path) }.disabled(worktree.isMissing)
            Divider()
            Button("Quitar…", role: .destructive) { store.confirmRemove(worktree) }
                .disabled(isCurrent || worktree.isMain || worktree.isLocked)
        }
    }

    private func submoduleRow(_ submodule: Submodule) -> some View {
        let (symbol, hint): (String, String) = switch submodule.state {
        case .current: ("shippingbox", tr("Al día"))
        case .notInitialized: ("shippingbox.and.arrow.backward", tr("Sin descargar"))
        case .differentCommit: ("exclamationmark.arrow.circlepath", tr("En un commit distinto del registrado"))
        case .conflicted: ("exclamationmark.triangle", tr("En conflicto"))
        }
        let path = store.id.appendingPathComponent(submodule.path).path
        return Label(submodule.path, systemImage: symbol)
            .lineLimit(1).truncationMode(.head)
            .foregroundStyle(submodule.state == .current ? .primary : Theme.warning)
            .help("\(hint) · \(submodule.hash.prefix(7))")
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .onTapGesture(count: 2) { if submodule.state != .notInitialized { open(path) } }
            .accessibilityValue(hint)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { if submodule.state != .notInitialized { open(path) } }
            .contextMenu {
                Button("Actualizar") { Task { await store.updateSubmodules(submodule.path) } }
                Button("Abrir en una pestaña") { open(path) }.disabled(submodule.state == .notInitialized)
                Button("Mostrar en Finder") { reveal(path) }
            }
    }

    private func open(_ path: String) { Task { await app.open(URL(fileURLWithPath: path)) } }
    private func reveal(_ path: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }

    private func localLabel(_ branch: Branch, title: String) -> some View {
        HStack(spacing: 6) {
            Label {
                Text(title).fontWeight(branch.isCurrent ? .bold : .regular)
                    .lineLimit(1).truncationMode(.middle)
            } icon: {
                Image(systemName: branch.isCurrent ? "checkmark.circle.fill" : "arrow.triangle.branch").foregroundStyle(Theme.accent)
            }
            .foregroundStyle(branch.isCurrent ? Theme.accent : .primary)
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                if branch.behind > 0 { count("\(branch.behind)↓", Theme.blue).help("Commits por recibir") }
                if branch.ahead > 0 { count("\(branch.ahead)↑", Theme.added).help("Commits por enviar") }
            }
        }
    }

    private func count(_ text: String, _ color: Color) -> some View {
        Text(verbatim: text).font(.caption2.weight(.semibold).monospacedDigit()).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(color.opacity(0.16), in: .capsule)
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
        pinButton(branch.fullRef)
        if let web = store.webRemote, branch.upstream != nil {
            Link("Abrir en el navegador", destination: web.branch(store.publishedName(of: branch)))
        }
        Button("Renombrar…") { store.prompt = .rename(branch) }
        Divider()
        Button("Limpiar ramas…") { store.sheet = .cleanup }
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
            Menu("Fusionar de otra forma") {
                ForEach(MergeMode.allCases.filter { $0 != .configured }, id: \.self) { mode in
                    Button(mode.title) { Task { await store.merge(ref, mode: mode) } }
                }
            }
            Button("Rebase de \(current) sobre \(ref)") { Task { await store.rebase(onto: ref) } }
        }
    }
}

struct RemoteEdit: Identifiable {
    /// `nil` to add a new one.
    let remote: Remote?
    var id: String { remote?.name ?? "" }
}

struct RemoteSheet: View {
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
                .keyboardShortcut(.defaultAction).tint(Theme.button)
                .disabled(name.isEmpty || address.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

/// Branches grouped in folders that open and close.
private struct RefTree<Leaf: View>: View {
    let nodes: [PathNode]
    let prefix: String
    @Binding var collapsed: Set<String>
    @ViewBuilder let leaf: (PathNode) -> Leaf

    var body: some View {
        ForEach(nodes) { node in
            if let children = node.children {
                let key = prefix + node.id
                DisclosureGroup(isExpanded: Binding(
                    get: { !collapsed.contains(key) },
                    set: { if $0 { collapsed.remove(key) } else { collapsed.insert(key) } }
                )) {
                    RefTree(nodes: children, prefix: prefix, collapsed: $collapsed, leaf: leaf)
                } label: {
                    TintedLabel(node.name, "folder", .secondary).foregroundStyle(.secondary)
                }
            } else {
                leaf(node)
            }
        }
    }
}
