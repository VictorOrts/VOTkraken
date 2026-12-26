import SwiftUI

/// Creates the repository on GitHub and pushes the current branch.
struct PublishSheet: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var details = ""
    @State private var isPrivate = true
    @State private var isSignedIn = GitHubRepositories.isSignedIn
    @State private var isWorking = false
    @State private var error: String?

    init(store: RepositoryStore) {
        self.store = store
        _name = State(initialValue: GitHubRepositories.validName(store.name))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Publicar en GitHub").font(.title2.bold())
            if isSignedIn {
                Form {
                    TextField("Nombre", text: $name)
                    TextField("Descripción (opcional)", text: $details)
                    Toggle("Privado", isOn: $isPrivate)
                }
                .disabled(isWorking)
                Text(isPrivate ? "Solo lo verás tú y a quien invites." : "Cualquiera podrá ver el código y toda su historia.")
                    .font(.callout).foregroundStyle(isPrivate ? AnyShapeStyle(.secondary) : AnyShapeStyle(Theme.warning))
            } else {
                Text("Primero, inicia sesión.").foregroundStyle(.secondary)
                GitHubLoginRow { isSignedIn = true }
            }
            if let error { Text(error).foregroundStyle(Theme.warning).textSelection(.enabled) }
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).disabled(isWorking)
                Button("Publicar") { publish() }
                    .mainButton()
                    .disabled(!isSignedIn || name.isEmpty || isWorking || store.isBusy)
            }
        }
        .padding(20)
        .frame(width: 460)
        .interactiveDismissDisabled(isWorking)
    }

    private func publish() {
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                let created = try await GitHubRepositories()
                    .create(GitHubRepositories.validName(name), description: details, isPrivate: isPrivate)
                dismiss()
                await store.connect(to: created.cloneUrl)
            } catch { self.error = error.localizedDescription }
        }
    }
}

/// The user's repositories, to clone one without looking for its address.
struct GitHubRepositoryPicker: View {
    @Binding var address: String
    @State private var repositories: [GitHubRepositories.Repository]?
    @State private var query = ""
    @State private var error: String?

    private var found: [GitHubRepositories.Repository] {
        (repositories ?? []).filter { query.isEmpty || $0.fullName.localizedStandardContains(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Buscar en tus repositorios de GitHub", text: $query).textFieldStyle(.roundedBorder)
            List(found, selection: Binding(
                get: { repositories?.first { $0.cloneUrl == address }?.id },
                set: { id in if let chosen = repositories?.first(where: { $0.id == id }) { address = chosen.cloneUrl } }
            )) { repository in
                HStack {
                    Image(systemName: repository.isPrivate ? "lock" : "book.closed").foregroundStyle(.secondary).frame(width: 16)
                        .accessibilityLabel(repository.isPrivate ? "Privado" : "Público")
                    Text(repository.fullName).lineLimit(1)
                    Spacer()
                    Text(repository.description ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .listWell()
            .frame(height: 200)
            .overlay {
                if let error { Text(error).foregroundStyle(Theme.warning).padding() }
                else if repositories == nil { ProgressView() }
                else if found.isEmpty { Text("Ningún repositorio coincide").foregroundStyle(.secondary) }
            }
        }
        .task {
            do { repositories = try await GitHubRepositories().all() } catch { self.error = error.localizedDescription }
        }
    }
}
