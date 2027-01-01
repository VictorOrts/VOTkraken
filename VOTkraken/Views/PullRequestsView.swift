import SwiftUI

struct PullRequestsView: View {
    let store: RepositoryStore
    @State private var isCreating = false

    var body: some View {
        if let (_, repository) = store.forgeRemote {
            VStack(spacing: 0) {
                HStack {
                    TintedLabel(repository.path, Workspace.pullRequests.symbol, Workspace.pullRequests.color).font(.headline).lineLimit(1)
                    ItemSearch(prompt: "Buscar pull requests", query: store.pullQuery, isLoading: store.isLoadingPulls) { await store.loadPullRequests($0) }
                    Spacer()
                    Button("Pila…") { store.sheet = .stack }.help("Ramas apiladas")
                    Button("Actualizar") { Task { await store.loadPullRequests() } }
                    Button("Nueva pull request…") { isCreating = true }
                        .mainButton()
                        .disabled(store.currentBranch == nil)
                }
                .padding(.horizontal, 12)
                .frame(height: 44)
                .background(Theme.panel)
                list
            }
            .sheet(isPresented: $isCreating) { CreatePullRequestSheet(store: store).sheetStyle() }
            .task { await store.followListedChecks() }
        } else {
            NoForgeView(store: store, workspace: .pullRequests, reason: Text("Añade un remoto de GitHub, GitLab o Bitbucket. Los servidores propios se añaden en Ajustes."))
        }
    }

    @ViewBuilder
    private var list: some View {
        if let error = store.pullRequestError {
            ContentUnavailableView {
                Label("No se pudieron cargar", systemImage: "wifi.exclamationmark")
            } description: {
                Text(error)
            } actions: {
                SettingsLink { Text("Abrir Ajustes") }
            }
        } else if let pulls = store.pullRequests {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(pulls) { pull in
                        PullRequestRow(store: store, pull: pull)
                        Divider()
                    }
                    if store.hasMorePulls { LoadMoreButton { await store.loadMorePullRequests() } }
                }
            }
            .overlay { if pulls.isEmpty { ContentUnavailableView("No hay pull requests que mostrar", systemImage: "checkmark.circle") } }
        } else {
            ProgressView().frame(maxHeight: .infinity)
        }
    }
}

private struct PullRequestRow: View {
    let store: RepositoryStore
    let pull: PullRequest
    @State private var showsChecks = false
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            ItemIcon(symbol: "arrow.triangle.pull", color: stateColor)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(pull.title).bold().lineLimit(1)
                    if pull.draft == true { ForgeTag(text: tr("Borrador"), color: Theme.neutral) }
                    if !pull.isOpen { ForgeTag(text: pull.state == "merged" ? tr("Fusionada") : tr("Cerrada"), color: stateColor) }
                    ForEach(pull.labels, id: \.self) { ForgeTag(text: $0.name, color: Theme.label($0.name)) }
                    checks(store.checks[pull.number] ?? [])
                    if store.pendingMerge?.target.pullRequest?.number == pull.number { ForgeTag(text: tr("Se fusionará sola"), color: Theme.accent) }
                    if store.unreadChecks.contains(pull.number) {
                        Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
                            .help("No se pudieron leer los checks").accessibilityLabel("No se pudieron leer los checks")
                    }
                }
                HStack(spacing: 6) {
                    Avatar(name: pull.user?.login ?? "?", size: 16)
                    Text("#\(String(pull.number)) · \(pull.user?.login ?? tr("usuario eliminado")) · \(pull.updatedAt.formatted(.relative(presentation: .named)))")
                    BranchPath(source: pull.head.ref, target: pull.base.ref)
                }
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let features = store.forgeFeatures, pull.isOpen || features.reopensPullRequests && pull.state != "merged" {
                ItemEditMenu(store: store, item: .pullRequest(pull), labels: pull.labels.map(\.name), assignees: pull.assignees ?? [],
                             reviewers: pull.requestedReviewers ?? [], isOpen: pull.isOpen)
            }
            Button(pull.isOpen ? "Revisar y fusionar" : "Revisar") { Task { await store.review(pull) } }.disabled(store.isBusy)
            Link("Abrir en \(store.forgeName)", destination: pull.htmlUrl)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(isHovering ? Theme.panel : .clear)
        .onHover { isHovering = $0 }
    }

    private var stateColor: Color {
        if pull.state == "merged" { return Theme.violet }
        return !pull.isOpen ? Theme.removed : pull.draft == true ? Theme.neutral : Theme.added
    }

    @ViewBuilder
    private func checks(_ runs: [CheckRun]) -> some View {
        if let state = runs.summary {
            Button { showsChecks = true } label: {
                HStack(spacing: 4) {
                    CheckIcon(state: state)
                    if runs.isRunning { Text("\(runs.finishedCount) de \(runs.count)").font(.caption).foregroundStyle(.secondary).monospacedDigit() }
                }
            }
                .buttonStyle(.plain)
                .popover(isPresented: $showsChecks) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(runs.byUrgency, id: \.self) { CheckRow(store: store, run: $0) { showsChecks = false } }
                        }
                        .padding(14)
                    }
                    .frame(width: 440).frame(maxHeight: 360)
                }
        }
    }
}

