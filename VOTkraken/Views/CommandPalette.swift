import SwiftUI

struct CommandPalette: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var isFocused: Bool

    private struct Item: Identifiable {
        let title: String
        let symbol: String
        let action: @MainActor () async -> Void
        var id: String { title }
    }

    private var items: [Item] {
        let sections = Workspace.allCases.map { section in
            Item(title: "Ir a \(section.rawValue)", symbol: "sidebar.squares.left") { await store.setWorkspace(section) }
        }
        let actions = [
            Item(title: "Fetch", symbol: "arrow.triangle.2.circlepath") { await store.fetch() },
            Item(title: "Pull", symbol: "arrow.down.to.line") { await store.pull() },
            Item(title: "Push", symbol: "arrow.up.to.line") { await store.push() },
            Item(title: "Nueva rama…", symbol: "arrow.triangle.branch") { store.prompt = .branch(at: nil) },
            Item(title: "Guardar stash…", symbol: "tray.and.arrow.down") { store.prompt = .stash },
            Item(title: "Preparar todo", symbol: "plus.square") { await store.stage(store.status.unstaged) },
            Item(title: "Deshacer acción de git", symbol: "arrow.uturn.backward") { await store.undo() },
            Item(title: "Rehacer acción de git", symbol: "arrow.uturn.forward") { await store.redo() },
            Item(title: "Mostrar todas las ramas", symbol: "eye") { await store.showAllRefs() },
        ]
        let local = store.references.branches.filter { !$0.isCurrent }.map { branch in
            Item(title: "Checkout \(branch.name)", symbol: "arrow.triangle.branch") { await store.checkout(branch) }
        }
        let remote = store.references.remoteBranches.map { branch in
            Item(title: "Checkout \(branch.fullName)", symbol: "cloud") { await store.checkout(branch) }
        }
        return (actions + sections + local + remote).filter { Self.matches($0.title, query) }
    }

    /// Every word of the query must appear, in any order.
    static func matches(_ title: String, _ query: String) -> Bool {
        query.split(separator: " ").allSatisfy { title.localizedStandardContains($0) }
    }

    var body: some View {
        let items = Array(items.prefix(60))
        VStack(spacing: 0) {
            TextField("Buscar acciones y ramas", text: $query)
                .textFieldStyle(.plain).font(.title3).padding(14)
                .focused($isFocused)
                .onSubmit { if items.indices.contains(highlighted) { run(items[highlighted]) } }
                .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(items.count - 1, 0)); return .handled }
                .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
                .onChange(of: query) { highlighted = 0 }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(items.indices, id: \.self) { index in
                            Button { run(items[index]) } label: {
                                Label(items[index].title, systemImage: items[index].symbol)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 12).padding(.vertical, 7)
                                    .background(index == highlighted ? Theme.accent.opacity(0.3) : .clear, in: .rect(cornerRadius: 5))
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(6)
                }
                .onChange(of: highlighted) { proxy.scrollTo(highlighted) }
            }
            .overlay { if items.isEmpty { Text("Sin resultados").foregroundStyle(.secondary) } }
        }
        .frame(width: 520, height: 380)
        .onAppear { isFocused = true }
        .onExitCommand { dismiss() }
    }

    private func run(_ item: Item) {
        dismiss()
        Task { await item.action() }
    }
}
