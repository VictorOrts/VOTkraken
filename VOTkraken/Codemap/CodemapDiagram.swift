import CoreGraphics
import AppKit

/// What a file is for, guessed from its name and location.
enum FileCategory: String, CaseIterable, Sendable {
    case logic = "Lógica", interface = "Interfaz", tests = "Tests"
    case assets = "Recursos", configuration = "Configuración", documents = "Documentación"

    private static let assetTypes: Set<String> = [
        "png", "jpg", "jpeg", "gif", "svg", "webp", "ico", "icns", "pdf", "ttf", "otf", "woff", "woff2",
        "strings", "xcstrings", "mp3", "wav", "ogg", "mp4", "mov", "glb", "gltf", "obj", "fbx", "blend",
    ]
    private static let interfaceTypes: Set<String> = [
        "css", "scss", "less", "html", "tsx", "jsx", "vue", "svelte", "storyboard", "xib",
    ]
    private static let configurationTypes: Set<String> = [
        "json", "yml", "yaml", "toml", "plist", "pbxproj", "lock", "ini", "cfg", "xml", "entitlements", "xcscheme", "xcworkspacedata",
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
        } else if name.hasPrefix(".") || type.isEmpty || Self.configurationTypes.contains(type) {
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
        /// Files inside a folder.
        let fileCount: Int
        var id: String { path }
    }

    struct Edge: Hashable, Sendable {
        let source: String
        let target: String
    }

    static let headerHeight: CGFloat = 30
    private static let padding: CGFloat = 18
    private static let rowGap: CGFloat = 16
    private static let columnGap: CGFloat = 64

