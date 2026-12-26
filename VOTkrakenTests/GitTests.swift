import Foundation
import Testing
@testable import VOTkraken

private func commit(_ hash: String, _ parents: String...) -> Commit {
    Commit(hash: hash, parents: parents, author: "A", email: "", date: .now, subject: hash)
}

@Suite struct GraphLayoutTests {
    @Test func linearHistoryStaysInOneLane() {
        let graph = GraphLayout([commit("c", "b"), commit("b", "a"), commit("a")])
        #expect(graph.laneCount == 1)
        #expect(graph.rows.map(\.lane) == [0, 0, 0])
        #expect(graph.rows[2].bottom.isEmpty)
    }

    @Test func mergeOpensAndClosesALane() {
        let graph = GraphLayout([commit("m", "b", "f"), commit("f", "a"), commit("b", "a"), commit("a")])
        #expect(graph.laneCount == 2)
        #expect(graph.rows.map(\.lane) == [0, 1, 0, 0])
        #expect(Set(graph.rows[0].bottom.map(\.to)) == [0, 1])
        // Both lanes converge on the common ancestor.
        #expect(graph.rows[3].top.map(\.to) == [0, 0])
    }

    /// Every line leaving a row must continue in the next one.
    @Test func edgesAreContinuousBetweenRows() {
        let graph = GraphLayout([
            commit("WIP", "d"), commit("x", "m"), commit("m", "d", "f", "g"), commit("g", "f"),
            commit("d", "c"), commit("f", "c"), commit("o", "c"), commit("c"), commit("z"),
        ])
        for (row, next) in zip(graph.rows, graph.rows.dropFirst()) {
            #expect(Set(row.bottom.map(\.to)) == Set(next.top.map(\.from)))
        }
    }
}

@Suite struct ParserTests {
    @Test func statusHandlesRenamesSpacesAndConflicts() {
        let h = String(repeating: "0", count: 40)
        let records = [
            "# branch.oid (initial)", "# branch.head main",
            "1 MM N... 100644 100644 100644 \(h) \(h) con espacio.txt",
            "2 R. N... 100644 100644 100644 \(h) \(h) R100 nuevo.txt", "viejo.txt",
            "u UU N... 100644 100644 100644 100644 \(h) \(h) \(h) choque.txt", "? otro archivo",
        ]
        let status = GitParser.status(Data(records.joined(separator: "\0").utf8) + [0])
        #expect(status.headHash == nil)
        #expect(status.branch == "main")
        #expect(status.staged.map(\.path) == ["con espacio.txt", "nuevo.txt"])
        #expect(status.staged[1].originalPath == "viejo.txt")
        #expect(status.unstaged.map(\.kind) == [.modified, .conflicted, .untracked])
        #expect(status.hasConflicts)
    }

    @Test func diffDoesNotConfuseContentWithHeaders() {
        let diff = FileDiff(Data("--- a/f\n+++ b/f\n@@ -1,2 +1,2 @@\n--- x\r\n+++ y\r\n z\n".utf8))
        #expect(diff.additions == 1)
        #expect(diff.deletions == 1)
        #expect(diff.hunks[0].lines[0].text == "-- x")
        #expect(diff.hunks[0].lines[2].newNumber == 2)
    }
}

/// Exercises the real git executable in throwaway repositories.
@MainActor @Suite final class GitClientTests {
    let folder: URL
    let client: GitClient

