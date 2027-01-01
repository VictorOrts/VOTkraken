import Foundation
import Testing
@testable import VOTkraken

@Suite struct ConflictFileTests {
    @Test func preservesBytesAndResolvesEachBlock() throws {
        let text = "a\r\n<<<<<<< HEAD\r\nuno\r\n||||||| base\r\nx\r\n=======\r\ndos\r\n>>>>>>> rama\r\nb\r\n"
            + "<<<<<<< HEAD\r\n=======\r\ntres\r\n>>>>>>> rama\r\nfin"
        var file = try #require(ConflictFile(Data(text.utf8)))
        #expect(file.conflicts.map(\.theirsLabel) == ["rama", "rama"])
        #expect(file.resolved == nil)
        file.resolve(file.conflicts[0].id, with: .theirsThenOurs)
        file.resolve(file.conflicts[1].id, with: .ours)
        #expect(file.resolved == Data("a\r\ndos\r\nuno\r\nb\r\nfin".utf8))
    }

    /// What is written by hand is saved in UTF-8.
    @Test func neverWritesByHandInOtherEncodings() throws {
        let latin = Data("<<<<<<< HEAD\ncafé\n=======\nté\n>>>>>>> rama\nfin".unicodeScalars.map { UInt8($0.value) })
        var file = try #require(ConflictFile(latin))
        #expect(!file.isUTF8)
        file.resolve(0, with: .custom("caf\u{FFFD}\n"))
        #expect(file.resolved == nil)
        file.resolve(0, with: .ours)
        #expect(file.resolved == Data("café\nfin".unicodeScalars.map { UInt8($0.value) }))
        #expect(ConflictFile(Data("<<<<<<< a\ncafé\n=======\n>>>>>>> b\n".utf8))?.isUTF8 == true)
    }

    @Test func rejectsFilesWithoutBalancedMarkers() {
        #expect(ConflictFile(Data("hola\n=======\n".utf8)) == nil)
        #expect(ConflictFile(Data("<<<<<<< HEAD\nuno\n=======\n".utf8)) == nil)
    }
}

@Suite struct DiffPairTests {
    @Test func alignsRemovedAndAddedRuns() {
        let diff = FileDiff(Data("@@ -1,4 +1,3 @@\n a\n-b\n-c\n+B\n d\n".utf8))
        let pairs = DiffPair.pairs(diff.hunks[0].lines)
        #expect(pairs.map { $0.left?.text } == ["a", "b", "c", "d"])
        #expect(pairs.map { $0.right?.text } == ["a", "B", nil, "d"])
        #expect(Set(pairs.map(\.id)).count == 4)
    }
}

@MainActor @Suite final class AdvancedGitTests {
    let folder: URL
    let client: GitClient

