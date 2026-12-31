import SwiftUI

enum CodemapColoring: String, CaseIterable {
    case category = "Tipo", activity = "Actividad", changes = "Sin commit"
}

extension FileCategory {
    var color: Color {
        switch self {
        case .logic: Theme.pink
        case .interface: Color(dark: 0x35C2A8, light: 0x12806B)
        case .tests: Theme.blue
        case .assets: Theme.violet
        case .configuration: Theme.neutral
        case .documents: Theme.yellow
        }
    }
}

/// Everything the map needs to colour a file or folder.
struct CodemapPalette {
    let map: Codemap
    let coloring: CodemapColoring
    let changed: Set<String>
    /// Unchanged files that use something changed.
    private let affected: Set<String>

    init(map: Codemap, coloring: CodemapColoring, changed: Set<String>) {
        (self.map, self.coloring, self.changed) = (map, coloring, changed)
        affected = coloring == .changes ? Set(changed.flatMap { map.files[$0]?.dependents ?? [] }).subtracting(changed) : []
    }

    func color(_ path: String, isFolder: Bool) -> Color {
        let files = map.files(in: path)
        switch coloring {
        case .category:
            guard isFolder else { return FileCategory(path: path).color }
            let counts = Dictionary(grouping: files) { FileCategory(path: $0.path) }.mapValues(\.count)
            // Ties resolve by declaration order, so colours do not flicker between runs.
            return FileCategory.allCases.max { (counts[$0] ?? 0) < (counts[$1] ?? 0) }?.color ?? .gray
        case .activity:
            let activity = files.map(\.activity).max() ?? 0
            guard activity > 0 else { return Theme.neutral }
            // Logarithmic: one very busy file should not flatten all the others.
            let heat = log(Double(activity) + 1) / log(Double(map.maxActivity) + 1)
            return Color(hue: 0.55 - 0.53 * heat, saturation: 0.7, brightness: 0.6 + 0.35 * heat)
        case .changes:
            if files.contains(where: { changed.contains($0.path) }) { return Theme.warning }
            return files.contains { affected.contains($0.path) } ? Theme.accent : Theme.neutral
        }
    }
}

/// What drawing needs and only changes with the diagram, not each time the mouse moves.
@MainActor
private final class CodemapDrawing {
    struct Key: Equatable { let diagram: UUID; let coloring: CodemapColoring; let changed: Set<String> }

    let nodes: [String: CodemapDiagram.Node]
    let colors: [String: Color]
    /// To notice which folders open and close.
    let shape: [String]
    private let cards: [CGRect]
    private var detours: [CodemapDiagram.Edge: CGFloat] = [:]

    init(_ diagram: CodemapDiagram, _ palette: CodemapPalette) {
        nodes = Dictionary(uniqueKeysWithValues: diagram.nodes.map { ($0.path, $0) })
        colors = Dictionary(uniqueKeysWithValues: diagram.nodes.map { ($0.path, palette.color($0.path, isFolder: $0.isFolder)) })
        shape = diagram.nodes.map { $0.isExpanded ? $0.path + "/" : $0.path }
        cards = diagram.nodes.filter { !$0.isExpanded }.map(\.rect)
    }

    /// How far a line must bend to avoid the cards on its way: up or down, whichever is shorter.
    func detour(_ edge: CodemapDiagram.Edge, from start: CGPoint, to end: CGPoint) -> CGFloat {
        if let known = detours[edge] { return known }
        let left = min(start.x, end.x) + 1, right = max(start.x, end.x) - 1
        var above: CGFloat = 0, below: CGFloat = 0
        for rect in cards where rect.minX > left && rect.maxX < right {
            let y = start.y + (end.y - start.y) * (rect.midX - start.x) / (end.x - start.x)
            guard rect.minY - 3 < y, rect.maxY + 3 > y else { continue }
            above = max(above, y - rect.minY + 10)
            below = max(below, rect.maxY - y + 10)
        }
        // The middle of the curve only reaches three quarters of the way to its control points.
        let result = (above <= below ? -above : below) / 0.75
        detours[edge] = result
        return result
    }
}

struct CodemapDiagramView: View {
    let diagram: CodemapDiagram
    let palette: CodemapPalette
    @Binding var selected: String?
    /// Set from outside to bring a node to the centre.
    @Binding var revealed: String?
    let toggle: (String) -> Void

