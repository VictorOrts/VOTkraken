import SwiftUI

/// Creates the repository on GitHub or GitLab and pushes the current branch.
struct PublishSheet: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var details = ""
    @State private var isPrivate = true
    @State private var host: String
    @State private var signedIn: Set<String>
    @State private var isWorking = false
    @State private var error: String?

    init(store: RepositoryStore) {
        self.store = store
        let signedIn = ForgeLogin.Service.all.map(\.host).filter(TokenStore.exists)
        _signedIn = State(initialValue: Set(signedIn))
        _host = State(initialValue: signedIn.first ?? ForgeLogin.Service.gitHub.host)
        _name = State(initialValue: store.name)
    }

    private var service: ForgeLogin.Service { .at(host) ?? .gitHub }
    private var isSignedIn: Bool { signedIn.contains(host) }
    private var validName: String { ForgeRepositories.validName(name, for: service.kind) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Publicar en \(service.kind.rawValue)").font(.title2.bold())
            Picker("Servidor", selection: $host) {
                ForEach(ForgeLogin.Service.all, id: \.host) { Text(verbatim: $0.kind.rawValue).tag($0.host) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            .disabled(isWorking)
            .onChange(of: host) { error = nil }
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
                ForgeLoginRow(service: service) { [host] in signedIn.insert(host) }.id(host)
            }
            if let error { Text(error).foregroundStyle(Theme.warning).textSelection(.enabled) }
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancelar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction).disabled(isWorking)
                Button("Publicar") { publish() }
                    .mainButton()
                    .disabled(!isSignedIn || validName.isEmpty || isWorking || store.isBusy)
            }
        }
        .padding(20)
        .frame(width: 460)
        .interactiveDismissDisabled(isWorking)
    }

    private func publish() {
        let service = service, name = validName
        isWorking = true
        error = nil
        Task {
            defer { isWorking = false }
            do {
                let address = try await ForgeRepositories(service)
                    .create(name, description: details, isPrivate: isPrivate)
                dismiss()
                await store.connect(to: address, on: service.kind)
            } catch { self.error = error.localizedDescription }
        }
    }
}