struct ForgeTag: View {
    let text: String
    let color: Color

    var body: some View {
        Text(verbatim: text).font(.caption2.weight(.medium)).lineLimit(1).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2).background(color.opacity(0.16), in: .capsule)
    }
}

/// State of a pull request or an issue, told by its colour; the tag next to the title says it in words.
struct ItemIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol).font(.callout.weight(.semibold)).foregroundStyle(color)
            .frame(width: 28, height: 28).background(color.opacity(0.16), in: .rect(cornerRadius: 7))
            .accessibilityHidden(true)
    }
}

/// "feature/login → main"
struct BranchPath: View {
    let source: String
    let target: String

    var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: source).foregroundStyle(Theme.blue).lineLimit(1).truncationMode(.middle)
            Image(systemName: "arrow.right").imageScale(.small).accessibilityHidden(true)
            Text(verbatim: target).foregroundStyle(Theme.violet).lineLimit(1).truncationMode(.middle)
        }
        .fontDesign(.monospaced)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(source) → \(target)"))
    }
}

struct LoadMoreButton: View {
    let action: () async -> Void
    @State private var isLoading = false

    var body: some View {
        Button(isLoading ? "Cargando…" : "Cargar más") { load() }
            .disabled(isLoading).padding()
            // Reaching the end of the list is asking for more.
            .onAppear { load() }
    }

    private func load() {
        guard !isLoading else { return }
        isLoading = true
        Task { await action(); isLoading = false }
    }
}

/// Searches on the server, so it also finds what is not loaded.
struct ItemSearch: View {
    let prompt: LocalizedStringKey
    let query: ItemQuery
    let isLoading: Bool
    let search: (ItemQuery) async -> Void
    @State private var text = ""

    var body: some View {
        TextField(prompt, text: $text).accessibilityLabel(Text(prompt)).textFieldStyle(.roundedBorder).frame(maxWidth: 260)
            .onSubmit { run(text, includesClosed: query.includesClosed) }
            .onChange(of: text) { if text.isEmpty, !query.text.isEmpty { run("", includesClosed: query.includesClosed) } }
            .onAppear { text = query.text }
        Picker("Estado", selection: Binding(get: { query.includesClosed }, set: { run(text, includesClosed: $0) })) {
            Text("Abiertas").tag(false)
            Text("Todas").tag(true)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        ProgressView().controlSize(.small).opacity(isLoading ? 1 : 0).accessibilityHidden(!isLoading)
    }

    private func run(_ text: String, includesClosed: Bool) {
        Task { await search(ItemQuery(text: text.trimmingCharacters(in: .whitespaces), includesClosed: includesClosed)) }
    }
}

/// Labels, people and state. Every choice is sent at once.
struct ItemEditMenu: View {
    let store: RepositoryStore
    let item: ForgeItem
    let labels: [String]
    let assignees: [PullRequest.User]
    var reviewers: [PullRequest.User]?
    let isOpen: Bool

