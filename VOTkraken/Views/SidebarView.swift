import SwiftUI

struct SidebarView: View {
    let store: RepositoryStore
    @AppStorage("sidebar.local") private var showLocal = true
    @AppStorage("sidebar.remote") private var showRemote = true
    @AppStorage("sidebar.tags") private var showTags = false
    @AppStorage("sidebar.stashes") private var showStashes = true

    var body: some View {
        List {
            Section("Local · \(store.references.branches.count)", isExpanded: $showLocal) {
                ForEach(store.references.branches) { branch in
                    row(hash: branch.hash) { Task { await store.checkout(branch) } } label: { localLabel(branch) }
                        .contextMenu { menu(for: branch) }
                }
            }
            Section("Remoto · \(store.references.remoteBranches.count)", isExpanded: $showRemote) {
                ForEach(store.references.remoteBranches) { branch in
                    row(hash: branch.hash) { Task { await store.checkout(branch) } } label: {
                        Label(branch.fullName, systemImage: "cloud").lineLimit(1).truncationMode(.middle)
                    }
                    .contextMenu {
                        Button("Checkout") { Task { await store.checkout(branch) } }
                        mergeButtons(branch.fullName)
                    }
                }
            }
            Section("Etiquetas · \(store.references.tags.count)", isExpanded: $showTags) {
                ForEach(store.references.tags) { tag in
                    row(hash: tag.hash) { Task { await store.checkout(commit: tag.hash) } } label: {
                        Label(tag.name, systemImage: "tag").lineLimit(1)
                    }
                    .contextMenu { Button("Eliminar…", role: .destructive) { store.confirmDelete(tag) } }
                }
            }
            Section("Stashes · \(store.stashes.count)", isExpanded: $showStashes) {
                ForEach(store.stashes) { stash in
                    row(hash: stash.hash) {} label: {
                        Label(stash.message, systemImage: "tray").lineLimit(1).help(stash.message)
                    }
                    .contextMenu {
                        Button("Aplicar") { Task { await store.apply(stash) } }
                        Button("Recuperar (pop)") { Task { await store.pop(stash) } }
                        Divider()
                        Button("Eliminar…", role: .destructive) { store.confirmDrop(stash) }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func row(hash: String, onDoubleClick: @escaping () -> Void,
                     @ViewBuilder label: () -> some View) -> some View {
        label()
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .gesture(TapGesture(count: 2).onEnded(onDoubleClick))
            .simultaneousGesture(TapGesture().onEnded { Task { await store.select(.commit(hash)) } })
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { Task { await store.select(.commit(hash)) } }
    }

    private func localLabel(_ branch: Branch) -> some View {
        HStack(spacing: 6) {
            Label {
                Text(branch.name).fontWeight(branch.isCurrent ? .bold : .regular)
                    .lineLimit(1).truncationMode(.middle)
            } icon: {
                Image(systemName: branch.isCurrent ? "checkmark.circle.fill" : "arrow.triangle.branch")
            }
            .foregroundStyle(branch.isCurrent ? Theme.accent : .primary)
            Spacer(minLength: 0)
            Group {
                if branch.behind > 0 { Text("\(branch.behind)↓") }
                if branch.ahead > 0 { Text("\(branch.ahead)↑") }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func menu(for branch: Branch) -> some View {
        Button("Checkout") { Task { await store.checkout(branch) } }.disabled(branch.isCurrent)
        if !branch.isCurrent { mergeButtons(branch.name) }
        Button("Nueva rama aquí…") { store.prompt = .branch(at: branch.hash) }
        Divider()
        Button("Eliminar…", role: .destructive) { store.confirmDelete(branch) }.disabled(branch.isCurrent)
    }

    @ViewBuilder
    private func mergeButtons(_ ref: String) -> some View {
        if let current = store.status.branch {
            Button("Fusionar \(ref) en \(current)") { Task { await store.merge(ref) } }
            Button("Rebase de \(current) sobre \(ref)") { Task { await store.rebase(onto: ref) } }
        }
    }
}
