import Foundation

/// What changed between two versions, as Markdown, taken from the titles of the commits.
enum ReleaseNotes {
    /// `titles` come newest first and without merges.
    static func markdown(version: String, titles: [String]) -> String {
        var features: [String] = [], fixes: [String] = [], others: [String] = [], seen: Set<String> = []
        for title in titles {
            let (kind, text) = read(title)
            guard !text.isEmpty, seen.insert(text).inserted else { continue }
            switch kind {
            case "feat": features.append(text)
            case "fix": fixes.append(text)
            default: others.append(text)
            }
        }
        let hasKinds = !features.isEmpty || !fixes.isEmpty
        var result = "## \(version)\n"
        for (heading, items) in [(tr("Novedades"), features), (tr("Correcciones"), fixes), (tr("Otros cambios"), others)] where !items.isEmpty {
            // A project that does not label its commits gets a plain list.
            if hasKinds { result += "\n### \(heading)\n" }
            result += "\n" + items.map { "- \($0)\n" }.joined()
        }
        return result
    }

    /// For the message of a tag, whose first line is the title and not a heading.
    static func tagMessage(version: String, titles: [String]) -> String {
        let notes = markdown(version: version, titles: titles)
        return version + "\n" + notes.drop { $0 != "\n" }.dropFirst()
    }

    /// Reads Conventional Commits: «feat(graph)!: text».
    private static func read(_ title: String) -> (kind: String, text: String) {
        guard let match = title.wholeMatch(of: #/(feat|fix|docs|style|refactor|perf|test|build|ci|chore|revert)(\([^)]*\))?!?: +(.+)/#) else { return ("", title) }
        let text = String(match.output.3)
        return (String(match.output.1), text.prefix(1).uppercased() + text.dropFirst())
    }
}

/// What an annotated tag says, besides the commit it points to.
struct TagMessage: Equatable, Sendable {
    let text: String
    let author: String
    let date: Date?
}

extension GitClient {
    /// `nil` when the tag is only a name for a commit.
    func message(of tag: Tag) async throws -> TagMessage? {
        let format = ["%(refname)", "%(objecttype)", "%(taggername)", "%(taggerdate:unix)", "%(contents:subject)", "%(contents:body)"].joined(separator: "%1f")
        // The pattern also brings "v1/beta" when asking for "v1", always later.
        let fields = try await GitRunner.run(["for-each-ref", "--count=1", "--format=\(format)", tag.fullRef], in: root).fields(separatedBy: 0x1f)
        guard fields.count == 6, fields[0] == tag.fullRef, fields[1] == "tag" else { return nil }
        return TagMessage(text: (fields[4] + "\n\n" + fields[5]).trimmingCharacters(in: .whitespacesAndNewlines), author: fields[2],
                          date: TimeInterval(fields[3]).map(Date.init(timeIntervalSince1970:)))
    }

    /// The versions `ref` comes after, nearest first. Tags on the same commit are the same version.
    func earlierTags(than ref: String) async throws -> [String] {
        func tags(_ filter: String) async throws -> [String] {
            try await GitRunner.run(["for-each-ref", "\(filter)=\(ref)", "--sort=-creatordate", "--format=%(refname:strip=2)", "refs/tags"], in: root)
                .fields(separatedBy: 0x0a).filter { !$0.isEmpty }
        }
        let same = Set(try await tags("--points-at"))
        let earlier = try await tags("--merged").filter { !same.contains($0) }
        // The date says little when several tags are made the same day; git knows which one is nearest.
        let exclusions = same.map { "--exclude=\($0)" }
        guard !earlier.isEmpty,
              let nearest = try? await GitRunner.run(["describe", "--tags", "--abbrev=0"] + exclusions + [ref], in: root).trimmedString else { return earlier }
        return [nearest] + earlier.filter { $0 != nearest }
    }

    /// Titles of the commits in `ref` that `tag` does not have, newest first and without merges.
    func titles(from tag: String?, to ref: String) async throws -> [String] {
        let range = tag.map { ["refs/tags/\($0)..\(ref)"] } ?? [ref]
        return try await GitRunner.run(["log", "-z", "--no-merges", "--format=%s"] + range + ["--"], in: root)
            .fields(separatedBy: 0).filter { !$0.isEmpty }
    }
}
