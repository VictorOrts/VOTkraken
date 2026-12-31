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
    /// Neither documents, settings nor images: what a map of the program is about.
    var isCode: Bool { [.logic, .interface, .tests].contains(FileCategory(path: path)) }
}

/// The files of a repository with their weight, activity and relations.
struct Codemap: Sendable {
    static let activityDays = 90
    /// Another one each time it is analysed.
    let id = UUID()
    let files: [String: CodemapFile]
    let maxActivity: Int

    static func build(_ client: GitClient) async throws -> Codemap {
        async let pathsTask = client.projectFiles()
        async let activityTask = client.fileActivity(days: activityDays)
        let (paths, activity) = try await (pathsTask, activityTask)
        var sizes: [String: Int] = [:], sources: [String] = []
        for path in paths {
            try Task.checkCancellation()
            let url = client.root.appendingPathComponent(path)
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                  values.isRegularFile == true, let size = values.fileSize else { continue }
            sizes[path] = size
            if size < 512_000, sources.count < 40_000, DependencyAnalyzer.supports(path) { sources.append(path) }
        }
        let root = client.root
        let dependencies = await DependencyAnalyzer.analyze(sources) { try? Data(contentsOf: root.appendingPathComponent($0)) }
        try Task.checkCancellation()
        return Codemap(sizes: sizes, activity: activity, dependencies: dependencies)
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
    func tree(at directory: String, codeOnly: Bool = false) -> CodemapNode {
        let inside = files(in: directory), code = codeOnly ? inside.filter(\.isCode) : inside
        // A folder of documents alone is still worth showing.
        return Self.node(directory, code.isEmpty ? inside : code, depth: directory.isEmpty ? 0 : directory.count + 1)
    }

    /// Every file below a folder, or the file itself.
    func files(in path: String) -> [CodemapFile] {
        if let file = files[path] { return [file] }
        return path.isEmpty ? Array(files.values) : files.values.filter { $0.path.hasPrefix(path + "/") }
    }

    /// Files outside `path` that its contents use directly, and the reverse.
    func relations(of path: String) -> (uses: [String], usedBy: [String]) {
        let inside = files(in: path), own = Set(inside.map(\.path))
        return (Set(inside.flatMap(\.dependencies)).subtracting(own).sorted(), Set(inside.flatMap(\.dependents)).subtracting(own).sorted())
    }

    /// Everything that a change here could reach, step by step through the files that use it.
    func affected(by path: String) -> Set<String> {
        let own = Set(files(in: path).map(\.path))
        var reached = own, pending = Array(own)
        while let next = pending.popLast() {
            for user in files[next]?.dependents ?? [] where reached.insert(user).inserted { pending.append(user) }
        }
        return reached.subtracting(own)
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
/// types that a single file declares at its top level. It does not resolve scopes, so treat it as a guide.
enum DependencyAnalyzer {
    private static let typed: Set<String> = ["swift", "kt", "java", "cs", "rs", "dart"]
    private static let script: Set<String> = ["js", "jsx", "mjs", "cjs", "ts", "tsx", "css", "scss"]
    private static let native: Set<String> = ["c", "h", "cc", "cpp", "hpp", "m", "mm", "metal"]

    private static func fileExtension(_ path: String) -> String { (path as NSString).pathExtension.lowercased() }

    static func supports(_ path: String) -> Bool {
        let ext = fileExtension(path)
        return typed.contains(ext) || script.contains(ext) || native.contains(ext) || ext == "py"
    }

    /// The files by name, to find the ones that are named without their folder. Comparing with every path
    /// would take minutes in a project with thousands of headers.
    private struct Paths {
        let all: Set<String>
        let byName: [Substring: [String]]

        init(_ paths: some Sequence<String>) {
            all = Set(paths)
            byName = Dictionary(grouping: all) { $0[($0.lastIndex(of: "/").map($0.index(after:)) ?? $0.startIndex)...] }
        }

        func contains(_ path: String) -> Bool { all.contains(path) }

        /// The only path that is, or ends in, one of these.
        func only(endingIn tails: String...) -> String? {
            let matches = tails.flatMap { tail in
                let name = tail[(tail.lastIndex(of: "/").map(tail.index(after:)) ?? tail.startIndex)...]
                return (byName[name] ?? []).filter { $0 == tail || $0.hasSuffix("/" + tail) }
            }
            return matches.count == 1 ? matches[0] : nil
        }
    }

    /// What one file says on its own.
    private struct Scan: Sendable {
        let path: String
        var declared: Set<String> = [], used: Set<String> = [], imports: Set<String> = []
    }

    private static func scan(_ path: String, _ data: Data) -> Scan {
        let ext = fileExtension(path)
        var scan = Scan(path: path)
        if typed.contains(ext) { (scan.declared, scan.used) = typeNames(data, topLevelIndent: ext == "cs" ? 4 : 0) }
        if script.contains(ext) || native.contains(ext) { scan.imports = Set(quotedImports(data)) }
        if ext == "py" { scan.imports = Set(pythonImports(data)) }
        return scan
    }

    /// Reads the files in several groups at the same time, and keeps none of them in memory.
    private static func scan(_ files: [String], _ read: @escaping @Sendable (String) -> Data?) async -> [Scan] {
        let size = max(files.count / (ProcessInfo.processInfo.activeProcessorCount * 4), 16)
        return await withTaskGroup(of: [Scan].self) { group in
            for start in stride(from: 0, to: files.count, by: size) {
                let part = files[start..<min(start + size, files.count)]
                group.addTask { part.compactMap { path in Task.isCancelled ? nil : read(path).map { scan(path, $0) } } }
            }
            return await group.reduce(into: []) { $0 += $1 }
        }
    }

    static func analyze(_ sources: [String: Data]) async -> [String: Set<String>] {
        await analyze(Array(sources.keys)) { sources[$0] }
    }

    static func analyze(_ files: [String], read: @escaping @Sendable (String) -> Data?) async -> [String: Set<String>] {
        let paths = Paths(files)
        var result: [String: Set<String>] = [:]
        var declarations: [String: Set<String>] = [:], references: [String: Set<String>] = [:]

        for file in await scan(files, read) {
            let path = file.path, ext = fileExtension(path)
            for name in file.declared { declarations["\(ext):\(name)", default: []].insert(path) }
            references[path] = file.used
            var found = Set(file.imports.compactMap {
                ext == "py" ? resolvePython($0, from: path, in: paths) : resolve($0, from: path, in: paths)
            })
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

    /// Skips comments and strings. Nested and private types are left out: other files cannot name them on their own,
    /// and they often share a name with something from the system.
    private static func typeNames(_ data: Data, topLevelIndent: Int) -> (declared: Set<String>, used: Set<String>) {
        /// A string interrupted by an interpolation, whose contents are code.
        struct Interpolation { let isMultiline: Bool; var depth = 1 }
        let bytes = [UInt8](data), quote = UInt8(ascii: "\""), slash = UInt8(ascii: "/"), star = UInt8(ascii: "*")
        var declared: Set<String> = [], used: Set<String> = []
        var word: [UInt8] = [], previous = "", indent = 0, isLineStart = true, isPrivate = false
        var isString = false, isMultiline = false, interpolations: [Interpolation] = []

        func finish() {
            guard let first = word.first else { return }
            let text = String(decoding: word, as: UTF8.self)
            if (0x41...0x5a).contains(first) {
                if declarationKeywords.contains(previous), indent <= topLevelIndent, !isPrivate { declared.insert(text) }
                used.insert(text)
            } else if text == "private" || text == "fileprivate" {
                isPrivate = true
            }
            previous = text
            word.removeAll(keepingCapacity: true)
        }
        func isTriple(_ index: Int) -> Bool { index + 2 < bytes.count && bytes[index + 1] == quote && bytes[index + 2] == quote }

        var index = 0
        while index < bytes.count {
            let byte = bytes[index], next = index + 1 < bytes.count ? bytes[index + 1] : 0
            index += 1
            if byte == 0x0a {
                finish()
                (previous, indent, isLineStart, isPrivate) = ("", 0, true, false)
                // Ordinary strings end with their line, which also recovers from quotes misread before.
                if !isMultiline { isString = false }
                if interpolations.last?.isMultiline == false { interpolations = [] }
                continue
            }
            if isString {
                if byte == UInt8(ascii: "\\") {
                    if next == UInt8(ascii: "(") {
                        interpolations.append(Interpolation(isMultiline: isMultiline))
                        (isString, isMultiline) = (false, false)
                    }
                    index += 1
                } else if byte == quote, !isMultiline {
                    isString = false
                } else if byte == quote, isTriple(index - 1) {
                    (isString, isMultiline) = (false, false)
                    index += 2
                }
                continue
            }
            switch byte {
            case 0x30...0x39, 0x41...0x5a, 0x61...0x7a, 0x5f:
                word.append(byte)
                isLineStart = false
                continue
            case 0x20, 0x09:
                finish()
                if isLineStart { indent += byte == 0x09 ? 4 : 1 }
                continue
            default:
                finish()
                previous = "" // A declaration keyword must be directly before the name.
                isLineStart = false
            }
            if byte == slash, next == slash {
                while index < bytes.count, bytes[index] != 0x0a { index += 1 }
            } else if byte == slash, next == star {
                index += 1
                while index + 1 < bytes.count, !(bytes[index] == star && bytes[index + 1] == slash) { index += 1 }
                index += 2
            } else if byte == quote {
                isMultiline = isTriple(index - 1)
                isString = true
                if isMultiline { index += 2 }
            } else if !interpolations.isEmpty, byte == UInt8(ascii: "(") {
                interpolations[interpolations.count - 1].depth += 1
            } else if !interpolations.isEmpty, byte == UInt8(ascii: ")") {
                interpolations[interpolations.count - 1].depth -= 1
                if let last = interpolations.last, last.depth == 0 {
                    interpolations.removeLast()
                    (isString, isMultiline) = (true, last.isMultiline)
                }
            }
        }
        finish()
        return (declared, used)
    }

    private static func isWord(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x30...0x39, 0x41...0x5a, 0x61...0x7a, 0x5f, 0x80...: true
        default: false
        }
    }

    private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || (0x09...0x0d).contains(byte) }

    private static let importKeywords = ["from", "import", "require", "include", "@use", "@forward"].map { Array($0.utf8) }

    /// `from './a'`, `require("./a")`, `import './a'`, `@use './a'`, `#include "a.h"`, except in lines that are a comment.
    /// By hand and not with a regular expression, which took most of the time in projects with thousands of files.
    private static func quotedImports(_ data: Data) -> [String] {
        let bytes = [UInt8](data), quote = UInt8(ascii: "\""), apostrophe = UInt8(ascii: "'")
        var result: [String] = [], index = 0, isLineStart = true
        func skipSpaces(_ index: inout Int) { while index < bytes.count, isSpace(bytes[index]) { index += 1 } }

        while index < bytes.count {
            let byte = bytes[index]
            if isLineStart, byte == UInt8(ascii: "/"), index + 1 < bytes.count, bytes[index + 1] == byte {
                while index < bytes.count, bytes[index] != 0x0a { index += 1 }
                continue
            }
            if byte == 0x0a { isLineStart = true } else if !isSpace(byte) { isLineStart = false }
            // Hardly any byte starts one of the words.
            guard byte == 0x66 || byte == 0x69 || byte == 0x72 || byte == 0x40,
                  byte == 0x40 || index == 0 || !isWord(bytes[index - 1]),
                  let word = importKeywords.first(where: { bytes[index...].starts(with: $0) }) else { index += 1; continue }
            var end = index + word.count
            skipSpaces(&end)
            if end < bytes.count, bytes[end] == UInt8(ascii: "(") { end += 1; skipSpaces(&end) }
            guard end < bytes.count, bytes[end] == quote || bytes[end] == apostrophe else { index += word.count; continue }
            let start = end + 1
            end = start
            while end < bytes.count, bytes[end] != quote, bytes[end] != apostrophe, bytes[end] != 0x0a { end += 1 }
            if end > start, end < bytes.count, bytes[end] != 0x0a { result.append(String(decoding: bytes[start..<end], as: UTF8.self)) }
            index = end
        }
        return result
    }

    private static func resolve(_ name: String, from path: String, in paths: Paths) -> String? {
        let isNative = native.contains(fileExtension(path))
        let folder = (path as NSString).deletingLastPathComponent
        func find(_ base: String) -> String? {
            if paths.contains(base) { return base }
            if isNative { return nil }
            // TypeScript may name the compiled file: './a.js' for a.ts.
            let source = base.replacing(/\.(?:m|c)?jsx?$/, with: "")
            let types = ["ts", "tsx", "js", "jsx", "mjs", "css", "scss"]
            return (types.flatMap { ["\(base).\($0)", "\(base)/index.\($0)", "\(source).\($0)"] }).first(where: paths.contains)
        }
        if !isNative, let alias = name.prefixMatch(of: /[@~]\//) {
            // The usual aliases of a project's own sources, looked up from the closest folder.
            var ancestor = folder
            while true {
                for root in [ancestor, normalize(ancestor + "/src")] {
                    if let match = find(normalize(root + "/" + name[alias.range.upperBound...])) { return match }
                }
                if ancestor.isEmpty { return nil }
                ancestor = (ancestor as NSString).deletingLastPathComponent
            }
        }
        guard isNative || name.hasPrefix(".") else { return nil }
        if let match = find(normalize(folder + "/" + name)) { return match }
        guard isNative else { return nil }
        // Headers are often found through search paths.
        return paths.only(endingIn: name)
    }

    /// `import a.b` and `from .a import b`, at the start of a line.
    private static func pythonImports(_ data: Data) -> [String] {
        data.split(separator: 0x0a).compactMap { line in
            let words = line.split(maxSplits: 3, whereSeparator: isSpace)
            guard words.count >= 2 else { return nil }
            let isFrom = words[0].elementsEqual("from".utf8)
            guard isFrom ? words.count >= 3 && words[2].starts(with: "import".utf8) : words[0].elementsEqual("import".utf8) else { return nil }
            let name = words[1].prefix { isWord($0) || $0 == UInt8(ascii: ".") }
            guard !name.isEmpty, !isFrom || name.count == words[1].count else { return nil }
            return String(decoding: name, as: UTF8.self)
        }
    }

    private static func resolvePython(_ module: String, from path: String, in paths: Paths) -> String? {
        let dots = module.prefix { $0 == "." }.count
        let tail = module.dropFirst(dots).replacingOccurrences(of: ".", with: "/")
        if dots > 0 {
            var folder = (path as NSString).deletingLastPathComponent
            for _ in 1..<max(dots, 1) { folder = (folder as NSString).deletingLastPathComponent }
            let base = normalize(folder + "/" + tail)
            return ["\(base).py", "\(base)/__init__.py"].first(where: paths.contains)
        }
        return paths.only(endingIn: "\(tail).py", "\(tail)/__init__.py")
    }

    private static func normalize(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            if part == ".." { _ = parts.popLast() } else { parts.append(part) }
        }
        return parts.joined(separator: "/")
    }
}