    var body: some View {
        Menu("Editar") {
            if store.forgeFeatures?.labels == true {
                Menu("Etiquetas") {
                    ForEach(store.knownLabels ?? labels, id: \.self) { label in
                        toggle(label, labels.contains(label)) { ItemEdit(labels: $0 ? labels + [label] : labels.filter { $0 != label }) }
                    }
                }
            }
            if store.forgeFeatures?.people == true {
                people("Asignados", assignees) { ItemEdit(assignees: $0) }
                if let reviewers { people("Revisores", reviewers) { ItemEdit(reviewers: $0) } }
                Divider()
            }
            switch item {
            case .issue: Button(isOpen ? "Cerrar la issue" : "Reabrir la issue") { Task { await store.edit(item, ItemEdit(isOpen: !isOpen)) } }
            case .pullRequest(let pull):
                Button(isOpen ? "Cerrar la pull request" : "Reabrir la pull request") { Task { await store.setOpen(!isOpen, pull) } }
            }
        }
        .fixedSize()
        .task { await store.loadChoices() }
    }

    private func people(_ title: LocalizedStringKey, _ current: [PullRequest.User], _ edit: @escaping ([PullRequest.User]) -> ItemEdit) -> some View {
        Menu(title) {
            ForEach(store.knownPeople ?? current, id: \.login) { person in
                toggle(person.login, current.contains { $0.login == person.login }) { isOn in
                    edit(isOn ? current + [person] : current.filter { $0.login != person.login })
                }
            }
        }
    }

    private func toggle(_ title: String, _ isOn: Bool, _ edit: @escaping (Bool) -> ItemEdit) -> some View {
        Toggle(isOn: Binding(get: { isOn }, set: { value in Task { await store.edit(item, edit(value)) } })) { Text(verbatim: title) }
    }
}

private struct CreatePullRequestSheet: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var text = ""
    @State private var base = ""
    @State private var isDraft = false
    @State private var isSending = false
    @State private var failure: String?

    private var bases: [String] {
        let remote = store.forgeRemote?.remote.name
        return store.references.remoteBranches.filter { $0.remote == remote }.map(\.name)
    }

    private var isPushed: Bool {
        guard let branch = store.currentBranch else { return false }
        return branch.upstream != nil && !branch.upstreamGone && branch.ahead == 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Nueva pull request").font(.title2.bold())
            Form {
                LabeledContent("Rama", value: store.currentBranch?.name ?? "")
                Picker("Hacia", selection: $base) { ForEach(bases, id: \.self) { Text($0).tag($0) } }
                TextField("Título", text: $title)
                TextField("Descripción", text: $text, axis: .vertical).lineLimit(5...10)
                Toggle("Borrador", isOn: $isDraft)
            }
            if let failure { Text(failure).foregroundStyle(Theme.removed).textSelection(.enabled) }
            if !isPushed {
                Label("Haz push de la rama antes de crear la pull request.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.warning)
            }
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Crear en \(store.forgeName)") {
                    isSending = true
                    Task {
                        let pull = await store.createPullRequest(title: title, body: text, base: base, draft: isDraft)
                        isSending = false
                        guard let pull else { failure = store.takeError(); return }
                        dismiss()
                        // On to the next step: its state, its comments and the button to merge it.
                        await store.review(pull)
                    }
                }
                .mainButton()
                .disabled(title.isEmpty || base.isEmpty || !isPushed || isSending || base == store.currentBranch?.name)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            let references = store.references, current = store.currentBranch?.name
            let main = references.defaultBranch.map { name in references.remoteBranches.first { $0.fullName == name }?.name ?? name }
            let others = bases.filter { $0 != current }
            base = ([main].compactMap { $0 } + ["main", "master", "develop"]).first(where: others.contains) ?? others.first ?? ""
            title = store.graph.rows.first { $0.commit.hash == store.status.headHash }?.commit.subject ?? ""
        }
    }
}

/// Shown where a remote on GitHub or similar is missing.
struct NoForgeView: View {
    let store: RepositoryStore
    let workspace: Workspace
    let reason: Text

    var body: some View {
        ContentUnavailableView {
            Label { Text("Sin remoto compatible") } icon: { Image(systemName: workspace.symbol).foregroundStyle(workspace.color) }
        } description: { reason } actions: {
            Button("Añadir remoto…") { store.sheet = .remote }.mainButton()
            SettingsLink { Text("Abrir Ajustes") }
        }
    }
}