    /// Another one each time it is arranged.
    let id = UUID()
    /// Parents come before their children.
    private(set) var nodes: [Node] = []
    /// Between the boxes on screen, one by one.
    private(set) var edges: Set<Edge> = []
    /// The same relations between siblings only, with how many files they stand for. Readable at a glance.
    private(set) var overview: [Edge: Int] = [:]
    /// Relations of the overview that go back and close a cycle.
    private(set) var cycles: Set<Edge> = []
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
                guard let target = visible[dependency], target != source else { continue }
                edges.insert(Edge(source: source, target: target))
                overview[Self.siblings(source, target), default: 0] += 1
            }
        }

        // Both ends of each relation are in the same folder, and each folder only looks at its own.
        var links: [Substring: [Edge: Int]] = [:]
        for (edge, count) in overview { links[Self.folder(of: edge.source), default: [:]][edge] = count }
        let layout = Self.arrange(root, expanded: expanded, notes: notes, links: links, depth: 0)
        nodes = layout.nodes
        size = layout.size
        cycles = layout.cycles
    }

    /// The two boxes of the same folder that contain each end.
    private static func siblings(_ source: String, _ target: String) -> Edge {
        let a = source.split(separator: "/"), b = target.split(separator: "/")
        let shared = zip(a, b).prefix { $0 == $1 }.count
        return Edge(source: a.prefix(shared + 1).joined(separator: "/"), target: b.prefix(shared + 1).joined(separator: "/"))
    }

    private static func folder(of path: String) -> Substring { path.lastIndex(of: "/").map { path[..<$0] } ?? "" }

    /// Opens whole levels while the map stays readable, so it starts as an overview of the architecture.
    /// Tests and folders without code start closed.
    static func initialExpansion(_ root: CodemapNode, limit: Int = 18) -> Set<String> {
        var expanded: Set<String> = [], count = root.children.count, level = root.children
        while true {
            let folders = level.filter { $0.isFolder && containsCode($0) && !isTests($0) }
            count += folders.reduce(0) { $0 + $1.children.count - 1 }
            guard !folders.isEmpty, count <= limit else { return expanded }
            expanded.formUnion(folders.map(\.path))
            level = folders.flatMap(\.children)
        }
    }

    private static func isTests(_ node: CodemapNode) -> Bool {
        node.isFolder ? node.children.allSatisfy(isTests) : FileCategory(path: node.path) == .tests
    }

    private static func containsCode(_ node: CodemapNode) -> Bool {
        node.isFolder ? node.children.contains(where: containsCode) : DependencyAnalyzer.supports(node.path)
    }

    // MARK: Layout

    private static func cardSize(_ node: CodemapNode, note: String?) -> CGSize {
        let name = (node.path as NSString).lastPathComponent
        let text = (name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]).width
        let width = min(max(text.rounded(.up) + (node.isFolder ? 44 : 26), node.isFolder ? 130 : 84), 230)
        let height: CGFloat = node.isFolder ? 48 : 32
        guard let note else { return CGSize(width: width, height: height) }
        let lines = min((note.count + 27) / 28, 4)
        return CGSize(width: max(width, 190), height: height + 4 + CGFloat(lines) * 14)
    }

    private static func fileCount(_ node: CodemapNode) -> Int {
        node.isFolder ? node.children.reduce(0) { $0 + fileCount($1) } : 1
    }

    private static func arrange(_ node: CodemapNode, expanded: Set<String>, notes: [String: String],
                                links: [Substring: [Edge: Int]], depth: Int) -> (nodes: [Node], size: CGSize, cycles: Set<Edge>) {
        let children = node.children.sorted { $0.path < $1.path }
        var inner: [String: [Node]] = [:], sizes: [String: CGSize] = [:], cycles: Set<Edge> = []
        for child in children {
            if child.isFolder, expanded.contains(child.path) {
                let content = arrange(child, expanded: expanded, notes: notes, links: links, depth: depth + 1)
                inner[child.path] = content.nodes
                cycles.formUnion(content.cycles)
                sizes[child.path] = CGSize(width: max(content.size.width + padding * 2, 130),
                                           height: content.size.height + headerHeight + padding)
            } else {
                sizes[child.path] = cardSize(child, note: notes[child.path])
            }
        }

        let names = Set(children.map(\.path))
        var weights: [String: [String: Int]] = [:]
        for (edge, count) in links[node.path[...]] ?? [:] where names.contains(edge.source) && names.contains(edge.target) {
            weights[edge.source, default: [:]][edge.target] = count
        }
        let placed = place(children.map(\.path), sizes: sizes, links: weights)
        cycles.formUnion(placed.cycles)
        var nodes: [Node] = []
        for child in children {
            let origin = placed.positions[child.path]!
            nodes.append(Node(path: child.path, rect: CGRect(origin: origin, size: sizes[child.path]!),
                              isFolder: child.isFolder, isExpanded: inner[child.path] != nil, depth: depth,
                              note: inner[child.path] == nil ? notes[child.path] : nil, fileCount: fileCount(child)))
            for item in inner[child.path] ?? [] {
                nodes.append(Node(path: item.path,
                                  rect: item.rect.offsetBy(dx: origin.x + padding, dy: origin.y + headerHeight),
                                  isFolder: item.isFolder, isExpanded: item.isExpanded, depth: item.depth, note: item.note,
                                  fileCount: item.fileCount))
            }
        }
        return (nodes, placed.size, cycles)
    }

    private static let targetAspect: CGFloat = 1.5

    /// Always the same reading order: each box is to the left of what it uses. Only cycles go back.
    /// Boxes without relations go below, in rows.
    private static func place(_ names: [String], sizes: [String: CGSize],
                              links: [String: [String: Int]]) -> (positions: [String: CGPoint], size: CGSize, cycles: Set<Edge>) {
        let linked = Set(links.keys).union(links.values.flatMap(\.keys))
        let (columns, cycles) = columns(names.filter(linked.contains), links: links)
        let area = names.reduce(0) { $0 + (sizes[$1]!.width + columnGap) * (sizes[$1]!.height + rowGap) }
        let maxHeight = max((area / targetAspect).squareRoot(), names.map { sizes[$0]!.height }.max() ?? 0, 260)

        // A column that is too tall continues in another one next to it.
        var blocks: [[String]] = []
        for column in columns {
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
        func height(_ block: [String]) -> CGFloat { block.reduce(-rowGap) { $0 + sizes[$1]!.height + rowGap } }

        var positions: [String: CGPoint] = [:], x: CGFloat = 0, right: CGFloat = 0
        let tallest = blocks.map(height).max() ?? 0
        for block in blocks {
            let width = block.map { sizes[$0]!.width }.max()!
            var y = (tallest - height(block)) / 2
            for name in block {
                positions[name] = CGPoint(x: x, y: y)
                y += sizes[name]!.height + rowGap
            }
            right = x + width
            x = right + columnGap
        }

        // Tall boxes first, so each row wastes little space.
        let loose = names.filter { !linked.contains($0) }.sorted { (sizes[$0]!.height, $1) > (sizes[$1]!.height, $0) }
        let maxWidth = max(right, (area * targetAspect).squareRoot(), 240)
        var cursor = CGPoint(x: 0, y: blocks.isEmpty ? 0 : tallest + rowGap * 2), rowHeight: CGFloat = 0
        for name in loose {
            let item = sizes[name]!
            if cursor.x > 0, cursor.x + item.width > maxWidth {
                cursor = CGPoint(x: 0, y: cursor.y + rowHeight + rowGap)
                rowHeight = 0
            }
            positions[name] = cursor
            right = max(right, cursor.x + item.width)
            cursor.x += item.width + rowGap
            rowHeight = max(rowHeight, item.height)
        }
        return (positions, CGSize(width: right, height: loose.isEmpty ? tallest : cursor.y + rowHeight), cycles)
    }

    /// An order in which the relations that go back weigh as little as possible (Eades, Lin and Smyth).
    private static func sequence(_ names: [String], links: [String: [String: Int]]) -> [String] {
        var incoming: [String: [String: Int]] = [:]
        for (source, targets) in links { for (target, weight) in targets { incoming[target, default: [:]][source] = weight } }
        var out = links.mapValues { $0.values.reduce(0, +) }, into = incoming.mapValues { $0.values.reduce(0, +) }
        var remaining = names, first: [String] = [], last: [String] = []
        while !remaining.isEmpty {
            let index: Int
            if let sink = remaining.firstIndex(where: { out[$0, default: 0] == 0 }) {
                index = sink
                last.append(remaining[sink])
            } else {
                index = remaining.firstIndex { into[$0, default: 0] == 0 } ?? remaining.indices.max {
                    let a = remaining[$0], b = remaining[$1]
                    return (out[a, default: 0] - into[a, default: 0], b) < (out[b, default: 0] - into[b, default: 0], a)
                }!
                first.append(remaining[index])
            }
            let name = remaining.remove(at: index)
            for (target, weight) in links[name] ?? [:] { into[target, default: 0] -= weight }
            for (source, weight) in incoming[name] ?? [:] { out[source, default: 0] -= weight }
        }
        return first + last.reversed()
    }

    private static func columns(_ names: [String], links: [String: [String: Int]]) -> ([[String]], Set<Edge>) {
        guard !names.isEmpty else { return ([], []) }
        let order = sequence(names, links: links)
        let position = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        var forward: [String: [String]] = [:], cycles: Set<Edge> = [], rank: [String: Int] = [:]
        for (source, targets) in links {
            for target in targets.keys {
                if position[source]! < position[target]! { forward[source, default: []].append(target) }
                else { cycles.insert(Edge(source: source, target: target)) }
            }
        }
        // The longest path from a root is the column.
        for name in order {
            for target in forward[name] ?? [] { rank[target] = max(rank[target] ?? 0, (rank[name] ?? 0) + 1) }
        }
        var columns = Array(repeating: [String](), count: (rank.values.max() ?? 0) + 1)
        for name in names { columns[rank[name] ?? 0].append(name) }

        // Order each column by the average position of its users, which removes most crossings.
        var users: [String: [String]] = [:], row: [String: Double] = [:]
        for (source, targets) in forward { for target in targets { users[target, default: []].append(source) } }
        for index in columns.indices {
            if index > 0 {
                let weights = Dictionary(uniqueKeysWithValues: columns[index].map { name in
                    let rows = (users[name] ?? []).compactMap { row[$0] }.sorted()
                    return (name, rows.isEmpty ? 1 : rows.reduce(0, +) / Double(rows.count))
                })
                columns[index].sort { (weights[$0]!, $0) < (weights[$1]!, $1) }
            }
            for (position, name) in columns[index].enumerated() { row[name] = Double(position) / Double(columns[index].count) }
        }
        return (columns, cycles)
    }
}

/// Notes the user writes on files and folders, saved inside the git directory.
enum CodemapNotes {
    private static func file(_ gitDirectory: URL) -> URL { gitDirectory.appendingPathComponent("votkraken-notes.json") }

    static func load(_ gitDirectory: URL) -> [String: String] {
        SavedFile.load(file(gitDirectory)) ?? [:]
    }

    static func save(_ notes: [String: String], in gitDirectory: URL) throws {
        try SavedFile.save(notes, to: file(gitDirectory))
    }
}
