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
            ScrollViewReader { proxy in ScrollView(.horizontal, showsIndicators: false) {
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
            // With many tabs, the current one could be out of sight.
            .onChange(of: app.selectedID, initial: true) { _, id in if let id { proxy.scrollTo(id) } }
            }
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
            // On its own line: next to the buttons, the size and the speed did not fit.
            if app.isWorking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(app.cloneProgress ?? tr("Clonando…")).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            HStack {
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
        alert("No se pudo completar la acción", isPresented: Binding(
            get: { message.wrappedValue != nil }, set: { if !$0 { message.wrappedValue = nil } }
        )) {
            Button("Aceptar") {}
        } message: {
            Text(message.wrappedValue ?? "")
        }
    }
}