    @State private var drawings = Memo<CodemapDrawing.Key, CodemapDrawing>()
    @State private var offset = CGSize.zero
    @State private var scale: CGFloat = 1
    @State private var hovered: String?
    @State private var viewport = CGSize.zero
    /// Until the user moves the map, it keeps fitting the window.
    @State private var hasMoved = false
    /// A folder about to change size and where its corner is on screen.
    @State private var anchor: (path: String, point: CGPoint)?

    /// The node whose relations are highlighted.
    private var focus: String? { selected ?? hovered }

    var body: some View {
        let drawing = drawings(.init(diagram: diagram.id, coloring: palette.coloring, changed: palette.changed)) { CodemapDrawing(diagram, palette) }
        let byPath = drawing.nodes, colors = drawing.colors
        Canvas { context, size in
            context.translateBy(x: offset.width, y: offset.height)
            context.scaleBy(x: scale, y: scale)
            let shown = CGRect(x: -offset.width / scale, y: -offset.height / scale,
                               width: size.width / scale, height: size.height / scale)
            // Without a selection only siblings are joined; the exact relations appear for the chosen box.
            let edges = focus == nil ? [] : diagram.edges.filter { belongs($0.source, to: focus) != belongs($0.target, to: focus) }
            let related = Set(edges.flatMap { [$0.source, $0.target] })
            let isFocused = !related.isEmpty

            for node in diagram.nodes where node.isExpanded && node.rect.intersects(shown) { drawFolder(node, in: context) }
            if !isFocused {
                for (edge, count) in diagram.overview {
                    guard let source = byPath[edge.source]?.rect, let target = byPath[edge.target]?.rect else { continue }
                    let isCycle = diagram.cycles.contains(edge)
                    draw(edge, drawing, from: source, to: target, color: isCycle ? Theme.removed.opacity(0.65) : Theme.ink.opacity(0.32),
                         width: 1 + min(log2(CGFloat(count)), 4) * 0.55, goesBack: isCycle, in: context)
                }
            }
            for edge in edges {
                guard let source = byPath[edge.source]?.rect, let target = byPath[edge.target]?.rect else { continue }
                draw(edge, drawing, from: source, to: target, color: belongs(edge.source, to: focus) ? Theme.accent : Theme.warning, width: 1.8, in: context)
            }
            for node in diagram.nodes where !node.isExpanded && node.rect.intersects(shown) {
                var layer = context
                layer.opacity = isFocused && !related.contains(node.path) && node.path != selected ? 0.3 : 1
                drawCard(node, color: colors[node.path] ?? .gray, in: layer)
            }
        }
        .overlay {
            PanZoomArea {
                hasMoved = true
                offset.width += $0.width
                offset.height += $0.height
            } onZoom: { zoom($0, around: $1) } onHover: { point in
                hovered = point.flatMap(node(at:)).flatMap { $0.isExpanded ? nil : $0.path }
            } onClick: { click($0, count: $1) }
        }
        // Before the controls: a label on the whole view would replace theirs.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Diagrama de dependencias. El árbol de archivos permite recorrerlo.")
        .overlay(alignment: .bottomTrailing) { controls }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            viewport = size
            if !hasMoved { fit() }
        }
        .onChange(of: revealed) { reveal(byPath) }
        .onChange(of: drawing.shape) { old, new in
            let opened = Set(new.filter { $0.hasSuffix("/") }).subtracting(old)
            if revealed != nil {
                reveal(byPath)
            } else if opened.count == 1, let path = opened.first, let rect = byPath[String(path.dropLast())]?.rect {
                show(rect)
            } else if hasMoved, let anchor, let rect = byPath[anchor.path]?.rect {
                // The folder that was just closed stays under the pointer.
                offset = CGSize(width: anchor.point.x - rect.minX * scale, height: anchor.point.y - rect.minY * scale)
            } else {
                hasMoved = false
                fit()
            }
            anchor = nil
        }
        .clipped()
    }

    private var controls: some View {
        HStack(spacing: 2) {
            Button("Alejar", systemImage: "minus") { zoom(1 / 1.25, around: center) }
            Text("\(Int((scale * 100).rounded())) %").font(.caption.monospacedDigit()).frame(width: 44)
            Button("Acercar", systemImage: "plus") { zoom(1.25, around: center) }
            Button("Ajustar a la ventana", systemImage: "arrow.up.left.and.arrow.down.right") { hasMoved = false; fit() }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(8)
        .background(Theme.raised, in: .rect(cornerRadius: 8))
        .padding(12)
    }

    // MARK: Navigation

    private var center: CGPoint { CGPoint(x: viewport.width / 2, y: viewport.height / 2) }

    private func zoom(_ factor: CGFloat, around point: CGPoint) {
        hasMoved = true
        let updated = min(max(scale * factor, 0.15), 2.5), ratio = updated / scale
        offset.width = point.x - (point.x - offset.width) * ratio
        offset.height = point.y - (point.y - offset.height) * ratio
        scale = updated
    }

    private func fit() {
        guard diagram.size.width > 0, diagram.size.height > 0, viewport.width > 48 else { return }
        scale = min(max(min((viewport.width - 64) / diagram.size.width, (viewport.height - 64) / diagram.size.height), 0.15), 1.2)
        offset = CGSize(width: (viewport.width - diagram.size.width * scale) / 2,
                        height: (viewport.height - diagram.size.height * scale) / 2)
    }

    /// Keeps the whole map if it is readable; otherwise moves to the folder that was just opened.
    private func show(_ rect: CGRect) {
        fit()
        guard scale < 0.7, viewport.width > 48 else { return }
        hasMoved = true
        scale = min(max(min((viewport.width - 48) / rect.width, (viewport.height - 48) / rect.height), 0.7), 1)
        // A folder larger than the window starts at its top left corner.
        offset = CGSize(width: rect.width * scale > viewport.width ? 24 - rect.minX * scale : center.x - rect.midX * scale,
                        height: rect.height * scale > viewport.height ? 24 - rect.minY * scale : center.y - rect.midY * scale)
    }

    private func reveal(_ nodes: [String: CodemapDiagram.Node]) {
        guard let path = revealed, let rect = nodes[path]?.rect else { return }
        hasMoved = true
        scale = max(scale, 0.8)
        offset = CGSize(width: center.x - rect.midX * scale, height: center.y - rect.midY * scale)
        revealed = nil
    }

    private func node(at point: CGPoint) -> CodemapDiagram.Node? {
        let position = CGPoint(x: (point.x - offset.width) / scale, y: (point.y - offset.height) / scale)
        return diagram.nodes.last { $0.rect.contains(position) }
    }

    /// One click selects; a second one, or the arrow, opens and closes folders.
    private func click(_ point: CGPoint, count: Int) {
        guard let node = node(at: point) else { selected = nil; return }
        let position = CGPoint(x: (point.x - offset.width) / scale - node.rect.minX, y: (point.y - offset.height) / scale - node.rect.minY)
        // The body of an open folder is background.
        guard !node.isExpanded || position.y < CodemapDiagram.headerHeight else { selected = nil; return }
        if node.isFolder, count == 2 || (count == 1 && position.x < 24) {
            anchor = (node.path, CGPoint(x: node.rect.minX * scale + offset.width, y: node.rect.minY * scale + offset.height))
            toggle(node.path)
            selected = node.path
        } else if count == 1 {
            selected = selected == node.path && !node.isFolder ? nil : node.path
        }
    }

    // MARK: Drawing

    /// An open folder stands for everything inside it.
    private func belongs(_ path: String, to focus: String?) -> Bool {
        guard let focus else { return false }
        return path == focus || path.hasPrefix(focus + "/")
    }

    private func drawFolder(_ node: CodemapDiagram.Node, in context: GraphicsContext) {
        let shape = Path(roundedRect: node.rect, cornerRadius: 6)
        context.fill(shape, with: .color(Color(hex: 0x8FB8D8).opacity(0.05)))
        context.stroke(shape, with: .color(Theme.ink.opacity(node.path == selected ? 0.5 : 0.12)))
        context.draw(Text("⌄ \((node.path as NSString).lastPathComponent)/").font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary), at: CGPoint(x: node.rect.minX + 12, y: node.rect.minY + 15), anchor: .leading)
    }

    private func drawCard(_ node: CodemapDiagram.Node, color: Color, in context: GraphicsContext) {
        let shape = Path(roundedRect: node.rect, cornerRadius: 4)
        context.fill(shape, with: .color(Theme.background))
        context.fill(shape, with: .color(color.opacity(node.path == selected ? 0.4 : node.path == hovered ? 0.3 : 0.15)))
        context.stroke(shape, with: .color(node.path == selected ? Theme.ink : color), lineWidth: node.path == selected ? 2 : 1.2)
        let name = (node.path as NSString).lastPathComponent
        var clipped = context
        clipped.clip(to: Path(node.rect.insetBy(dx: 6, dy: 2)))
        if node.isFolder {
            clipped.draw(Text(verbatim: fileCount(node.fileCount)).font(.system(size: 10)).foregroundStyle(Theme.ink.opacity(0.65)),
                         at: CGPoint(x: node.rect.minX + 21, y: node.rect.minY + 33), anchor: .leading)
        }
        clipped.draw(Text(node.isFolder ? "› \(name)/" : name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink),
                     at: CGPoint(x: node.rect.minX + 12, y: node.rect.minY + 16), anchor: .leading)
        if let note = node.note {
            clipped.draw(Text(note).font(.system(size: 10)).foregroundStyle(Theme.ink.opacity(0.65)),
                         in: CGRect(x: node.rect.minX + 12, y: node.rect.minY + (node.isFolder ? 46 : 30),
                                    width: node.rect.width - 24, height: node.rect.height - (node.isFolder ? 50 : 34)))
        }
    }

    /// Lines go from side to side and pass around the boxes in between. Those that close a cycle go back underneath.
    private func draw(_ edge: CodemapDiagram.Edge, _ drawing: CodemapDrawing, from source: CGRect, to target: CGRect, color: Color, width: CGFloat,
                      goesBack: Bool = false, in context: GraphicsContext) {
        var start: CGPoint, end: CGPoint, first: CGVector, second: CGVector
        if goesBack {
            start = CGPoint(x: source.midX, y: source.maxY)
            end = CGPoint(x: target.midX, y: target.maxY)
            let depth = max(start.y, end.y) + 30
            (first, second) = (CGVector(dx: 0, dy: depth - start.y), CGVector(dx: 0, dy: depth - end.y))
        } else if target.minX >= source.maxX || target.maxX <= source.minX {
            let direction: CGFloat = target.minX >= source.maxX ? 1 : -1
            start = CGPoint(x: direction > 0 ? source.maxX : source.minX, y: source.midY)
            end = CGPoint(x: direction > 0 ? target.minX : target.maxX, y: target.midY)
            let reach = direction * max(abs(end.x - start.x) * 0.45, 20), detour = drawing.detour(edge, from: start, to: end)
            // Leaves from the edge closest to the detour, so it does not cross its own box.
            start.y += min(max(detour, -source.height / 3), source.height / 3)
            end.y += min(max(detour, -target.height / 3), target.height / 3)
            (first, second) = (CGVector(dx: reach, dy: detour), CGVector(dx: -reach, dy: detour))
        } else {
            let direction: CGFloat = target.midY >= source.midY ? 1 : -1
            start = CGPoint(x: source.midX, y: direction > 0 ? source.maxY : source.minY)
            end = CGPoint(x: target.midX, y: direction > 0 ? target.minY : target.maxY)
            let reach = direction * max(abs(end.y - start.y) * 0.45, 12)
            (first, second) = (CGVector(dx: 0, dy: reach), CGVector(dx: 0, dy: -reach))
        }
        var line = Path()
        line.move(to: start)
        line.addCurve(to: end, control1: CGPoint(x: start.x + first.dx, y: start.y + first.dy),
                      control2: CGPoint(x: end.x + second.dx, y: end.y + second.dy))
        context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: width, dash: goesBack ? [6, 4] : []))

        let length = max(hypot(second.dx, second.dy), 1), ux = -second.dx / length, uy = -second.dy / length
        var head = Path()
        head.move(to: end)
        head.addLine(to: CGPoint(x: end.x - ux * 8 - uy * 4, y: end.y - uy * 8 + ux * 4))
        head.addLine(to: CGPoint(x: end.x - ux * 8 + uy * 4, y: end.y - uy * 8 - ux * 4))
        head.closeSubpath()
        context.fill(head, with: .color(color))
    }
}
