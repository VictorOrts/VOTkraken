import SwiftUI

/// The user's repositories in all their accounts, to clone one without looking for its address.
struct RepositoryPicker: View {
    let accounts: [(host: String, name: String)]
    @Binding var address: String
    @State private var repositories: [OwnRepository] = []
    @State private var pending: Set<String>
    @State private var errors: [String: String] = [:]
    @State private var query = ""
    /// `nil` shows all the accounts together.
    @State private var host: String?

    init(accounts: [(host: String, name: String)], address: Binding<String>) {
        self.accounts = accounts
        _address = address
        _pending = State(initialValue: Set(accounts.map(\.host)))
    }

    private var shown: [(host: String, name: String)] { accounts.filter { host == nil || $0.host == host } }

    var body: some View {
        let found = OwnRepository.matching(query, host: host, in: repositories)
        let isLoading = shown.contains { pending.contains($0.host) }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Buscar en tus repositorios", text: $query).textFieldStyle(.roundedBorder)
                if accounts.count > 1 {
                    Picker("Cuenta", selection: $host) {
                        Text("Todas las cuentas").tag(String?.none)
                        ForEach(accounts, id: \.host) { Text(verbatim: $0.name).tag(String?.some($0.host)) }
                    }
                    .labelsHidden().fixedSize()
                }
            }
            List(found, selection: Binding(
                get: { repositories.first { $0.cloneUrl == address }?.id },
                set: { id in if let id { address = id } }
            )) { repository in
                HStack {
                    Image(systemName: repository.isPrivate ? "lock" : "book.closed").foregroundStyle(.secondary).frame(width: 16)
                        .accessibilityLabel(repository.isPrivate ? "Privado" : "Público")
                    Text(repository.fullName).lineLimit(1)
                    Spacer()
                    Text(repository.description ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    if host == nil, accounts.count > 1, let name = accounts.first(where: { $0.host == repository.host })?.name {
                        Text(verbatim: name).font(.caption).foregroundStyle(.secondary).fixedSize()
                    }
                }
            }
            .listWell()
            .frame(height: 200)
            .overlay {
                if found.isEmpty {
                    if isLoading { ProgressView() }
                    else if !shown.contains(where: { errors[$0.host] != nil }) { Text("Ningún repositorio coincide").foregroundStyle(.secondary) }
                }
            }
            // One account that fails must not hide the others.
            ForEach(shown.filter { errors[$0.host] != nil }, id: \.host) { account in
                Text(verbatim: "\(account.name): \(errors[account.host] ?? "")").font(.callout).foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .task { await load() }
    }

    private func load() async {
        await withTaskGroup(of: (String, Result<[OwnRepository], any Error>).self) { group in
            for host in accounts.map(\.host) {
                group.addTask {
                    do { return (host, .success(try await ForgeRepository.server(host)?.signedInClient().ownRepositories() ?? [])) }
                    catch { return (host, .failure(error)) }
                }
            }
            for await (host, result) in group where !Task.isCancelled {
                pending.remove(host)
                switch result {
                case .success(let new): repositories += new
                case .failure(let error): errors[host] = error.localizedDescription
                }
            }
        }
    }
}
