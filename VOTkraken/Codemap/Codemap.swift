import Foundation

struct CodemapFile: Identifiable, Hashable, Sendable {
    let path: String
    let size: Int
    /// Commits that touched the file in the analysed period.
    let activity: Int
    /// Files this one refers to, and the reverse.
    var dependencies: [String] = []
    var dependents: [String] = []
    var id: String { path }
}

/// The tracked files of a repository with their weight, activity and relations.
struct Codemap: Sendable {
    static let activityDays = 90
    let files: [String: CodemapFile]
    let maxActivity: Int

    static func build(_ client: GitClient) async throws -> Codemap {
        async let pathsTask = client.trackedFiles()
        async let activityTask = client.fileActivity(days: activityDays)
        let (paths, activity) = try await (pathsTask, activityTask)
        var sizes: [String: Int] = [:], sources: [String: Data] = [:]
        for path in paths {
            try Task.checkCancellation()
            let url = client.root.appendingPathComponent(path)
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true, let size = values.fileSize else { continue }
            sizes[path] = size
            if size < 512_000, sources.count < 8000, DependencyAnalyzer.supports(path) {
                sources[path] = try? Data(contentsOf: url)
            }
        }
        return Codemap(sizes: sizes, activity: activity, dependencies: DependencyAnalyzer.analyze(sources))
    }

    init(sizes: [String: Int], activity: [String: Int], dependencies: [String: Set<String>]) {
        var files = Dictionary(uniqueKeysWithValues: sizes.map { path, size in
            (path, CodemapFile(path: path, size: size, activity: activity[path] ?? 0,
                               dependencies: (dependencies[path] ?? []).sorted()))
        })
        for (path, targets) in dependencies {
            for target in targets { files[target]?.dependents.append(path) }
        }
        for path in files.keys { files[path]!.dependents.sort() }
        self.files = files
        maxActivity = files.values.map(\.activity).max() ?? 0
    }

    /// The file tree below `directory` ("" for the root).
    func tree(at directory: String) -> CodemapNode {
        let prefix = directory.isEmpty ? "" : directory + "/"
        return Self.node(directory, files.values.filter { $0.path.hasPrefix(prefix) }, depth: prefix.count)
    }

    private static func node(_ path: String, _ files: [CodemapFile], depth: Int) -> CodemapNode {
        var children: [CodemapNode] = [], folders: [Substring: [CodemapFile]] = [:]
        for file in files {
            let rest = file.path.dropFirst(depth)
            if let slash = rest.firstIndex(of: "/") {
                folders[rest[..<slash], default: []].append(file)
            } else {
                // Empty files still deserve a visible tile.
                children.append(CodemapNode(path: file.path, weight: Double(max(file.size, 64)), children: []))
            }
        }
        for (name, files) in folders {
            children.append(node(path.isEmpty ? String(name) : "\(path)/\(name)", files, depth: depth + name.count + 1))
        }
        children.sort { ($0.weight, $1.path) > ($1.weight, $0.path) }
        return CodemapNode(path: path, weight: children.reduce(0) { $0 + $1.weight }, children: children)
    }
}

struct CodemapNode: Identifiable, Sendable {
    let path: String
    let weight: Double
    let children: [CodemapNode]
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    var isFolder: Bool { !children.isEmpty }
    /// Folders first, as file browsers do; `nil` for files so outlines show no arrow.
    var outline: [CodemapNode]? {
        isFolder ? children.sorted { ($0.isFolder ? 0 : 1, $0.path) < ($1.isFolder ? 0 : 1, $1.path) } : nil
    }
}

struct CodemapTile: Hashable, Sendable {
    let path: String
    let rect: CGRect
    let isFolder: Bool
}

/// Squarified treemap: area is proportional to weight and tiles stay close to square.
enum Treemap {
    static let headerHeight: CGFloat = 18

    /// Parents come before their children, so drawing in order nests them correctly.
    static func layout(_ root: CodemapNode, in rect: CGRect) -> [CodemapTile] {
        var tiles: [CodemapTile] = []
        place(root.children, in: rect, into: &tiles)
        return tiles
    }

