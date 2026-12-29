import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var app
    @AppStorage(Notifier.minutesKey) private var watchMinutes = 0

    var body: some View {
        @Bindable var app = app
        Group {
            if app.isGitMissing {
                GitSetupView()
            } else if let store = app.selected {
                RepositoryView(store: store).id(store.id)
            } else {
                VStack(spacing: 0) {
                    if !app.repositories.isEmpty { TabStrip() }
                    WelcomeView()
                }
            }
        }
        .background(Theme.background)
        .sheet(isPresented: $app.isCloning) { CloneSheet().sheetStyle() }
        .sheet(item: $app.initializing) { InitializeSheet(new: $0.new, existing: $0.existing).sheetStyle() }
        .task(id: watchMinutes) { await app.watchForges(every: watchMinutes) }
        .errorAlert($app.errorMessage)
    }
}

struct TabStrip: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(app.repositories) { store in
                        let isSelected = store.id == app.selectedID
                        HStack(spacing: 8) {
                            Button { app.selectedID = store.id } label: {
                                HStack(spacing: 6) {
                                    TintedLabel(store.name, isSelected ? "folder.fill" : "folder", Theme.blue).lineLimit(1)
                                    if !store.status.isClean {
                                        Circle().fill(Theme.warning).frame(width: 6, height: 6).accessibilityLabel("Con cambios sin commit")
                                    }
                                }
                                    .contentShape(.rect)
                            }
                            Button { app.close(store) } label: {
                                Image(systemName: "xmark").font(.caption2.bold()).foregroundStyle(.secondary)
                            }
                            .help("Cerrar pestaña")
                            .accessibilityLabel("Cerrar \(store.name)")
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(isSelected ? Theme.raised : .clear, in: .rect(cornerRadius: 6))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .help(store.id.path)
                        .contextMenu {
                            Button("Abrir en la terminal") { ExternalApp.openInTerminal(store.id) }
                            Button("Mostrar en Finder") { NSWorkspace.shared.activateFileViewerSelecting([store.id]) }
                            Button("Copiar ruta") { ExternalApp.copy(store.id.path) }
                            Divider()
                            Button("Cerrar pestaña") { app.close(store) }
                        }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Button { app.selectedID = nil } label: {
                Image(systemName: "plus").frame(width: 28, height: 28).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Abrir otro repositorio")
            .accessibilityLabel("Abrir otro repositorio")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Theme.border.frame(height: 1) }
    }
}

struct WelcomeView: View {
    @Environment(AppModel.self) private var app
    @State private var grouping: String?
    @State private var groupName = ""

