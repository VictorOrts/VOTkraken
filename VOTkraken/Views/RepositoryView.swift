import SwiftUI

struct RepositoryView: View {
    @Bindable var store: RepositoryStore
    @State private var search = ""
    @State private var scope = CommitSearchScope.message
    @Environment(AppModel.self) private var app
    @AppStorage(PanelLayout.detailAtBottomKey) private var detailAtBottom = false
    @AppStorage(PanelLayout.keepsGraphKey) private var keepsGraph = true
    @AppStorage("autoFetchMinutes") private var autoFetchMinutes = 0
    @AppStorage(PullMode.defaultsKey) private var pullMode = PullMode.merge
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        NavigationSplitView {
            SidebarView(store: store)
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 360)
        } detail: {
            // Must live inside the split view: above it, the window toolbar would cover the content.
            VStack(spacing: 0) {
                if app.repositories.count > 1 { TabStrip() }
                if let activity = store.activity { ActivityBar(store: store, activity: activity) }
                if let operation = store.operation { OperationBanner(store: store, operation: operation) }
                NoticeBar(store: store)
                if let ink = store.ink {
                    InkView(store: store, target: ink).id(ink)
                } else if store.isComparing, let file = store.selectedFile {
                    ComparisonView(store: store, selection: file)
                } else if store.isReadingFolders {
                    ProgressView("Comparando…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let folders = store.folders {
                    FoldersView(store: store, comparison: folders)
                } else {
                    switch store.workspace {
                    case .changes: changes
                    case .review where store.review == nil && store.selectedFile == nil:
                        ReviewOverview(store: store).frame(maxWidth: .infinity, maxHeight: .infinity)
                    case .graph, .review: split
                    case .codemap: CodemapView(store: store).frame(maxWidth: .infinity, maxHeight: .infinity)
                    case .issues: IssuesView(store: store).frame(maxWidth: .infinity, maxHeight: .infinity)
                    case .pullRequests: PullRequestsView(store: store).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .background(Theme.background)
            .overlay(alignment: .bottom) { RevertedBar(store: store).animation(reducesMotion ? nil : .snappy, value: store.reverted) }
        }
        .navigationTitle(store.name)
        .searchable(text: $search, prompt: "Buscar commits")
        // The results are marked on the graph.
        .onChange(of: search) { if !search.isEmpty, store.workspace != .graph { Task { await store.setWorkspace(.graph) } } }
        .task(id: [search, scope.rawValue]) { await store.search(search, scope: scope) }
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
            if let steps = store.rebaseSteps { RebaseSheet(store: store, steps: steps, splitting: store.commitToSplit).sheetStyle() }
        }
        .sheet(item: $store.branchDrop) { drop in
            DropSheet(title: "\(drop.source) → \(drop.target)", message: tr("¿Qué quieres hacer con estas ramas?"), choices: [
                .init(title: tr("Fusionar \(drop.source) en \(drop.target)"), symbol: "arrow.triangle.merge") { await store.complete(drop, rebasing: false) },
            ] + [MergeMode.commit, .squash].filter { $0 != .preferred }.map { mode in
                .init(title: tr("Fusionar: \(mode.title)"), symbol: "arrow.triangle.merge") { await store.complete(drop, rebasing: false, mode: mode) }
            } + [
                .init(title: tr("Rebase de \(drop.source) sobre \(drop.target)"), symbol: "arrow.triangle.branch") { await store.complete(drop, rebasing: true) },
            ]).sheetStyle()
        }
        .sheet(item: $store.commitDrop) { drop in
            DropSheet(title: tr("Mover un commit reescribe la historia de la rama"),
                      message: tr("\(title(of: drop.source)) → \(title(of: drop.target)). Si ya los enviaste, hará falta un force push."), choices: [
                .init(title: tr("Colocar encima"), symbol: "arrow.up") { await store.complete(drop, .above) },
                .init(title: tr("Colocar debajo"), symbol: "arrow.down") { await store.complete(drop, .below) },
                .init(title: tr("Unir los dos commits (squash)"), symbol: "arrow.triangle.merge") { await store.complete(drop, .squash) },
            ]).sheetStyle()
        }
        .sheet(item: $store.fragment) { FragmentHistorySheet(store: store, request: $0).sheetStyle() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !store.isBusy { Task { await store.refresh() } }
        }
        .sheet(isPresented: $store.showsPalette) { CommandPalette(store: store).sheetStyle() }
        .sheet(item: $store.sheet) { sheet in
            Group {
                switch sheet {
                case .stash: StashSheet(store: store)
                case .lfs: LFSSheet(store: store)
                case .reflog: RecoverySheet(store: store)
                case .cleanup: CleanupSheet(store: store)
                case .identity: IdentitySheet(store: store)
                case .remote: RemoteSheet(store: store, edit: RemoteEdit(remote: nil))
                case .partial: PartialSheet(store: store)
                case .notes(let tag): ReleaseNotesSheet(store: store, tag: tag)
                case .compare(let file): CompareFilesSheet(store: store, right: file)
                case .compareFolders: CompareFoldersSheet(store: store)
                case .publish: PublishSheet(store: store)
                case .gitFlow: GitFlowSheet(store: store)
                case .statistics: StatisticsSheet(store: store)
                case .stack: StackSheet(store: store)
                case .worktree: WorktreeSheet(store: store) { folder in Task { await app.open(folder) } }
                }
            }
            .sheetStyle()
        }
        .sheet(item: $store.commandOutput) { CommandOutputSheet(output: $0).sheetStyle() }
        .sheet(item: $store.prompt) { NameSheet(store: store, prompt: $0).sheetStyle() }
        .errorAlert($store.errorMessage)
        .alert(store.confirmation?.title ?? "", isPresented: Binding(
            get: { store.confirmation != nil }, set: { if !$0 { store.confirmation = nil } }
        ), presenting: store.confirmation) { confirmation in
            Button(confirmation.button, role: .destructive) { Task { await confirmation.action() } }
            Button("Cancelar", role: .cancel) {}
        } message: { Text($0.message) }
    }

    private func title(of hash: String) -> String {
        store.commits.first { $0.hash == hash }.map { "«\($0.subject)»" } ?? String(hash.prefix(7))
    }

    /// Files and message on the left, the diff filling the rest.
    private var changes: some View {
        HSplitView {
            DetailPanel(store: store).frame(minWidth: 300, idealWidth: 360, maxWidth: 560, maxHeight: .infinity)
            Group {
                if let file = store.selectedFile { fileView(file) } else { ChangesPlaceholder(store: store) }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            .layoutPriority(1)
        }
    }

    private var showsMainList: Bool {
        store.selectedFile == nil || (keepsGraph && store.workspace == .graph)
    }

    /// The graph stays on screen next to the open file, with the details on the right or below.
    @ViewBuilder
    private var split: some View {
        if detailAtBottom {
            VSplitView {
                if showsMainList { mainList.frame(minHeight: 200, idealHeight: 360, maxHeight: .infinity) }
                HSplitView {
                    DetailPanel(store: store).frame(minWidth: 320, idealWidth: 380, maxWidth: store.selectedFile == nil ? .infinity : 620, maxHeight: .infinity)
                    if let file = store.selectedFile { fileView(file).frame(minWidth: 380, idealWidth: 800, maxWidth: .infinity).layoutPriority(1) }
                }
                .frame(minHeight: 300, idealHeight: 460, maxHeight: .infinity)
                .layoutPriority(1)
            }
        } else {
            HSplitView {
                VSplitView {
                    if showsMainList { mainList.frame(minHeight: 200, idealHeight: 260, maxHeight: .infinity) }
                    if let file = store.selectedFile { fileView(file).frame(minHeight: 220, idealHeight: 520, maxHeight: .infinity).layoutPriority(1) }
                }
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)
                DetailPanel(store: store)
                    .frame(minWidth: 320, idealWidth: 340, maxWidth: 520, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private var mainList: some View {
        if store.workspace == .review {
            ReviewOverview(store: store)
        } else {
            GraphView(store: store, search: search, scope: $scope)
        }
    }

    private func fileView(_ file: FileSelection) -> some View {
        FileView(store: store, selection: file).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func counted(_ title: String, _ symbol: String, _ count: Int, _ color: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol)
            Text(LocalizedStringKey(title))
            if count > 0 { Text("\(count)").font(.caption.bold().monospacedDigit()).foregroundStyle(color) }
        }
        .accessibilityLabel(countedLabel(title, count))
    }

    private func countedLabel(_ title: String, _ count: Int) -> String {
        count > 0 ? "\(title), \(count) commits" : title
    }

    /// A button with its menu next to it. Not a `Menu` with a primary action: SwiftUI draws its arrow, and VoiceOver finds it without a name.
    private func withOptions(_ title: String, _ symbol: String, _ count: Int, _ color: Color, help: String,
                             action: @escaping () async -> Void, @ViewBuilder options: () -> some View) -> some View {
        ControlGroup {
            Button { Task { await action() } } label: { counted(title, symbol, count, color) }
                .help(help)
                .accessibilityLabel(countedLabel(title, count))
            Menu(content: options) { Image(systemName: "chevron.down").imageScale(.small) }
                .menuIndicator(.hidden)
                .help(tr("Opciones de \(title)"))
                .accessibilityLabel(tr("Opciones de \(title)"))
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) { BranchMenu(store: store) }
        ToolbarItemGroup(placement: .primaryAction) {
            Group {
                Button("Deshacer", systemImage: "arrow.uturn.backward") { Task { await store.undo() } }
                    .help(store.undoTitle.map { tr("Deshacer: \($0)") } ?? tr("Nada que deshacer"))
                    .disabled(store.undoTitle == nil)
                Button("Rehacer", systemImage: "arrow.uturn.forward") { Task { await store.redo() } }
                    .help(store.redoTitle.map { tr("Rehacer: \($0)") } ?? tr("Nada que rehacer"))
                    .disabled(store.redoTitle == nil)
                Button("Fetch", systemImage: "arrow.triangle.2.circlepath") { Task { await store.fetch() } }
                    .help("Fetch de todos los remotos")
                .labelStyle(.titleAndIcon)
                withOptions(tr("Pull"), "arrow.down.to.line", store.currentBranch?.behind ?? 0, Theme.blue, help: tr("Pull: \(pullMode.title)")) {
                    await store.pull(pullMode)
                } options: {
                    ForEach(PullMode.allCases, id: \.self) { mode in
                        Button(mode.title) { Task { await store.pull(mode) } }
                    }
                }
                withOptions(tr("Push"), "arrow.up.to.line", store.currentBranch?.ahead ?? 0, Theme.added, help: tr("Push")) {
                    await store.push()
                } options: {
                    Button("Push") { Task { await store.push() } }
                    Button("Force push (with lease)…") { Task { await store.confirmForcePush() } }
                }
                Button("Rama", systemImage: "arrow.triangle.branch") { store.prompt = .branch(at: nil) }
                    .help("Nueva rama").labelStyle(.titleAndIcon)
                Button("Stash", systemImage: "tray.and.arrow.down") { store.sheet = .stash }
                    .help("Guardar cambios en un stash").labelStyle(.titleAndIcon)
                    .disabled(store.status.isClean)
                Button("Pop", systemImage: "tray.and.arrow.up") {
                    if let stash = store.stashes.first { Task { await store.pop(stash) } }
                }
                .help("Recuperar el último stash").labelStyle(.titleAndIcon)
                .disabled(store.stashes.isEmpty)
            }
            .disabled(store.isBusy)
            Menu("Distribución", systemImage: "rectangle.3.group") { PanelLayout() }.help("Distribución de los paneles")
        }
    }
}

/// The current branch, and a quick way to another one.
private struct BranchMenu: View {
    let store: RepositoryStore

    var body: some View {
        Menu {
            Section("Cambiar de rama") {
                ForEach(store.references.branches.filter { !$0.isCurrent }.prefix(30)) { branch in
                    Button(branch.name) { Task { await store.checkout(branch) } }
                }
            }
            Divider()
            Button("Nueva rama…") { store.prompt = .branch(at: nil) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.triangle.branch").foregroundStyle(Theme.accent)
                Text(store.status.branch ?? tr("HEAD separado")).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: 240)
        }
        .disabled(store.isBusy)
        .help("Rama actual")
        .accessibilityLabel(tr("Rama actual: \(store.status.branch ?? tr("HEAD separado"))"))
    }
}

private struct ChangesPlaceholder: View {
    let store: RepositoryStore

    var body: some View {
        let ahead = store.currentBranch?.ahead ?? 0
        if store.status.isClean {
            ContentUnavailableView {
                Label("Todo al día", systemImage: "checkmark.circle")
            } description: {
                Text(ahead > 0 ? "No hay cambios sin commit. Quedan \(ahead) commits por enviar." : "No hay cambios sin commit.")
            } actions: {
                if ahead > 0 { Button("Push") { Task { await store.push() } }.mainButton().disabled(store.isBusy) }
                Button("Ver el grafo") { Task { await store.setWorkspace(.graph) } }
            }
        } else {
            ContentUnavailableView("Elige un archivo", systemImage: "doc.text.magnifyingglass",
                                   description: Text("Aquí verás sus cambios."))
        }
    }
}

/// Menu items shared by the toolbar and the View menu.
struct PanelLayout: View {
    static let detailAtBottomKey = "layout.detailAtBottom"
    static let keepsGraphKey = "layout.keepsGraph"
    @AppStorage(detailAtBottomKey) private var detailAtBottom = false
    @AppStorage(keepsGraphKey) private var keepsGraph = true

    var body: some View {
        Picker("Detalles", selection: $detailAtBottom) {
            Text("Detalles a la derecha").tag(false)
            Text("Detalles abajo").tag(true)
        }
        .pickerStyle(.inline)
        Toggle("Mantener el grafo junto al archivo", isOn: $keepsGraph)
    }
}

/// Takes no space unless there is something to say.
private struct NoticeBar: View {
    let store: RepositoryStore
    @State private var showsConflicts = false

    var body: some View {
        if store.visibility.isActive || !store.predictedConflicts.isEmpty { content }
    }

    private var content: some View {
        HStack(spacing: 12) {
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

struct ActivityBar: View {
    let store: RepositoryStore
    let activity: String
    @State private var isVisible = false

    var body: some View {
        // Most commands finish at once; wait a moment so the bar does not flicker.
        // A stack and not a `Group`: inside another stack, an empty group never starts its task.
        VStack(spacing: 0) {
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

/// What to do after dropping one thing onto another. A system dialog drops the buttons that do not fit, Cancel included.
private struct DropSheet: View {
    struct Choice: Identifiable {
        let title: String
        let symbol: String
        let action: @MainActor () async -> Void
        var id: String { title }
    }

    let title: String
    let message: String
    let choices: [Choice]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: title).font(.title3.bold()).lineLimit(2).truncationMode(.middle)
            Text(verbatim: message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 6) {
                ForEach(choices) { choice in
                    Button {
                        dismiss()
                        Task { await choice.action() }
                    } label: {
                        Label { Text(verbatim: choice.title).lineLimit(1).truncationMode(.middle) } icon: { Image(systemName: choice.symbol).frame(width: 18) }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
                    }
                }
            }
            .controlSize(.large)
            HStack { Spacer(); Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(20).frame(width: 420)
    }
}

private struct OperationBanner: View {
    let store: RepositoryStore
    let operation: PendingOperation

    var body: some View {
        HStack {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
            Text("\(operation.rawValue.capitalized) en curso").bold()
            if operation == .bisect { bisect } else { standard }
        }
        .disabled(store.isBusy)
        .padding(10)
        .background(Theme.warning.opacity(0.12))
    }

    private var bisect: some View {
        Group {
            Text(store.bisectMessage ?? tr("Prueba esta versión y di si funciona.")).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
            if store.bisectCulprit == nil {
                Button("Funciona") { Task { await store.markBisect(.good) } }
                Button("Falla") { Task { await store.markBisect(.bad) } }
                Button("No se puede probar") { Task { await store.markBisect(.skip) } }
            }
            Button("Terminar") { Task { await store.finishBisect() } }.mainButton()
        }
    }

    private var standard: some View {
        Group {
            Text(store.status.hasConflicts ? "Resuelve los conflictos y prepara los archivos."
                : store.isCommitEmpty ? "No queda ningún cambio que aplicar: omite el commit." : "Listo para continuar.")
                .foregroundStyle(.secondary)
            Spacer()
            Button("Abortar") { store.confirmAbortOperation() }
            if store.canSkipCommit {
                Button("Omitir commit") { Task { await store.skipCommit() } }
                    .help("Deja fuera este commit y sigue con el siguiente")
            }
            Button("Continuar") { Task { await store.continueOperation() } }
                .mainButton()
                .disabled(store.status.hasConflicts)
        }
    }
}

private struct NameSheet: View {
    let store: RepositoryStore
    let prompt: NamePrompt
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var message = ""
    @State private var isReadingNotes = false
    @State private var failure: String?

    /// The commit of a new tag.
    private var tagged: String? { if case .tag(let hash) = prompt { hash } else { nil } }
    private var isRenaming: Bool { if case .rename = prompt { true } else { false } }

    init(store: RepositoryStore, prompt: NamePrompt) {
        self.store = store
        self.prompt = prompt
        if case .rename(let branch) = prompt { _name = State(initialValue: branch.name) } else { _name = State(initialValue: "") }
    }

    private var title: String {
        switch prompt {
        case .branch: tr("Nueva rama")
        case .tag: tr("Nueva etiqueta")
        case .rename: tr("Renombrar rama")
        }
    }

    private var origin: String {
        switch prompt {
        case .branch(nil): tr("Desde \(store.status.branch ?? "HEAD")")
        case .branch(let hash?), .tag(let hash): tr("En el commit \(hash.prefix(7))")
        case .rename(let branch): tr("Nombre actual: \(branch.name)")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title3.bold())
            Text(origin).foregroundStyle(.secondary)
            TextField("Nombre", text: $name).accessibilityLabel("Nombre").textFieldStyle(.roundedBorder).onSubmit(create)
            if let tagged {
                HStack {
                    Text("Mensaje (opcional)")
                    Spacer()
                    Button("Usar las notas de la versión") { Task { await writeNotes(to: tagged) } }.controlSize(.small)
                        .disabled(name.isEmpty || isReadingNotes)
                        .help("Los cambios desde la versión anterior, para corregirlos antes de crear la etiqueta")
                }
                TextEditor(text: $message).accessibilityLabel("Mensaje de la etiqueta").font(.body.monospaced()).padding(6).frame(height: 150).listWell()
                if let failure { Text(verbatim: failure).font(.callout).foregroundStyle(Theme.warning) }
            }
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isRenaming ? "Guardar" : "Crear", action: create).keyboardShortcut(.defaultAction).tint(Theme.button).disabled(name.isEmpty)
            }
        }
        .padding(20)
        .frame(width: tagged == nil ? 360 : 480)
    }

    private func writeNotes(to hash: String) async {
        isReadingNotes = true
        defer { isReadingNotes = false }
        do {
            let previous = try await store.client.earlierTags(than: hash).first
            let notes = ReleaseNotes.tagMessage(version: name, titles: try await store.client.titles(from: previous, to: hash))
            // What was already written stays.
            message = message.isEmpty ? notes : message + "\n\n" + notes
            failure = nil
        } catch { failure = error.localizedDescription }
    }

    private func create() {
        guard !name.isEmpty else { return }
        dismiss()
        Task { await store.create(prompt, named: name, message: message) }
    }
}