    private static func place(_ nodes: [CodemapNode], in rect: CGRect, into tiles: inout [CodemapTile]) {
        for (node, frame) in zip(nodes, squarify(nodes.map(\.weight), in: rect)) {
            tiles.append(CodemapTile(path: node.path, rect: frame, isFolder: node.isFolder))
            guard node.isFolder, frame.width > 24, frame.height > headerHeight + 12 else { continue }
            var inner = frame.insetBy(dx: 2, dy: 2)
            inner.origin.y += headerHeight - 2
            inner.size.height -= headerHeight - 2
            place(node.children, in: inner, into: &tiles)
        }
    }

    /// `weights` must be sorted in descending order.
    static func squarify(_ weights: [Double], in rect: CGRect) -> [CGRect] {
        var total = weights.reduce(0, +)
        guard total > 0, rect.width > 0, rect.height > 0 else { return weights.map { _ in .zero } }
        var result: [CGRect] = [], free = rect, index = 0
        while index < weights.count {
            let scale = Double(free.width * free.height) / total
            let side = Double(min(free.width, free.height))
            var sum = 0.0, end = index, best = Double.infinity
            while end < weights.count {
                let newSum = sum + weights[end]
                let thickness = newSum * scale / side
                // Weights are sorted, so the extremes of the row are its first and last items.
                let lengths = [weights[index], weights[end]].map { $0 * scale / thickness }
                let worst = lengths.map { max($0 / thickness, thickness / $0) }.max()!
                if worst > best { break }
                best = worst; sum = newSum; end += 1
            }
            if end == index { sum = weights[index]; end += 1 } // Degenerate sizes.
            let thickness = CGFloat(sum * scale / side)
            var offset: CGFloat = 0
            for weight in weights[index..<end] {
                let length = CGFloat(weight / sum * side)
                result.append(free.width >= free.height
                    ? CGRect(x: free.minX, y: free.minY + offset, width: thickness, height: length)
                    : CGRect(x: free.minX + offset, y: free.minY, width: length, height: thickness))
                offset += length
            }
            if free.width >= free.height {
                free = CGRect(x: free.minX + thickness, y: free.minY, width: max(0, free.width - thickness), height: free.height)
            } else {
                free = CGRect(x: free.minX, y: free.minY + thickness, width: free.width, height: max(0, free.height - thickness))
            }
            total -= sum
            index = end
            if total <= 0 || free.width <= 0 || free.height <= 0 { break }
        }
        while result.count < weights.count { result.append(.zero) }
        return result
    }
}

/// Approximates relations between files without compiling: relative imports, plus references to
/// types that a single file declares. Names in comments count too, so treat it as a guide.
enum DependencyAnalyzer {
    private static let typed: Set<String> = ["swift", "kt", "java", "cs", "rs", "ts", "tsx", "dart"]
    private static let script: Set<String> = ["js", "jsx", "mjs", "cjs", "ts", "tsx", "css", "scss"]
    private static let native: Set<String> = ["c", "h", "cc", "cpp", "hpp", "m", "mm", "metal"]

    private static func fileExtension(_ path: String) -> String { (path as NSString).pathExtension.lowercased() }

    static func supports(_ path: String) -> Bool {
        let ext = fileExtension(path)
        return typed.contains(ext) || script.contains(ext) || native.contains(ext) || ext == "py"
    }

