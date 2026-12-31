import SwiftUI

struct CodemapView: View {
    let store: RepositoryStore

    private struct SearchKey: Equatable { let map: UUID; let text: String }
    private struct DiagramKey: Equatable { let version: Int; let expanded: Set<String>; let notes: [String: String] }

    @State private var tree: CodemapNode?
    /// How many times it has been built.
    @State private var version = 0
    @State private var diagrams = Memo<DiagramKey, CodemapDiagram>()
    @State private var outlines = Memo<UUID, [CodemapNode]>()
    @State private var results = Memo<SearchKey, [String]>()
    @State private var suggestions = Memo<UUID, CodemapTour?>()
    @State private var categories: [FileCategory] = []
    @State private var revealed: String?
    @State private var search = ""
    @State private var tour: CodemapTour?
    @State private var step = 0
    @State private var editedTour: CodemapTour?
    @State private var isNamingBookmark = false
    @State private var bookmarkName = ""

    private var state: CodemapState {
        get { store.codemapState }
        nonmutating set { store.codemapState = newValue }
    }
    private var expanded: Set<String> { state.expanded ?? [] }

    private func binding<T>(_ path: WritableKeyPath<CodemapState, T>) -> Binding<T> {
        Binding { state[keyPath: path] } set: { state[keyPath: path] = $0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            if let map = store.codemap, let tree {
                if map.files.isEmpty {
                    ContentUnavailableView("Este repositorio aún no tiene archivos", systemImage: "square.grid.3x3")
                } else {
                    HSplitView {
                        if state.showsFiles || !search.isEmpty {
                            fileTree(map).frame(minWidth: 170, idealWidth: 210, maxWidth: 320, maxHeight: .infinity)
                        }
                        VStack(spacing: 0) {
                            canvas(map, tree).frame(maxWidth: .infinity, maxHeight: .infinity)
                            CodemapLegend(coloring: state.coloring, mode: state.mode, hasSelection: state.selected != nil, categories: categories)
                        }
                            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                            .layoutPriority(1)
                        CodemapDetail(store: store, map: map, mode: state.mode, path: state.selected,
                                      isOpen: state.selected.map(expanded.contains) ?? false, toggle: toggle) { reveal($0) }
                            .frame(minWidth: 240, idealWidth: 280, maxWidth: 380, maxHeight: .infinity)
                            .background(Theme.panel)
                    }
                }
                if let tour, !tour.steps.isEmpty {
                    TourBar(tour: tour, position: $step, exists: { map.files[$0] != nil }) { self.tour = nil }
                }
            } else {
                ProgressView("Analizando el repositorio…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear(perform: rebuildTree)
        .onChange(of: step) { showStep() }
        .onChange(of: state.codeOnly) { rebuildTree() }
        .onChange(of: store.isBuildingCodemap) { rebuildTree() }
        .sheet(item: $editedTour) { edited in
            TourEditor(tour: edited, paths: (store.codemap?.files.keys).map { $0.sorted() } ?? []) { saved in
                Task {
                    await store.editCodemapGuides { guides in
                        if let index = guides.tours.firstIndex(where: { $0.id == saved.id }) { guides.tours[index] = saved }
                        else { guides.tours.append(saved) }
                    }
                }
            }
        }
        .alert("Guardar esta vista", isPresented: $isNamingBookmark) {
            TextField("Nombre", text: $bookmarkName)
            Button("Guardar") { saveBookmark() }
            Button("Cancelar", role: .cancel) {}
        }
    }

    private func rebuildTree() {
        guard let map = store.codemap else { return }
        let root = map.tree(at: "", codeOnly: state.codeOnly)
        let present = Set(map.files.values.lazy.filter { !state.codeOnly || $0.isCode }.map { FileCategory(path: $0.path) })
        categories = FileCategory.allCases.filter(present.contains)
        tree = root
        version += 1
        if state.expanded == nil { state.expanded = CodemapDiagram.initialExpansion(root) }
        // The file may be gone since then.
        if let selected = state.selected, map.files(in: selected).isEmpty { state.selected = nil }
        if map.files(in: state.directory).isEmpty { state.directory = "" }
    }

    private func toggle(_ folder: String) { state.expanded = expanded.symmetricDifference([folder]) }

    private func folders(_ node: CodemapNode) -> [String] {
        node.children.filter(\.isFolder).flatMap { [$0.path] + folders($0) }
    }

    // MARK: Tours and saved views

    private func play(_ tour: CodemapTour) {
        self.tour = tour
        step = 0
        state.mode = .dependencies
        showStep()
    }

    private func showStep() {
        guard let tour, tour.steps.indices.contains(step), store.codemap?.files[tour.steps[step].path] != nil else { return }
        reveal(tour.steps[step].path)
    }

    private func saveBookmark() {
        let name = bookmarkName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let bookmark = CodemapBookmark(name: name, mode: state.mode.rawValue, coloring: state.coloring.rawValue, expanded: expanded,
                                       selected: state.selected, directory: state.directory)
        bookmarkName = ""
        Task { await store.editCodemapGuides { $0.bookmarks.append(bookmark) } }
    }

    private func open(_ bookmark: CodemapBookmark) {
        state.mode = CodemapMode(rawValue: bookmark.mode) ?? state.mode
        state.coloring = CodemapColoring(rawValue: bookmark.coloring) ?? state.coloring
        state.expanded = bookmark.expanded
        state.directory = bookmark.directory
        state.selected = nil
        // The file may be gone since then.
        if let path = bookmark.selected, store.codemap?.files(in: path).isEmpty == false { reveal(path) }
    }

    private var guidesMenus: some View {
        Group {
            Menu("Recorridos") {
                ForEach(store.codemapGuides.tours) { tour in
                    Menu(tour.name) {
                        Button("Empezar") { play(tour) }
                        Button("Editar…") { editedTour = tour }
                        Button("Eliminar") { Task { await store.editCodemapGuides { $0.tours.removeAll { $0.id == tour.id } } } }
                    }
                }
                Divider()
                Button("Recorrido sugerido") {
                    if let map = store.codemap, let tour = CodemapTour.suggested(for: map) { play(tour) }
                }
                .disabled(store.codemap.flatMap { map in suggestions(map.id) { CodemapTour.suggested(for: map) } } == nil)
                Button("Nuevo recorrido…") {
                    editedTour = CodemapTour(name: "", steps: state.selected.flatMap { store.codemap?.files[$0] }.map { [.init(path: $0.path)] } ?? [])
                }
            }
            Menu("Vistas") {
                ForEach(store.codemapGuides.bookmarks) { bookmark in
                    Button(bookmark.name) { open(bookmark) }
                }
                if !store.codemapGuides.bookmarks.isEmpty {
                    Menu("Eliminar") {
                        ForEach(store.codemapGuides.bookmarks) { bookmark in
                            Button(bookmark.name) {
                                Task { await store.editCodemapGuides { $0.bookmarks.removeAll { $0.id == bookmark.id } } }
                            }
                        }
                    }
                    Divider()
                }
                Button("Guardar esta vista…") { isNamingBookmark = true }
            }
        }
        .fixedSize()
        .disabled(store.codemap == nil)
    }

    /// Selects a file and opens whatever hides it.
    private func reveal(_ path: String) {
        if let file = store.codemap?.files[path], !file.isCode { state.codeOnly = false }
        state.selected = path
        switch state.mode {
        case .dependencies:
            var parent = (path as NSString).deletingLastPathComponent
            while !parent.isEmpty {
                state.expanded = expanded.union([parent])
                parent = (parent as NSString).deletingLastPathComponent
            }
            revealed = path
        case .size:
            if !state.directory.isEmpty, !path.hasPrefix(state.directory + "/") { state.directory = "" }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Toggle("Archivos", systemImage: "sidebar.left", isOn: binding(\.showsFiles))
                .toggleStyle(.button).labelStyle(.iconOnly).help("Mostrar la lista de archivos")
            Picker("Vista", selection: binding(\.mode)) {
                ForEach(CodemapMode.allCases, id: \.self) { Text(title: $0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            if state.mode == .size { breadcrumbs.lineLimit(1) }
            Spacer(minLength: 0)
            if store.isBuildingCodemap, store.codemap != nil { ProgressView().controlSize(.small).help("Actualizando el mapa") }
            TextField("Buscar archivo", text: $search).accessibilityLabel("Buscar archivo")
                .textFieldStyle(.roundedBorder).frame(minWidth: 110, maxWidth: 200)
            guidesMenus
            Picker("Color", selection: binding(\.coloring)) {
                ForEach(CodemapColoring.allCases, id: \.self) { Text(title: $0.rawValue).tag($0) }
            }
            .fixedSize()
            Menu("Opciones", systemImage: "slider.horizontal.3") {
                Toggle("Solo código", isOn: binding(\.codeOnly))
                if state.mode == .dependencies {
                    Divider()
                    Button("Abrir todas las carpetas") { state.expanded = Set(tree.map(folders) ?? []) }
                    Button("Cerrar todas las carpetas") { state.expanded = [] }
                    Button("Volver a la vista general") {
                        state.selected = nil
                        if let tree { state.expanded = CodemapDiagram.initialExpansion(tree) }
                    }
                }
                Divider()
                Button("Volver a analizar") { Task { await store.buildCodemap() } }.disabled(store.isBuildingCodemap)
            }
            .labelStyle(.iconOnly).fixedSize().help("Opciones del mapa")
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Theme.panel)
    }

    private var breadcrumbs: some View {
        HStack(spacing: 6) {
            Button(store.name) { state.directory = "" }.buttonStyle(.link)
            let parts = state.directory.split(separator: "/")
            ForEach(parts.indices, id: \.self) { index in
                Text("›").foregroundStyle(.secondary)
                Button(String(parts[index])) { state.directory = parts[...index].joined(separator: "/") }.buttonStyle(.link)
            }
        }
    }

    /// Every file, also those the map leaves out.
    @ViewBuilder
    private func fileTree(_ map: Codemap) -> some View {
        if search.isEmpty {
            List(outlines(map.id) { map.tree(at: "").outline ?? [] }, children: \.outline) { row($0.path, name: $0.isFolder ? $0.name + "/" : $0.name) }
                .accessibilityLabel("Archivos")
                .scrollContentBackground(.hidden).background(Theme.panel)
        } else {
            let matches = results(SearchKey(map: map.id, text: search)) { map.files.keys.filter { $0.localizedStandardContains(search) }.sorted() }
            List(matches.prefix(200), id: \.self) { row($0, name: $0) }
                .accessibilityLabel("Archivos")
                .scrollContentBackground(.hidden).background(Theme.panel)
                .overlay { if matches.isEmpty { Text("Sin resultados").foregroundStyle(.secondary) } }
        }
    }

    private func row(_ path: String, name: String) -> some View {
        Button { reveal(path) } label: {
            HStack(spacing: 6) {
                let isFolder = name.hasSuffix("/")
                Image(systemName: isFolder ? "folder.fill" : "doc.fill").font(.caption2)
                    .foregroundStyle(isFolder ? Theme.neutral : FileCategory(path: path).color).frame(width: 14)
                    .accessibilityHidden(true)
                Text(name).font(.callout).lineLimit(1).truncationMode(.head)
                    .foregroundStyle(path == state.selected ? Theme.accent : .primary)
            }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(path)
    }

    @ViewBuilder
    private func canvas(_ map: Codemap, _ tree: CodemapNode) -> some View {
        let palette = CodemapPalette(map: map, coloring: state.coloring,
                                     changed: Set((store.status.staged + store.status.unstaged).map(\.path)))
        switch state.mode {
        case .dependencies:
            CodemapDiagramView(
                diagram: diagrams(DiagramKey(version: version, expanded: expanded, notes: store.codemapNotes)) {
                    CodemapDiagram(map, root: tree, expanded: expanded, notes: store.codemapNotes)
                },
                palette: palette, selected: binding(\.selected), revealed: $revealed, toggle: toggle)
        case .size:
            TreemapView(map: map, palette: palette, codeOnly: state.codeOnly, directory: binding(\.directory), selected: binding(\.selected))
        }
    }
}

/// Files as blocks whose area is their size.
private struct TreemapView: View {
    let map: Codemap
    let palette: CodemapPalette
    let codeOnly: Bool
    @Binding var directory: String
    @Binding var selected: String?
    @State private var hovered: String?
    @State private var tiles = Memo<TilesKey, [CodemapTile]>()

    private struct TilesKey: Equatable { let map: UUID; let codeOnly: Bool; let directory: String; let size: CGSize }

    var body: some View {
        GeometryReader { geometry in
            // Not again with each block under the mouse.
            let tiles = tiles(TilesKey(map: map.id, codeOnly: codeOnly, directory: directory, size: geometry.size)) {
                Treemap.layout(map.tree(at: directory, codeOnly: codeOnly), in: CGRect(origin: .zero, size: geometry.size).insetBy(dx: 6, dy: 6))
            }
            let related = selected.flatMap { map.files[$0] }.map { Set($0.dependencies + $0.dependents + [$0.path]) }
            Canvas { context, _ in
                for tile in tiles { draw(tile, related: related, in: context) }
                if let selected { drawLinks(from: selected, tiles: tiles, in: context) }
            }
            .contentShape(.rect)
            .onContinuousHover { phase in
                if case .active(let point) = phase { hovered = tile(at: point, tiles)?.path } else { hovered = nil }
            }
            .onTapGesture(count: 1, coordinateSpace: .local) { point in
                guard let tile = tile(at: point, tiles) else { return }
                if tile.isFolder { directory = tile.path } else { selected = selected == tile.path ? nil : tile.path }
            }
            .overlay(alignment: .bottomLeading) {
                if let hovered {
                    Text(hovered).font(.caption).padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Theme.raised, in: .rect(cornerRadius: 5)).padding(10)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Mapa de archivos por tamaño. La lista de archivos permite recorrerlo.")
        }
    }

    /// Children come later in the list, so the last hit is the deepest.
    private func tile(at point: CGPoint, _ tiles: [CodemapTile]) -> CodemapTile? {
        tiles.last { $0.rect.contains(point) }
    }

    private func draw(_ tile: CodemapTile, related: Set<String>?, in context: GraphicsContext) {
        let rect = tile.rect.insetBy(dx: 0.75, dy: 0.75)
        guard rect.width > 0.5, rect.height > 0.5 else { return }
        let shape = Path(roundedRect: rect, cornerRadius: min(4, rect.width / 4))
        let name = (tile.path as NSString).lastPathComponent
        if tile.isFolder {
            context.fill(shape, with: .color(hovered == tile.path ? Theme.raised : Theme.panel))
            context.stroke(shape, with: .color(Theme.border))
            label(name, in: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: Treemap.headerHeight),
                  color: .secondary, bold: true, context)
            return
        }
        let isDimmed = related.map { !$0.contains(tile.path) } ?? false
        var layer = context
        layer.opacity = isDimmed ? 0.18 : 1
        layer.fill(shape, with: .color(palette.color(tile.path, isFolder: false).opacity(0.55)))
        if tile.path == selected || tile.path == hovered {
            layer.stroke(shape, with: .color(Theme.ink), lineWidth: tile.path == selected ? 2 : 1)
        }
        label(name, in: rect, color: Theme.ink, bold: false, layer)
    }

    private func label(_ text: String, in rect: CGRect, color: Color, bold: Bool, _ context: GraphicsContext) {
        guard rect.width > 34, rect.height >= 14 else { return }
        var clipped = context
        clipped.clip(to: Path(rect.insetBy(dx: 4, dy: 0)))
        clipped.draw(Text(text).font(.system(size: 10, weight: bold ? .bold : .regular)).foregroundStyle(color),
                     at: CGPoint(x: rect.minX + 5, y: rect.minY + 3), anchor: .topLeading)
    }

    private func drawLinks(from path: String, tiles: [CodemapTile], in context: GraphicsContext) {
        guard let file = map.files[path] else { return }
        let frames = Dictionary(uniqueKeysWithValues: tiles.map { ($0.path, $0.rect) })
        guard let origin = frames[path] else { return }
        let start = CGPoint(x: origin.midX, y: origin.midY)
        for (targets, color) in [(file.dependencies, Theme.accent), (file.dependents, Theme.warning)] {
            for target in targets {
                guard let frame = frames[target] else { continue }
                let end = CGPoint(x: frame.midX, y: frame.midY)
                var line = Path()
                line.move(to: start)
                line.addQuadCurve(to: end, control: CGPoint(x: (start.x + end.x) / 2 + (end.y - start.y) * 0.15,
                                                            y: (start.y + end.y) / 2 - (end.x - start.x) * 0.15))
                context.stroke(line, with: .color(color), lineWidth: 1.5)
                context.fill(Path(ellipseIn: CGRect(x: end.x - 3, y: end.y - 3, width: 6, height: 6)), with: .color(color))
            }
        }
    }
}

/// What the colours and lines mean, in a strip under the map.
private struct CodemapLegend: View {
    let coloring: CodemapColoring
    let mode: CodemapMode
    let hasSelection: Bool
    let categories: [FileCategory]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) { keys.padding(.horizontal, 12) }
            .font(.caption)
            .frame(height: 30)
            .background(Theme.panel)
    }

    private var keys: some View {
        HStack(spacing: 16) {
            switch coloring {
            case .category:
                ForEach(categories, id: \.self) { key(tr(title: $0.rawValue), $0.color) }
            case .activity:
                HStack {
                    Text("Menos")
                    LinearGradient(colors: stride(from: 0.0, through: 1, by: 0.25).map {
                        Color(hue: 0.55 - 0.53 * $0, saturation: 0.7, brightness: 0.6 + 0.35 * $0)
                    }, startPoint: .leading, endPoint: .trailing).frame(width: 70, height: 8).clipShape(.capsule)
                    Text("Más")
                }
                .help("Commits en \(Codemap.activityDays) días")
            case .changes:
                key(tr("Con cambios sin commit"), Theme.warning)
                key(tr("Usa algo que ha cambiado"), Theme.accent)
                key(tr("Sin cambios"), Theme.neutral)
            }
            if hasSelection {
                key(tr("Lo que usa"), Theme.accent, isLine: true)
                key(tr("Quién lo usa"), Theme.warning, isLine: true)
            } else if mode == .dependencies {
                key(tr("A usa B: A → B"), Theme.ink.opacity(0.5), isLine: true)
                key(tr("Dependencia circular"), Theme.removed, isLine: true)
            }
        }
    }

    private func key(_ text: String, _ color: Color, isLine: Bool = false) -> some View {
        HStack(spacing: 7) {
            if isLine {
                color.frame(width: 12, height: 2)
            } else {
                RoundedRectangle(cornerRadius: 3).fill(color.opacity(0.2)).stroke(color).frame(width: 12, height: 12)
            }
            Text(verbatim: text)
        }
    }
}

private struct CodemapDetail: View {
    let store: RepositoryStore
    let map: Codemap
    let mode: CodemapMode
    let path: String?
    let isOpen: Bool
    let toggle: (String) -> Void
    let select: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let path { item(path) } else { summary }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var summary: some View {
        Text("Resumen").font(.title3.bold())
        fact("Archivos", "\(map.files.count)")
        fact("De código", "\(map.files.values.count { $0.isCode })")
        Text(mode == .dependencies
            ? "Cada caja está a la izquierda de lo que usa. Pulsa una para ver sus relaciones y haz doble clic en una carpeta para abrirla."
            : "Cada bloque ocupa lo que pesa el archivo. Pulsa el nombre de una carpeta para entrar en ella.")
            .foregroundStyle(.secondary)
        RelationList(title: tr("Más usados por otros"), paths: top { $0.dependents.count }, color: Theme.blue, select: select)
        RelationList(title: tr("Más activos"), paths: top { $0.isCode ? $0.activity : 0 }, color: Theme.orange, select: select)
    }

    @ViewBuilder
    private func item(_ path: String) -> some View {
        let file = map.files[path], relations = map.relations(of: path), affected = map.affected(by: path)
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: (path as NSString).lastPathComponent + (file == nil ? "/" : "")).font(.title3.bold())
            Text(verbatim: path).font(.caption).foregroundStyle(.secondary)
        }
        .textSelection(.enabled)
        actions(path, isFolder: file == nil)
        VStack(spacing: 6) {
            if file == nil { fact("Archivos", "\(map.files(in: path).count)") }
            fact("Tamaño", map.files(in: path).reduce(0) { $0 + $1.size }.formatted(.byteCount(style: .file)))
            if let file { fact("Commits en \(Codemap.activityDays) días", "\(file.activity)") }
            fact("Afecta a", fileCount(affected.count))
                .help("Hasta dónde puede llegar un cambio: los archivos que lo usan, los que usan a esos, y así sucesivamente")
        }
        NoteEditor(store: store, path: path).id(path)
        let mutual = Set(relations.uses).intersection(relations.usedBy)
        RelationList(title: tr("Usa"), paths: relations.uses, color: Theme.accent, mutual: mutual, select: select)
        RelationList(title: tr("Lo usan"), paths: relations.usedBy, color: Theme.warning, mutual: mutual, select: select)
        if relations.uses.isEmpty, relations.usedBy.isEmpty {
            Text("No se han encontrado relaciones con otros archivos.").foregroundStyle(.secondary)
        }
        Text("Relaciones aproximadas, a partir de imports y nombres de tipos.").font(.caption).foregroundStyle(.secondary)
    }

    private func fact(_ title: LocalizedStringKey, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(verbatim: value).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private func actions(_ path: String, isFolder: Bool) -> some View {
        let url = store.client.root.appendingPathComponent(path)
        return HStack {
            if isFolder {
                Button(isOpen ? "Cerrar carpeta" : "Abrir carpeta") { toggle(path) }
            } else if let change = store.status.unstaged.first(where: { $0.path == path }) {
                Button("Ver cambios") { show(FileSelection(file: change, source: .unstaged)) }
            } else if let change = store.status.staged.first(where: { $0.path == path }) {
                Button("Ver cambios") { show(FileSelection(file: change, source: .staged)) }
            } else if let head = store.status.headHash {
                Button("Ver historial") {
                    Task {
                        await store.setWorkspace(.graph)
                        await store.show(FileSelection(file: FileChange(path: path, kind: .modified), source: .commit(head)))
                        await store.setFileMode(.history)
                    }
                }
            }
            if !isFolder {
                Button("Abrir en el editor", systemImage: "square.and.pencil") { ExternalApp.openInEditor(url) }
                    .labelStyle(.iconOnly).help("Abrir en el editor")
            }
            Button("Mostrar en Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                .labelStyle(.iconOnly).help("Mostrar en Finder")
        }
    }

    private func show(_ selection: FileSelection) {
        Task {
            await store.setWorkspace(.changes)
            await store.show(selection)
        }
    }

    private func top(_ value: (CodemapFile) -> Int) -> [String] {
        map.files.values.filter { value($0) > 0 }
            .sorted { (value($0), $1.path) > (value($1), $0.path) }
            .prefix(8).map(\.path)
    }
}

/// File names first, with their folder next to them; long lists start cut.
private struct RelationList: View {
    let title: String
    let paths: [String]
    let color: Color
    var mutual: Set<String> = []
    let select: (String) -> Void
    @State private var showsAll = false

    var body: some View {
        if !paths.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: "\(title) · \(paths.count)").font(.headline).foregroundStyle(color)
                ForEach(showsAll ? paths : Array(paths.prefix(12)), id: \.self) { path in
                    Button { select(path) } label: {
                        HStack(spacing: 6) {
                            Circle().fill(FileCategory(path: path).color).frame(width: 7, height: 7).accessibilityHidden(true)
                            Text(verbatim: (path as NSString).lastPathComponent).lineLimit(1).layoutPriority(1)
                            Text(verbatim: (path as NSString).deletingLastPathComponent).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.head)
                            Spacer(minLength: 0)
                            if mutual.contains(path) {
                                Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(Theme.removed)
                                    .help("Dependencia circular").accessibilityLabel("Dependencia circular")
                            }
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(path)
                }
                if paths.count > 12, !showsAll { Button("Ver todos") { showsAll = true }.buttonStyle(.link) }
            }
        }
    }
}

private struct NoteEditor: View {
    let store: RepositoryStore
    let path: String
    @State private var text: String

    init(store: RepositoryStore, path: String) {
        self.store = store
        self.path = path
        _text = State(initialValue: store.codemapNotes[path] ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Nota").font(.headline)
            TextField("Qué hace y por qué existe", text: $text, axis: .vertical).accessibilityLabel("Qué hace y por qué existe").lineLimit(2...6).textFieldStyle(.roundedBorder)
            if text != store.codemapNotes[path] ?? "" {
                Button("Guardar nota") { Task { await store.setCodemapNote(text, for: path) } }.controlSize(.small)
            }
        }
    }
}
