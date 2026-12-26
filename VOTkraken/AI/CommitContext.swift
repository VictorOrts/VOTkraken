import Foundation
import NaturalLanguage

/// What the model needs to know about the staged changes, cut to a size it can read.
struct CommitContext: Equatable, Sendable {
    struct File: Equatable, Sendable {
        enum Kind: String, Sendable { case added, deleted, renamed, modified }
        let path: String
        let kind: Kind
        let added: Int
        let removed: Int
        /// Changed lines with a little context. Empty when the contents say nothing to a reader.
        let lines: [Substring]
    }

    let files: [File]
    /// English name of the language to write in.
    let language: String
    /// The history uses prefixes such as `feat:` and `fix:`.
    let usesPrefixes: Bool

    init(patch: String, recentMessages: [String], fallbackLanguage: String = Locale.preferredLanguages.first ?? "en") {
        files = Self.files(in: patch)
        let titles = recentMessages.map { $0.prefix { $0 != "\n" } }
        let prefixed = titles.count { $0.prefixMatch(of: #/[a-z]+(?:\([^)]*\))?!?: /#) != nil }
        usesPrefixes = prefixed > 0 && prefixed * 2 >= titles.count
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(titles.joined(separator: ". "))
        // A couple of words are not enough to tell one language from another.
        let guess = titles.reduce(0) { $0 + $1.count } >= 40 ? recognizer.languageHypotheses(withMaximum: 1).first { $0.value > 0.6 }?.key.rawValue : nil
        let code = guess ?? fallbackLanguage
        language = Locale(identifier: "en").localizedString(forLanguageCode: code) ?? "English"
    }

    private init(files: [File], like other: CommitContext) {
        self.files = files
        (language, usesPrefixes) = (other.language, other.usesPrefixes)
    }

    /// Groups of neighbouring files to read one at a time, so that little is cut from each. Just one when everything fits.
    func parts(limit: Int, maximum: Int = 6) -> [CommitContext] {
        // One huge file is not worth more than one reading.
        func size(_ file: File) -> Int { min(file.lines.reduce(file.path.count * 2 + 40) { $0 + $1.count + 1 }, limit) }
        guard files.reduce(0, { $0 + size($1) }) > limit else { return [self] }
        // Documents say what changed in words, so they are read on their own.
        let documents = files.filter { Self.isDocument($0.path) && !$0.lines.isEmpty }
        let files = files.filter { !documents.contains($0) }
        guard !files.isEmpty else { return [self] }
        let total = files.reduce(0) { $0 + size($1) }
        let count = min((total + limit - 1) / limit, documents.isEmpty ? maximum : maximum - 1), share = total / count
        var groups: [[File]] = [[]], used = 0
        for file in files.sorted(by: { $0.path < $1.path }) {
            // A file goes where most of it falls.
            if used + size(file) / 2 > share * groups.count, groups.count < count, !groups[groups.count - 1].isEmpty { groups.append([]) }
            groups[groups.count - 1].append(file)
            used += size(file)
        }
        if !documents.isEmpty { groups.insert(documents, at: 0) }
        return groups.map { CommitContext(files: $0, like: self) }
    }

    /// "Sources/Git, Tests (8 files, +300 -20)"
    var heading: String {
        if files.allSatisfy({ Self.isDocument($0.path) }) { return "Documentation" }
        var folders: [String] = []
        for file in files {
            let folder = (file.path as NSString).deletingLastPathComponent
            if !folders.contains(folder) { folders.append(folder) }
        }
        let names = folders.prefix(3).map { $0.isEmpty ? "project root" : $0 }.joined(separator: ", ")
        return "\(names) (\(files.count) files, +\(files.reduce(0) { $0 + $1.added }) -\(files.reduce(0) { $0 + $1.removed }))"
    }

    /// A handful of lines needs a title and nothing else.
    var isSmall: Bool { files.reduce(0) { $0 + $1.added + $1.removed } <= 12 }

    // MARK: Reading the patch

    private static let noise: Set<String> = [
        "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "podfile.lock", "cargo.lock", "gemfile.lock", "composer.lock",
        "poetry.lock", "package.resolved", "go.sum", "project.pbxproj",
    ]

    /// Written by tools: their name is enough.
    static func isGenerated(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        return noise.contains(name) || name.contains(".min.") || ["xcstrings", "map", "snap", "svg", "xcscheme"].contains((name as NSString).pathExtension)
    }

    private static func isDocument(_ path: String) -> Bool {
        ["md", "txt", "rst", "adoc"].contains((path as NSString).pathExtension.lowercased())
    }

    /// Comments and declarations explain a change better than the code inside.
    private static func isTelling(_ line: Substring) -> Bool {
        let text = line.dropFirst().drop { $0 == " " || $0 == "\t" }
        if ["//", "#", "/*", "* ", "- ", "@@"].contains(where: text.hasPrefix) || line.hasPrefix("@@") { return true }
        return text.contains(/\b(?:func|function|class|struct|enum|protocol|interface|def|fn|type|trait|export|case)\s/)
    }

    static func files(in patch: String) -> [File] {
        var files: [File] = [], path = "", kind = File.Kind.modified, lines: [Substring] = [], added = 0, removed = 0, isBody = false
        func close() {
            guard !path.isEmpty else { return }
            files.append(File(path: path, kind: kind, added: added, removed: removed, lines: isGenerated(path) ? [] : lines))
        }
        for line in patch.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("diff --git ") {
                close()
                // "a/x b/x": both halves are the same unless it is a rename, which says so below.
                let names = line.dropFirst(11)
                path = String(names.suffix((names.count - 1) / 2).dropFirst(2))
                (kind, lines, added, removed, isBody) = (.modified, [], 0, 0, false)
            } else if line.hasPrefix("@@") {
                isBody = true
                // Git adds the function or type where the change is.
                // In a document it would be some unrelated sentence.
                if !isDocument(path), let range = line.range(of: " @@ ") { lines.append("@@ " + line[range.upperBound...]) }
            } else if isBody {
                if line.hasPrefix("+") { added += 1 } else if line.hasPrefix("-") { removed += 1 } else { continue }
                // A task still to do says what the commit does not have.
                if isDocument(path), line.contains(#/^[+-]\s*[-*+] \[ \]/#) { continue }
                if line.dropFirst().contains(where: { $0.isLetter }) { lines.append(line.prefix(160)) }
            } else if line.hasPrefix("new file") {
                kind = .added
            } else if line.hasPrefix("deleted file") {
                kind = .deleted
            } else if line.hasPrefix("rename to ") {
                (kind, path) = (.renamed, String(line.dropFirst(10)))
            }
        }
        close()
        return files
    }

    // MARK: Writing for the model

    /// Every file by name, and as much of the contents as fits, shared so that a big file does not hide the rest.
    func text(limit: Int) -> String {
        var result = "Changed files:\n"
        for file in files.prefix(60) { result += "- \(file.path) (\(file.kind.rawValue), +\(file.added) -\(file.removed))\n" }
        if files.count > 60 { result += "- and \(files.count - 60) more\n" }

        // Small files get all they need; the space they leave goes to the bigger ones.
        let withText = files.filter { !$0.lines.isEmpty }.sorted { ($0.added + $0.removed, $0.path) < ($1.added + $1.removed, $1.path) }
        var left = limit - result.count, pending = withText.count, blocks: [(file: File, text: String)] = []
        for file in withText {
            let share = left / pending
            pending -= 1
            guard share > 80 else { continue }
            var block = "\n### \(file.path)\n"
            let fits = file.lines.reduce(block.count) { $0 + $1.count + 1 } <= share
            for line in fits ? file.lines : file.lines.filter(Self.isTelling) {
                if block.count + line.count + 1 > share { break }
                block += line + "\n"
            }
            blocks.append((file, block))
            left -= block.count
        }
        // What comes first weighs more: documents say it in words, then new files, then the biggest changes.
        func rank(_ file: File) -> Int { Self.isDocument(file.path) ? 0 : file.kind == .added ? 1 : 2 }
        for block in blocks.sorted(by: { (rank($0.file), -$0.file.added, $0.file.path) < (rank($1.file), -$1.file.added, $1.file.path) }) {
            result += block.text
        }
        return result
    }
}
