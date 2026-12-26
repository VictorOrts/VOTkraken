import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        Group {
            if let store = app.selected {
                RepositoryView(store: store).id(store.id)
            } else {
                VStack(spacing: 0) {
                    if !app.repositories.isEmpty { TabStrip() }
                    WelcomeView()
                }
            }
        }
        .background(Theme.background)
        .sheet(isPresented: $app.isCloning) { CloneSheet() }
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
                                Label(store.name, systemImage: "folder")
                                    .lineLimit(1)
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

    var body: some View {
        VStack(spacing: 28) {
            VStack(spacing: 8) {
                Image(systemName: "point.3.connected.trianglepath.dotted")
                    .font(.system(size: 52, weight: .light))
                    .foregroundStyle(Theme.accent)
                Text("VOTkraken").font(.largeTitle.bold())
            }
            HStack(spacing: 12) {
                action("Abrir", "folder") { app.chooseRepository() }
                action("Clonar", "square.and.arrow.down") { app.isCloning = true }
                action("Inicializar", "plus.square") { app.initializeRepository() }
            }
            if !app.recents.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Recientes").font(.headline).padding(.bottom, 6)
                    ForEach(app.recents, id: \.self) { path in
                        Button { Task { await app.open(URL(fileURLWithPath: path)) } } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text((path as NSString).lastPathComponent)
                                Text((path as NSString).abbreviatingWithTildeInPath)
                                    .font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).truncationMode(.middle)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 5)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .contextMenu { Button("Quitar de recientes") { app.removeRecent(path) } }
                    }
                }
                .frame(width: 420)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func action(_ title: String, _ icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            VStack(spacing: 10) {
                Image(systemName: icon).font(.title2).foregroundStyle(Theme.accent).frame(height: 26)
                Text(title)
            }
            .frame(width: 130, height: 88)
            .background(Theme.raised, in: .rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}

private struct CloneSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var name = ""
    @State private var parent = FileManager.default.homeDirectoryForCurrentUser

    var body: some View {
        @Bindable var app = app
        VStack(alignment: .leading, spacing: 16) {
            Text("Clonar repositorio").font(.title2.bold())
            Form {
                TextField("URL", text: $address, prompt: Text("https://… o git@…"))
                    .onChange(of: address) { name = Self.suggestedName(address) }
                TextField("Carpeta", text: $name)
                LabeledContent("Ubicación") {
                    Button((parent.path as NSString).abbreviatingWithTildeInPath) {
                        if let folder = AppModel.chooseFolder(prompt: "Elegir") { parent = folder }
                    }
                }
            }
            .disabled(app.isWorking)
            HStack {
                if app.isWorking { ProgressView().controlSize(.small); Text(app.cloneProgress ?? "Clonando…").foregroundStyle(.secondary).lineLimit(1) }
                Spacer()
                Button("Cancelar", role: .cancel) { app.isWorking ? app.cancelClone() : dismiss() }.keyboardShortcut(.cancelAction)
                Button("Clonar") {
                    Task { if await app.clone(address, into: parent, name: name) { dismiss() } }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(address.isEmpty || name.isEmpty || app.isWorking)
            }
        }
        .padding(20)
        .frame(width: 480)
        .errorAlert($app.errorMessage)
        .interactiveDismissDisabled(app.isWorking)
    }

    private static func suggestedName(_ address: String) -> String {
        let last = address.split(whereSeparator: { "/:".contains($0) }).last.map(String.init) ?? ""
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
