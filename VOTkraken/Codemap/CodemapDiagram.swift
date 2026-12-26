import CoreGraphics
import AppKit

/// What a file is for, guessed from its name and location.
enum FileCategory: String, CaseIterable, Sendable {
    case logic = "Lógica", interface = "Interfaz", tests = "Tests"
    case assets = "Recursos", configuration = "Configuración", documents = "Documentación"

    private static let assetTypes: Set<String> = [
        "png", "jpg", "jpeg", "gif", "svg", "webp", "ico", "icns", "pdf", "ttf", "otf", "woff", "woff2",
        "mp3", "wav", "ogg", "mp4", "mov", "glb", "gltf", "obj", "fbx", "blend",
    ]
    private static let interfaceTypes: Set<String> = [
        "css", "scss", "less", "html", "tsx", "jsx", "vue", "svelte", "storyboard", "xib",
    ]
    private static let configurationTypes: Set<String> = [
        "json", "yml", "yaml", "toml", "plist", "pbxproj", "lock", "ini", "cfg", "xml", "entitlements", "xcscheme",
    ]
    private static let interfaceFolders: Set<String> = ["views", "view", "ui", "components", "pages", "screens", "widgets", "styles"]

    init(path: String) {
        let parts = path.lowercased().split(separator: "/").map(String.init)
        let name = parts.last ?? ""
        let type = (name as NSString).pathExtension
        if parts.contains(where: { $0.hasSuffix(".xcassets") }) || Self.assetTypes.contains(type) {
            self = .assets
        } else if ["md", "txt", "rst", "adoc"].contains(type) || name.hasPrefix("license") {
            self = .documents
        } else if name.hasPrefix(".") || Self.configurationTypes.contains(type) {
            self = .configuration
        } else if parts.dropLast().contains(where: { $0 == "test" || $0.hasSuffix("tests") || $0 == "spec" })
                    || name.contains(".test.") || name.contains(".spec.") || name.hasPrefix("test_") {
            self = .tests
        } else if Self.interfaceTypes.contains(type) || !Self.interfaceFolders.isDisjoint(with: parts.dropLast()) {
            self = .interface
        } else {
            self = .logic
        }
    }
}

/// Nested boxes for folders, cards for files and arrows for dependencies.
struct CodemapDiagram: Sendable {
    struct Node: Identifiable, Sendable {
        let path: String
        let rect: CGRect
        let isFolder: Bool
        let isExpanded: Bool
        let depth: Int
        let note: String?
        var id: String { path }
    }

    struct Edge: Hashable, Sendable {
        let source: String
        let target: String
    }

    static let headerHeight: CGFloat = 30
    private static let padding: CGFloat = 16
    private static let rowGap: CGFloat = 14
    private static let columnGap: CGFloat = 54

    /// Parents come before their children.
    private(set) var nodes: [Node] = []
    private(set) var edges: Set<Edge> = []
    private(set) var size = CGSize.zero

    init(_ map: Codemap, root: CodemapNode, expanded: Set<String>, notes: [String: String]) {
        // Files inside a collapsed folder are represented by that folder.
        var visible: [String: String] = [:]
        func register(_ node: CodemapNode, as owner: String?) {
            for child in node.children {
                let shown = owner ?? (child.isFolder && expanded.contains(child.path) ? nil : child.path)
                if child.isFolder { register(child, as: shown) } else { visible[child.path] = shown ?? child.path }
            }
        }
        register(root, as: nil)
        for file in map.files.values {
            guard let source = visible[file.path] else { continue }
            for dependency in file.dependencies {
                if let target = visible[dependency], target != source { edges.insert(Edge(source: source, target: target)) }
            }
        }

        let layout = Self.arrange(root, expanded: expanded, notes: notes, edges: edges, depth: 0)
        nodes = layout.nodes
        size = layout.size
    }

    /// Opens folders level by level while the map stays readable. Folders without code start closed.
    static func initialExpansion(_ root: CodemapNode, limit: Int = 60) -> Set<String> {
        var expanded: Set<String> = [], count = root.children.count, level = root.children
        while !level.isEmpty {
            var next: [CodemapNode] = []
            for node in level where node.isFolder && containsCode(node) {
                guard count + node.children.count - 1 <= limit else { continue }
                count += node.children.count - 1
                expanded.insert(node.path)
                next += node.children
            }
            level = next
        }
        return expanded
    }

    private static func containsCode(_ node: CodemapNode) -> Bool {
        node.isFolder ? node.children.contains(where: containsCode) : DependencyAnalyzer.supports(node.path)
    }

    // MARK: Layout

