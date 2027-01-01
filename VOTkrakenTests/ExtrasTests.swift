import Foundation
import Testing
@testable import VOTkraken

@Suite struct WordDiffTests {
    private func pieces(_ text: String, _ ranges: [Range<Int>]) -> [String] {
        ranges.map { String(Array(text)[$0]) }
    }

    @Test func marksOnlyTheWordsThatChanged() throws {
        let old = "let días = calcular(uno, 30)", new = "let días = calcular(dos, 30, true)"
        let changes = try #require(WordDiff.changes(old, new))
        #expect(pieces(old, changes.old) == ["uno"])
        #expect(pieces(new, changes.new) == ["dos", ", true"])
        #expect(WordDiff.changes("return x + 1", "import Foundation") == nil)
        #expect(WordDiff.changes("igual", "igual") == nil)
    }

    @Test func diffLinesCarryTheirChanges() {
        let diff = FileDiff(Data("@@ -1,3 +1,3 @@\n a\n-let a = 1\n+let a = 2\n b\n".utf8))
        #expect(diff.hunks[0].lines.map(\.changes) == [[], [8..<9], [8..<9], []])
    }
}

@Suite struct PathTests {
    @Test func groupsBySlashes() {
        let tree = PathNode.tree(["main", "feat/b", "feat/a/x", "feat"])
        #expect(tree.map(\.name) == ["feat", "feat", "main"])
        #expect(tree[0].children?.map(\.id) == ["feat/a/", "feat/b"])
        #expect(Set(tree.map(\.id)).count == 3)
    }

    @Test func readsWebAddresses() {
        for address in ["https://user@github.com/o/r.git", "git@github.com:o/r.git", "ssh://git@github.com:22/o/r", "https://github.com/o/r/"] {
            #expect(WebRemote(address: address)?.base.absoluteString == "https://github.com/o/r", "\(address)")
        }
        #expect(WebRemote(address: "/tmp/repo.git") == nil)
        #expect(WebRemote(address: "https://git.example.com:8443/o/r.git")?.base.absoluteString == "https://git.example.com:8443/o/r")
        #expect(WebRemote(address: "https://git.example.com:443/o/r.git")?.base.absoluteString == "https://git.example.com/o/r")
        #expect(WebRemote(address: "git@bitbucket.org:o/r.git")?.commit("abc").absoluteString == "https://bitbucket.org/o/r/commits/abc")
    }
}

@MainActor @Suite final class ExtrasTests {
    let folder: URL
    let client: GitClient

    init() async throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("vot extras \(UUID().uuidString)")
        client = try await Self.makeRepository(folder.appendingPathComponent("repo"))
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    static func makeRepository(_ url: URL) async throws -> GitClient {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try await GitRunner.run(["init", "-b", "main"], in: url)
        for (key, value) in [("user.name", "Test"), ("user.email", "test@example.com"), ("commit.gpgsign", "false")] {
            try await GitRunner.run(["config", key, value], in: url)
        }
        return try await GitClient.open(url)
    }