    init() async throws {
        // The quote and space check that rebase helper paths are escaped.
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("vot kraken's \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        client = try await Self.makeRepository(folder.appendingPathComponent("repo"))
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private static func configure(_ url: URL) async throws {
        for (key, value) in [("user.name", "Test"), ("user.email", "test@example.com"), ("commit.gpgsign", "false")] {
            try await GitRunner.run(["config", key, value], in: url)
        }
    }

    private static func makeRepository(_ url: URL) async throws -> GitClient {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try await GitRunner.run(["init", "-b", "main"], in: url)
        try await configure(url)
        return try await GitClient.open(url)
    }

    @discardableResult
    private func commit(_ message: String, _ files: [String: String], in repo: GitClient? = nil) async throws -> String {
        let repo = repo ?? client
        for (path, text) in files { try Data(text.utf8).write(to: repo.root.appendingPathComponent(path)) }
        try await repo.stage(try await repo.status().unstaged)
        try await repo.commit(message: message, amend: false)
        return try #require(try await repo.status().headHash)
    }

    private func subjects(_ repo: GitClient? = nil) async throws -> [String] {
        try await GitRunner.run(["log", "--format=%s"], in: (repo ?? client).root)
            .fields(separatedBy: 0x0a).filter { !$0.isEmpty }
    }

    private func read(_ path: String) throws -> String { String(decoding: try client.readFile(path), as: UTF8.self) }

    // MARK: Remotes

    @Test func clonePullForcePushAndDeleteRemoteBranch() async throws {
        try await commit("uno", ["f.txt": "1\n"])
        let bare = folder.appendingPathComponent("remoto.git")
        try await GitRunner.run(["init", "--bare", "-b", "main", bare.path], in: folder)
        try await client.addRemote(Remote(name: "origin", address: "no-existe"))
        try await client.updateRemote(Remote(name: "origin", address: bare.path))
        #expect(try await client.remotes() == [Remote(name: "origin", address: bare.path)])
        try await client.push(branch: "main", settingUpstreamOn: "origin")

        let other = try await GitClient.open(try await GitClient.clone(bare.path, into: folder, name: "copia"))
        try await Self.configure(other.root)
        try await commit("dos", ["g.txt": "2\n"], in: other)
        try await other.push()

        try await client.fetch()
        #expect(try await client.references(remotes: ["origin"]).branches[0].behind == 1)
        try await client.pull(.fastForwardOnly)
        #expect(try await subjects() == ["dos", "uno"])

        try await commit("tres", ["h.txt": "3\n"], in: other)
        try await other.push()
        try await commit("local", ["i.txt": "4\n"])
        await #expect(throws: GitError.self) { try await self.client.pull(.fastForwardOnly) }
        try await client.pull(.rebase)
        #expect(try await subjects() == ["local", "tres", "dos", "uno"])
        try await client.push()

        // Commits this branch never had are protected, also once fetched.
        try await other.commit(message: "reescrito", amend: true)
        await #expect(throws: GitError.self) { try await other.forcePush() }
        try await other.fetch()
        await #expect(throws: GitError.self) { try await other.forcePush() }
        // After bringing them, rewriting them is a choice.
        try await other.pull(.rebase)
        try await other.commit(message: "reescrito otra vez", amend: true)
        try await other.forcePush()

        try await client.createBranch("temporal", at: nil)
        try await client.push(branch: "temporal", settingUpstreamOn: "origin")
        try await client.createTag("v1", at: "HEAD")
        try await client.push(Tag(name: "v1", hash: ""), to: "origin")
        try await client.delete(RemoteBranch(remote: "origin", name: "temporal", hash: ""))
        let names = try await GitRunner.run(["for-each-ref", "--format=%(refname:short)"], in: bare).trimmedString
        #expect(names == "main\nv1")
        try await client.removeRemote("origin")
        #expect(try await client.remotes().isEmpty)
    }

    @Test func commitCanPushRightAway() async throws {
        try await commit("uno", ["f.txt": "1\n"])
        let bare = folder.appendingPathComponent("remoto.git")
        try await GitRunner.run(["init", "--bare", "-b", "main", bare.path], in: folder)
        let store = RepositoryStore(client: client)
        func change(_ text: String, _ message: String) async throws {
            try Data(text.utf8).write(to: client.root.appendingPathComponent("f.txt"))
            await store.refresh()
            await store.stage(store.status.unstaged)
            store.commitMessage = message
        }
        func pushed() async throws -> String {
            try await GitRunner.run(["log", "-1", "--format=%s", "main"], in: bare).trimmedString
        }

        try await change("2\n", "sin remoto")
        #expect(!store.canPushAfterCommit)
        await store.commit(pushing: true)
        #expect(store.errorMessage == nil)

        try await client.addRemote(Remote(name: "origin", address: bare.path))
        try await change("3\n", "enviado") // The first push also sets the upstream.
        await store.commit(pushing: true)
        #expect(store.errorMessage == nil)
        #expect(try await pushed() == "enviado")
        #expect(store.currentBranch?.upstream == "origin/main")

        try await change("4\n", "local")
        await store.commit()
        #expect(try await pushed() == "enviado")
        #expect(store.currentBranch?.ahead == 1)
    }

    @Test func cancellingStopsTheProcess() async throws {
        let root = client.root
        let start = Date()
        let slow = Task { try await GitRunner.run(["fetch", "ext::sleep 20"], in: root,
                                                 extraEnvironment: ["GIT_ALLOW_PROTOCOL": "ext"]) }
        try await Task.sleep(for: .milliseconds(400))
        slow.cancel()
        await #expect(throws: CancellationError.self) { try await slow.value }
        #expect(Date().timeIntervalSince(start) < 10)
    }

    // MARK: History

    @Test func cherryPickRevertResetAndRebase() async throws {
        let base = try await commit("base", ["f.txt": "1\n"])
        try await client.createBranch("rama", at: nil)
        let feature = try await commit("rama", ["g.txt": "2\n"])
        try await client.switchTo(branch: "main")
        try await client.cherryPick(feature)
        #expect(try await subjects() == ["rama", "base"])
        try await client.revert("HEAD")
        #expect(!FileManager.default.fileExists(atPath: client.root.appendingPathComponent("g.txt").path))

        try await client.reset(to: base, mode: .soft)
        try await commit("en main", ["h.txt": "3\n"])
        try await client.reset(to: base, mode: .mixed)
        #expect(try await client.status().unstaged.map(\.path) == ["h.txt"])
        try await commit("en main", [:])

        try await client.switchTo(branch: "rama")
        try await client.rebase(onto: "main")
        #expect(try await subjects() == ["rama", "en main", "base"])
        try await client.reset(to: base, mode: .hard)
        #expect(try await client.status().isClean)
        try await client.renameBranch("rama", to: "otra/rama")
        #expect(try await client.status().branch == "otra/rama")
    }

    @Test func interactiveRebaseReordersRewordsSquashesAndDrops() async throws {
        try await commit("base", ["f.txt": "0\n"])
        let first = try await commit("a", ["a.txt": "a\n"])
        try await commit("b", ["b.txt": "b\n"])
        try await commit("c", ["c.txt": "c\n"])
        try await commit("d", ["d.txt": "d\n"])

        var steps = try await client.rebaseSteps(from: first)
        #expect(steps.map(\.message) == ["a", "b", "c", "d"])
        let original = steps[0].commit
        steps[1].action = .drop
        steps[2].action = .fixup
        steps[3].action = .reword
        steps[3].message = "d'nuevo\n\ncuerpo"
        steps.move(fromOffsets: [3], toOffset: 0) // d, a, (b), c
        try await client.rebaseInteractively(steps, originalFirst: original)
        #expect(try await subjects() == ["a", "d'nuevo", "base"])
        #expect(!FileManager.default.fileExists(atPath: client.root.appendingPathComponent("b.txt").path))
        #expect(try await client.detail("HEAD").files.map(\.path) == ["a.txt", "c.txt"])

        let root = try await GitRunner.run(["rev-list", "--max-parents=0", "HEAD"], in: client.root).trimmedString
        var all = try await client.rebaseSteps(from: root)
        all[0].action = .reword
        all[0].message = "raíz"
        try await client.rebaseInteractively(all, originalFirst: all[0].commit)
        #expect(try await subjects() == ["a", "d'nuevo", "raíz"])
    }

    @Test func anEmptyCommitCanBeReworded() async throws {
        try await commit("base", ["f.txt": "0\n"])
        try await GitRunner.run(["commit", "--allow-empty", "-m", "vacío"], in: client.root)
        var steps = try await client.rebaseSteps(from: try await client.resolve("HEAD"))
        let original = steps[0].commit
        steps[0].action = .reword
        steps[0].message = "sigue vacío"
        try await client.rebaseInteractively(steps, originalFirst: original)
        #expect(try await subjects() == ["sigue vacío", "base"])
        #expect(try await client.pendingOperation() == nil)
    }

    @Test func theFirstCommitShowsItsFilesWhateverTheUserHasSet() async throws {
        try await commit("base", ["f.txt": "0\n"])
        try await GitRunner.run(["config", "log.showRoot", "false"], in: client.root)
        #expect(try await client.detail("HEAD").files.map(\.path) == ["f.txt"])
    }

    @Test func undoAndRedoFollowCommitsAndCheckouts() async throws {
        try await commit("base", ["f.txt": "1\n"])
        try Data("2\n".utf8).write(to: client.root.appendingPathComponent("f.txt"))
        let store = RepositoryStore(client: client)
        await store.refresh()
        await store.stage(store.status.unstaged)
        store.commitMessage = "dos"
        await store.commit()
        #expect(store.undoTitle != nil)

        await store.undo()
        #expect(store.errorMessage == nil)
        #expect(try await subjects() == ["base"])
        #expect(store.status.staged.map(\.path) == ["f.txt"]) // The work comes back staged.
        await store.redo()
        #expect(try await subjects() == ["dos", "base"])
        #expect(store.status.isClean)

        await store.create(.branch(at: nil), named: "rama")
        await store.undo()
        #expect(store.status.branch == "main")

        // Commits made elsewhere must never be thrown away.
        try await commit("externo", ["g.txt": "3\n"])
        await store.refresh()
        #expect(store.undoTitle == nil)
    }

    /// Merging into another branch switches to it and moves it: undoing takes back both.
    @Test func undoAndRedoMoveTheBranchThatWasNotCurrent() async throws {
        let base = try await commit("base", ["f.txt": "1\n"])
        try await client.createBranch("rama", at: nil)
        try await commit("dos", ["g.txt": "2\n"])
        let store = RepositoryStore(client: client)
        await store.refresh()
        await store.merge("rama", into: "main", mode: .commit)
        let merge = try #require(store.status.headHash)
        #expect(store.status.branch == "main" && merge != base)
        func main() async throws -> String { try await client.resolve("refs/heads/main") }

        await store.undo()
        #expect(store.status.branch == "rama")
        #expect(try await main() == base)
        await store.redo()
        #expect(store.status.branch == "main" && store.status.isClean)
        #expect(try await main() == merge)
        #expect(FileManager.default.fileExists(atPath: client.root.appendingPathComponent("g.txt").path))

        // Moved elsewhere after undoing: it stays where it is.
        await store.undo()
        try await GitRunner.run(["update-ref", "refs/heads/main", "rama"], in: client.root)
        let moved = try await main()
        await store.redo()
        #expect(store.errorMessage != nil)
        #expect(try await main() == moved)
    }

    /// Someone else's commit that a fetch brought must survive, and our own rewritten ones must not get in the way.
    @Test func forcePushRespectsWhatWasOnlyFetched() async throws {
        try await commit("base", ["f.txt": "1\n"])
        let server = folder.appendingPathComponent("servidor.git"), other = folder.appendingPathComponent("otro")
        try await GitRunner.run(["init", "--bare", "-b", "main", server.path], in: folder)
        try await client.addRemote(Remote(name: "origin", address: server.path))
        try await client.push(branch: "main", settingUpstreamOn: "origin")
        try await client.commit(message: "base, otra vez", amend: true)
        try await client.forcePush()
        try await client.commit(message: "base, y otra", amend: true)
        try await client.pushStack(["main"], to: "origin")

        try await GitRunner.run(["clone", server.path, other.path], in: folder)
        try await Self.configure(other)
        try await commit("ajeno", ["g.txt": "2\n"], in: try await GitClient.open(other))
        try await GitRunner.run(["push"], in: other)
        try await GitRunner.run(["fetch"], in: client.root)
        try await client.commit(message: "mío", amend: true)
        await #expect(throws: GitError.self) { try await client.forcePush() }
        await #expect(throws: GitError.self) { try await client.pushStack(["main"], to: "origin") }
        #expect(try await GitRunner.run(["log", "-1", "--format=%s", "main"], in: server).trimmedString == "ajeno")
    }

    @Test func keepsWhatIsWrittenWhileCommitting() async throws {
        try await commit("base", ["f.txt": "1\n"])
        let hook = client.root.appendingPathComponent(".git/hooks/pre-commit")
        try Data("#!/bin/sh\nsleep 1\n".utf8).write(to: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try Data("2\n".utf8).write(to: client.root.appendingPathComponent("f.txt"))
        let store = RepositoryStore(client: client)
        await store.refresh()
        await store.stage(store.status.unstaged)
        store.commitMessage = "dos"
        let commit = Task { await store.commit() }
        try await Task.sleep(for: .milliseconds(400))
        #expect(store.isBusy)
        store.commitMessage = "lo siguiente"
        await commit.value
        #expect(try await subjects() == ["dos", "base"])
        #expect(store.commitMessage == "lo siguiente")
    }

    // MARK: Files

    @Test func remembersHowAConflictWasResolved() async throws {
        let name = "UserDefaults \(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(GitRunner.resolutionArguments(defaults).isEmpty)
        for isOn in [true, false] {
            defaults.set(isOn, forKey: GitRunner.remembersResolutionsKey)
            #expect(GitRunner.resolutionArguments(defaults) == ["-c", "rerere.enabled=\(isOn)"])
        }

        try await client.run("config", "rerere.enabled", "true")
        try await commit("Base", ["f [1].txt": "1\nbase\n3\n"])
        try await client.run("switch", "-c", "rama")
        try await commit("Rama", ["f [1].txt": "1\nrama\n3\n"])
        try await client.run("switch", "main")
        let before = try await commit("Main", ["f [1].txt": "1\nmain\n3\n"])
        func conflict() async throws -> FileChange {
            await #expect(throws: GitError.self) { try await client.merge("refs/heads/rama") }
            return try #require(try await client.status().unstaged.first { $0.kind == .conflicted })
        }
        func solve(_ text: String) async throws {
            try await client.writeResolved(Data(text.utf8), to: "f [1].txt")
            try await client.commit(message: "Fusión", amend: false)
            try await client.reset(to: before, mode: .hard)
        }
        var file = try await conflict()
        var data = try client.readFile(file.path)
        #expect(ConflictFile(data) != nil && ConflictFile.solvedLines(data, code: file.conflictCode) == nil)
        try await solve("1\nlas dos\n3\n")

        // It comes back solved, waiting for the user to stage it.
        file = try await conflict()
        data = try client.readFile(file.path)
        #expect(ConflictFile(data) == nil && ConflictFile.solvedLines(data, code: file.conflictCode) == ["1", "las dos", "3", ""])
        #expect(ConflictFile.solvedLines(data, code: "AU") == nil && ConflictFile.solvedLines(data + [0], code: "UU") == nil)

        // And it can be solved in another way, which is the one kept from then on.
        try await client.reopenConflict(file.path)
        #expect(ConflictFile(try client.readFile(file.path))?.conflicts.first?.theirsText == "rama\n")
        try await solve("1\notra\n3\n")
        file = try await conflict()
        #expect(String(decoding: try client.readFile(file.path), as: UTF8.self) == "1\notra\n3\n")
    }

    @Test func formattingCommitsAreNotAuthors() async throws {
        let first = try await commit("Crea", ["f.txt": "a=1\nb=2\n"])
        let format = try await commit("Formatea", ["f.txt": "a = 1\nb = 2\n"])
        #expect(try await client.blame("f.txt", at: nil).map(\.hash) == [format, format])
        try await commit("Lista", [".git-blame-ignore-revs": "# Formato\n\(format)\n"])
        #expect(try await client.blame("f.txt", at: nil).map(\.hash) == [first, first])
        #expect(try await client.blame("f.txt", at: nil, countingFormatting: true).map(\.hash) == [format, format])
        // With a mistake in the list, it is as if there were none.
        try await commit("Mal", [".git-blame-ignore-revs": "esto no es un commit\n"])
        #expect(try await client.blame("f.txt", at: nil).map(\.hash) == [format, format])
        // Nor is it read through a link.
        let list = client.root.appendingPathComponent(".git-blame-ignore-revs"), other = folder.appendingPathComponent("fuera")
        try Data("\(format)\n".utf8).write(to: other)
        try FileManager.default.removeItem(at: list)
        try FileManager.default.createSymbolicLink(at: list, withDestinationURL: other)
        #expect(try await client.blame("f.txt", at: nil).map(\.hash) == [format, format])
    }

    @Test func historyFollowsRenamesAndBlameSeesLocalEdits() async throws {
        let text = (1...20).map { "línea \($0)\n" }.joined()
        let first = try await commit("crea", ["viejo.txt": text])
        try FileManager.default.moveItem(at: client.root.appendingPathComponent("viejo.txt"),
                                         to: client.root.appendingPathComponent("nuevo.txt"))
        try await commit("renombra", [:])
        try await commit("edita", ["nuevo.txt": text + "última\n"])

        let history = try await client.history(of: "nuevo.txt", at: nil)
        #expect(history.map(\.commit.subject) == ["edita", "renombra", "crea"])
        #expect(history.map(\.file.path) == ["nuevo.txt", "nuevo.txt", "viejo.txt"])
        #expect(history[1].file.originalPath == "viejo.txt")
        let diff = try await client.diff(FileSelection(file: history[2].file, source: .commit(first)))
        #expect(diff.additions == 20)

        try Data((text + "última\nlocal\n").utf8).write(to: client.root.appendingPathComponent("nuevo.txt"))
        let blame = try await client.blame("nuevo.txt", at: nil)
        #expect(blame.count == 22)
        #expect(blame[0].hash == first && blame[0].summary == "crea" && blame[0].text == "línea 1")
        #expect(blame[1].author == "Test")
        #expect(blame[21].isUncommitted)
    }

    @Test func stagesUnstagesAndDiscardsSingleLines() async throws {
        try await commit("base", ["f.txt": "a\nb\nc\n"])
        try Data("A\nB\nc\nd".utf8).write(to: client.root.appendingPathComponent("f.txt"))
        let file = try #require(try await client.status().unstaged.first)
        func diff(_ source: DiffSource) async throws -> FileDiff {
            try await client.diff(FileSelection(file: file, source: source))
        }
        func index() async throws -> String {
            String(decoding: try await GitRunner.run(["show", ":f.txt"], in: client.root), as: UTF8.self)
        }
        func ids(_ hunk: DiffHunk, _ texts: Set<String>) -> Set<Int> {
            Set(hunk.lines.filter { $0.kind != .context && texts.contains($0.text) }.map(\.id))
        }

        var current = try await diff(.unstaged)
        var hunk = current.hunks[0]
        try await client.applyToIndex(current.patch(for: hunk, lines: ids(hunk, ["b", "B", "d"]), reverse: false), reverse: false)
        #expect(try await index() == "a\nB\nc\nd")

        current = try await diff(.staged)
        hunk = current.hunks[0]
        try await client.applyToIndex(current.patch(for: hunk, lines: ids(hunk, ["d"]), reverse: true), reverse: true)
        #expect(try await index() == "a\nB\nc\n")

        current = try await diff(.unstaged)
        try await client.discardFromWorkingTree(current.patch(for: current.hunks[0]))
        #expect(try read("f.txt") == "a\nB\nc\n")
    }

    /// Every choice of lines, both ways, compared with joining them by hand.
    @Test(arguments: [("a\nb", "a\nc"), ("a\nb", "a\nb\nc\n"), ("a\nb\nc", "a\nB"), ("a\r\nb", "a\r\nb\r\nc"), ("a\nb\n", "a\nb"), ("a", "b\nc\nd"),
                      ("a\nb\nc\n", "x\nb\ny")])
    func partialPatchesNeverJoinLines(old: String, new: String) async throws {
        try await commit("base", ["f.txt": old])
        try Data(new.utf8).write(to: client.root.appendingPathComponent("f.txt"))
        let file = try #require(try await client.status().unstaged.first)
        let diff = try await client.diff(FileSelection(file: file, source: .unstaged))
        let hunk = try #require(diff.hunks.first), changed = hunk.lines.filter { $0.kind == .added || $0.kind == .removed }.map(\.id)
        #expect(diff.hunks.count == 1)
        func index() async throws -> String { String(decoding: try await GitRunner.run(["show", ":f.txt"], in: client.root), as: UTF8.self) }

        for choice in 1..<(1 << changed.count) {
            let chosen = Set(changed.enumerated().filter { choice >> $0.offset & 1 == 1 }.map(\.element))
            for reverse in [false, true] {
                var kept: [(text: Data, endsFile: Bool)] = [], keptPrevious = false
                for line in hunk.lines {
                    if line.kind == .note {
                        if keptPrevious { kept[kept.count - 1].endsFile = true }
                        continue
                    }
                    keptPrevious = line.kind == .context || chosen.contains(line.id) == ((line.kind == .added) != reverse)
                    if keptPrevious { kept.append((line.raw.dropFirst(), false)) }
                }
                let expected = kept.enumerated().map { String(decoding: $1.text, as: UTF8.self) + ($1.endsFile && $0 == kept.count - 1 ? "" : "\n") }.joined()
                if reverse { try await GitRunner.run(["add", "f.txt"], in: client.root) } else { try await GitRunner.run(["reset", "-q", "f.txt"], in: client.root) }
                try await client.applyToIndex(diff.patch(for: hunk, lines: chosen, reverse: reverse), reverse: reverse)
                #expect(try await index() == expected, "\(chosen) \(reverse)")
            }
        }
    }

    // MARK: Conflicts

    private func makeConflict() async throws {
        try await commit("base", ["f.txt": "x\n", "borrado.txt": "x\n"])
        try await client.createBranch("rama", at: nil)
        try FileManager.default.removeItem(at: client.root.appendingPathComponent("borrado.txt"))
        try await commit("rama", ["f.txt": "suyo\n"])
        try await client.switchTo(branch: "main")
        try await commit("main", ["f.txt": "nuestro\n", "borrado.txt": "y\n"])
        await #expect(throws: GitError.self) { try await self.client.merge("rama") }
    }

    @Test func resolvesContentAndDeletionConflicts() async throws {
        try await makeConflict()
        let conflicts = try await client.status().unstaged
        let deleted = try #require(conflicts.first { $0.path == "borrado.txt" })
        #expect(deleted.isDeleteConflict)
        try await client.resolve(deleted, using: .theirs)

        var file = try #require(ConflictFile(try client.readFile("f.txt")))
        file.resolve(file.conflicts[0].id, with: .custom("ambos\n"))
        try await client.writeResolved(try #require(file.resolved), to: "f.txt")
        #expect(try await !client.status().hasConflicts)
        try await client.continueOperation(.merge)
        #expect(try await client.pendingOperation() == nil)
        #expect(try read("f.txt") == "ambos\n")
        #expect(!FileManager.default.fileExists(atPath: client.root.appendingPathComponent("borrado.txt").path))
    }

    @Test func takesOneSideOfTheWholeFile() async throws {
        try await makeConflict()
        for file in try await client.status().unstaged { try await client.resolve(file, using: .ours) }
        #expect(try read("f.txt") == "nuestro\n")
        #expect(try read("borrado.txt") == "y\n")
        #expect(try await !client.status().hasConflicts)
    }

    // MARK: Review and graph filters

    @Test func predictsConflictsWithoutTouchingTheRepository() async throws {
        try await makeConflict()
        try await client.abortOperation(.merge)
        #expect(try await Set(client.conflictingFiles("main", "rama")) == ["f.txt", "borrado.txt"])
        #expect(try await client.conflictingFiles("main", "main~1").isEmpty)
        #expect(try await client.status().isClean)
    }

    @Test func hidesAndSolosBranches() async throws {
        try await makeConflict()
        try await client.abortOperation(.merge)
        func log(_ visibility: RefVisibility) async throws -> [String] {
            try await client.log(includeHead: true, limit: 10, visibility: visibility).map(\.subject).sorted()
        }
        #expect(try await log(RefVisibility()) == ["base", "main", "rama"])
        #expect(try await log(RefVisibility(hidden: ["refs/heads/rama"])) == ["base", "main"])
        #expect(try await log(RefVisibility(solo: ["refs/heads/rama"])) == ["base", "rama"])
    }

    @Test func reviewsABranchAndKeepsTheDraft() async throws {
        try await makeConflict()
        try await client.abortOperation(.merge)
        try await client.switchTo(branch: "rama")
        let store = RepositoryStore(client: client)
        await store.refresh()
        #expect(store.predictedConflicts.count == 2)
        await store.startReview(base: "main", head: "rama")
        #expect(Set(store.reviewFiles.map(\.path)) == ["f.txt", "borrado.txt"])
        // Only what the branch did, not what main did meanwhile.
        let file = try #require(store.reviewFiles.first { $0.path == "f.txt" })
        await store.show(FileSelection(file: file, source: try #require(store.review).source))
        #expect(store.diff?.hunks[0].lines.map(\.text) == ["x", "suyo"])

        store.addComment("Revisa esto", path: "f.txt", line: 1, side: .RIGHT)
        store.toggleViewed("f.txt")
        store.endReview()
        await store.startReview(base: "main", head: "rama")
        #expect(store.draft.comments.map(\.body) == ["Revisa esto"])
        #expect(store.draft.viewed == ["f.txt"])
        #expect(store.draft.markdown(for: store.review!).contains("- **Línea 1**: Revisa esto"))

        try await commit("más", ["g.txt": "1\n"])
        await store.startReview(base: "main", head: "rama")
        #expect(store.draft.viewed.isEmpty)
        #expect(store.draft.comments.count == 1)
    }

    @Test func codemapCountsActivity() async throws {
        try await commit("uno", ["A.swift": "struct Uno {}"])
        try await commit("dos", ["A.swift": "struct Uno { var x: Dos }", "B.swift": "struct Dos {}"])
        let map = try await Codemap.build(client)
        #expect(map.files["A.swift"]?.activity == 2)
        #expect(map.files["A.swift"]?.dependencies == ["B.swift"])
    }

    // MARK: Watching

    @Test func watcherReportsChangesInTheWorkingTree() async throws {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let watcher = RepositoryWatcher(paths: [client.root.path]) { _ in continuation.yield() }
        try await Task.sleep(for: .milliseconds(300))
        try Data("x".utf8).write(to: client.root.appendingPathComponent("nuevo.txt"))
        let timeout = Task { try await Task.sleep(for: .seconds(8)); continuation.finish() }
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next() != nil)
        timeout.cancel()
        watcher.stop()
    }
}
