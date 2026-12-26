import SwiftUI

struct RepositoryView: View {
    @Bindable var store: RepositoryStore
    @State private var search = ""
    @AppStorage("autoFetchMinutes") private var autoFetchMinutes = 0
    @AppStorage(PullMode.defaultsKey) private var pullMode = PullMode.merge

    var body: some View {
        NavigationSplitView {
            SidebarView(store: store)
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 360)
        } detail: {
            // Must live inside the split view: above it, the window toolbar would cover the content.
            VStack(spacing: 0) {
                TabStrip()
                if let activity = store.activity { ActivityBar(store: store, activity: activity) }
                if let operation = store.operation { OperationBanner(store: store, operation: operation) }
                WorkspaceBar(store: store)
                switch store.workspace {
                case .graph, .review: split
                case .codemap: CodemapView(store: store).frame(maxWidth: .infinity, maxHeight: .infinity)
                case .pullRequests: PullRequestsView(store: store).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(Theme.background)
        }
        .navigationTitle(store.name)
        .navigationSubtitle(store.status.branch ?? "HEAD separado")
        .searchable(text: $search, prompt: "Buscar commits")
        .toolbar { toolbar }
        .task {
            await store.refresh()
            await store.startWatching()
        }
        .task(id: autoFetchMinutes) {
            guard autoFetchMinutes > 0 else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(autoFetchMinutes * 60))
                if !Task.isCancelled { await store.autoFetch() }
            }
        }
        .sheet(isPresented: Binding(
            get: { store.rebaseSteps != nil }, set: { if !$0 { store.rebaseSteps = nil } }
        )) {
            if let steps = store.rebaseSteps { RebaseSheet(store: store, steps: steps) }
        }
        .confirmationDialog(
            store.branchDrop.map { "\($0.source) → \($0.target)" } ?? "",
            isPresented: Binding(get: { store.branchDrop != nil }, set: { if !$0 { store.branchDrop = nil } }),
            titleVisibility: .visible, presenting: store.branchDrop
        ) { drop in
            Button("Fusionar \(drop.source) en \(drop.target)") { Task { await store.complete(drop, rebasing: false) } }
            Button("Rebase de \(drop.source) sobre \(drop.target)") { Task { await store.complete(drop, rebasing: true) } }
            Button("Cancelar", role: .cancel) {}
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !store.isBusy { Task { await store.refresh() } }
        }
        .sheet(isPresented: $store.showsPalette) { CommandPalette(store: store) }
        .sheet(item: $store.prompt) { NameSheet(store: store, prompt: $0) }
        .errorAlert($store.errorMessage)
        .alert(store.confirmation?.title ?? "", isPresented: Binding(
            get: { store.confirmation != nil }, set: { if !$0 { store.confirmation = nil } }
        ), presenting: store.confirmation) { confirmation in
            Button(confirmation.button, role: .destructive) { Task { await confirmation.action() } }
            Button("Cancelar", role: .cancel) {}
        } message: { Text($0.message) }
    }

    private var split: some View {
        HSplitView {
            Group {
                if let file = store.selectedFile {
                    FileView(store: store, selection: file)
                } else if store.workspace == .review {
                    ReviewOverview(store: store)
                } else {
                    GraphView(store: store, search: search)
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            DetailPanel(store: store)
                .frame(minWidth: 280, idealWidth: 340, maxWidth: 520, maxHeight: .infinity)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Group {
                Button("Deshacer", systemImage: "arrow.uturn.backward") { Task { await store.undo() } }
                    .help(store.undoTitle.map { "Deshacer: \($0)" } ?? "Nada que deshacer")
                    .disabled(store.undoTitle == nil)
                Button("Rehacer", systemImage: "arrow.uturn.forward") { Task { await store.redo() } }
                    .help(store.redoTitle.map { "Rehacer: \($0)" } ?? "Nada que rehacer")
                    .disabled(store.redoTitle == nil)
                Button("Fetch", systemImage: "arrow.triangle.2.circlepath") { Task { await store.fetch() } }
                    .help("Fetch de todos los remotos")
                Menu {
                    ForEach(PullMode.allCases, id: \.self) { mode in
                        Button(mode.title) { Task { await store.pull(mode) } }
                    }
                } label: {
                    Label("Pull", systemImage: "arrow.down.to.line")
                } primaryAction: {
                    Task { await store.pull(pullMode) }
                }
                .help("Pull: \(pullMode.title)")
                Menu {
                    Button("Push") { Task { await store.push() } }
                    Button("Force push (with lease)…") { store.confirmForcePush() }
                } label: {
                    Label("Push", systemImage: "arrow.up.to.line")
                } primaryAction: {
                    Task { await store.push() }
                }
                .help("Push")
                Button("Rama", systemImage: "arrow.triangle.branch") { store.prompt = .branch(at: nil) }
                    .help("Nueva rama")
                Button("Stash", systemImage: "tray.and.arrow.down") { store.prompt = .stash }
                    .help("Guardar cambios en un stash")
                    .disabled(store.status.isClean)
                Button("Pop", systemImage: "tray.and.arrow.up") {
                    if let stash = store.stashes.first { Task { await store.pop(stash) } }
                }
                .help("Recuperar el último stash")
                .disabled(store.stashes.isEmpty)
            }
            .disabled(store.isBusy)
        }
    }
}

private struct WorkspaceBar: View {
    let store: RepositoryStore
    @State private var showsConflicts = false

    var body: some View {
        HStack(spacing: 12) {
            Picker("Sección", selection: Binding(
                get: { store.workspace }, set: { section in Task { await store.setWorkspace(section) } }
            )) {
                ForEach(Workspace.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Spacer()
            if store.visibility.isActive {
                Button("Mostrar todas las ramas", systemImage: "eye") { Task { await store.showAllRefs() } }
            }
            if !store.predictedConflicts.isEmpty, let target = store.references.defaultBranch {
                Button { showsConflicts = true } label: {
                    Label("Conflictos con \(target): \(store.predictedConflicts.count)", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warning)
                }
                .popover(isPresented: $showsConflicts) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Al fusionar habría conflictos en:").bold()
                        ForEach(store.predictedConflicts.prefix(20), id: \.self) { Text($0).font(.body.monospaced()) }
                        if store.predictedConflicts.count > 20 { Text("y \(store.predictedConflicts.count - 20) más") }
                    }
                    .padding(16)
                }
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 10)
        .frame(height: 34)
        .overlay(alignment: .bottom) { Theme.border.frame(height: 1) }
    }
}

private struct ActivityBar: View {
    let store: RepositoryStore
    let activity: String
    @State private var isVisible = false

    var body: some View {
        // Most commands finish at once; wait a moment so the bar does not flicker.
        Group {
            if isVisible {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(activity + "…").bold()
                    Text(store.progress ?? "").foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Button("Cancelar") { store.cancelActivity() }.controlSize(.small)
                }
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(Theme.raised)
            }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(500))
            isVisible = !Task.isCancelled
        }
    }
}

