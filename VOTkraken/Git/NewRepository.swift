import Foundation

/// A folder about to become a repository, and the files to start with. Nothing that already exists is touched.
struct NewRepository: Identifiable, Equatable, Sendable {
    let folder: URL
    var branch = "main"
    var summary = ""
    var addsReadme = true
    var ignores: IgnoreTemplate?
    var license: License?
    /// Name in the licence.
    var author = ""
    var commits = true

    var id: URL { folder }
    var name: String { folder.lastPathComponent }

    enum License: String, CaseIterable, Sendable { case mit = "MIT" }

    enum IgnoreTemplate: String, CaseIterable, Sendable {
        case basic, swift, node, python, java, rust, go

        var title: String {
            switch self {
            case .basic: tr("Básico")
            case .swift: "Swift / Xcode"
            case .node: "Node / Web"
            case .python: "Python"
            case .java: "Java / Kotlin"
            case .rust: "Rust"
            case .go: "Go"
            }
        }

        var text: String {
            let lines: [String] = switch self {
            case .basic: []
            case .swift: ["xcuserdata/", "DerivedData/", "build/", ".build/", ".swiftpm/", "*.xcresult"]
            case .node: ["node_modules/", "dist/", "build/", "coverage/", ".next/", ".cache/", "npm-debug.log*"]
            case .python: ["__pycache__/", "*.py[cod]", ".venv/", "venv/", "*.egg-info/", "dist/", "build/", ".pytest_cache/"]
            case .java: ["*.class", "target/", "build/", ".gradle/", "out/", ".idea/", "*.iml"]
            case .rust: ["target/"]
            case .go: ["bin/", "*.test", "*.out"]
            }
            // Keys and passwords usually live here, and once in the history they are hard to take out.
            return ([".DS_Store", ".env", ".env.local"] + lines).map { $0 + "\n" }.joined()
        }

        /// Guesses from what the folder already has.
        static func suited(to names: [String]) -> IgnoreTemplate {
            func has(_ options: String...) -> Bool { options.contains(where: names.contains) }
            func hasFile(_ ending: String) -> Bool { names.contains { $0.hasSuffix(ending) } }
            if has("Package.swift") || hasFile(".xcodeproj") || hasFile(".xcworkspace") { return .swift }
            if has("Cargo.toml") { return .rust }
            if has("go.mod") { return .go }
            if has("pom.xml", "build.gradle", "build.gradle.kts") { return .java }
            if has("package.json") { return .node }
            if has("pyproject.toml", "requirements.txt", "setup.py") || hasFile(".py") { return .python }
            return .basic
        }
    }

    /// What the folder already has of what we offer.
    struct Existing: Equatable, Sendable {
        var readme = false, ignore = false, license = false
        /// The folder is the root of a repository.
        var isRepository = false
        /// The repository this folder is inside of.
        var parent: URL?
    }

    static func names(in folder: URL) -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    }

    static func existing(in folder: URL) async -> Existing {
        let names = names(in: folder).map { $0.lowercased() }
        var result = Existing()
        result.readme = names.contains { $0 == "readme" || $0.hasPrefix("readme.") }
        result.ignore = names.contains(".gitignore")
        result.license = names.contains { ["license", "licence", "copying"].contains(($0 as NSString).deletingPathExtension) }
        if let root = try? await GitClient.open(folder).root {
            if root.resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path { result.isRepository = true } else { result.parent = root }
        }
        return result
    }

    /// As configured, for a folder that is not a repository yet.
    static func suggestion(for folder: URL) async -> NewRepository {
        func config(_ key: String) async -> String? {
            (try? await GitRunner.run(["config", "--get", key], in: folder).trimmedString).flatMap { $0.isEmpty ? nil : $0 }
        }
        var result = NewRepository(folder: folder)
        result.branch = await config("init.defaultBranch") ?? "main"
        result.author = await config("user.name") ?? ""
        result.ignores = .suited(to: names(in: folder))
        return result
    }

    func files(year: Int = Calendar(identifier: .gregorian).component(.year, from: .now)) -> [(name: String, text: String)] {
        var files: [(String, String)] = []
        if addsReadme {
            let summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            files.append(("README.md", "# \(name)\n" + (summary.isEmpty ? "" : "\n\(summary)\n")))
        }
        if let ignores { files.append((".gitignore", ignores.text)) }
        if license == .mit { files.append(("LICENSE", Self.mit(year: year, author: author.trimmingCharacters(in: .whitespaces)))) }
        return files
    }

    func create() async throws {
        try await GitRunner.run(["init", "-b", branch.trimmingCharacters(in: .whitespaces)], in: folder)
        var written: [String] = []
        for file in files() {
            do {
                try Data(file.text.utf8).write(to: folder.appendingPathComponent(file.name), options: .withoutOverwriting)
                written.append(file.name)
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        guard commits, !written.isEmpty else { return }
        // Only what we wrote: what the user already had is theirs to review.
        try await GitRunner.run(["add", "-f", "--"] + written, in: folder)
        try await GitRunner.run(["commit", "-F", "-"], in: folder, input: Data(tr("Primer commit").utf8))
    }

    private static func mit(year: Int, author: String) -> String {
        """
        MIT License

        Copyright (c) \(year) \(author)

        Permission is hereby granted, free of charge, to any person obtaining a copy
        of this software and associated documentation files (the "Software"), to deal
        in the Software without restriction, including without limitation the rights
        to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
        copies of the Software, and to permit persons to whom the Software is
        furnished to do so, subject to the following conditions:

        The above copyright notice and this permission notice shall be included in all
        copies or substantial portions of the Software.

        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
        IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
        FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
        AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
        LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
        OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
        SOFTWARE.

        """
    }
}
