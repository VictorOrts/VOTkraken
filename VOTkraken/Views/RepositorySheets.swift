import SwiftUI

struct StashSheet: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var excluded: Set<String> = []

    /// One entry per path, even when a file is both staged and modified.
    private var files: [FileChange] {
        var seen: Set<String> = []
        return (store.status.staged + store.status.unstaged).filter { seen.insert($0.path).inserted }
    }

    var body: some View {
        let files = files
        let chosen = files.filter { !excluded.contains($0.path) }
        VStack(alignment: .leading, spacing: 12) {
            Text("Guardar stash").font(.title2.bold())
            TextField("Nombre (opcional)", text: $name).accessibilityLabel("Nombre (opcional)").textFieldStyle(.roundedBorder)
            HStack {
                Text("\(chosen.count) de \(fileCount(files.count))").foregroundStyle(.secondary)
                Spacer()
                Button("Todos") { excluded = [] }
                Button("Ninguno") { excluded = Set(files.map(\.path)) }
            }
            .controlSize(.small)
            List(files) { file in
                Toggle(isOn: Binding(
                    get: { !excluded.contains(file.path) },
                    set: { if $0 { excluded.remove(file.path) } else { excluded.insert(file.path) } }
                )) {
                    Label { Text(file.path).lineLimit(1).truncationMode(.head) } icon: {
                        Image(systemName: file.kind.symbol).foregroundStyle(file.kind.color).accessibilityLabel(file.kind.label)
                    }
                }
            }
            .listWell()
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Guardar") {
                    dismiss()
                    Task { await store.stash(named: name, files: excluded.isEmpty ? nil : chosen) }
                }
                .keyboardShortcut(.defaultAction).tint(Theme.button)
                .disabled(chosen.isEmpty || store.status.hasConflicts)
            }
        }
        .padding(20)
        .frame(width: 520, height: 440)
    }
}

struct WorktreeSheet: View {
    let store: RepositoryStore
    let open: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var isNew = true
    @State private var name = ""
    @State private var existing = ""
    @State private var parent: URL

    init(store: RepositoryStore, open: @escaping (URL) -> Void) {
        self.store = store
        self.open = open
        _parent = State(initialValue: store.id.deletingLastPathComponent())
    }

    /// A branch can only be checked out in one worktree.
    private var available: [String] {
        let used = Set(store.worktrees.compactMap(\.branch))
        return store.references.branches.map(\.name).filter { !used.contains($0) }
    }

    private var branch: String { isNew ? name : existing }
    private var folder: URL {
        parent.appendingPathComponent("\(store.name)-\(branch.replacingOccurrences(of: "/", with: "-"))", isDirectory: true)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Nuevo worktree").font(.title2.bold())
            Text("Otra carpeta con otra rama del mismo repositorio, para trabajar en las dos a la vez.").foregroundStyle(.secondary)
            Form {
                Picker("Rama", selection: $isNew) {
                    Text("Nueva").tag(true)
                    Text("Existente").tag(false)
                }
                .pickerStyle(.segmented)
                if isNew {
                    TextField("Nombre", text: $name)
                } else {
                    Picker("Nombre", selection: $existing) { ForEach(available, id: \.self) { Text($0).tag($0) } }
                }
                LabeledContent("Dentro de") {
                    Button((parent.path as NSString).abbreviatingWithTildeInPath) {
                        if let chosen = AppModel.chooseFolder(prompt: tr("Elegir")) { parent = chosen }
                    }
                }
                LabeledContent("Carpeta", value: branch.isEmpty ? "—" : folder.lastPathComponent)
            }
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Crear y abrir") {
                    let folder = folder, branch = branch, isNew = isNew
                    dismiss()
                    Task { if await store.addWorktree(at: folder, branch: branch, isNew: isNew) { open(folder) } }
                }
                .keyboardShortcut(.defaultAction).tint(Theme.button)
                .disabled(branch.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear { existing = available.first ?? "" }
    }
}

struct LFSSheet: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var info: LFSInfo?
    @State private var pattern = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Git LFS").font(.title2.bold())
            if let info {
                if info.isInstalled { content(info) } else {
                    ContentUnavailableView("Git LFS no está instalado", systemImage: "externaldrive.badge.xmark",
                                           description: Text("Instálalo en la terminal con «brew install git-lfs» y vuelve a abrir esta ventana."))
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Spacer()
                Button("Cerrar") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 500, height: 440)
        .task { info = await store.client.lfsInfo() }
    }

    private func content(_ info: LFSInfo) -> some View {
        Group {
            HStack {
                TextField("Patrón, por ejemplo *.psd", text: $pattern).accessibilityLabel("Patrón, por ejemplo *.psd").textFieldStyle(.roundedBorder)
                Button("Seguir con LFS") {
                    Task {
                        await store.trackWithLFS(pattern)
                        pattern = ""
                        self.info = await store.client.lfsInfo()
                    }
                }
                .disabled(pattern.isEmpty || store.isBusy)
            }
            List {
                Section("Patrones · \(info.patterns.count)") { ForEach(info.patterns, id: \.self) { Text($0).font(.body.monospaced()) } }
                Section("Archivos · \(info.files.count)") {
                    ForEach(info.files, id: \.self) { Text($0).lineLimit(1).truncationMode(.head) }
                }
            }
            .listWell()
            Button("Descargar archivos de LFS") { Task { await store.pullLFS() } }.disabled(store.isBusy)
        }
    }
}
