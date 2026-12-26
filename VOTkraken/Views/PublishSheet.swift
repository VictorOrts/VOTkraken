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
                ForgeLoginRow(service: .gitHub) { isSignedIn = true }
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
