import SwiftUI

/// What part of the repository is on this Mac: how much history and which folders.
struct PartialSheet: View {
    let store: RepositoryStore
    @Environment(\.dismiss) private var dismiss
    @State private var state: PartialState?
    @State private var folders: [String] = []
    @State private var chosen: Set<String> = []
    @State private var choosesFolders = false
    @State private var query = ""

    private var shown: [String] { folders.filter { query.isEmpty || $0.localizedStandardContains(query) } }
    private var hasChanges: Bool { choosesFolders != (state?.folders != nil) || choosesFolders && chosen != Set(state?.folders ?? []) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Qué se descarga").font(.title2.bold())
            if let state { content(state) } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            HStack {
                Spacer()
                Button("Cerrar", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Aplicar") {
                    dismiss()
                    Task { await store.setFolders(choosesFolders ? chosen.sorted() : nil) }
                }
                .mainButton()
                .disabled(!hasChanges || store.isBusy)
            }
        }
        .padding(20)
        .frame(width: 520, height: 500)
        .task {
            do {
                let found = try await store.client.partialState()
                if store.status.headHash != nil { folders = try await store.client.foldersToChoose() }
                chosen = Set(found.folders ?? [])
                choosesFolders = found.folders != nil
                state = found
            } catch {
                store.errorMessage = error.localizedDescription
                dismiss()
            }
        }
    }

    @ViewBuilder private func content(_ state: PartialState) -> some View {
        HStack {
            Text(state.isShallow ? "Historia: solo los últimos commits."
                 : state.isOnDemand ? "Historia: completa. Los archivos antiguos se piden al abrirlos." : "Historia: completa.")
            Spacer()
            if state.isShallow {
                Button("Descargar el resto") {
                    dismiss()
                    Task { await store.fetchWholeHistory() }
                }
                .disabled(store.isBusy)
            }
        }
        Toggle("Tener solo algunas carpetas", isOn: $choosesFolders)
        Text("Las demás siguen en el repositorio, pero no ocupan sitio en tu Mac. Los archivos de la carpeta principal están siempre.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        TextField("Filtrar carpetas", text: $query).textFieldStyle(.roundedBorder).disabled(!choosesFolders)
        List(shown, id: \.self) { folder in
            let parent = (folder as NSString).deletingLastPathComponent
            let comesWithParent = !parent.isEmpty && chosen.contains(parent)
            Toggle(isOn: Binding(
                get: { comesWithParent || chosen.contains(folder) },
                set: { if $0 { chosen.insert(folder) } else { chosen.remove(folder) } }
            )) { Text(verbatim: folder).lineLimit(1).truncationMode(.middle) }
                .disabled(comesWithParent)
                .padding(.leading, parent.isEmpty || !query.isEmpty ? 0 : 18)
        }
        .listWell()
        .disabled(!choosesFolders)
        .overlay { if shown.isEmpty { Text("No hay carpetas").foregroundStyle(.secondary) } }
    }
}
