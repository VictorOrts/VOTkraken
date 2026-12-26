import Foundation

/// What is being reviewed: everything `head` adds since it left `base`.
struct ReviewTarget: Hashable, Sendable {
    let title: String
    let baseName: String
    let headName: String
    let mergeBase: String
    let headHash: String
    var pullRequest: PullRequest?

    /// Stable across new commits, so comments survive them.
    var key: String { pullRequest.map { "pr-\($0.number)" } ?? "\(baseName)...\(headName)" }
    var source: DiffSource { .range(base: mergeBase, head: headHash) }
}

/// Progress of a review, saved inside the git directory.
struct ReviewDraft: Codable, Equatable, Sendable {
    var comments: [ReviewComment] = []
    var viewed: Set<String> = []
    /// "Viewed" marks only hold for the commit they were made on.
    var viewedHash = ""

    func markdown(for target: ReviewTarget) -> String {
        var lines = ["# Revisión: \(target.title)", "", "`\(target.baseName)` ← `\(target.headName)` (\(target.headHash.prefix(7)))"]
        for (path, comments) in Dictionary(grouping: comments, by: \.path).sorted(by: { $0.key < $1.key }) {
            lines += ["", "## `\(path)`", ""]
            for comment in comments.sorted(by: { $0.line < $1.line }) {
                let side = comment.side == .LEFT ? " (versión anterior)" : ""
                lines.append("- **Línea \(comment.line)**\(side): " + comment.body.replacingOccurrences(of: "\n", with: "\n  "))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

enum ReviewStorage {
    private static func file(_ gitDirectory: URL) -> URL {
        gitDirectory.appendingPathComponent("votkraken-reviews.json")
    }

    static func load(_ gitDirectory: URL) -> [String: ReviewDraft] {
        guard let data = try? Data(contentsOf: file(gitDirectory)) else { return [:] }
        return (try? JSONDecoder().decode([String: ReviewDraft].self, from: data)) ?? [:]
    }

    static func save(_ draft: ReviewDraft, key: String, in gitDirectory: URL) throws {
        var all = load(gitDirectory)
        all[key] = draft == ReviewDraft(viewedHash: draft.viewedHash) ? nil : draft
        try JSONEncoder().encode(all).write(to: file(gitDirectory), options: .atomic)
    }
}