    private func write(_ text: String, _ path: String, in repo: GitClient? = nil) throws {
        let url = (repo ?? client).root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    @discardableResult
    private func commit(_ message: String, in repo: GitClient? = nil) async throws -> String {
        let repo = repo ?? client
        try await repo.stage(try await repo.status().unstaged)
        try await repo.commit(message: message, amend: false)
        return try #require(try await repo.status().headHash)
    }

    @Test func searchesWithoutABranch() async throws {
        #expect(try await client.search("a", scope: .message).isEmpty)
        #expect(try await client.search("a", scope: .file).isEmpty)
        try write("uno\n", "f.txt")
        try await commit("uno")
        try await GitRunner.run(["checkout", "-q", "--detach"], in: client.root)
        try write("dos\n", "suelto.txt")
        let loose = try await commit("suelto")
        for scope in [CommitSearchScope.message, .file] { #expect(try await client.search("suelto", scope: scope) == [loose], "\(scope)") }
        #expect(try await client.search("dos", scope: .content) == [loose])
    }

    @Test func searchesContentAndFilesInOrder() async throws {
        try write("clave = 1\nlinea\nlinea\nlinea\n", "a.txt")
        let first = try await commit("crear")
        try await GitRunner.run(["mv", "a.txt", "b.txt"], in: client.root)
        try await GitRunner.run(["commit", "-q", "-m", "mover"], in: client.root)
        let moved = try #require(try await client.status().headHash)
        try write("otra\n", "b.txt")
        let removed = try await commit("quitar")
        // Moving a file does not add nor remove what it says.
        #expect(try await client.search("clave", scope: .content) == [removed, first])
        #expect(try await client.search("B.TXT", scope: .file) == [removed, moved])
        #expect(try await client.search(".txt", scope: .file, limit: 2) == [removed, moved])
    }

    @Test func readsTheFilesOfEachCommit() {
        let output = Data("aaa\0src/Uno.swift\0otro\0bbb\0ccc\0uno.txt\0uno.md\0".utf8)
        #expect(GitClient.commits(["aaa", "bbb", "ccc"], touching: "UNO", in: output) == ["aaa", "ccc"])
        #expect(GitClient.commits(["aaa", "bbb", "ccc"], touching: "bbb", in: output).isEmpty)
        #expect(GitClient.commits(["aaa"], touching: "", in: output).isEmpty)
    }

    @Test func savesWhatItCheckedOnlyWhenAsked() async throws {
        try write("1\n", "f.txt")
        try await commit("uno")
        let index = client.root.appendingPathComponent(".git/index")
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-500)],
                                              ofItemAtPath: client.root.appendingPathComponent("f.txt").path)
        let before = try Data(contentsOf: index)
        #expect(try await client.status().changedFileCount == 0)
        #expect(try Data(contentsOf: index) == before)
        #expect(try await client.status(savingChecks: true).changedFileCount == 0)
        #expect(try Data(contentsOf: index) != before)
    }

    @Test func indexesTheHistoryUnlessToldNotTo() async throws {
        try write("1\n", "f.txt")
        let hash = try await commit("uno")
        let graph = client.root.appendingPathComponent(".git/objects/info/commit-graphs/commit-graph-chain")
        try await GitRunner.run(["config", "core.commitGraph", "false"], in: client.root)
        await client.indexHistory()
        #expect(!FileManager.default.fileExists(atPath: graph.path))
        try await GitRunner.run(["config", "--unset", "core.commitGraph"], in: client.root)
        await client.indexHistory()
        #expect(FileManager.default.fileExists(atPath: graph.path))
        #expect(try await client.search("uno", scope: .message) == [hash])
    }

    @Test func addsListsAndRemovesWorktrees() async throws {
        try write("1\n", "f.txt")
        try await commit("uno")
        let place = folder.appendingPathComponent("otra copia")
        try await client.addWorktree(at: place, branch: "rama", isNew: true)
        let list = try await client.worktrees()
        #expect(list.map(\.branch) == ["main", "rama"])
        #expect(list.map(\.isMain) == [true, false])
        #expect(list[1].name == "otra copia" && !list[1].isMissing)

        let other = try await GitClient.open(place)
        try write("sin guardar\n", "f.txt", in: other)
        await #expect(throws: GitError.self) { try await self.client.removeWorktree(list[1]) }
        try await other.reset(to: "HEAD", mode: .hard)
        try await client.removeWorktree(list[1])
        #expect(try await client.worktrees().count == 1)
    }

    @Test func forgetsOnlyTheMissingWorktreeThatWasChosen() async throws {
        try write("1\n", "f.txt")
        try await commit("uno")
        for name in ["w1", "w2"] {
            let place = folder.appendingPathComponent(name)
            try await client.addWorktree(at: place, branch: name, isNew: true)
            try FileManager.default.removeItem(at: place)
        }
        let list = try await client.worktrees()
        #expect(list.dropFirst().map(\.isMissing) == [true, true])
        try await client.removeWorktree(try #require(list.first { $0.name == "w1" }))
        #expect(try await client.worktrees().dropFirst().map(\.name) == ["w2"])
    }

    @Test func suggestsTheMergeMessageAndFindsTheSharedDirectory() async throws {
        try write("1\n", "f.txt")
        try await commit("base")
        try await client.createBranch("rama", at: nil)
        try write("2\n", "f.txt")
        try await commit("en rama")
        try await client.switchTo(branch: "main")
        try write("3\n", "f.txt")
        try await commit("en main")
        await #expect(throws: GitError.self) { try await self.client.merge("rama") }
        let store = RepositoryStore(client: client)
        await store.refresh()
        #expect(store.commitMessage == "Merge branch 'rama'")
        store.commitMessage = "" // Drafts are saved; leave nothing behind.
        try await client.abortOperation(.merge)

        let place = folder.appendingPathComponent("wt")
        try await client.addWorktree(at: place, branch: "otra", isNew: true)
        let shared = try await GitClient.open(place).commonDirectory()
        #expect(shared.resolvingSymlinksInPath().path == client.root.appendingPathComponent(".git").resolvingSymlinksInPath().path)
    }

    @Test func readsAndUpdatesSubmodules() async throws {
        let library = try await Self.makeRepository(folder.appendingPathComponent("libreria"))
        try write("x\n", "x.txt", in: library)
        try await commit("lib", in: library)
        #expect(try await client.submodules().isEmpty)
        // Local clones over file:// are blocked by default; only this setup needs them.
        let allow = ["GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "protocol.file.allow", "GIT_CONFIG_VALUE_0": "always"]
        try await GitRunner.run(["submodule", "add", library.root.path, "vendor/mi lib"], in: client.root, extraEnvironment: allow)
        #expect(try await client.submodules().map(\.path) == ["vendor/mi lib"])
        #expect(try await client.submodules().map(\.state) == [.current])
        try await commit("submódulo")
        try await GitRunner.run(["submodule", "deinit", "-f", "--all"], in: client.root)
        #expect(try await client.submodules().map(\.state) == [.notInitialized])
        try await client.updateSubmodules("vendor/mi lib") // Already cloned under .git/modules.
        #expect(try await client.submodules().map(\.state) == [.current])
    }

    @Test func stashesOnlyTheChosenFiles() async throws {
        for path in ["a [1].txt", "b.txt"] { try write("1\n", path) }
        try await commit("base")
        for path in ["a [1].txt", "b.txt", "nuevo*.txt", "nuevo2.txt"] { try write("2\n", path) }
        let chosen = try await client.status().unstaged.filter { ["a [1].txt", "nuevo*.txt"].contains($0.path) }
        #expect(chosen.count == 2)
        try await client.stash(chosen, message: "parcial")
        #expect(Set(try await client.status().unstaged.map(\.path)) == ["b.txt", "nuevo2.txt"])
        let stash = try #require(try await client.stashes().first)
        #expect(stash.message == "On main: parcial")
        try await client.popStash(stash)
        #expect(try await client.status().changedFileCount == 4)
    }

    @Test func searchesByMessageAuthorFileAndContent() async throws {
        try write("hola\n", "src/Vista[1].swift")
        let first = try await commit("Añade vista (beta)")
        try write("hola\nsecreto()\n", "src/Vista[1].swift")
        let second = try await commit("cambia")
        try write("x\n", "otro.txt")
        let third = try await commit("otro")
        #expect(try await client.search("VISTA (b", scope: .message) == [first])
        #expect(Set(try await client.search("test@", scope: .author)) == [first, second, third])
        #expect(try await client.search("nadie", scope: .author).isEmpty)
        #expect(try await client.search("secreto(", scope: .content) == [second])
        #expect(Set(try await client.search("vista[1]", scope: .file)) == [first, second])
        #expect(Set(try await client.search("SRC", scope: .file)) == [first, second])
    }

    @Test func bisectFindsTheGuiltyCommit() async throws {
        var hashes: [String] = []
        for index in 0..<8 {
            try write("\(index)\n", "f.txt")
            hashes.append(try await commit("c\(index)"))
        }
        _ = try await client.startBisect(bad: "HEAD", good: hashes[0])
        #expect(try await client.pendingOperation() == .bisect)
        var message = ""
        for _ in 0..<5 where !message.contains("is the first bad commit") {
            let value = Int(String(decoding: try client.readFile("f.txt"), as: UTF8.self).trimmingCharacters(in: .newlines))!
            message = try await client.bisect(value >= 5 ? .bad : .good)
        }
        #expect(message.hasPrefix(hashes[5]))
        try await client.resetBisect()
        #expect(try await client.pendingOperation() == nil)
        #expect(try await client.status().branch == "main")
    }

    @Test func findsLostCommitsAndPushedOnes() async throws {
        try write("1\n", "f.txt")
        let first = try await commit("uno")
        try write("2\n", "f.txt")
        let second = try await commit("dos: con \"comillas\"")
        try await client.reset(to: first, mode: .hard)
        let entries = try await client.reflog()
        #expect(entries.map(\.hash) == [first, second, first])
        #expect(entries.map(\.isLost) == [false, true, false])
        #expect(entries[1].subject == "dos: con \"comillas\"")
        #expect(abs(entries[1].date.timeIntervalSinceNow) < 60)

        #expect(try await !client.isOnRemote(first))
        try await GitRunner.run(["update-ref", "refs/remotes/origin/main", first], in: client.root)
        #expect(try await client.isOnRemote(first))
        #expect(try await !client.isOnRemote(second))
    }

    @Test func stashShowsUntrackedFiles() async throws {
        try write("1\n", "f.txt")
        try await commit("uno")
        try write("2\n", "f.txt")
        try write("n\n", "nuevo é.txt")
        try await client.stash(message: "wip")
        let stash = try #require(try await client.stashes().first)
        let detail = try await client.detail(stash.hash)
        #expect(detail.files.map(\.path) == ["f.txt"])
        let untracked = try await client.untrackedFiles(inStash: detail.commit)
        #expect(untracked.map(\.path) == ["nuevo é.txt"])
        let diff = try await client.diff(FileSelection(file: untracked[0], source: .commit(detail.commit.parents[2])))
        #expect(diff.additions == 1)
    }

    @Test func warnsAboutSecretsOnlyInNewContent() async throws {
        // Built in pieces so that scanners do not flag this file.
        let key = "AK" + "IA" + String(repeating: "A", count: 16)
        try write("a = \(key)\n", "viejo.txt")
        try await commit("base")
        try write("a = \(key)\nb = 1\n", "viejo.txt")
        try write("t = gh" + "p_" + String(repeating: "x", count: 36), "nuevo.txt")
        try write("A=1", ".env")
        try write("A=", ".env.example")
        let risks = await client.stagingRisks(try await client.status().unstaged)
        #expect(Set(risks.map(\.path)) == ["nuevo.txt", ".env"])
        try write("b = \(key)\na = \(key)\n", "viejo.txt")
        #expect(await client.stagingRisks(try await client.status().unstaged).contains { $0.path == "viejo.txt" })

        let store = RepositoryStore(client: client)
        await store.refresh()
        await store.stage(store.status.unstaged)
        #expect(store.status.staged.isEmpty)
        await store.confirmation?.action()
        #expect(store.status.staged.count == 4)
    }

    @Test func undoingAPushedCommitAsksFirst() async throws {
        try write("1\n", "f.txt")
        try await commit("uno")
        let store = RepositoryStore(client: client)
        try write("2\n", "f.txt")
        await store.refresh()
        await store.stage(store.status.unstaged)
        store.commitMessage = "dos"
        await store.commit()
        let second = try #require(store.status.headHash)
        try await GitRunner.run(["update-ref", "refs/remotes/origin/main", second], in: client.root)
        await store.undo()
        #expect(store.status.headHash == second)
        await store.confirmation?.action()
        #expect(store.status.headHash != second)
    }

    @Test func picksAndRevertsSeveralCommits() async throws {
        try write("0\n", "base.txt")
        try await commit("base")
        try await client.createBranch("rama", at: nil)
        var hashes: [String] = []
        for name in ["a", "b"] {
            try write("\(name)\n", "\(name).txt")
            hashes.append(try await commit(name))
        }
        try await client.switchTo(branch: "main")
        let store = RepositoryStore(client: client)
        await store.refresh()
        // Selected newest first; must be applied oldest first.
        store.toggleInSelection(hashes[1])
        store.toggleInSelection(hashes[0])
        await store.cherryPickSelected()
        #expect(store.errorMessage == nil)
        #expect(try await client.log(includeHead: true, limit: 2, visibility: RefVisibility(solo: ["refs/heads/main"])).map(\.subject) == ["b", "a"])
        #expect(store.selectedCommits.isEmpty)
        let picked = try await client.log(includeHead: true, limit: 2, visibility: RefVisibility(solo: ["refs/heads/main"])).map(\.hash)
        try await client.revert(picked)
        #expect(!FileManager.default.fileExists(atPath: client.root.appendingPathComponent("a.txt").path))
    }

    @Test func ignoresExactPaths() async throws {
        for path in ["raro [1]*.log", "raro 1.log", "build/x.o", "src/a.txt"] { try write("x", path) }
        try write("previo", ".gitignore") // No final newline.
        try client.ignore(GitClient.ignorePattern(for: "raro [1]*.log"))
        try client.ignore("build/")
        #expect(Set(try await client.status().unstaged.map(\.path)) == [".gitignore", "raro 1.log", "src/a.txt"])
        #expect(try await client.ignored(["build/x.o", "src/a.txt", "raro [1]*.log"]) == ["build/x.o", "raro [1]*.log"])
        #expect(try await client.ignored(["src/a.txt"]).isEmpty)
    }

    @Test func ignoredChangesDoNotRefresh() async throws {
        for path in ["build/x.o", "src/a.txt"] { try write("x", path) }
        try client.ignore("build/")
        let store = RepositoryStore(client: client), root = client.root.path
        #expect(await !store.matters(["\(root)/build/x.o", "\(root)/build"]))
        #expect(await store.matters(["\(root)/build/x.o", "\(root)/src/a.txt"]))
        #expect(await store.matters(["\(root)/.git/HEAD"]))
        #expect(await store.matters(["/otro/repo/.git/refs/heads/main"]))
        #expect(await store.matters(nil))
    }

    @Test func diffOptionsPatchesAndTree() async throws {
        try write((1...30).map { "l\($0)\n" }.joined(), "d/f.txt")
        let first = try await commit("uno")
        try write((1...30).map { $0 == 15 ? "l15  \n" : $0 == 20 ? "x\n" : "l\($0)\n" }.joined(), "d/f.txt")
        let file = FileSelection(file: try #require(try await client.status().unstaged.first), source: .unstaged)
        #expect(try await client.diff(file).additions == 2)
        #expect(try await client.diff(file, options: DiffOptions(ignoresWhitespace: true)).additions == 1)
        #expect(try await client.diff(file, options: DiffOptions(contextLines: DiffOptions.wholeFile)).hunks[0].lines.count == 32)
        let second = try await commit("dos")
        #expect(try await client.tree(at: second) == ["d/f.txt"])
        let patch = try await client.patch(of: [second])
        try await client.reset(to: first, mode: .hard)
        try await client.apply(patch)
        #expect(try await client.status().unstaged.map(\.path) == ["d/f.txt"])
        try await client.restore("d/f.txt", from: first)
        #expect(try await client.status().isClean)
    }

    @Test func addsStagedChangesToAnOlderCommit() async throws {
        try write("1\n", "a.txt")
        let first = try await commit("uno")
        try write("b\n", "b.txt")
        try await commit("dos")
        try write("c\n", "c.txt")
        let head = try await commit("tres")

        // Staged goes in; unstaged stays as it was.
        try write("1\n2\n", "a.txt")
        try await GitRunner.run(["add", "a.txt"], in: client.root)
        try write("sin preparar\n", "b.txt")
        #expect(try await client.isPublished(first) == false)
        try await client.addStaged(to: first)
        let log = try await GitRunner.run(["log", "--reverse", "--format=%s"], in: client.root).trimmedString
        #expect(log == "uno\ndos\ntres")
        #expect(try await GitRunner.run(["show", "HEAD~2:a.txt"], in: client.root).trimmedString == "1\n2")
        #expect(try await client.status().unstaged.map(\.path) == ["b.txt"])
        #expect(try await GitRunner.run(["rev-parse", "HEAD"], in: client.root).trimmedString != head)
    }

    /// Cancelled in the commit, and in the middle of the rebase.
    @Test(arguments: ["post-commit", "post-checkout"]) func leavesEverythingAsItWasWhenCancelled(at hook: String) async throws {
        try write("1\n", "a.txt")
        let first = try await commit("uno")
        try write("b\n", "b.txt")
        try await commit("dos")
        try write("c\n", "c.txt")
        let head = try await commit("tres")
        try write("1\n2\n", "a.txt")
        try await GitRunner.run(["add", "a.txt"], in: client.root)
        try write("sin preparar\n", "b.txt")
        let signal = folder.appendingPathComponent("en marcha")
        try write("#!/bin/sh\ntouch '\(signal.path)'\nsleep 3\n", ".git/hooks/\(hook)")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: client.root.appendingPathComponent(".git/hooks/\(hook)").path)

        let task = Task { [client] in try await client.addStaged(to: first) }
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: signal.path) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(FileManager.default.fileExists(atPath: signal.path))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }

        #expect(try await GitRunner.run(["rev-parse", "HEAD"], in: client.root).trimmedString == head)
        #expect(!FileManager.default.fileExists(atPath: client.root.appendingPathComponent(".git/rebase-merge").path))
        let status = try await client.status()
        #expect(status.staged.map(\.path) == ["a.txt"] && status.unstaged.map(\.path) == ["b.txt"])
        #expect(try String(contentsOf: client.root.appendingPathComponent("b.txt"), encoding: .utf8) == "sin preparar\n")
    }

    @Test func leavesEverythingAsItWasWhenTheOlderCommitClashes() async throws {
        try write("1\n", "a.txt")
        try await commit("uno")
        try write("2\n", "a.txt")
        let second = try await commit("dos")
        try write("3\n", "a.txt")
        let head = try await commit("tres")
        try write("otra cosa\n", "a.txt")
        try await GitRunner.run(["add", "a.txt"], in: client.root)
        try write("sin preparar\n", "nuevo.txt")
        await #expect(throws: GitError.self) { try await client.addStaged(to: second) }
        #expect(try await GitRunner.run(["rev-parse", "HEAD"], in: client.root).trimmedString == head)
        let status = try await client.status()
        #expect(status.staged.map(\.path) == ["a.txt"])
        #expect(status.unstaged.map(\.path) == ["nuevo.txt"])
        #expect(try await GitRunner.run(["show", ":a.txt"], in: client.root).trimmedString == "otra cosa")
    }

    @Test func picksWithoutCommittingExportsAndDeletesRemoteTags() async throws {
        try write("1\n", "a.txt")
        let base = try await commit("uno")
        try await client.createBranch("otra", at: nil)
        try write("b\n", "b.txt")
        let picked = try await commit("dos")
        try await client.switchTo(branch: "main")
        try await client.cherryPickWithoutCommit(picked)
        #expect(try await client.status().staged.map(\.path) == ["b.txt"])
        #expect(try await GitRunner.run(["rev-parse", "HEAD"], in: client.root).trimmedString == base)

        let zip = folder.appendingPathComponent("salida.zip")
        try await client.archive(picked, to: zip, prefix: "repo")
        #expect(try Data(contentsOf: zip).starts(with: Data("PK".utf8)))

        let remote = folder.appendingPathComponent("remoto.git")
        try await GitRunner.run(["init", "--bare", "-q", remote.path], in: folder)
        try await client.addRemote(Remote(name: "origin", address: remote.path))
        try await client.createTag("v1", at: base)
        try await GitRunner.run(["push", "-q", "origin", "main", "v1"], in: client.root)
        #expect(try await client.isPublished(base))
        try await client.deleteRemoteTag("v1", from: "origin")
        #expect(try await GitRunner.run(["tag"], in: remote).isEmpty)
        #expect(try await GitRunner.run(["tag"], in: client.root).trimmedString == "v1")
    }

    @Test func initializesAFolderWithItsFirstFiles() async throws {
        let place = folder.appendingPathComponent("mi app")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        try Data("mío".utf8).write(to: place.appendingPathComponent("package.json"))
        #expect(await NewRepository.existing(in: place).isRepository == false)

        var new = await NewRepository.suggestion(for: place)
        #expect(new.ignores == .node)
        (new.branch, new.summary, new.license, new.author) = ("principal", "Hace cosas.", .mit, "Ana")
        // The computer's own identity may be missing.
        new.commits = false
        try await new.create()
        let made = try await GitClient.open(place)
        func text(_ name: String) throws -> String { try String(contentsOf: place.appendingPathComponent(name), encoding: .utf8) }
        #expect(try text("README.md") == "# mi app\n\nHace cosas.\n")
        #expect(try text(".gitignore").contains("node_modules/\n"))
        #expect(try text("LICENSE").contains("\(Calendar(identifier: .gregorian).component(.year, from: .now)) Ana\n"))
        #expect(try await made.status().branch == "principal")
        let existing = await NewRepository.existing(in: place)
        #expect(existing.isRepository && existing.readme && existing.ignore && existing.license)

        // Again with the commit: what was there is neither replaced nor included.
        try FileManager.default.removeItem(at: place.appendingPathComponent("LICENSE"))
        for (key, value) in [("user.name", "Ana"), ("user.email", "ana@example.com"), ("commit.gpgsign", "false")] { try await made.run("config", key, value) }
        (new.commits, new.summary) = (true, "Otra cosa.")
        try await new.create()
        #expect(try text("README.md").contains("Hace cosas."))
        #expect(try await made.run("ls-tree", "--name-only", "HEAD").trimmedString == "LICENSE")

        let inner = place.appendingPathComponent("dentro")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        #expect(await NewRepository.existing(in: inner).parent?.lastPathComponent == "mi app")
    }

    @Test func tagsKeepTheirMessage() async throws {
        try write("a", "a.txt")
        try await commit("feat: algo nuevo")
        let notes = ReleaseNotes.tagMessage(version: "v1", titles: ["feat: algo nuevo", "fix: un fallo"])
        #expect(notes.hasPrefix("v1\n\n### ") && notes.contains("- Algo nuevo\n"))
        try await client.createTag("v1/beta", at: "HEAD~0")
        try await client.createTag("v2", at: "HEAD", message: notes)
        let message = try #require(try await client.message(of: Tag(name: "v2", hash: "")))
        // The headings are not comments.
        #expect(message.text == notes.trimmingCharacters(in: .whitespacesAndNewlines) && message.author == "Test")
        #expect(try #require(message.date).timeIntervalSinceNow > -60)
        #expect(try await client.message(of: Tag(name: "v1/beta", hash: "")) == nil)
        #expect(try await client.message(of: Tag(name: "v1", hash: "")) == nil)
        // It still counts as a tag of that commit.
        let head = try await client.resolve("HEAD")
        #expect(try await client.references(remotes: []).tags.allSatisfy { $0.hash == head })
    }

    @Test func writesTheNotesOfAVersion() async throws {
        try write("1", "a.txt"); try await commit("Crea la app")
        #expect(try await client.earlierTags(than: "HEAD").isEmpty)
        try await client.createTag("v1.0", at: "HEAD")
        try write("2", "a.txt"); try await commit("Añade el grafo")
        try await client.createTag("v1.1", at: "HEAD")
        try await client.createTag("estable", at: "HEAD")
        try write("3", "a.txt"); try await commit("Corrige el grafo\n\nCon detalle.")
        #expect(try await client.earlierTags(than: "HEAD").first.map { ["v1.1", "estable"].contains($0) } == true)
        #expect(try await client.earlierTags(than: "refs/tags/v1.1") == ["v1.0"])
        #expect(try await client.titles(from: "v1.1", to: "HEAD") == ["Corrige el grafo"])
        #expect(try await client.titles(from: nil, to: "refs/tags/v1.1") == ["Añade el grafo", "Crea la app"])

        #expect(ReleaseNotes.markdown(version: "v2", titles: ["Uno", "Dos", "Uno"]) == "## v2\n\n- Uno\n- Dos\n")
        let grouped = ReleaseNotes.markdown(version: "v2", titles: ["fix: arregla x", "feat(ui)!: nuevo panel", "Nota: suelta"])
        #expect(grouped == "## v2\n\n### \(tr("Novedades"))\n\n- Nuevo panel\n\n### \(tr("Correcciones"))\n\n- Arregla x\n\n### \(tr("Otros cambios"))\n\n- Nota: suelta\n")
    }

    @Test func downloadsOnlyAPart() async throws {
        for (path, text) in [("raiz.txt", "r"), ("app/a.txt", "a"), ("app/ios/i.txt", "i"), ("web \"x\"/w.txt", "w"), ("docs/d.txt", "d")] {
            let url = client.root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try await commit("uno")
        // Many commits at once.
        let commits = (1...60).map { "commit refs/heads/main\ncommitter Ana <a@b.c> \(1_700_000_000 + $0) +0000\ndata 4\npaso\n" + ($0 == 1 ? "from refs/heads/main^0\n" : "") + "\n" }
        try await GitRunner.run(["fast-import", "--quiet"], in: client.root, input: Data(commits.joined().utf8))
        for key in ["uploadpack.allowFilter", "uploadpack.allowAnySHA1InWant"] { try await GitRunner.run(["config", key, "true"], in: client.root) }
        let address = "file://" + client.root.path
        func exists(_ path: String, in client: GitClient) -> Bool { FileManager.default.fileExists(atPath: client.root.appendingPathComponent(path).path) }

        var options = CloneOptions(history: .recent)
        let recent = try await GitClient.open(try await GitClient.clone(address, into: folder, name: "reciente", options: options))
        #expect(try await recent.partialState() == PartialState(isShallow: true))
        try await recent.fetchWholeHistory()
        #expect(try await recent.partialState() == PartialState())
        #expect(try await GitRunner.run(["rev-list", "--count", "HEAD"], in: recent.root).trimmedString == "61")

        options = CloneOptions(choosesFolders: true)
        let part = try await GitClient.open(try await GitClient.clone(address, into: folder, name: "parte", options: options))
        #expect(try await part.partialState() == PartialState(isOnDemand: true, folders: []))
        // Git adds what was left out to the address.
        #expect(try await part.remotes().map(\.address) == [address])
        #expect(exists("raiz.txt", in: part) && !exists("app/a.txt", in: part))
        #expect(try await part.foldersToChoose() == ["app", "app/ios", "docs", "web \"x\""])
        try await part.setFolders(["app/ios", "web \"x\""])
        #expect(exists("app/ios/i.txt", in: part) && exists("web \"x\"/w.txt", in: part) && !exists("docs/d.txt", in: part))
        #expect(try await part.status().isClean)
        #expect(try await Set(part.partialState().folders ?? []) == ["app/ios", "web \"x\""])
        try await part.setFolders(nil)
        #expect(exists("docs/d.txt", in: part))
        #expect(try await part.partialState().folders == nil)
    }

    @Test func installsTheTerminalCommand() throws {
        let bin = folder.appendingPathComponent("bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        #expect(throws: CommandLineTool.InstallError.noFolder) { try CommandLineTool.install(in: ["/no/existe"], bundleID: "x") }
        let url = try CommandLineTool.install(in: ["/no/existe", bin.path], bundleID: "com.ejemplo")
        #expect(FileManager.default.isExecutableFile(atPath: url.path))
        #expect(try String(contentsOf: url, encoding: .utf8).contains("open -b com.ejemplo"))
        // Again over itself, but never over another program.
        _ = try CommandLineTool.install(in: [bin.path], bundleID: "com.ejemplo")
        try Data("otro".utf8).write(to: url)
        #expect(throws: CommandLineTool.InstallError.taken(url.path)) { try CommandLineTool.install(in: [bin.path], bundleID: "x") }
    }

    @Test func findsBranchesMergedWithSquashOrRebase() async throws {
        try write("1\n", "f.txt")
        let base = try await commit("uno")
        for name in ["squash", "rebase", "sin-fusionar"] {
            try await client.createBranch(name, at: base)
            for step in 1...2 { try write("\(step)\n", "\(name)-\(step).txt"); try await commit("\(name) \(step)") }
        }
        try await client.switchTo(branch: "main")
        try write("otro\n", "otro.txt")
        try await commit("en main")
        try await client.merge("squash", mode: .squash)
        try await client.commit(message: "squash entero", amend: false)
        try await GitRunner.run(["cherry-pick", "main..rebase"], in: client.root)
        let stale = try await client.staleBranches(mergedInto: "main", references: try await client.references(remotes: []))
        #expect(Set(stale) == [StaleBranch(name: "squash", reason: .squashed), StaleBranch(name: "rebase", reason: .squashed)])
    }

    @Test func findsBranchesToCleanUp() async throws {
        try write("1\n", "f.txt")
        try await commit("uno")
        for name in ["hecha", "en/worktree"] { try await GitRunner.run(["branch", name], in: client.root) }
        try await client.addWorktree(at: folder.appendingPathComponent("wt"), branch: "en/worktree", isNew: false)
        try await client.createBranch("pendiente", at: nil)
        try write("2\n", "f.txt")
        try await commit("dos")
        try await client.switchTo(branch: "main")
        let stale = try await client.staleBranches(mergedInto: "main", references: try await client.references(remotes: []))
        #expect(stale == [StaleBranch(name: "hecha", reason: .merged)])
        try await client.deleteBranches(["hecha"])
        #expect(try await client.references(remotes: []).branches.count == 3)
    }

    @Test func identityTemplateMessagesAndScripts() async throws {
        try await client.setIdentity(GitIdentity(name: "Otra Persona", email: "", signsCommits: false))
        #expect(await client.identity(isLocal: true) == GitIdentity(name: "Otra Persona"))
        try await client.setIdentity(GitIdentity(name: "Test", email: "test@example.com"))
        #expect(try await client.recentMessages().isEmpty)
        try write("Título\n# comentario\n", "plantilla.txt")
        try await GitRunner.run(["config", "commit.template", "plantilla.txt"], in: client.root)
        #expect(await client.commitTemplate() == "Título")
        let hash = try await commit("uno\n\ncuerpo")
        #expect(try await client.recentMessages() == ["uno\n\ncuerpo"])
        #expect(try await client.signature(of: hash) == .none)
        // Without git: a login shell may find another one, which depends on each Mac.
        let output = try await client.runScript("echo \"$BRANCH:${PWD:t}\"", variables: ["BRANCH": "a; echo mal"])
        #expect(output == "a; echo mal:repo\n")
        await #expect(throws: GitError.self) { try await self.client.runScript("echo fallo >&2; exit 3", variables: [:]) }
    }

    @Test func readsBothVersionsOfAFile() async throws {
        try write("viejo", "i.png")
        let first = try await commit("uno")
        try write("nuevo", "i.png")
        let file = try #require(try await client.status().unstaged.first)
        func read(_ source: DiffSource) async -> FileVersions {
            await client.versions(of: FileSelection(file: file, source: source))
        }
        #expect(await read(.unstaged) == FileVersions(old: Data("viejo".utf8), new: Data("nuevo".utf8)))
        try await client.stage([file])
        #expect(await read(.staged) == FileVersions(old: Data("viejo".utf8), new: Data("nuevo".utf8)))
        #expect(await read(.commit(first)) == FileVersions(old: nil, new: Data("viejo".utf8)))
    }
}