    init() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("votkraken-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await GitRunner.run(["init", "-b", "main"], in: folder)
        for (key, value) in [("user.name", "Test"), ("user.email", "test@example.com"),
                             ("commit.gpgsign", "false"), ("core.autocrlf", "false")] {
            try await GitRunner.run(["config", key, value], in: folder)
        }
        client = try await GitClient.open(folder)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func write(_ text: String, to path: String) throws {
        try Data(text.utf8).write(to: folder.appendingPathComponent(path))
    }

    private func commitAll(_ message: String) async throws {
        try await client.stage(try await client.status().unstaged)
        try await client.commit(message: message, amend: false)
    }

    @Test func firstCommitAndUnstageWithoutHead() async throws {
        try write("hola\n", to: "ñandú [1].txt")
        var status = try await client.status()
        #expect(status.unstaged.map(\.path) == ["ñandú [1].txt"])
        #expect(try await client.diff(FileSelection(file: status.unstaged[0], source: .unstaged)).additions == 1)
        #expect(try await client.log(includeHead: false, limit: 10).isEmpty)

        try await client.stage(status.unstaged)
        status = try await client.status()
        try await client.unstage(status.staged, hasHead: false)
        #expect(try await client.status().staged.isEmpty)

        try await commitAll("# Título\n\nCuerpo")
        let log = try await client.log(includeHead: true, limit: 10)
        #expect(log.map(\.subject) == ["# Título"])
        let detail = try await client.detail(log[0].hash)
        #expect(detail.message == "# Título\n\nCuerpo")
        #expect(detail.files.map(\.kind) == [.added])
    }

    @Test func stagesAndUnstagesASingleHunkWithCRLF() async throws {
        let lines = (1...30).map { "línea \($0)" }
        try write(lines.joined(separator: "\r\n"), to: "f.txt")
        try await commitAll("base")
        var edited = lines
        edited[0] = "primera"
        edited[29] = "última"
        try write(edited.joined(separator: "\r\n"), to: "f.txt")

        let file = try #require(try await client.status().unstaged.first)
        let diff = try await client.diff(FileSelection(file: file, source: .unstaged))
        #expect(diff.hunks.count == 2)
        let ids = diff.hunks.flatMap(\.lines).map(\.id)
        #expect(Set(ids).count == ids.count)
        try await client.applyToIndex(diff.patch(for: diff.hunks[1]), reverse: false)

        let staged = try await client.diff(FileSelection(file: file, source: .staged))
        #expect(staged.hunks.count == 1)
        #expect(staged.hunks[0].lines.contains { $0.kind == .added && $0.text == "última" })
        #expect(try await client.diff(FileSelection(file: file, source: .unstaged)).hunks.count == 1)

        try await client.applyToIndex(staged.patch(for: staged.hunks[0]), reverse: true)
        #expect(try await client.status().staged.isEmpty)
    }

    @Test func conflictedMergeCanBeAborted() async throws {
        try write("a\n", to: "f.txt")
        try await commitAll("base")
        try await client.createBranch("feature/x", at: nil)
        try write("b\n", to: "f.txt")
        try await commitAll("en rama")
        try await client.switchTo(branch: "main")
        try write("c\n", to: "f.txt")
        try await commitAll("en main")

        await #expect(throws: GitError.self) { try await self.client.merge("feature/x") }
        let status = try await client.status()
        #expect(status.hasConflicts)
        #expect(try await client.pendingOperation() == .merge)
        #expect(try await !client.diff(FileSelection(file: status.unstaged[0], source: .unstaged)).hunks.isEmpty)
        try await client.abortOperation(.merge)
        #expect(try await client.status().isClean)
        #expect(try await client.pendingOperation() == nil)
    }

    @Test func mergeModesDecideTheShapeOfHistory() async throws {
        try write("a\n", to: "f.txt")
        try await commitAll("base")
        try await client.createBranch("rama", at: nil)
        try write("b\n", to: "g.txt")
        try await commitAll("uno")
        try write("c\n", to: "h.txt")
        try await commitAll("dos")
        try await client.switchTo(branch: "main")
        let base = try await client.resolve("HEAD"), tip = try await client.resolve("rama")
        // The configuration that git does not let a squash go with.
        try await client.run("config", "merge.ff", "false")

        try await client.merge("rama", mode: .fastForward)
        #expect(try await client.resolve("HEAD") == tip)

        try await client.reset(to: base, mode: .hard)
        try await client.merge("rama", mode: .commit)
        #expect(try await client.run("rev-list", "--count", "--merges", "HEAD").trimmedString == "1")

        try await client.reset(to: base, mode: .hard)
        #expect(try await client.squashMessage("rama")?.hasSuffix("\n\n- uno\n- dos") == true)
        try await client.merge("rama", mode: .squash)
        #expect(try await client.resolve("HEAD") == base)
        #expect(try await client.status().staged.map(\.path).sorted() == ["g.txt", "h.txt"])
        #expect(try await client.squashMessage("main") == nil)
    }

    @Test func pushTracksRemoteAndCountsAhead() async throws {
        try write("a\n", to: "f.txt")
        try await commitAll("uno")
        let remote = folder.appendingPathComponent(".git/test-remote.git").path
        try await GitRunner.run(["init", "--bare", remote], in: folder)
        try await GitRunner.run(["remote", "add", "origin", remote], in: folder)
        try await client.push(branch: "main", settingUpstreamOn: "origin")
        try write("b\n", to: "f.txt")
        try await commitAll("dos")

        let references = try await client.references(remotes: try await client.remotes().map(\.name))
        #expect(references.branches.first?.upstream == "origin/main")
        #expect(references.branches.first?.ahead == 1)
        #expect(references.remoteBranches.map(\.fullName) == ["origin/main"])
    }

    @Test func stashRoundTripIncludesUntracked() async throws {
        try write("a\n", to: "f.txt")
        try await commitAll("base")
        try write("b\n", to: "f.txt")
        try write("nuevo\n", to: "g.txt")
        try await client.stash(message: "con nombre")
        #expect(try await client.status().isClean)
        let stash = try #require(try await client.stashes().first)
        #expect(stash.message == "On main: con nombre")
        try await client.popStash(stash)
        #expect(try await client.status().changedFileCount == 2)
        #expect(try await client.stashes().isEmpty)
    }

    /// The main user flow: edit, inspect the diff, stage a hunk, commit and end on a clean graph.
    @Test func storeCommitsAStagedHunk() async throws {
        try write("a\n", to: "f.txt")
        try await commitAll("base")
        try write("b\n", to: "f.txt")

        let store = RepositoryStore(client: client)
        await store.refresh()
        #expect(store.selection == .wip)
        #expect(store.graph.rows.map(\.commit.isWIP) == [true, false])
        #expect(!store.canCommit)

        let file = try #require(store.status.unstaged.first)
        await store.show(FileSelection(file: file, source: .unstaged))
        await store.toggleStaging(of: try #require(store.diff?.hunks.first))
        #expect(store.selectedFile == nil) // Nothing left on the unstaged side.
        #expect(store.status.staged.map(\.path) == ["f.txt"])

        store.commitMessage = "cambio"
        await store.commit()
        #expect(store.errorMessage == nil)
        #expect(store.commitMessage.isEmpty)
        #expect(store.graph.rows.map(\.commit.subject) == ["cambio", "base"])
        #expect(store.detail?.commit.subject == "cambio")
        #expect(store.labels[store.graph.rows[0].id]?.first?.isCurrent == true)
    }
}