private struct OperationBanner: View {
    let store: RepositoryStore
    let operation: PendingOperation

    var body: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
            Text("\(operation.rawValue.capitalized) en curso").bold()
            Text(store.status.hasConflicts ? "Resuelve los conflictos y prepara los archivos." : "Listo para continuar.")
                .foregroundStyle(.secondary)
            Spacer()
            Button("Abortar") { store.confirmAbortOperation() }
            Button("Continuar") { Task { await store.continueOperation() } }
                .buttonStyle(.borderedProminent)
                .disabled(store.status.hasConflicts)
        }
        .disabled(store.isBusy)
        .padding(10)
        .background(Theme.warning.opacity(0.12))
    }
}

private struct NameSheet: View {
    let store: RepositoryStore
    let prompt: NamePrompt
    @Environment(\.dismiss) private var dismiss
    @State private var name: String

    init(store: RepositoryStore, prompt: NamePrompt) {
        self.store = store
        self.prompt = prompt
        if case .rename(let branch) = prompt { _name = State(initialValue: branch.name) } else { _name = State(initialValue: "") }
    }

    private var title: String {
        switch prompt {
        case .branch: "Nueva rama"
        case .tag: "Nueva etiqueta"
        case .rename: "Renombrar rama"
        case .stash: "Guardar stash"
        }
    }

    private var origin: String {
        switch prompt {
        case .branch(nil): "Desde \(store.status.branch ?? "HEAD")"
        case .branch(let hash?), .tag(let hash): "En el commit \(hash.prefix(7))"
        case .rename(let branch): "Nombre actual: \(branch.name)"
        case .stash: "Incluye los archivos sin seguimiento. El nombre es opcional."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title3.bold())
            Text(origin).foregroundStyle(.secondary)
            TextField("Nombre", text: $name).textFieldStyle(.roundedBorder).onSubmit(create)
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Guardar", action: create).keyboardShortcut(.defaultAction).disabled(!isValid)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private var isValid: Bool { !name.isEmpty || prompt == .stash }

    private func create() {
        guard isValid else { return }
        dismiss()
        Task { await store.create(prompt, named: name) }
    }
}
