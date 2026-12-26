import SwiftUI

struct RepositoryView: View {
    @Bindable var store: RepositoryStore
    @State private var search = ""

    var body: some View {
        NavigationSplitView {
            SidebarView(store: store)
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 360)
        } detail: {
            // Must live inside the split view: above it, the window toolbar would cover the content.
            VStack(spacing: 0) {
                TabStrip()
                if let operation = store.operation { OperationBanner(store: store, operation: operation) }
                HSplitView {
                    Group {
                        if let file = store.selectedFile {
                            DiffView(store: store, selection: file)
                        } else {
                            GraphView(store: store, search: search)
                        }
                    }
                    .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                    DetailPanel(store: store)
                        .frame(minWidth: 280, idealWidth: 340, maxWidth: 520, maxHeight: .infinity)
                }
            }
            .background(Theme.background)
        }
        .navigationTitle(store.name)
        .navigationSubtitle(store.activity.map { $0 + "…" } ?? store.status.branch ?? "HEAD separado")
        .searchable(text: $search, prompt: "Buscar commits")
        .toolbar { toolbar }
        .task { await store.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !store.isBusy { Task { await store.refresh() } }
        }
        .sheet(item: $store.prompt) { NameSheet(store: store, prompt: $0) }
        .errorAlert($store.errorMessage)
        .alert(store.confirmation?.title ?? "", isPresented: Binding(
            get: { store.confirmation != nil }, set: { if !$0 { store.confirmation = nil } }
        ), presenting: store.confirmation) { confirmation in
            Button(confirmation.button, role: .destructive) { Task { await confirmation.action() } }
            Button("Cancelar", role: .cancel) {}
        } message: { Text($0.message) }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Group {
                Button("Fetch", systemImage: "arrow.triangle.2.circlepath") { Task { await store.fetch() } }
                    .help("Fetch de todos los remotos")
                Menu {
                    Button("Fast-forward o merge") { Task { await store.pull(.merge) } }
                    Button("Solo fast-forward") { Task { await store.pull(.fastForwardOnly) } }
                    Button("Rebase") { Task { await store.pull(.rebase) } }
                } label: {
                    Label("Pull", systemImage: "arrow.down.to.line")
                } primaryAction: {
                    Task { await store.pull(.merge) }
                }
                .help("Pull")
                Button("Push", systemImage: "arrow.up.to.line") { Task { await store.push() } }
                    .help("Push")
                Button("Rama", systemImage: "arrow.triangle.branch") { store.prompt = .branch(at: nil) }
                    .help("Nueva rama")
                Button("Stash", systemImage: "tray.and.arrow.down") { Task { await store.stash() } }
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
    @State private var name = ""

    private var title: String {
        switch prompt {
        case .branch: "Nueva rama"
        case .tag: "Nueva etiqueta"
        }
    }

    private var origin: String {
        switch prompt {
        case .branch(nil): "Desde \(store.status.branch ?? "HEAD")"
        case .branch(let hash?), .tag(let hash): "En el commit \(hash.prefix(7))"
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
                Button("Crear", action: create).keyboardShortcut(.defaultAction).disabled(name.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private func create() {
        guard !name.isEmpty else { return }
        dismiss()
        Task { await store.create(prompt, named: name) }
    }
}
