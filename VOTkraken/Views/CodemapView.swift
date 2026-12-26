import SwiftUI

struct CodemapView: View {
    let store: RepositoryStore

    private enum Coloring: String, CaseIterable {
        case activity = "Actividad", folder = "Carpeta", changes = "Sin commit"
    }

    @State private var directory = ""
    @State private var coloring = Coloring.activity
    @State private var selected: String?
    @State private var hovered: String?
    @State private var search = ""

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            if let map = store.codemap {
                if map.files.isEmpty {
                    ContentUnavailableView("Sin archivos con seguimiento", systemImage: "square.grid.3x3")
                } else {
                    HSplitView {
                        treemap(map).frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
                        CodemapDetail(store: store, map: map, path: selected) { selected = $0 }
                            .frame(minWidth: 260, idealWidth: 300, maxWidth: 440, maxHeight: .infinity)
                            .background(Theme.panel)
                    }
                }
            } else {
                ProgressView("Analizando el repositorio…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            Button(store.name) { directory = "" }.buttonStyle(.link)
            let parts = directory.split(separator: "/")
            ForEach(parts.indices, id: \.self) { index in
                Text("›").foregroundStyle(.secondary)
                Button(String(parts[index])) { directory = parts[...index].joined(separator: "/") }.buttonStyle(.link)
            }
            Spacer()
            TextField("Buscar archivo", text: $search).textFieldStyle(.roundedBorder).frame(width: 160)
            Picker("Color", selection: $coloring) {
                ForEach(Coloring.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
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

    private func treemap(_ map: Codemap) -> some View {
        GeometryReader { geometry in
            let tiles = Treemap.layout(map.tree(at: directory), in: CGRect(origin: .zero, size: geometry.size).insetBy(dx: 6, dy: 6))
            let changed = Set((store.status.staged + store.status.unstaged).map(\.path))
            let related = selected.flatMap { map.files[$0] }.map { Set($0.dependencies + $0.dependents + [$0.path]) }
            Canvas { context, _ in
                for tile in tiles { draw(tile, map: map, changed: changed, related: related, in: context) }
                if let selected { drawLinks(from: selected, map: map, tiles: tiles, in: context) }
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

    private func draw(_ tile: CodemapTile, map: Codemap, changed: Set<String>, related: Set<String>?, in context: GraphicsContext) {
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
            || !search.isEmpty && !tile.path.localizedStandardContains(search)
        var layer = context
        layer.opacity = isDimmed ? 0.18 : 1
        layer.fill(shape, with: .color(color(tile.path, map: map, changed: changed)))
        if tile.path == selected || tile.path == hovered {
            layer.stroke(shape, with: .color(.white), lineWidth: tile.path == selected ? 2 : 1)
        }
        label(name, in: rect, color: .white, bold: false, layer)
    }

    private func label(_ text: String, in rect: CGRect, color: Color, bold: Bool, _ context: GraphicsContext) {
        guard rect.width > 34, rect.height >= 14 else { return }
        var clipped = context
        clipped.clip(to: Path(rect.insetBy(dx: 4, dy: 0)))
        clipped.draw(Text(text).font(.system(size: 10, weight: bold ? .bold : .regular)).foregroundStyle(color),
                     at: CGPoint(x: rect.minX + 5, y: rect.minY + 3), anchor: .topLeading)
    }

    private func drawLinks(from path: String, map: Codemap, tiles: [CodemapTile], in context: GraphicsContext) {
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

    private func color(_ path: String, map: Codemap, changed: Set<String>) -> Color {
        switch coloring {
        case .activity:
            guard let file = map.files[path], file.activity > 0 else { return Color(hex: 0x3A4050) }
            // Logarithmic: one very busy file should not flatten all the others.
            let heat = log(Double(file.activity) + 1) / log(Double(map.maxActivity) + 1)
            return Color(hue: 0.55 - 0.53 * heat, saturation: 0.65, brightness: 0.45 + 0.35 * heat)
        case .folder:
            let depth = directory.isEmpty ? 0 : directory.count + 1
            let folder = path.dropFirst(depth).split(separator: "/").dropLast().first ?? ""
            // A stable sum; Swift's hashValue changes on every launch.
            return Theme.lane(folder.utf8.reduce(0) { ($0 * 31 + Int($1)) % 9973 }).opacity(0.55)
        case .changes: return changed.contains(path) ? Theme.warning.opacity(0.8) : Color(hex: 0x3A4050)
        }
    }
}

private struct CodemapDetail: View {
    let store: RepositoryStore
    let map: Codemap
    let path: String?
    let select: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let path, let file = map.files[path] {
                    Text((path as NSString).lastPathComponent).font(.title3.bold()).textSelection(.enabled)
                    Text(path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    LabeledContent("Tamaño", value: file.size.formatted(.byteCount(style: .file)))
                    LabeledContent("Commits en \(Codemap.activityDays) días", value: "\(file.activity)")
                    Button("Mostrar en Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([store.client.root.appendingPathComponent(path)])
                    }
                    list("Depende de", file.dependencies, Theme.accent)
                    list("Lo usan", file.dependents, Theme.warning)
                    Text("Relaciones aproximadas, a partir de imports y nombres de tipos.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Resumen").font(.title3.bold())
                    LabeledContent("Archivos", value: "\(map.files.count)")
                    Text("El tamaño de cada bloque es el del archivo. Pulsa una carpeta para entrar o un archivo para ver sus relaciones.")
                        .foregroundStyle(.secondary)
                    list("Más activos", top { $0.activity }, Theme.warning)
                    list("Más usados por otros", top { $0.dependents.count }, Theme.accent)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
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