    private static func cardSize(_ node: CodemapNode, note: String?) -> CGSize {
        let name = (node.path as NSString).lastPathComponent
        let text = (name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]).width
        let width = min(max(text.rounded(.up) + (node.isFolder ? 38 : 26), 84), 230)
        guard let note else { return CGSize(width: width, height: 32) }
        let lines = min((note.count + 27) / 28, 4)
        return CGSize(width: max(width, 190), height: 36 + CGFloat(lines) * 14)
    }

    private static func arrange(_ node: CodemapNode, expanded: Set<String>, notes: [String: String],
                                edges: Set<Edge>, depth: Int) -> (nodes: [Node], size: CGSize) {
        let children = node.children.sorted { $0.path < $1.path }
        var inner: [String: [Node]] = [:], sizes: [String: CGSize] = [:]
        for child in children {
            if child.isFolder, expanded.contains(child.path) {
                let content = arrange(child, expanded: expanded, notes: notes, edges: edges, depth: depth + 1)
                inner[child.path] = content.nodes
                sizes[child.path] = CGSize(width: max(content.size.width + padding * 2, 110),
                                           height: content.size.height + headerHeight + padding)
            } else {
                sizes[child.path] = cardSize(child, note: notes[child.path])
            }
        }

        // Dependencies between files, lifted to the children of this folder.
        let prefix = node.path.isEmpty ? 0 : node.path.count + 1
        func child(of path: String) -> String? {
            guard prefix == 0 || path.hasPrefix(node.path + "/") else { return nil }
            let rest = path.dropFirst(prefix)
            return String(path.prefix(prefix) + (rest.firstIndex(of: "/").map { rest[..<$0] } ?? rest))
        }
        var links: [String: Set<String>] = [:]
        for edge in edges {
            guard let source = child(of: edge.source), let target = child(of: edge.target), source != target else { continue }
            links[source, default: []].insert(target)
        }

        let names = children.map(\.path)
        let (positions, size) = place(names, sizes: sizes, links: links)
        var nodes: [Node] = []
        for child in children {
            let origin = positions[child.path]!
            nodes.append(Node(path: child.path, rect: CGRect(origin: origin, size: sizes[child.path]!),
                              isFolder: child.isFolder, isExpanded: inner[child.path] != nil, depth: depth,
                              note: inner[child.path] == nil ? notes[child.path] : nil))
            for item in inner[child.path] ?? [] {
                nodes.append(Node(path: item.path,
                                  rect: item.rect.offsetBy(dx: origin.x + padding, dy: origin.y + headerHeight),
                                  isFolder: item.isFolder, isExpanded: item.isExpanded, depth: item.depth, note: item.note))
            }
        }
        return (nodes, size)
    }

    private static let targetAspect: CGFloat = 1.5

    /// Dependencies set the order; the shape stays close to a window so the whole map can be read at once.
    private static func place(_ names: [String], sizes: [String: CGSize],
                              links: [String: Set<String>]) -> ([String: CGPoint], CGSize) {
        guard !names.isEmpty else { return ([:], .zero) }
        let linked = Set(links.keys).union(links.values.joined())
        let ranked = columns(names.filter(linked.contains), links: links)
        let loose = names.filter { !linked.contains($0) }
        let hasBoxes = sizes.values.contains { $0.height > 120 }

        if hasBoxes, names.count <= 80 {
            // Big loose boxes first among the loose ones, so small cards fill the gaps.
            let order = ranked.flatMap { $0 } + loose.sorted { (sizes[$0]!.height, $1) > (sizes[$1]!.height, $0) }
            return pack(order, sizes: sizes)
        }
        return flow(ranked, loose: loose, sizes: sizes)
    }

    /// Drops each box into the highest free spot, trying several widths and keeping the best shape.
    private static func pack(_ names: [String], sizes: [String: CGSize]) -> ([String: CGPoint], CGSize) {
        let gap: CGFloat = 26
        let area = names.reduce(0) { $0 + (sizes[$1]!.width + gap) * (sizes[$1]!.height + gap) }
        let widest = names.map { sizes[$0]!.width }.max() ?? 0
        var best: ([String: CGPoint], CGSize)?, bestScore = CGFloat.infinity

        for factor in [1.0, 1.15, 1.3, 1.5, 1.75, 2.0] as [CGFloat] {
            let limit = max(widest, area.squareRoot() * factor)
            var placed: [(name: String, rect: CGRect)] = [], size = CGSize.zero
            for name in names {
                let item = sizes[name]!
                var spot: CGPoint?
                for x in Set([0] + placed.flatMap { [$0.rect.minX, $0.rect.maxX + gap] }).sorted() where x + item.width <= limit + 0.5 {
                    let y = placed.filter { $0.rect.minX < x + item.width + gap && $0.rect.maxX + gap > x }
                        .map { $0.rect.maxY + gap }.max() ?? 0
                    if y < spot?.y ?? .infinity { spot = CGPoint(x: x, y: y) }
                }
                let rect = CGRect(origin: spot ?? CGPoint(x: 0, y: size.height + gap), size: item)
                placed.append((name, rect))
                size = CGSize(width: max(size.width, rect.maxX), height: max(size.height, rect.maxY))
            }
            // The side that limits the zoom in a window of the target shape.
            let score = max(size.width / targetAspect, size.height)
            if score < bestScore {
                bestScore = score
                best = (Dictionary(uniqueKeysWithValues: placed.map { ($0.name, $0.rect.origin) }), size)
            }
        }
        return best ?? ([:], .zero)
    }

    /// Cards in columns, users on the left of what they use; columns wrap like words in a paragraph.
    private static func flow(_ ranked: [[String]], loose: [String], sizes: [String: CGSize]) -> ([String: CGPoint], CGSize) {
        let all = ranked.flatMap { $0 } + loose
        let area = all.reduce(0) { $0 + (sizes[$1]!.width + columnGap) * (sizes[$1]!.height + rowGap) }
        let maxHeight = max((area / targetAspect).squareRoot(), 180)
        let maxWidth = max((area * targetAspect).squareRoot() * 1.1, 240)

        var blocks: [[String]] = []
        for column in ranked {
            var block: [String] = [], height: CGFloat = 0
            for name in column {
                if !block.isEmpty, height + sizes[name]!.height > maxHeight {
                    blocks.append(block)
                    block = []; height = 0
                }
                block.append(name)
                height += sizes[name]!.height + rowGap
            }
            if !block.isEmpty { blocks.append(block) }
        }

        var positions: [String: CGPoint] = [:], cursor = CGPoint.zero, rowHeight: CGFloat = 0, right: CGFloat = 0
        func advance(_ width: CGFloat, by gap: CGFloat, height: CGFloat) -> CGPoint {
            if cursor.x > 0, cursor.x + width > maxWidth {
                cursor = CGPoint(x: 0, y: cursor.y + rowHeight + rowGap * 2)
                rowHeight = 0
            }
            defer { cursor.x += width + gap }
            rowHeight = max(rowHeight, height)
            right = max(right, cursor.x + width)
            return cursor
        }
        for block in blocks {
            let width = block.map { sizes[$0]!.width }.max()!
            let height = block.reduce(-rowGap) { $0 + sizes[$1]!.height + rowGap }
            var origin = advance(width, by: columnGap, height: height)
            for name in block {
                positions[name] = origin
                origin.y += sizes[name]!.height + rowGap
            }
        }
        if !blocks.isEmpty, !loose.isEmpty {
            cursor = CGPoint(x: 0, y: cursor.y + rowHeight + rowGap * 2)
            rowHeight = 0
        }
        for name in loose { positions[name] = advance(sizes[name]!.width, by: rowGap, height: sizes[name]!.height) }
        return (positions, CGSize(width: right, height: cursor.y + rowHeight))
    }

    private static func columns(_ names: [String], links: [String: Set<String>]) -> [[String]] {
        // Drop the edges that close a cycle, then use the longest path from a root as the column.
        var state: [String: Int] = [:], order: [String] = [], forward: [String: [String]] = [:]
        func visit(_ name: String) {
            state[name] = 1
            for target in (links[name] ?? []).sorted() where state[target] != 1 {
                forward[name, default: []].append(target)
                if state[target] == nil { visit(target) }
            }
            state[name] = 2
            order.append(name)
        }
        for name in names where state[name] == nil { visit(name) }
        var rank: [String: Int] = [:]
        for name in order.reversed() {
            for target in forward[name] ?? [] { rank[target] = max(rank[target] ?? 0, (rank[name] ?? 0) + 1) }
        }
        var columns = Array(repeating: [String](), count: (rank.values.max() ?? -1) + 1)
        if columns.isEmpty, !names.isEmpty { columns = [[]] }
        for name in names { columns[rank[name] ?? 0].append(name) }

        // Order each column by the average position of its users, which removes most crossings.
        for index in columns.indices.dropFirst() {
            let previous = columns[..<index].reduce(into: [String: Double]()) { result, column in
                for (row, name) in column.enumerated() { result[name] = Double(row) / Double(column.count) }
            }
            func weight(_ name: String) -> Double {
                let rows = previous.filter { forward[$0.key]?.contains(name) == true }.map(\.value)
                return rows.isEmpty ? 1 : rows.reduce(0, +) / Double(rows.count)
            }
            let weights = Dictionary(uniqueKeysWithValues: columns[index].map { ($0, weight($0)) })
            columns[index].sort { (weights[$0]!, $0) < (weights[$1]!, $1) }
        }
        return columns
    }
}

/// Notes the user writes on files and folders, saved inside the git directory.
enum CodemapNotes {
    private static func file(_ gitDirectory: URL) -> URL { gitDirectory.appendingPathComponent("votkraken-notes.json") }

    static func load(_ gitDirectory: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: file(gitDirectory)) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }

    static func save(_ notes: [String: String], in gitDirectory: URL) throws {
        try JSONEncoder().encode(notes).write(to: file(gitDirectory), options: .atomic)
    }
}
