import SwiftUI

struct CodemapView: View {
    let store: RepositoryStore

    private enum Mode: String, CaseIterable {
        case dependencies = "Dependencias", size = "Tamaño"
    }

    @State private var mode = Mode.dependencies
    @State private var coloring = CodemapColoring.category
    @State private var tree: CodemapNode?
    @State private var expanded: Set<String> = []
    @State private var selected: String?
    @State private var revealed: String?
    @State private var directory = ""
    @State private var search = ""
    @State private var tour: CodemapTour?
    @State private var step = 0
    @State private var editedTour: CodemapTour?
    @State private var isNamingBookmark = false
    @State private var bookmarkName = ""

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            if let map = store.codemap, let tree {
                if map.files.isEmpty {
                    ContentUnavailableView("Sin archivos con seguimiento", systemImage: "square.grid.3x3")
                } else {
                    HSplitView {
                        fileTree(map, tree).frame(minWidth: 150, idealWidth: 180, maxWidth: 220, maxHeight: .infinity)
                        canvas(map, tree).frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                        CodemapDetail(store: store, map: map, path: selected, coloring: coloring) { reveal($0) }
                            .frame(minWidth: 210, idealWidth: 240, maxWidth: 280, maxHeight: .infinity)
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
        .onChange(of: store.isBuildingCodemap) { rebuildTree() }
    }

    private func rebuildTree() {
        guard !store.isBuildingCodemap, let map = store.codemap else { return }
        let isFirst = tree == nil
        let root = map.tree(at: "")
        tree = root
        if isFirst { expanded = CodemapDiagram.initialExpansion(root) }
    }

    // MARK: Tours and saved views

    private func play(_ tour: CodemapTour) {
        self.tour = tour
        step = 0
        mode = .dependencies
        showStep()
    }

    private func showStep() {
        guard let tour, tour.steps.indices.contains(step), store.codemap?.files[tour.steps[step].path] != nil else { return }
        reveal(tour.steps[step].path)
    }

    private func saveBookmark() {
        let name = bookmarkName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let bookmark = CodemapBookmark(name: name, mode: mode.rawValue, coloring: coloring.rawValue, expanded: expanded,
                                       selected: selected, directory: directory)
        bookmarkName = ""
        Task { await store.editCodemapGuides { $0.bookmarks.append(bookmark) } }
    }

    private func open(_ bookmark: CodemapBookmark) {
        mode = Mode(rawValue: bookmark.mode) ?? mode
        coloring = CodemapColoring(rawValue: bookmark.coloring) ?? coloring
        expanded = bookmark.expanded
        directory = bookmark.directory
        // The file may be gone since then.
        selected = bookmark.selected.flatMap { store.codemap?.files[$0] == nil ? nil : $0 }
        if mode == .dependencies { revealed = selected }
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
                .disabled(store.codemap.flatMap(CodemapTour.suggested) == nil)
                Button("Nuevo recorrido…") {
                    editedTour = CodemapTour(name: "", steps: selected.map { [.init(path: $0)] } ?? [])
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

    /// Selects a file and opens the folders that hide it.
    private func reveal(_ path: String) {
        var parent = (path as NSString).deletingLastPathComponent
        while !parent.isEmpty {
            expanded.insert(parent)
            parent = (parent as NSString).deletingLastPathComponent
        }
        selected = path
        revealed = path
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Picker("Vista", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text(title: $0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            if mode == .size { breadcrumbs }
            Spacer()
            guidesMenus
            if mode == .dependencies {
                Button("Plegar todo") { expanded = [] }.disabled(expanded.isEmpty)
            }
            Picker("Color", selection: $coloring) {
                ForEach(CodemapColoring.allCases, id: \.self) { Text(title: $0.rawValue).tag($0) }
            }
            .fixedSize()
            Button("Reanalizar", systemImage: "arrow.clockwise") { Task { await store.buildCodemap() } }
                .labelStyle(.iconOnly)
                .disabled(store.isBuildingCodemap)
                .help("Volver a analizar")
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Theme.panel)
    }

    private var breadcrumbs: some View {
        HStack(spacing: 6) {
            Button(store.name) { directory = "" }.buttonStyle(.link)
            let parts = directory.split(separator: "/")
            ForEach(parts.indices, id: \.self) { index in
                Text("›").foregroundStyle(.secondary)
                Button(String(parts[index])) { directory = parts[...index].joined(separator: "/") }.buttonStyle(.link)
            }
        }
    }

    private func fileTree(_ map: Codemap, _ tree: CodemapNode) -> some View {
        VStack(spacing: 0) {
            TextField("Buscar archivo", text: $search).textFieldStyle(.roundedBorder).padding(8)
            if search.isEmpty {
                List(tree.outline ?? [], children: \.outline) { row($0.path, name: $0.isFolder ? $0.name + "/" : $0.name) }
                    .scrollContentBackground(.hidden)
            } else {
                let matches = map.files.keys.filter { $0.localizedStandardContains(search) }.sorted()
                List(matches.prefix(200), id: \.self) { row($0, name: $0) }
                    .scrollContentBackground(.hidden)
                    .overlay { if matches.isEmpty { Text("Sin resultados").foregroundStyle(.secondary) } }
            }
        }
        .background(Theme.panel)
    }

    private func row(_ path: String, name: String) -> some View {
        Button { reveal(path) } label: {
            Text(name).font(.callout).lineLimit(1).truncationMode(.head)
                .foregroundStyle(path == selected ? Theme.accent : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(path)
    }

    @ViewBuilder
    private func canvas(_ map: Codemap, _ tree: CodemapNode) -> some View {
        let palette = CodemapPalette(map: map, coloring: coloring,
                                     changed: Set((store.status.staged + store.status.unstaged).map(\.path)))
        switch mode {
        case .dependencies:
            CodemapDiagramView(
                diagram: CodemapDiagram(map, root: tree, expanded: expanded, notes: store.codemapNotes),
                palette: palette, selected: $selected, revealed: $revealed
            ) { expanded.formSymmetricDifference([$0]) }
        case .size:
            TreemapView(map: map, palette: palette, directory: $directory, selected: $selected)
        }
    }
}

/// Files as blocks whose area is their size.
private struct TreemapView: View {
    let map: Codemap
    let palette: CodemapPalette
    @Binding var directory: String
    @Binding var selected: String?
    @State private var hovered: String?

    var body: some View {
        GeometryReader { geometry in
            let tiles = Treemap.layout(map.tree(at: directory), in: CGRect(origin: .zero, size: geometry.size).insetBy(dx: 6, dy: 6))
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
            .accessibilityLabel("Mapa de archivos. Usa el panel lateral para recorrerlo.")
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

private struct CodemapDetail: View {
    let store: RepositoryStore
    let map: Codemap
    let path: String?
    let coloring: CodemapColoring
    let select: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                legend
                Divider()
                if let path, let file = map.files[path] {
                    Text((path as NSString).lastPathComponent).font(.title3.bold()).textSelection(.enabled)
                    Text(path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    LabeledContent("Tamaño", value: file.size.formatted(.byteCount(style: .file)))
                    LabeledContent("Commits en \(Codemap.activityDays) días", value: "\(file.activity)")
                    Button("Mostrar en Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([store.client.root.appendingPathComponent(path)])
                    }
                    NoteEditor(store: store, path: path).id(path)
                    list(tr("Depende de"), file.dependencies, Theme.accent)
                    list(tr("Lo usan"), file.dependents, Theme.warning)
                    Text("Relaciones aproximadas, a partir de imports y nombres de tipos.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if let path {
                    Text((path as NSString).lastPathComponent + "/").font(.title3.bold())
                    LabeledContent("Archivos", value: "\(map.files.keys.count { $0.hasPrefix(path + "/") })")
                    NoteEditor(store: store, path: path).id(path)
                } else {
                    Text("Resumen").font(.title3.bold())
                    LabeledContent("Archivos", value: "\(map.files.count)")
                    Text("Las flechas van de cada archivo a lo que usa. Pulsa una carpeta para abrirla o cerrarla. Arrastra para moverte y pellizca para acercar.")
                        .foregroundStyle(.secondary)
                    list(tr("Más activos"), top { $0.activity }, Theme.warning)
                    list(tr("Más usados por otros"), top { $0.dependents.count }, Theme.accent)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var legend: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Leyenda").font(.headline)
            switch coloring {
            case .category:
                ForEach(FileCategory.allCases, id: \.self) { key(tr(title: $0.rawValue), $0.color) }
            case .activity:
                HStack {
                    Text("Menos")
                    LinearGradient(colors: stride(from: 0.0, through: 1, by: 0.25).map {
                        Color(hue: 0.55 - 0.53 * $0, saturation: 0.7, brightness: 0.6 + 0.35 * $0)
                    }, startPoint: .leading, endPoint: .trailing).frame(height: 8).clipShape(.capsule)
                    Text("Más")
                }
                .font(.caption)
            case .changes:
                key(tr("Con cambios sin commit"), Theme.warning)
                key(tr("Sin cambios"), Theme.neutral)
            }
            if path != nil {
                key(tr("Lo que usa"), Theme.accent, isLine: true)
                key(tr("Quién lo usa"), Theme.warning, isLine: true)
            }
        }
    }

    private func key(_ text: String, _ color: Color, isLine: Bool = false) -> some View {
        HStack(spacing: 8) {
            if isLine {
                color.frame(width: 13, height: 2)
            } else {
                RoundedRectangle(cornerRadius: 3).fill(color.opacity(0.2)).stroke(color).frame(width: 13, height: 13)
            }
            Text(text).font(.callout)
        }
    }

    private func top(_ value: (CodemapFile) -> Int) -> [String] {
        map.files.values.filter { value($0) > 0 }
            .sorted { (value($0), $1.path) > (value($1), $0.path) }
            .prefix(8).map(\.path)
    }

    @ViewBuilder
    private func list(_ title: String, _ paths: [String], _ color: Color) -> some View {
        if !paths.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text("\(title) · \(paths.count)").font(.headline).foregroundStyle(color)
                ForEach(paths, id: \.self) { path in
                    Button { select(path) } label: {
                        Text(path).lineLimit(1).truncationMode(.head)
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(path)
                }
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
            TextField("Qué hace y por qué existe", text: $text, axis: .vertical).lineLimit(2...6).textFieldStyle(.roundedBorder)
            if text != store.codemapNotes[path] ?? "" {
                Button("Guardar nota") { Task { await store.setCodemapNote(text, for: path) } }.controlSize(.small)
            }
        }
    }
}
