import AppKit
import Foundation
import SwiftUI
import Testing
@testable import VOTkraken

/// What the window asks the repository to do, above all what cannot be undone.
@MainActor @Suite final class StoreActionTests {
    let folder: URL
    let client: GitClient
    let store: RepositoryStore

    init() async throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("vot acciones \(UUID().uuidString)")
        client = try await ExtrasTests.makeRepository(folder.appendingPathComponent("repo"))
        store = RepositoryStore(client: client)
        try write("uno\ndos\ntres\n", "f.txt")
        try await git("add", ".")
        try await git("commit", "-m", "base")
        await store.refresh()
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func write(_ text: String, _ path: String) throws { try Data(text.utf8).write(to: client.root.appendingPathComponent(path)) }
    private func read(_ path: String) throws -> String { String(decoding: try client.readFile(path), as: UTF8.self) }

    @discardableResult
    private func git(_ arguments: String...) async throws -> String { try await GitRunner.run(arguments, in: client.root).trimmedString }

    /// Presses the button of the alert.
    private func confirm() async throws {
        let confirmation = try #require(store.confirmation)
        store.confirmation = nil
        await confirmation.action()
    }

    // MARK: Discarding

    @Test func discardedChangesCanBePutBack() async throws {
        try write("uno\ncambio\ntres\n", "f.txt")
        await store.refresh()
        let file = try #require(store.status.unstaged.first)
        store.confirmDiscard(file)
        // Nothing happens until the answer.
        #expect(try read("f.txt") == "uno\ncambio\ntres\n" && store.reverted == nil)
        try await confirm()
        #expect(try read("f.txt") == "uno\ndos\ntres\n" && store.status.isClean)
        await store.undoRevert()
        #expect(try read("f.txt") == "uno\ncambio\ntres\n" && store.errorMessage == nil && store.reverted == nil)
    }

