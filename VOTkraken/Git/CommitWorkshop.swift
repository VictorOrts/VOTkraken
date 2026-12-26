import Foundation

/// A file of a commit that is being split, with the changes that can go to either half.
struct SplitFile: Identifiable, Equatable, Sendable {
    struct Entry: Equatable, Sendable { let mode: String, hash: String }

    let change: FileChange
    let old: Entry
    let new: Entry
    /// `nil` when it can only go whole: binaries, renames, new and deleted files.
    let diff: FileDiff?
    let comparison: Comparison?
    var id: String { change.path }
    var pieces: Int { comparison?.blocks.count ?? 1 }
}

/// What will come out of a list of steps.
struct RebaseResult: Identifiable, Equatable {
    let parts: [RebaseStep]
    let title: String
    /// Keeps its hash, because nothing before it changes either.
    let isUntouched: Bool
    var id: String { parts[0].id }

    static func of(_ steps: [RebaseStep], original: [RebaseStep]) -> [RebaseResult] {
        let untouched = untouchedCount(steps, original: original)
        var groups: [(parts: [RebaseStep], start: Int)] = []
        for (index, step) in steps.enumerated() {
            switch step.action {
            case .drop: break
            case .squash, .fixup: if groups.isEmpty { groups.append(([step], index)) } else { groups[groups.count - 1].parts.append(step) }
            case .pick, .reword: groups.append(([step], index))
            }
        }
        return groups.map { group in
            let first = group.parts[0]
            let title = first.action == .reword ? CommitText(first.message).title : first.commit.subject
            return RebaseResult(parts: group.parts, title: title, isUntouched: group.start + group.parts.count <= untouched)
        }
    }

    /// How many commits, from the oldest, stay exactly as they are.
    static func untouchedCount(_ steps: [RebaseStep], original: [RebaseStep]) -> Int {
        zip(steps, original).prefix { $0.commit.hash == $1.commit.hash && $0.action == .pick }.count
    }
}

/// What would happen, found out without touching anything.
enum RebaseForecast: Equatable, Sendable {
    case conflict(PickConflict)
    /// Whether the files end up exactly as they are now.
    case clean(keepsFiles: Bool)
}

extension GitClient {
    /// `nil` when it cannot be known beforehand.
    func forecast(_ steps: [RebaseStep], originalFirst: Commit) async throws -> RebaseForecast? {
        var commits = steps.filter { $0.action != .drop }.map(\.commit)
        let base: String
        if let parent = originalFirst.parents.first {
            base = parent
        } else {
            // From the very first commit: whatever has a parent cannot be simulated over nothing.
            guard let first = commits.first, first.parents.isEmpty else { return nil }
            base = first.hash
            commits.removeFirst()
        }
        guard commits.count <= 100, commits.allSatisfy({ !$0.parents.isEmpty }) else { return nil }
        let (conflict, tip) = try await simulate(picking: commits, onto: base)
        if let conflict { return .conflict(conflict) }
        async let after = run("rev-parse", "\(tip)^{tree}")
        async let now = run("rev-parse", "HEAD^{tree}")
        let trees = try await (after, now)
        return .clean(keepsFiles: trees.0 == trees.1)
    }

    func splitFiles(of commit: Commit) async throws -> [SplitFile] {
        let fields = try await run("diff-tree", "--root", "--no-commit-id", "-r", "-M", "--raw", "--no-abbrev", "-z", commit.hash).fields(separatedBy: 0)
        var files: [SplitFile] = [], index = 0
        // :<old mode> <new mode> <old hash> <new hash> <status> NUL <path> NUL [<new path> NUL]
        while index + 1 < fields.count {
            let info = fields[index].dropFirst().split(separator: " ").map(String.init)
            guard fields[index].hasPrefix(":"), info.count == 5 else { break }
            let isRename = info[4].hasPrefix("R"), path = fields[index + (isRename ? 2 : 1)]
            let kind: ChangeKind = switch info[4].prefix(1) { case "A": .added; case "D": .deleted; case "R": .renamed; case "T": .typeChanged; default: .modified }
            let change = FileChange(path: path, originalPath: isRename ? fields[index + 1] : nil, kind: kind)
            let old = SplitFile.Entry(mode: info[0], hash: info[2]), new = SplitFile.Entry(mode: info[1], hash: info[3])
            index += isRename ? 3 : 2
            // Reading each one takes a process; with this many nobody chooses lines.
            guard kind == .modified, old.mode.hasPrefix("100"), files.count < 200,
                  let (diff, comparison) = try? await wholeDiff(FileSelection(file: change, source: .commit(commit.hash)), ignoresWhitespace: false),
                  comparison.blocks.count > 1, try await isExact(comparison, diff, old, new) else {
                files.append(SplitFile(change: change, old: old, new: new, diff: nil, comparison: nil))
                continue
            }
            files.append(SplitFile(change: change, old: old, new: new, diff: diff, comparison: comparison))
        }
        return files
    }

