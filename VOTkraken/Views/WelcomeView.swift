import SwiftUI

/// What is shown without a repository in front: open one, or go back to a known one.
struct WelcomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.controlActiveState) private var windowState
    @State private var grouping: String?
    @State private var groupName = ""
    @State private var query = ""
    /// The height of the whole list, kept while searching so that nothing jumps.
    @State private var listHeight = 0.0
    @State private var isDropping = false
    @State private var groupToDelete: RepositoryGroup?

    private static let width = 620.0

    private var recents: [String] { app.recents.filter { Self.matches($0, query) } }
    private var groups: [RepositoryGroup] {
        app.groups.compactMap { group in
            var shown = group
            if !Self.matches(name: group.name, query) { shown.paths = group.paths.filter { Self.matches($0, query) } }
            return shown.paths.isEmpty && !query.isEmpty ? nil : shown
        }
    }
    /// With a few, looking is quicker than typing.
    private var isSearchable: Bool { Set(app.recents + app.groups.flatMap(\.paths)).count > 6 }

    static func matches(_ path: String, _ query: String) -> Bool { matches(name: (path as NSString).abbreviatingWithTildeInPath, query) }
    private static func matches(name: String, _ query: String) -> Bool {
        query.split(separator: " ").allSatisfy { name.localizedStandardContains($0) }
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(spacing: 24) {
                    VStack(spacing: 8) {
                        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84).accessibilityHidden(true)
                        Text("VOTkraken").font(.largeTitle.bold())
                    }
                    VStack(spacing: 10) {
                        HStack(spacing: 12) {
                            action(tr("Abrir"), "folder", "⌘O", Theme.accent, isMain: true) { app.chooseRepository() }
                            action(tr("Clonar"), "square.and.arrow.down", "⇧⌘N", Theme.violet) { app.isCloning = true }
                            action(tr("Inicializar"), "plus.square", "⌘N", Theme.added) { app.initializeRepository() }
                        }
                        Text("También puedes arrastrar una carpeta a esta ventana.").font(.callout).foregroundStyle(.secondary)
                    }
                    if !app.recents.isEmpty || !app.groups.isEmpty { list }
                }
                .frame(width: Self.width)
                .padding(.vertical, 32)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .overlay {
            if isDropping { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.accent, lineWidth: 3).padding(6).allowsHitTesting(false) }
        }
        .alert(groupToDelete.map { tr("¿Eliminar el grupo «\($0.name)»?") } ?? "", isPresented: Binding(
            get: { groupToDelete != nil }, set: { if !$0 { groupToDelete = nil } }
        ), presenting: groupToDelete) { group in
            Button("Eliminar grupo", role: .destructive) { app.groups.removeAll { $0.id == group.id } }
            Button("Cancelar", role: .cancel) {}
        } message: { _ in Text("Los repositorios no se tocan.") }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            Task { for file in files { await app.openFromOutside(file) } }
            return !files.isEmpty
        } isTargeted: { isDropping = $0 }
        // Again when the window comes back to the front: something may have changed outside.
        .task(id: Reading(paths: app.recents + app.groups.flatMap(\.paths), isActive: windowState != .inactive)) {
            if windowState != .inactive { await app.readSummaries() }
        }
        .alert("Nuevo grupo", isPresented: Binding(get: { grouping != nil }, set: { if !$0 { grouping = nil } }), presenting: grouping) { path in
            TextField("Nombre", text: $groupName)
            Button("Crear") { app.add(path, toGroup: groupName); groupName = "" }
            Button("Cancelar", role: .cancel) { groupName = "" }
        }
    }

    private struct Reading: Equatable {
        let paths: [String]
        let isActive: Bool
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 16) {
            if isSearchable { searchField }
            VStack(alignment: .leading, spacing: 22) {
                ForEach(groups) { group in groupSection(group) }
                if !recents.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("Recientes").font(.headline)
                            Spacer()
                            fetchButton(recents)
                        }
                        .padding(.bottom, 6)
                        ForEach(recents, id: \.self) { path in
                            row(path) { Button("Quitar de recientes") { app.removeRecent(path) } }
                        }
                    }
                }
                if groups.isEmpty, recents.isEmpty {
                    Text("Ningún repositorio coincide.").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 20)
                }
            }
            .onGeometryChange(for: Double.self) { $0.size.height } action: { if query.isEmpty { listHeight = $0 } }
            .frame(maxWidth: .infinity, minHeight: query.isEmpty ? nil : listHeight, alignment: .topLeading)
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Buscar en tus repositorios", text: $query).textFieldStyle(.plain)
                .accessibilityLabel("Buscar en tus repositorios")
                .onSubmit { if !query.isEmpty, let first = groups.first?.paths.first ?? recents.first { open(first) } }
                .onExitCommand { query = "" }
            if !query.isEmpty {
                Button("Borrar búsqueda", systemImage: "xmark.circle.fill") { query = "" }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10).frame(height: 32)
        .background(Theme.panel, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(Theme.border) }
    }

    private func open(_ path: String) { Task { await app.open(URL(fileURLWithPath: path)) } }

    private func groupSection(_ group: RepositoryGroup) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(verbatim: group.name).font(.headline)
                Spacer()
                fetchButton(app.groups.first { $0.id == group.id }?.paths ?? group.paths)
                Button("Abrir todo") { Task { await app.openAll(app.groups.first { $0.id == group.id } ?? group) } }.controlSize(.small)
                Button("Eliminar grupo", systemImage: "trash") { groupToDelete = app.groups.first { $0.id == group.id } }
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

    private func fetchButton(_ paths: [String]) -> some View {
        Button("Actualizar todo") { Task { await app.fetchAll(paths) } }.controlSize(.small)
            .disabled(paths.isEmpty || paths.contains(where: app.fetching.contains))
            .help("Busca commits nuevos en los remotos (fetch). No cambia tus ramas ni tus archivos.")
    }

    private func row(_ path: String, @ViewBuilder menu: () -> some View) -> some View {
        let summary = app.summaries[path], isMissing = summary == .missing
        return HoverRow { open(path) } content: {
            HStack(spacing: 10) {
                Image(systemName: isMissing ? "questionmark.folder" : "folder.fill").foregroundStyle(isMissing ? Theme.neutral : Theme.blue).frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: (path as NSString).lastPathComponent).fontWeight(.medium).lineLimit(1)
                    Text(verbatim: (path as NSString).abbreviatingWithTildeInPath)
                        .font(.subheadline).foregroundStyle(Theme.ink.opacity(0.65))
                        .lineLimit(1).truncationMode(.middle)
                }
                .frame(minWidth: 200, alignment: .leading)
                Spacer(minLength: 16)
                if app.fetching.contains(path) {
                    ProgressView().controlSize(.mini).accessibilityLabel("Buscando commits nuevos")
                } else if let failure = app.fetchFailures[path] {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                        .help(Text(verbatim: failure)).accessibilityLabel(Text("No se pudo actualizar: \(failure)"))
                }
                VStack(alignment: .trailing, spacing: 2) {
                    switch summary {
                    case .ready(let head, let hasChanges, let ahead, let behind):
                        HStack(spacing: 6) {
                            if behind > 0 { count("\(behind)↓", Theme.blue).help("Commits por recibir").accessibilityLabel("\(behind) commits por recibir") }
                            if ahead > 0 { count("\(ahead)↑", Theme.added).help("Commits por enviar").accessibilityLabel("\(ahead) commits por enviar") }
                            if hasChanges { Circle().fill(Theme.warning).frame(width: 7, height: 7).help("Con cambios sin commit").accessibilityLabel("Con cambios sin commit") }
                            Label { Text(verbatim: head).lineLimit(1).truncationMode(.middle) } icon: { Image(systemName: "arrow.triangle.branch") }
                                .labelStyle(.titleAndIcon).font(.callout)
                        }
                    case .missing: Text("La carpeta ya no está").font(.callout).foregroundStyle(Theme.warning)
                    case nil: EmptyView()
                    }
                    if let date = app.lastOpened[path] {
                        Text(date, format: .relative(presentation: .named)).font(.subheadline).foregroundStyle(Theme.ink.opacity(0.65))
                            .help("Última vez que lo abriste")
                    }
                }
                // A long path gives way, not the branch nor the counts.
                .layoutPriority(1)
            }
            .frame(height: 34)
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

    private func count(_ text: String, _ color: Color) -> some View {
        Text(verbatim: text).font(.callout.weight(.medium)).monospacedDigit().foregroundStyle(color)
    }

    /// The main one stands out; the others are used now and then.
    private func action(_ title: String, _ icon: String, _ shortcut: String, _ color: Color, isMain: Bool = false, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.title2).foregroundStyle(color).frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).fontWeight(isMain ? .semibold : .regular)
                    Text(verbatim: shortcut).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity).frame(height: 56)
            .background(isMain ? color.opacity(0.2) : Theme.panel, in: .rect(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).stroke(isMain ? color.opacity(0.7) : Theme.border) }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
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