    @Test func puttingBackNeverOverwritesNewerWork() async throws {
        try write("cambio\n", "f.txt")
        await store.refresh()
        store.confirmDiscard(try #require(store.status.unstaged.first))
        try await confirm()
        try write("más nuevo\n", "f.txt")
        await store.undoRevert()
        #expect(try read("f.txt") == "más nuevo\n" && store.errorMessage != nil)
    }

    @Test func discardsOneHunkAndPutsItBack() async throws {
        try write("uno\ncambio\ntres\n", "f.txt")
        await store.refresh()
        await store.show(FileSelection(file: try #require(store.status.unstaged.first), source: .unstaged))
        store.confirmDiscard(try #require(store.diff?.hunks.first))
        try await confirm()
        #expect(try read("f.txt") == "uno\ndos\ntres\n")
        await store.undoRevert()
        #expect(try read("f.txt") == "uno\ncambio\ntres\n")
    }

    /// Only what is offered can be kept: not a link, whose contents are somewhere else.
    @Test func linksAreDiscardedWithoutACopy() async throws {
        let link = client.root.appendingPathComponent("enlace")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "f.txt")
        try await git("add", ".")
        try await git("commit", "-m", "enlace")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "otro")
        await store.refresh()
        store.confirmDiscard(try #require(store.status.unstaged.first))
        try await confirm()
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "f.txt" && store.reverted == nil)
    }

    // MARK: Recovering what was discarded

    @Test func whatWasDiscardedCanBeRecoveredLater() async throws {
        for text in ["primero\n", "segundo\n"] {
            try write(text, "f.txt")
            await store.refresh()
            store.confirmDiscard(try #require(store.status.unstaged.first))
            try await confirm()
        }
        // As after closing the app: nothing is left in memory.
        let later = RepositoryStore(client: client)
        await later.refresh()
        let copies = await later.discardedChanges()
        #expect(copies.map(\.path) == ["f.txt", "f.txt"] && later.status.isClean)
        await later.recover(try #require(copies.last))
        #expect(try read("f.txt") == "primero\n" && later.errorMessage == nil)
        // What the file had is kept too.
        await later.recover(try #require(copies.first))
        #expect(try read("f.txt") == "segundo\n")
        await later.undoRevert()
        #expect(try read("f.txt") == "primero\n")
        await later.forget(await later.discardedChanges())
        #expect(await later.discardedChanges().isEmpty)
    }

    @Test func puttingBackOrFailingLeavesNoCopies() async throws {
        try write("cambio\n", "f.txt")
        await store.refresh()
        store.confirmDiscard(try #require(store.status.unstaged.first))
        try await confirm()
        #expect(await store.discardedChanges().count == 1)
        await store.undoRevert()
        #expect(await store.discardedChanges().isEmpty)
        await store.discard("f.txt", "Falla") { _ in throw CancellationError() }
        #expect(await store.discardedChanges().isEmpty)
        #expect(try read("f.txt") == "cambio\n")
    }

    /// A new file goes to the Trash, so a copy would be one too many.
    @Test func recoversAFileThatIsNoLongerThere() async throws {
        try FileManager.default.createDirectory(at: client.root.appendingPathComponent("a"), withIntermediateDirectories: true)
        try write("uno\n", "a/b.txt")
        try await git("add", ".")
        try await git("commit", "-m", "dos")
        try write("cambio\n", "a/b.txt")
        await store.refresh()
        store.confirmDiscard(try #require(store.status.unstaged.first))
        try await confirm()
        try await git("rm", "-r", "a")
        try await git("commit", "-m", "tres")
        await store.refresh()
        await store.recover(try #require(await store.discardedChanges().first))
        #expect(try read("a/b.txt") == "cambio\n" && store.errorMessage == nil)
    }

    @Test func hardResetKeepsACopyOfEachChangedFile() async throws {
        try write("preparado\n", "g.txt")
        try await git("add", ".")
        try write("cambio\n", "f.txt")
        await store.refresh()
        await store.reset(to: try #require(store.commits.first { !$0.isWIP }), mode: .hard)
        try await confirm()
        #expect(store.status.isClean)
        #expect(await store.discardedChanges().map(\.path).sorted() == ["f.txt", "g.txt"])
    }

    @Test func takingOneSideKeepsWhatWasResolvedByHand() async throws {
        try await pickTwo()
        try write("a mano\n", "f.txt")
        await store.refresh()
        await store.resolve(try #require(store.status.unstaged.first { $0.path == "f.txt" }), using: .ours)
        #expect(try read("f.txt") == "main\n")
        await store.recover(try #require(await store.discardedChanges().first))
        #expect(try read("f.txt") == "a mano\n")
    }

    @Test func aDeletedStashComesBack() async throws {
        try write("guardado\n", "f.txt")
        await store.stash(named: "con nombre")
        let stash = try #require(store.stashes.first)
        store.confirmDrop(stash)
        try await confirm()
        #expect(store.stashes.isEmpty)
        let dropped = try #require(await store.droppedStashes().first)
        #expect(dropped.hash == stash.hash && dropped.message == stash.message)
        // It is not one more branch of the graph.
        #expect(!store.commits.contains { $0.hash == stash.hash })
        await store.recover(dropped)
        #expect(store.stashes == [stash] && store.errorMessage == nil)
        #expect(await store.droppedStashes().isEmpty)

        let old = try await client.keep(stash, date: .now - 31 * 24 * 3600)
        #expect(try await client.droppedStashes(now: old.date) == [old])
        #expect(try await client.droppedStashes().isEmpty)
        #expect(try await git("for-each-ref", "refs/votkraken").isEmpty)
    }

    @Test func restoringAVersionKeepsTheCurrentOne() async throws {
        try write("sin commit\n", "f.txt")
        await store.refresh()
        store.confirmRestore("f.txt", from: try await client.resolve("HEAD"))
        try await confirm()
        #expect(try read("f.txt") == "uno\ndos\ntres\n")
        await store.recover(try #require(await store.discardedChanges().first))
        #expect(try read("f.txt") == "sin commit\n")
    }

    @Test func oldAndExcessiveCopiesGoAway() async throws {
        let changes = try await client.discardedChanges()
        let first = try #require(try changes.keep("f.txt")), second = try #require(try changes.keep("f.txt"))
        #expect(changes.all().count == 2)
        changes.clean(keeping: second, now: .now.addingTimeInterval(31 * 24 * 3600))
        #expect(changes.all() == [second] && !FileManager.default.fileExists(atPath: changes.contents(of: first).path))
        // Only for the user.
        let folder = changes.contents(of: second).deletingLastPathComponent()
        #expect(try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int == 0o700)
    }

    /// The list may come inside a folder made by someone else.
    @Test func copiesNeverLeadOutOfTheRepository() async throws {
        #expect(["a", "a/b.txt", ".github/x", "a b/ñ"].allSatisfy(DiscardedChanges.isSafe))
        #expect(["/etc/hosts", "../x", "a/../../x", ".git/hooks/pre-commit", "a/.GIT/config", "", "a//b", "./a"].allSatisfy { !DiscardedChanges.isSafe($0) })
        let changes = try await client.discardedChanges()
        #expect(try changes.keep("../repo/f.txt") == nil)
        let copy = try #require(try changes.keep("f.txt"))
        let fake = DiscardedChange(id: copy.id, path: ".git/hooks/f.txt", size: 1)
        try SavedFile.save(fake, to: changes.folder.appendingPathComponent("\(copy.id.uuidString).json"))
        #expect(changes.all().isEmpty)
        // Nor through a folder that is a link.
        try FileManager.default.createSymbolicLink(at: client.root.appendingPathComponent("fuera"), withDestinationURL: folder)
        #expect(throws: GitError.self) { try client.create("fuera/x.txt", with: Data()) }
        #expect(throws: (any Error).self) { try client.create("f.txt", with: Data()) }
    }

    // MARK: Staging and committing

    @Test func asksBeforeStagingASecretAndRemembersTheAnswer() async throws {
        try write("clave = ghp_\(String(repeating: "a", count: 36))\n", "nuevo.txt")
        await store.refresh()
        let file = try #require(store.status.unstaged.first)
        await store.stage([file])
        #expect(store.status.staged.isEmpty)
        try await confirm()
        #expect(store.status.staged.map(\.path) == ["nuevo.txt"])
        await store.unstage([file])
        #expect(store.status.staged.isEmpty)
        await store.stage([file])
        #expect(store.confirmation == nil && store.status.staged.count == 1)
    }

    @Test func stagesAndUnstagesTheOpenFile() async throws {
        #expect(!store.canToggleStaging)
        try write("otro\n", "f.txt")
        await store.refresh()
        await store.show(FileSelection(file: try #require(store.status.unstaged.first), source: .unstaged))
        await store.toggleStagingOfSelectedFile()
        #expect(store.status.staged.map(\.path) == ["f.txt"] && store.status.unstaged.isEmpty)
        await store.show(FileSelection(file: try #require(store.status.staged.first), source: .staged))
        await store.toggleStagingOfSelectedFile()
        #expect(store.status.staged.isEmpty && store.status.unstaged.map(\.path) == ["f.txt"])
    }

    @Test func commitsPushesAndAmends() async throws {
        let remote = folder.appendingPathComponent("remoto.git")
        try await GitRunner.run(["init", "--bare", "-b", "main", remote.path], in: folder)
        await store.push()
        #expect(store.errorMessage != nil)
        store.errorMessage = nil
        await store.saveRemote(Remote(name: "origin", address: remote.path), isNew: true)

        try write("otro\n", "f.txt")
        await store.refresh()
        await store.stage(store.status.unstaged)
        store.commitMessage = "dos"
        await store.commit(pushing: true)
        #expect(store.commitMessage.isEmpty && store.errorMessage == nil)
        #expect(try await GitRunner.run(["log", "--format=%s", "main"], in: remote).trimmedString == "dos\nbase")

        await store.setAmending(true)
        #expect(store.commitMessage == "dos" && !store.canPushAfterCommit)
        store.commitMessage = "dos, mejor"
        await store.commit()
        #expect(try await git("log", "--format=%s") == "dos, mejor\nbase")
        // Rewritten: only with force, and only after asking.
        await store.confirmForcePush()
        #expect(try await GitRunner.run(["log", "-1", "--format=%s", "main"], in: remote).trimmedString == "dos")
        try await confirm()
        #expect(try await GitRunner.run(["log", "-1", "--format=%s", "main"], in: remote).trimmedString == "dos, mejor")

        store.confirmDelete(try #require(store.remotes.first))
        #expect(store.remotes.count == 1)
        try await confirm()
        #expect(store.remotes.isEmpty)
    }

    // MARK: Branches

    @Test func createsRenamesAndDeletesBranchesAndTags() async throws {
        await store.create(.branch(at: nil), named: "rama")
        #expect(store.status.branch == "rama")
        await store.create(.rename(try #require(store.currentBranch)), named: "otra")
        #expect(store.status.branch == "otra")
        await store.checkout(try #require(store.references.branches.first { $0.name == "main" }))
        #expect(store.status.branch == "main")

        store.confirmDelete(try #require(store.references.branches.first { $0.name == "otra" }))
        #expect(store.references.branches.count == 2)
        try await confirm()
        #expect(store.references.branches.map(\.name) == ["main"])

        await store.create(.tag(at: try await client.resolve("HEAD")), named: "v1")
        store.confirmDelete(try #require(store.references.tags.first))
        try await confirm()
        #expect(store.references.tags.isEmpty && store.errorMessage == nil)
    }

    @Test func hardResetAsksAndCanBeUndone() async throws {
        let base = try #require(store.commits.first { !$0.isWIP })
        try write("otro\n", "f.txt")
        try await git("commit", "-am", "dos")
        let second = try await client.resolve("HEAD")
        await store.refresh()
        await store.reset(to: base, mode: .hard)
        #expect(try await client.resolve("HEAD") == second)
        try await confirm()
        #expect(try await client.resolve("HEAD") == base.hash)
        await store.undo()
        #expect(try await client.resolve("HEAD") == second)
    }

    /// Cherry-picks two commits: the first one has conflicts in `f.txt` and the second one brings `g.txt`.
    private func pickTwo() async throws {
        try await git("switch", "-c", "rama")
        try write("rama\n", "f.txt")
        try await git("commit", "-am", "con conflicto")
        try write("g\n", "g.txt")
        try await git("add", ".")
        try await git("commit", "-m", "sin conflicto")
        await store.refresh()
        let commits = store.commits.filter { !$0.isWIP }.prefix(2)
        try await git("switch", "main")
        try write("main\n", "f.txt")
        try await git("commit", "-am", "en main")
        await store.refresh()
        await store.cherryPick(commits.reversed())
        // It warns of the conflicts first.
        try await confirm()
    }

    @Test func skipsACommitThatIsLeftEmpty() async throws {
        try await pickTwo()
        #expect(store.operation == .cherryPick && store.status.hasConflicts && !store.isCommitEmpty)
        await store.resolve(try #require(store.status.unstaged.first { $0.path == "f.txt" }), using: .ours)
        #expect(store.isCommitEmpty)
        // Nothing to lose, so it does not ask.
        await store.skipCommit()
        #expect(store.confirmation == nil && store.operation == nil && store.errorMessage == nil)
        #expect(try read("g.txt") == "g\n" && read("f.txt") == "main\n")
    }

    @Test func skippingWithConflictsAsksFirst() async throws {
        try await pickTwo()
        await store.skipCommit()
        #expect(store.operation == .cherryPick)
        try await confirm()
        #expect(store.operation == nil && store.status.isClean)
        #expect(try read("g.txt") == "g\n" && read("f.txt") == "main\n")
    }

    /// With the button for commits instead of the one to continue.
    @Test func committingApartDoesNotForgetTheRest() async throws {
        try await pickTwo()
        try write("resuelto\n", "f.txt")
        try await git("add", ".")
        try await git("commit", "-m", "a mano")
        await store.refresh()
        #expect(store.operation == .cherryPick)
        await store.continueOperation()
        #expect(store.operation == nil && store.errorMessage == nil)
        #expect(try read("g.txt") == "g\n" && read("f.txt") == "resuelto\n")
    }

    @Test func theServerSaysWhichIsTheMainBranch() async throws {
        #expect(store.references.defaultBranch == "main")
        try await git("remote", "add", "origin", client.root.path)
        try await git("update-ref", "refs/remotes/origin/main", "HEAD")
        try await git("update-ref", "refs/remotes/origin/trunk", "HEAD")
        try await git("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/trunk")
        await store.refresh()
        #expect(store.references.defaultBranch == "origin/trunk")
        #expect(store.references.remoteBranches.map(\.name).sorted() == ["main", "trunk"])
        // The branch may be gone since then.
        try await git("update-ref", "-d", "refs/remotes/origin/trunk")
        await store.refresh()
        #expect(store.references.defaultBranch == "origin/main")
    }

    @Test func revertsAMerge() async throws {
        try await git("switch", "-c", "rama")
        try write("g\n", "g.txt")
        try await git("add", ".")
        try await git("commit", "-m", "en rama")
        try await git("switch", "main")
        try await git("merge", "--no-ff", "-m", "fusión", "rama")
        await store.refresh()
        store.confirmRevertMerge(try #require(store.commits.first { $0.parents.count == 2 }))
        try await confirm()
        #expect(store.errorMessage == nil && !FileManager.default.fileExists(atPath: client.root.appendingPathComponent("g.txt").path))
        await store.undo()
        #expect(try read("g.txt") == "g\n")
    }

    @Test func abortsAMergeOnlyAfterAsking() async throws {
        try await git("switch", "-c", "rama")
        try write("rama\n", "f.txt")
        try await git("commit", "-am", "en rama")
        try await git("switch", "main")
        try write("main\n", "f.txt")
        try await git("commit", "-am", "en main")
        await store.refresh()
        await store.merge("rama", mode: .configured)
        #expect(store.operation == .merge && store.status.hasConflicts)
        store.confirmAbortOperation()
        #expect(store.operation == .merge)
        try await confirm()
        #expect(store.operation == nil && store.status.isClean)
        #expect(try read("f.txt") == "main\n")
    }

    // MARK: Files

    @Test func ignoresAndRestores() async throws {
        try write("x\n", "salida.log")
        await store.ignore("*.log")
        #expect(store.status.unstaged.map(\.path) == [".gitignore"])
        let old = try await client.resolve("HEAD")
        try write("otro\n", "f.txt")
        try await git("commit", "-am", "dos")
        store.confirmRestore("f.txt", from: old)
        #expect(try read("f.txt") == "otro\n")
        try await confirm()
        #expect(try read("f.txt") == "uno\ndos\ntres\n")
    }

    @Test func pinsAndIdentityBelongToTheRepository() async throws {
        store.togglePin("refs/heads/main")
        #expect(RepositoryStore(client: client).pins == ["refs/heads/main"])
        store.togglePin("refs/heads/main")
        #expect(RepositoryStore(client: client).pins.isEmpty)
        await store.setIdentity(GitIdentity(name: "Eva", email: "eva@example.com", signsCommits: false))
        #expect(try await git("config", "--local", "user.name") == "Eva")
    }
}

/// Small things that nothing else looks at.
@MainActor @Suite struct KeepingTests {
    /// With a server that does not exist, and removed at the end.
    @Test func keepsTokensInTheKeychain() throws {
        let host = "prueba-\(UUID().uuidString.lowercased()).invalid"
        defer { TokenStore.save("", for: host) }
        #expect(!TokenStore.exists(host) && TokenStore.read(host) == nil)
        try #require(TokenStore.save("uno", for: host))
        #expect(TokenStore.exists(host) && TokenStore.credential(host) == Credential(token: "uno"))
        let session = Credential(token: "dos", refreshToken: "r", expires: Date(timeIntervalSince1970: 2_000_000_000))
        #expect(TokenStore.save(session, for: host) && TokenStore.credential(host) == session)
        #expect(!TokenStore.exists("otro-" + host))
        #expect(TokenStore.save("", for: host) && !TokenStore.exists(host))
        #expect(TokenStore.save("", for: host))
    }

    @Test func forgetsTheRepositoriesThatWereDeleted() throws {
        let suite = "vot.\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let here = FileManager.default.temporaryDirectory.path
        let kept = ["draft:" + here, "pins:/no/existe/en-lista", "visibility:/Volumes/sin-conectar-\(UUID().uuidString)/repo", "otra:/no/existe"]
        for key in kept + ["draft:/no/existe", "pins:/no/existe", "visibility:/no/existe"] { defaults.set("x", forKey: key) }
        AppModel.forgetDeleted(in: defaults, keeping: ["/no/existe/en-lista"])
        #expect(Set(defaults.persistentDomain(forName: suite)?.keys.map { $0 } ?? []) == Set(kept))
    }

    @Test func worksOutSlowThingsOnlyWhenTheyChange() {
        let memo = Memo<Int, String>()
        var times = 0
        for key in [1, 1, 2, 2, 1] { #expect(memo(key) { times += 1; return "\(key)" } == "\(key)") }
        #expect(times == 3)
    }

    /// Bigger than what used to be read, and with what looks like a mark everywhere.
    @Test func findsSecretsInBigFiles() {
        var big = Data(String(repeating: "task-list y nada más\n", count: 150_000).utf8)
        #expect(StagingRisk.secret(in: big) == nil)
        big += Data("clave = AKIA\(String(repeating: "A", count: 16))\n".utf8)
        #expect(StagingRisk.secret(in: big) != nil)
        #expect(StagingRisk.secret(in: Data("-----BEGIN OPENSSH PRIVATE KEY-----".utf8)) != nil)
    }

    /// 4.5 to 1 is the least for small text.
    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua]) func textCanBeRead(in name: NSAppearance.Name) throws {
        func parts(_ color: Color) throws -> [Double] {
            var found: NSColor?
            try #require(NSAppearance(named: name)).performAsCurrentDrawingAppearance { found = NSColor(color).usingColorSpace(.sRGB) }
            let color = try #require(found)
            return [color.redComponent, color.greenComponent, color.blueComponent]
        }
        func light(_ parts: [Double]) -> Double {
            zip(parts, [0.2126, 0.7152, 0.0722]).reduce(0) { $0 + ($1.0 <= 0.04045 ? $1.0 / 12.92 : pow(($1.0 + 0.055) / 1.055, 2.4)) * $1.1 }
        }
        func contrast(_ a: [Double], _ b: [Double]) -> Double {
            let (a, b) = (light(a), light(b))
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }
        let texts = ["accent": Theme.accent, "added": Theme.added, "removed": Theme.removed, "warning": Theme.warning, "neutral": Theme.neutral,
                     "blue": Theme.blue, "violet": Theme.violet, "pink": Theme.pink, "orange": Theme.orange, "yellow": Theme.yellow,
                     "comment": Theme.Code.comment, "string": Theme.Code.string, "keyword": Theme.Code.keyword, "type": Theme.Code.type, "number": Theme.Code.number]
        let panel = try parts(Theme.panel)
        for (title, color) in texts {
            let text = try parts(color), tag = zip(text, panel).map { $0 * 0.16 + $1 * 0.84 }
            for background in try [Theme.background, Theme.panel, Theme.raised, Theme.sidebar].map(parts) + [tag] {
                #expect(contrast(text, background) >= 4.5, "\(title)")
            }
        }
    }
}
