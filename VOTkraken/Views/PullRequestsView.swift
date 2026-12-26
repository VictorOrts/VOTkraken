import SwiftUI

struct PullRequestsView: View {
    let store: RepositoryStore
    @State private var isCreating = false

    var body: some View {
        if let (_, repository) = store.gitHubRemote {
            VStack(spacing: 0) {
                HStack {
                    Text("\(repository.owner)/\(repository.name)").font(.headline)
                    Spacer()
                    Button("Actualizar") { Task { await store.loadPullRequests() } }
                    Button("Nueva pull request…") { isCreating = true }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.currentBranch == nil)
                }
                .padding(.horizontal, 12)
                .frame(height: 44)
                .background(Theme.panel)
                list
            }
            .sheet(isPresented: $isCreating) { CreatePullRequestSheet(store: store) }
        } else {
            ContentUnavailableView("Sin remoto de GitHub", systemImage: "arrow.triangle.pull",
                                   description: Text("Añade un remoto de github.com para ver sus pull requests."))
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
                        row(pull)
                        Divider()
                    }
                }
            }
            .overlay { if pulls.isEmpty { ContentUnavailableView("No hay pull requests abiertas", systemImage: "checkmark.circle") } }
        } else {
            ProgressView().frame(maxHeight: .infinity)
        }
    }

    private func row(_ pull: PullRequest) -> some View {
        HStack(spacing: 12) {
            checks(store.checks[pull.number]).frame(width: 20)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(pull.title).bold().lineLimit(1)
                    if pull.draft == true { tag("Borrador") }
                    ForEach(pull.labels, id: \.self) { tag($0.name) }
                }
                Text("#\(String(pull.number)) · \(pull.user?.login ?? "usuario eliminado") · \(pull.head.ref) → \(pull.base.ref) · \(pull.updatedAt.formatted(.relative(presentation: .named)))")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button("Revisar") { Task { await store.review(pull) } }.disabled(store.isBusy)
            Link("Abrir en GitHub", destination: pull.htmlUrl)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func tag(_ text: String) -> some View {
        Text(text).font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
            .background(Theme.raised, in: .capsule)
    }

    @ViewBuilder
    private func checks(_ runs: [CheckRun]?) -> some View {
        if let runs, !runs.isEmpty {
            let failed = runs.filter { $0.state == .failed }
            Group {
                if !failed.isEmpty {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.removed)
                        .help("Fallan: " + failed.map(\.name).joined(separator: ", "))
                        .accessibilityLabel("Checks fallidos")
                } else if runs.contains(where: { $0.state == .running }) {
                    Image(systemName: "clock.fill").foregroundStyle(Theme.warning).help("Checks en curso")
                        .accessibilityLabel("Checks en curso")
                } else {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.added).help("Checks correctos")
                        .accessibilityLabel("Checks correctos")
                }
            }
        } else {
            Image(systemName: "arrow.triangle.pull").foregroundStyle(.secondary).accessibilityLabel("Sin checks")
        }
    }
}

private struct CreatePullRequestSheet: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var title = ""
    @State private var text = ""
    @State private var base = ""
    @State private var isDraft = false
    @State private var isSending = false

    private var bases: [String] {
        let remote = store.gitHubRemote?.remote.name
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
            if !isPushed {
                Label("Haz push de la rama antes de crear la pull request.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.warning)
            }
            HStack {
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Crear en GitHub") {
                    isSending = true
                    Task {
                        let url = await store.createPullRequest(title: title, body: text, base: base, draft: isDraft)
                        isSending = false
                        dismiss() // On failure the store shows the error on the main window.
                        if let url { openURL(url) }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(title.isEmpty || base.isEmpty || !isPushed || isSending || base == store.currentBranch?.name)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            base = ["main", "master", "develop"].first(where: bases.contains) ?? bases.first ?? ""
            title = store.graph.rows.first { $0.commit.hash == store.status.headHash }?.commit.subject ?? ""
        }
    }
}
