import Foundation

/// Two whole trees, from folders or from the repository, and what differs between them.
struct FolderComparison: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case folders(left: URL, right: URL)
        /// Resolved, because a branch may move while it is on screen.
        case revisions(left: String, right: String)
    }

    struct Entry: Identifiable, Equatable, Sendable {
        let path: String
        /// Another name on the left, only between revisions.
        var originalPath: String?
        /// `nil` when both are equal; `.added` when only the right has it and `.deleted` when only the left does.
        let kind: ChangeKind?
        var id: String { path }
    }

    let source: Source
    /// As the user knows them.
    let names: (left: String, right: String)
    let entries: [Entry]

    static func == (a: Self, b: Self) -> Bool { a.source == b.source && a.names == b.names && a.entries == b.entries }

    func count(_ kind: ChangeKind?) -> Int { entries.count { Self.group($0.kind) == kind } }

    /// Renames and changes of type are shown as changes.
    static func group(_ kind: ChangeKind?) -> ChangeKind? {
        switch kind {
        case nil, .added, .deleted: kind
        default: .modified
        }
    }

    func selection(of entry: Entry) -> FileSelection {
        switch source {
        case .revisions(let left, let right):
            return FileSelection(file: FileChange(path: entry.path, originalPath: entry.originalPath, kind: entry.kind ?? .modified), source: .range(base: left, head: right))
        case .folders(let left, let right):
            let nothing = URL(fileURLWithPath: "/dev/null")
            let old = entry.kind == .added ? nothing : left.appendingPathComponent(entry.path)
            let new = entry.kind == .deleted ? nothing : right.appendingPathComponent(entry.path)
            return FileSelection(file: FileChange(path: entry.kind == .deleted ? old.path : new.path, kind: entry.kind ?? .modified), source: .files(left: old, right: new))
        }
    }

    // MARK: Folders

    static func compare(_ left: URL, _ right: URL) async throws -> FolderComparison {
        async let old = files(in: left)
        async let new = files(in: right)
        let paths = try await old.union(new).sorted()
        let entries = try await Task.detached {
            try paths.map { path in
                try Task.checkCancellation()
                // Asked to the disk: what one of them ignores may be in the other's list.
                let a = left.appendingPathComponent(path), b = right.appendingPathComponent(path)
                return switch (size(a), size(b)) {
                case (nil, _): Entry(path: path, kind: .added)
                case (_, nil): Entry(path: path, kind: .deleted)
                case (let first, let second):
                    Entry(path: path, kind: first == second && FileManager.default.contentsEqual(atPath: a.path, andPath: b.path) ? nil : .modified)
                }
            }
        }.value
        func name(_ folder: URL) -> String { (folder.path as NSString).abbreviatingWithTildeInPath }
        return FolderComparison(source: .folders(left: left, right: right), names: (name(left), name(right)), entries: entries)
    }

    /// `nil` when it does not exist or is a folder.
    private static func size(_ file: URL) -> Int? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path), attributes[.type] as? FileAttributeType != .typeDirectory else { return nil }
        return attributes[.size] as? Int ?? 0
    }

    /// Without what git ignores, when it is a repository.
    private static func files(in folder: URL) async throws -> Set<String> {
        // Any folder can be compared, trusted or not, so its settings run nothing.
        if let output = try? await GitRunner.run(["-c", "core.fsmonitor=false", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], in: folder) {
            let paths = output.fields(separatedBy: 0).filter { !$0.isEmpty && size(folder.appendingPathComponent($0)) != nil }
            if !paths.isEmpty { return Set(paths) }
        }
        return try await Task.detached {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue,
                  let found = FileManager.default.enumerator(atPath: folder.path) else {
                throw GitError(command: "", message: tr("No se puede leer la carpeta «\(folder.lastPathComponent)»."))
            }
            var paths: Set<String> = []
            while let path = found.nextObject() as? String {
                try Task.checkCancellation()
                let name = (path as NSString).lastPathComponent
                if name == ".git" { found.skipDescendants(); continue }
                if name != ".DS_Store", found.fileAttributes?[.type] as? FileAttributeType != .typeDirectory { paths.insert(path) }
            }
            return paths
        }.value
    }
}

extension GitClient {
    func compareTrees(_ left: String, _ right: String) async throws -> FolderComparison {
        async let old = resolve(left)
        async let new = resolve(right)
        let (base, head) = try await (old, new)
        async let changed = changedFiles(from: base, to: head)
        async let all = tree(at: head)
        let files = try await changed, known = Set(files.map(\.path))
        let entries = files.map { FolderComparison.Entry(path: $0.path, originalPath: $0.originalPath, kind: $0.kind) }
            + (try await all).filter { !known.contains($0) }.map { FolderComparison.Entry(path: $0, kind: nil) }
        return FolderComparison(source: .revisions(left: base, right: head), names: (left, right), entries: entries)
    }
}