    var body: some View {
        VStack(spacing: 28) {
            VStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84).accessibilityHidden(true)
                Text("VOTkraken").font(.largeTitle.bold())
            }
            HStack(spacing: 12) {
                action(tr("Abrir"), "folder", Theme.accent) { app.chooseRepository() }
                action(tr("Clonar"), "square.and.arrow.down", Theme.violet) { app.isCloning = true }
                action(tr("Inicializar"), "plus.square", Theme.added) { app.initializeRepository() }
            }
            if !app.recents.isEmpty || !app.groups.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        ForEach(app.groups) { group in groupSection(group) }
                        if !app.recents.isEmpty {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Recientes").font(.headline).padding(.bottom, 6)
                                ForEach(app.recents, id: \.self) { path in
                                    row(path) { Button("Quitar de recientes") { app.removeRecent(path) } }
                                }
                            }
                        }
                    }
                    .frame(width: 420).frame(maxWidth: .infinity)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .padding(.vertical, 40)
        .alert("Nuevo grupo", isPresented: Binding(get: { grouping != nil }, set: { if !$0 { grouping = nil } }), presenting: grouping) { path in
            TextField("Nombre", text: $groupName)
            Button("Crear") { app.add(path, toGroup: groupName); groupName = "" }
            Button("Cancelar", role: .cancel) { groupName = "" }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func groupSection(_ group: RepositoryGroup) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(verbatim: group.name).font(.headline)
                Spacer()
                Button("Abrir todo") { Task { await app.openAll(group) } }.controlSize(.small)
                Button("Eliminar grupo", systemImage: "trash") { app.groups.removeAll { $0.id == group.id } }
                    .labelStyle(.iconOnly).controlSize(.small).help("Eliminar el grupo; los repositorios no se tocan")
            }
            .padding(.bottom, 6)
            ForEach(group.paths, id: \.self) { path in
                row(path) {
                    Button("Quitar del grupo") {
                        guard let index = app.groups.firstIndex(where: { $0.id == group.id }) else { return }
                        app.groups[index].paths.removeAll { $0 == path }
                        if app.groups[index].paths.isEmpty { app.groups.remove(at: index) }
                    }
                }
            }
        }
    }

    private func row(_ path: String, @ViewBuilder menu: () -> some View) -> some View {
        HoverRow { Task { await app.open(URL(fileURLWithPath: path)) } } content: {
            HStack(spacing: 10) {
                Image(systemName: "folder.fill").foregroundStyle(Theme.blue)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: (path as NSString).lastPathComponent).fontWeight(.medium)
                    Text(verbatim: (path as NSString).abbreviatingWithTildeInPath)
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .contextMenu {
            Menu("Añadir a un grupo") {
                ForEach(app.groups) { group in Button(group.name) { app.add(path, toGroup: group.name) } }
                Divider()
                Button("Nuevo grupo…") { grouping = path }
            }
            menu()
        }
    }

    private func action(_ title: String, _ icon: String, _ color: Color, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            VStack(spacing: 10) {
                Image(systemName: icon).font(.title2).foregroundStyle(color).frame(height: 26)
                Text(title)
            }
            .frame(width: 130, height: 88)
            .background(color.opacity(0.1), in: .rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).stroke(color.opacity(0.35)) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

private struct HoverRow<Content: View>: View {
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(isHovering ? Theme.raised : .clear, in: .rect(cornerRadius: 8))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

private struct CloneSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var name = ""
    @State private var options = CloneOptions()
    /// Read once: it looks in the keychain.
    @State private var accounts = ForgeHost.signedIn
    @State private var parent = FileManager.default.homeDirectoryForCurrentUser

    var body: some View {
        @Bindable var app = app
        VStack(alignment: .leading, spacing: 16) {
            Text("Clonar repositorio").font(.title2.bold())
            if !accounts.isEmpty { RepositoryPicker(accounts: accounts, address: $address).disabled(app.isWorking) }
            Form {
                TextField("URL", text: $address, prompt: Text("https://… o git@…"))
                    .onChange(of: address) { name = Self.suggestedName(address) }
                TextField("Carpeta", text: $name)
                LabeledContent("Ubicación") {
                    Button((parent.path as NSString).abbreviatingWithTildeInPath) {
                        if let folder = AppModel.chooseFolder(prompt: tr("Elegir")) { parent = folder }
                    }
                }
                Picker("Descargar", selection: $options.history) {
                    ForEach(CloneOptions.History.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Elegir qué carpetas quiero", isOn: $options.choosesFolders)
            }
            .disabled(app.isWorking)
            Text(options.history.help).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if app.isWorking { ProgressView().controlSize(.small); Text(app.cloneProgress ?? tr("Clonando…")).foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                Button("Cancelar", role: .cancel) { app.isWorking ? app.cancelClone() : dismiss() }.keyboardShortcut(.cancelAction)
                Button("Clonar") {
                    Task { if await app.clone(address, into: parent, name: name, options: options) { dismiss() } }
                }
                .keyboardShortcut(.defaultAction).tint(Theme.button)
                .disabled(address.isEmpty || name.isEmpty || app.isWorking)
            }
        }
        .padding(20)
        .frame(width: 520)
        .errorAlert($app.errorMessage)
        .interactiveDismissDisabled(app.isWorking)
    }

    private static func suggestedName(_ address: String) -> String {
        let last = address.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: { "/:".contains($0) }).last.map(String.init) ?? ""
        return last.hasSuffix(".git") ? String(last.dropLast(4)) : last
    }
}

extension View {
    func errorAlert(_ message: Binding<String?>) -> some View {
        alert("Git no pudo completar la acción", isPresented: Binding(
            get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } }
        )) {
            Button("Aceptar") {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