    static func analyze(_ sources: [String: Data]) -> [String: Set<String>] {
        let paths = Set(sources.keys)
        var result: [String: Set<String>] = [:]
        var declarations: [String: Set<String>] = [:], references: [String: Set<String>] = [:]

        for (path, data) in sources {
            let ext = fileExtension(path)
            if typed.contains(ext) {
                let (declared, used) = typeNames(data)
                for name in declared { declarations["\(ext):\(name)", default: []].insert(path) }
                references[path] = used
            }
            var found: Set<String> = []
            if script.contains(ext) || native.contains(ext) {
                found = Set(quotedImports(data).compactMap { resolve($0, from: path, in: paths) })
            } else if ext == "py" {
                found = Set(pythonImports(data).compactMap { resolvePython($0, from: path, in: paths) })
            }
            found.remove(path)
            if !found.isEmpty { result[path] = found }
        }
        for (path, names) in references {
            let ext = fileExtension(path)
            for name in names {
                // Ambiguous names say nothing about which file is meant.
                guard let owners = declarations["\(ext):\(name)"], owners.count == 1,
                      let owner = owners.first, owner != path else { continue }
                result[path, default: []].insert(owner)
            }
        }
        return result
    }

    private static let declarationKeywords: Set<String> = [
        "class", "struct", "enum", "protocol", "actor", "interface", "trait", "typealias", "type", "object", "record",
    ]

    private static func typeNames(_ data: Data) -> (declared: Set<String>, used: Set<String>) {
        var declared: Set<String> = [], used: Set<String> = []
        var word: [UInt8] = [], previous = ""
        func finish() {
            guard let first = word.first else { return }
            let text = String(decoding: word, as: UTF8.self)
            if (0x41...0x5a).contains(first) {
                if declarationKeywords.contains(previous) { declared.insert(text) }
                used.insert(text)
            }
            previous = text
            word.removeAll(keepingCapacity: true)
        }
        for byte in data {
            switch byte {
            case 0x30...0x39, 0x41...0x5a, 0x61...0x7a, 0x5f: word.append(byte)
            case 0x20, 0x09: finish()
            default:
                finish()
                previous = "" // A declaration keyword must be directly before the name.
            }
        }
        finish()
        return (declared, used)
    }

    /// `from './a'`, `require("./a")`, `import './a'`, `@use './a'`, `#include "a.h"`
    private static func quotedImports(_ data: Data) -> [String] {
        String(decoding: data, as: UTF8.self)
            .matches(of: /(?:\bfrom|\bimport|\brequire|\binclude|@use|@forward)\s*\(?\s*["']([^"'\n]+)["']/)
            .map { String($0.output.1) }
    }

    private static func resolve(_ name: String, from path: String, in paths: Set<String>) -> String? {
        let isNative = native.contains(fileExtension(path))
        guard isNative || name.hasPrefix(".") else { return nil }
        let base = normalize((path as NSString).deletingLastPathComponent + "/" + name)
        let candidates = [base] + ["ts", "tsx", "js", "jsx", "mjs", "css", "scss"].flatMap { ["\(base).\($0)", "\(base)/index.\($0)"] }
        if let match = candidates.first(where: paths.contains) { return match }
        guard isNative else { return nil }
        // Headers are often found through search paths.
        let matches = paths.filter { $0 == name || $0.hasSuffix("/" + name) }
        return matches.count == 1 ? matches.first : nil
    }

    private static func pythonImports(_ data: Data) -> [String] {
        String(decoding: data, as: UTF8.self).matches(of: /(?m)^\s*(?:from\s+([.\w]+)\s+import|import\s+([.\w]+))/)
            .compactMap { ($0.output.1 ?? $0.output.2).map(String.init) }
    }

    private static func resolvePython(_ module: String, from path: String, in paths: Set<String>) -> String? {
        let dots = module.prefix { $0 == "." }.count
        let tail = module.dropFirst(dots).replacingOccurrences(of: ".", with: "/")
        if dots > 0 {
            var folder = (path as NSString).deletingLastPathComponent
            for _ in 1..<max(dots, 1) { folder = (folder as NSString).deletingLastPathComponent }
            let base = normalize(folder + "/" + tail)
            return ["\(base).py", "\(base)/__init__.py"].first(where: paths.contains)
        }
        let matches = paths.filter { file in
            ["\(tail).py", "\(tail)/__init__.py"].contains { file == $0 || file.hasSuffix("/" + $0) }
        }
        return matches.count == 1 ? matches.first : nil
    }

    private static func normalize(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return parts.joined(separator: "/")
    }
}
