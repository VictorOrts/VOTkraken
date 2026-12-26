import SwiftUI

enum CodemapColoring: String, CaseIterable {
    case category = "Tipo", activity = "Actividad", changes = "Sin commit"
}

extension FileCategory {
    var color: Color {
        switch self {
        case .logic: Color(hex: 0xE0467F)
        case .interface: Color(hex: 0x35C2A8)
        case .tests: Color(hex: 0x5B8DEF)
        case .assets: Color(hex: 0xA970FF)
        case .configuration: Color(hex: 0x9AA3B2)
        case .documents: Color(hex: 0xD9BE4A)
        }
    }
}

/// Everything the map needs to colour a file or folder.
struct CodemapPalette {
    let map: Codemap
    let coloring: CodemapColoring
    let changed: Set<String>

    func color(_ path: String, isFolder: Bool) -> Color {
        let files = isFolder ? map.files.values.filter { $0.path.hasPrefix(path + "/") } : [map.files[path]].compactMap { $0 }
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
            return files.contains { changed.contains($0.path) } ? Theme.warning : Theme.neutral
        }
    }
}

struct CodemapDiagramView: View {
    let diagram: CodemapDiagram
    let palette: CodemapPalette
    @Binding var selected: String?
    /// Set from outside to bring a node to the centre.
    @Binding var revealed: String?
    let toggle: (String) -> Void

    @State private var offset = CGSize.zero
    @State private var scale: CGFloat = 1
    @State private var hovered: String?
    @State private var viewport = CGSize.zero
    /// Until the user moves the map, it keeps fitting the window.
    @State private var hasMoved = false

    /// The node whose relations are highlighted.
    private var focus: String? { hovered ?? selected }

    var body: some View {
        let byPath = Dictionary(uniqueKeysWithValues: diagram.nodes.map { ($0.path, $0) })
        let colors = Dictionary(uniqueKeysWithValues: diagram.nodes.map { ($0.path, palette.color($0.path, isFolder: $0.isFolder)) })
        Canvas { context, size in
            context.translateBy(x: offset.width, y: offset.height)
            context.scaleBy(x: scale, y: scale)
            let shown = CGRect(x: -offset.width / scale, y: -offset.height / scale,
                               width: size.width / scale, height: size.height / scale)
            let edges = diagram.edges.filter { touches($0, focus) }
            let related = Set(edges.flatMap { [$0.source, $0.target] })
            let isFocused = !related.isEmpty

            for node in diagram.nodes where node.isExpanded && node.rect.intersects(shown) { drawFolder(node, in: context) }
            for edge in diagram.edges {
                guard let source = byPath[edge.source]?.rect, let target = byPath[edge.target]?.rect else { continue }
                let color: Color = !isFocused ? Theme.ink.opacity(0.22)
                    : !edges.contains(edge) ? Theme.ink.opacity(0.05)
                    : belongs(edge.source, to: focus) ? Theme.accent : Theme.warning
                draw(from: source, to: target, color: color, width: edges.contains(edge) ? 1.8 : 1, in: context)
            }
            for node in diagram.nodes where !node.isExpanded && node.rect.intersects(shown) {
                var layer = context
                layer.opacity = isFocused && !related.contains(node.path) ? 0.35 : 1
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
            } onClick: { click($0) }
        }
        .overlay(alignment: .bottomTrailing) { controls }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            viewport = size
            if !hasMoved { fit() }
        }
        .onChange(of: revealed) { reveal(byPath) }
        .onChange(of: diagram.nodes.map(\.path)) {
            if revealed != nil { reveal(byPath) } else if !hasMoved { fit() }
        }
        .clipped()
        .accessibilityLabel("Diagrama de dependencias. El árbol de archivos permite recorrerlo.")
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
        scale = min(max(min((viewport.width - 48) / diagram.size.width, (viewport.height - 48) / diagram.size.height), 0.15), 1.2)
        offset = CGSize(width: (viewport.width - diagram.size.width * scale) / 2,
                        height: (viewport.height - diagram.size.height * scale) / 2)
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

    private func click(_ point: CGPoint) {
        guard let node = node(at: point) else { selected = nil; return }
        if node.isFolder {
            // The body of an open folder is background; only its title closes it.
            let y = (point.y - offset.height) / scale
            guard !node.isExpanded || y < node.rect.minY + CodemapDiagram.headerHeight else { selected = nil; return }
            toggle(node.path)
            selected = node.path
        } else {
            selected = selected == node.path ? nil : node.path
        }
    }

    // MARK: Drawing

    /// An open folder stands for everything inside it.
    private func belongs(_ path: String, to focus: String?) -> Bool {
        guard let focus else { return false }
        return path == focus || path.hasPrefix(focus + "/")
    }

    private func touches(_ edge: CodemapDiagram.Edge, _ focus: String?) -> Bool {
        belongs(edge.source, to: focus) || belongs(edge.target, to: focus)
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
        clipped.draw(Text(node.isFolder ? "› \(name)/" : name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.ink),
                     at: CGPoint(x: node.rect.minX + 12, y: node.rect.minY + 16), anchor: .leading)
        if let note = node.note {
            clipped.draw(Text(note).font(.system(size: 10)).foregroundStyle(Theme.ink.opacity(0.65)),
                         in: CGRect(x: node.rect.minX + 12, y: node.rect.minY + 30,
                                    width: node.rect.width - 24, height: node.rect.height - 34))
        }
    }

    private func draw(from source: CGRect, to target: CGRect, color: Color, width: CGFloat, in context: GraphicsContext) {
        let start: CGPoint, end: CGPoint, bend: CGVector
        if target.minX >= source.maxX || target.maxX <= source.minX {
            let direction: CGFloat = target.minX >= source.maxX ? 1 : -1
            start = CGPoint(x: direction > 0 ? source.maxX : source.minX, y: source.midY)
            end = CGPoint(x: direction > 0 ? target.minX : target.maxX, y: target.midY)
            bend = CGVector(dx: direction * max(abs(end.x - start.x) * 0.45, 20), dy: 0)
        } else {
            let direction: CGFloat = target.midY >= source.midY ? 1 : -1
            start = CGPoint(x: source.midX, y: direction > 0 ? source.maxY : source.minY)
            end = CGPoint(x: target.midX, y: direction > 0 ? target.minY : target.maxY)
            bend = CGVector(dx: 0, dy: direction * max(abs(end.y - start.y) * 0.45, 12))
        }
        var line = Path()
        line.move(to: start)
        line.addCurve(to: end, control1: CGPoint(x: start.x + bend.dx, y: start.y + bend.dy),
                      control2: CGPoint(x: end.x - bend.dx, y: end.y - bend.dy))
        context.stroke(line, with: .color(color), lineWidth: width)

        let length = max(hypot(bend.dx, bend.dy), 1), ux = bend.dx / length, uy = bend.dy / length
        var head = Path()
        head.move(to: end)
        head.addLine(to: CGPoint(x: end.x - ux * 7 - uy * 3.5, y: end.y - uy * 7 + ux * 3.5))
        head.addLine(to: CGPoint(x: end.x - ux * 7 + uy * 3.5, y: end.y - uy * 7 - ux * 3.5))
        head.closeSubpath()
        context.fill(head, with: .color(color))
    }
}
