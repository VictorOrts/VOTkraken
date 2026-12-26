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
        var shortcut = ""
        let action: @MainActor () async -> Void
        var id: String { title }
    }

    private var items: [Item] {
        let sections = Workspace.allCases.enumerated().map { index, section in
            Item(title: tr("Ir a \(tr(title: section.rawValue))"), symbol: section.symbol, shortcut: "⌘\(index + 1)") { await store.setWorkspace(section) }
        }
        let actions = [
            Item(title: tr("Fetch"), symbol: "arrow.triangle.2.circlepath", shortcut: "⇧⌘F") { await store.fetch() },
            Item(title: tr("Pull"), symbol: "arrow.down.to.line", shortcut: "⇧⌘L") { await store.pull() },
            Item(title: tr("Push"), symbol: "arrow.up.to.line", shortcut: "⇧⌘P") { await store.push() },
            Item(title: tr("Escribir el mensaje del commit"), symbol: "sparkles") {
                await store.setWorkspace(.changes)
                store.writeMessage()
            },
            Item(title: tr("Nueva rama…"), symbol: "arrow.triangle.branch", shortcut: "⌘B") { store.prompt = .branch(at: nil) },
            Item(title: tr("Guardar stash…"), symbol: "tray.and.arrow.down") { store.sheet = .stash },
            Item(title: tr("Nuevo worktree…"), symbol: "folder.badge.plus") { store.sheet = .worktree },
            Item(title: tr("Git Flow…"), symbol: "arrow.triangle.merge") { store.sheet = .gitFlow },
            Item(title: tr("Ramas apiladas…"), symbol: "square.stack.3d.up") { store.sheet = .stack },
            Item(title: tr("Comparar dos archivos…"), symbol: "arrow.left.arrow.right.square") { store.sheet = .compare(with: nil) },
            Item(title: tr("Comparar carpetas o ramas…"), symbol: "folder.badge.gearshape") { store.sheet = .compareFolders },
            Item(title: tr("Estadísticas…"), symbol: "chart.bar") { store.sheet = .statistics },
            Item(title: tr("Notas de la versión…"), symbol: "list.bullet.rectangle") { store.sheet = .notes(of: nil) },
            Item(title: tr("Qué se descarga…"), symbol: "square.and.arrow.down.on.square") { store.sheet = .partial },
            Item(title: tr("Git LFS…"), symbol: "externaldrive") { store.sheet = .lfs },
            Item(title: tr("Recuperar trabajo…"), symbol: "lifepreserver") { store.sheet = .reflog },
            Item(title: tr("Limpiar ramas…"), symbol: "leaf") { store.sheet = .cleanup },
            Item(title: tr("Identidad y firma…"), symbol: "person.text.rectangle") { store.sheet = .identity },
            Item(title: tr("Abrir en la terminal"), symbol: "terminal", shortcut: "⌥⌘T") { ExternalApp.openInTerminal(store.id) },
            Item(title: tr("Aplicar parche del portapapeles"), symbol: "doc.on.clipboard") { await store.applyPatch(fromClipboard: true) },
            Item(title: tr("Preparar todo"), symbol: "plus.square") { await store.stage(store.status.unstaged) },
            Item(title: tr("Deshacer acción de git"), symbol: "arrow.uturn.backward", shortcut: "⌥⌘Z") { await store.undo() },
            Item(title: tr("Rehacer acción de git"), symbol: "arrow.uturn.forward", shortcut: "⌥⇧⌘Z") { await store.redo() },
            Item(title: tr("Mostrar todas las ramas"), symbol: "eye") { await store.showAllRefs() },
        ]
        let publish = store.remotes.isEmpty ? [Item(title: tr("Publicar en GitHub o GitLab…"), symbol: "icloud.and.arrow.up") { store.sheet = .publish }] : []
        let local = store.references.branches.filter { !$0.isCurrent }.map { branch in
            Item(title: tr("Checkout \(branch.name)"), symbol: "arrow.triangle.branch") { await store.checkout(branch) }
        }
        let remote = store.references.remoteBranches.map { branch in
            Item(title: tr("Checkout \(branch.fullName)"), symbol: "cloud") { await store.checkout(branch) }
        }
        let commands = CustomCommand.all.map { command in
            Item(title: tr("Ejecutar \(command.name)"), symbol: "play") { await store.run(command) }
        }
        let found = (actions + publish + commands + sections + local + remote).filter { Self.matches($0.title, query) }
        return found.filter { Self.startsWords($0.title, query) } + found.filter { !Self.startsWords($0.title, query) }
    }

    /// "ir a" means "Ir a Codemap" rather than "Abrir en la terminal".
    static func startsWords(_ title: String, _ query: String) -> Bool {
        let words = title.split { !$0.isLetter && !$0.isNumber }
        return query.split(separator: " ").allSatisfy { part in
            words.contains { $0.range(of: part, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    /// Every word of the query must appear, in any order.
    static func matches(_ title: String, _ query: String) -> Bool {
        query.split(separator: " ").allSatisfy { title.localizedStandardContains($0) }
    }

    var body: some View {
        let items = Array(items.prefix(60))
        VStack(spacing: 0) {
            TextField("Buscar acciones y ramas", text: $query).accessibilityLabel("Buscar acciones y ramas")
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
                                HStack(spacing: 8) {
                                    Image(systemName: items[index].symbol).foregroundStyle(Theme.accent).frame(width: 22).accessibilityHidden(true)
                                    Text(verbatim: items[index].title).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 8)
                                    Text(verbatim: items[index].shortcut).foregroundStyle(.secondary)
                                }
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