    /// Only offers to choose blocks when each version can be put together again byte by byte.
    private func isExact(_ comparison: Comparison, _ diff: FileDiff, _ old: SplitFile.Entry, _ new: SplitFile.Entry) async throws -> Bool {
        async let before = run("cat-file", "blob", old.hash)
        async let after = run("cat-file", "blob", new.hash)
        let blobs = try await (before, after)
        let left = Dictionary(uniqueKeysWithValues: comparison.blocks.map { ($0.id, MergeChoice.onlyLeft) })
        return comparison.merged(diff, left) == blobs.0 && comparison.merged(diff, [:]) == blobs.1
    }

    /// Makes two commits that together are the same as this one. They stay loose: no branch, file or index changes
    /// until the rebase uses them, and git cleans them up if it never does.
    func split(_ step: RebaseStep, files: [SplitFile], first: [String: Set<Int>], messages: (first: String, second: String)) async throws -> [RebaseStep] {
        let commit = step.commit
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("votkraken-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let index = ["GIT_INDEX_FILE": folder.appendingPathComponent("index").path]

        var removed = Data(), added = Data()
        func remove(_ path: String, _ entry: SplitFile.Entry) { removed += Data("0 \(String(repeating: "0", count: entry.hash.count))\t\(path)\0".utf8) }
        func add(_ path: String, _ mode: String, _ hash: String) { added += Data("\(mode) \(hash)\t\(path)\0".utf8) }
        for file in files {
            let chosen = first[file.id] ?? []
            if chosen.isEmpty { continue }
            if chosen.count == file.pieces {
                if let original = file.change.originalPath { remove(original, file.old) }
                if file.change.kind == .deleted { remove(file.change.path, file.old) } else { add(file.change.path, file.new.mode, file.new.hash) }
            } else if let diff = file.diff, let comparison = file.comparison {
                let choices = Dictionary(uniqueKeysWithValues: comparison.blocks.map { ($0.id, chosen.contains($0.id) ? MergeChoice() : .onlyLeft) })
                let blob = try await run("hash-object", "-w", "--stdin", input: comparison.merged(diff, choices)).trimmedString
                add(file.change.path, file.old.mode, blob)
            }
        }
        try await GitRunner.run(["read-tree", commit.parents.first ?? "--empty"], in: root, extraEnvironment: index)
        // First what goes away: a folder may take the name of a file.
        try await GitRunner.run(["update-index", "-z", "--index-info"], in: root, input: removed + added, extraEnvironment: index)
        let tree = try await GitRunner.run(["write-tree"], in: root, extraEnvironment: index).trimmedString
        let whole = try await run("rev-parse", "\(commit.hash)^{tree}").trimmedString
        let before = if let parent = commit.parents.first { try await run("rev-parse", "\(parent)^{tree}").trimmedString } else { "" }
        guard !added.isEmpty || !removed.isEmpty, tree != whole, tree != before else {
            throw GitError(command: "", message: tr("Cada parte necesita al menos un cambio."))
        }

        let author = try await run("log", "-1", "--format=%an%x00%ae%x00%ad", "--date=raw", commit.hash).trimmedString.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        let environment = author.count == 3 ? ["GIT_AUTHOR_NAME": author[0], "GIT_AUTHOR_EMAIL": author[1], "GIT_AUTHOR_DATE": "@" + author[2]] : [:]
        let signs = (try? await run("config", "--type=bool", "commit.gpgsign").trimmedString) == "true"
        func make(_ tree: String, _ parent: String?, _ message: String, carriesRefs: Bool) async throws -> RebaseStep {
            let hash = try await GitRunner.run(["commit-tree", tree] + (parent.map { ["-p", $0] } ?? []) + (signs ? ["-S"] : []) + ["-F", "-"], in: root,
                                               input: Data((message.trimmingCharacters(in: .whitespacesAndNewlines) + "\n").utf8), extraEnvironment: environment).trimmedString
            guard let made = GitParser.commits(try await run("log", "-z", "-n", "1", "--format=\(GitParser.logFormat)", hash)).first else {
                throw GitError(command: "git commit-tree", message: hash)
            }
            return RebaseStep(commit: made, message: message, origin: step.origin, carriesRefs: carriesRefs)
        }
        let one = try await make(tree, commit.parents.first, messages.first, carriesRefs: false)
        return [one, try await make(whole, one.commit.hash, messages.second, carriesRefs: step.carriesRefs)]
    }
}
