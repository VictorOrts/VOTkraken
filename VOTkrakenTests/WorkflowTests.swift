import Foundation
import Testing
@testable import VOTkraken

@Suite struct FoldingTests {
    private func commit(_ hash: String, _ parents: String...) -> Commit {
        Commit(hash: hash, parents: parents, author: "a", email: "a@e.com", date: .now, subject: hash)
    }

    @Test func hidesWhatOnlyTheMergeBrings() {
        // main: m2 - m1 - b - a;  feature: f2 - f1 - b;  inner merge: f2 merges x.
        let commits = [commit("m2", "m1", "f2"), commit("f2", "f1", "x"), commit("m1", "b"), commit("x", "b"), commit("f1", "b"), commit("b", "a"), commit("a")]
        var folding = MergeFolding()
        #expect(folding.apply(to: commits, head: "m2").commits == commits)
        folding.toggle("m2")
        let result = folding.apply(to: commits, head: "m2")
        #expect(result.commits.map(\.hash) == ["m2", "m1", "b", "a"])
        #expect(result.commits[0].parents == ["m1"])
        #expect(result.counts == ["m2": 3])
        #expect(result.owners == ["f2": "m2", "f1": "m2", "x": "m2"])
        // HEAD always stays on screen.
        #expect(folding.apply(to: commits, head: "f1").commits.map(\.hash).contains("f1"))
        #expect(MergeFolding(foldsAll: true, exceptions: ["m2"]).apply(to: commits, head: nil).commits.map(\.hash) == ["m2", "f2", "m1", "f1", "b", "a"])
    }
}

@Suite struct SuggestionTests {
    private func comment(_ body: String, line: Int?, start: Int? = nil, side: String = "RIGHT") -> PublishedComment {
        PublishedComment(id: 1, body: body, user: nil, createdAt: .now, path: "f", line: line, side: side, inReplyToId: nil, startLine: start)
    }

    @Test func readsBothDialects() throws {
        let gitHub = try #require(Suggestion(comment("Mejor:\r\n```suggestion\r\nx\r\ny\r\n```", line: 3, start: 2)))
        #expect(gitHub.lines == 2...3 && gitHub.replacement == ["x", "y"])
        let gitLab = try #require(Suggestion(comment("```suggestion:-1+1\nz\n```", line: 3)))
        #expect(gitLab.lines == 2...4 && gitLab.replacement == ["z"])
        #expect(Suggestion(comment("```swift\nx\n```", line: 3)) == nil)
        #expect(Suggestion(comment("```suggestion\nx\n```", line: nil)) == nil)
        #expect(Suggestion(comment("```suggestion\nx\n```", line: 3, side: "LEFT")) == nil)
        // Anyone can write these, and they must not stop the app.
        for range in ["-0+9223372036854775807", "-9223372036854775807+0", "-3+0", "-99999999999999999999+0"] {
            #expect(Suggestion(comment("```suggestion:\(range)\nx\n```", line: 3)) == nil, "\(range)")
        }
        #expect(Suggestion(comment("```suggestion\nx\n```", line: 0)) == nil)
    }

    @Test func appliesOnlyWhereItBelongs() throws {
        let suggestion = try #require(Suggestion(comment("```suggestion\nB\n```", line: 2)))
        #expect(suggestion.apply(to: "a\r\nb\r\nc\r\n", reviewed: "a\nb\nc\n") == "a\r\nB\r\nc\r\n")
        #expect(suggestion.apply(to: "nueva\na\nb\nc\n", reviewed: "a\nb\nc\n") == "nueva\na\nB\nc\n")
        #expect(suggestion.apply(to: "a\ncambiada\nc\n", reviewed: "a\nb\nc\n") == nil)
        #expect(suggestion.apply(to: "x\ny\nb\nb\n", reviewed: "a\nb\nc\n") == nil)
    }
}

@Suite struct WatchTests {
    @Test func announcesOnlyNews() {
        let old = ForgeWatch(reviews: [1: "uno"], checks: [5: .running, 6: .failed, 7: .running],
                             titles: [5: "cinco", 6: "seis", 7: "siete"], heads: [5: "a", 6: "b", 7: "c"])
        let new = ForgeWatch(reviews: [1: "uno", 2: "dos"], checks: [5: .passed, 6: .failed, 7: .running], titles: old.titles, heads: old.heads)
        let events = new.events(since: old, repository: "o/r")
        #expect(events.map(\.body) == ["#2 dos", "#5 cinco"])
        #expect(events.map(\.number) == [2, 5])
        #expect(new.events(since: new, repository: "o/r").isEmpty)
    }

    @Test func announcesChecksThatFinishBetweenTwoLooks() {
        func numbers(_ new: ForgeWatch, since old: ForgeWatch) -> [Int] { new.events(since: old, repository: "o/r").map(\.number) }
        let old = ForgeWatch(checks: [1: .passed], heads: [1: "a", 2: "b"], unread: [3])
        // Another commit with the same result, the first checks of a commit, and a new pull request.
        #expect(numbers(ForgeWatch(checks: [1: .passed], heads: [1: "z"]), since: old) == [1])
        #expect(numbers(ForgeWatch(checks: [2: .failed], heads: [2: "b"]), since: old) == [2])
        #expect(numbers(ForgeWatch(checks: [4: .passed], heads: [4: "d"]), since: old) == [4])
        // Run again on the same commit.
        #expect(numbers(ForgeWatch(checks: [1: .failed], heads: [1: "a"]), since: old) == [1])
        // They could not be read before, so they may be old.
        #expect(numbers(ForgeWatch(checks: [3: .passed], heads: [3: "c"]), since: old).isEmpty)
        #expect(numbers(ForgeWatch(checks: [4: .running], heads: [4: "d"]), since: old).isEmpty)
    }

    @Test func alertsRememberWhatToOpen() throws {
        let folder = URL(fileURLWithPath: "/tmp/mi repo")
        let target = try #require(Notifier.target(of: Notifier.info(folder: folder, number: 7)))
        #expect(target.folder == folder && target.number == 7)
        #expect(Notifier.target(of: [:]) == nil)
    }
}

@Suite struct StatisticsTests {
    @Test func countsByAuthorWeekAndHour() throws {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        // Monday 2026-01-05 10:00 and Monday 2026-01-19 23:00: one empty week in between.
        let data = Data("Ana\u{1f}1767607200\0Ana\u{1f}1768863600\0Luis\u{1f}1767607200\0".utf8)
        let all = RepositoryStatistics(data, calendar: calendar)
        #expect(all.total == 3 && all.authors.map(\.key) == ["Ana", "Luis"])
        #expect(all.weeks.map(\.count) == [2, 0, 1])
        #expect(all.hours[10].count == 2 && all.hours[23].count == 1)
        let one = RepositoryStatistics(data, author: "Luis", calendar: calendar)
        #expect(one.total == 1 && one.authors.count == 2)
        #expect(RepositoryStatistics(Data()).weeks.isEmpty)
        // A few weeks still leave room for twelve.
        #expect(all.shownWeeks.upperBound.timeIntervalSince(all.shownWeeks.lowerBound) >= 12 * 7 * 24 * 3600)
        #expect(all.shownWeeks.contains(all.weeks[0].key))
    }
}

@Suite struct TranslationTests {
    @Test func titlesExistInEnglish() throws {
        let english = try #require(Bundle.main.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:)))
        let titles = Workspace.allCases.map(\.rawValue) + FileCategory.allCases.map(\.rawValue) + CodemapColoring.allCases.map(\.rawValue)
            + CommitSearchScope.allCases.map(\.rawValue) + Appearance.allCases.map(\.rawValue)
        for title in titles { #expect(english.localizedString(forKey: title, value: "?", table: nil) != "?", "\(title)") }
        #expect(english.localizedString(forKey: "Cambios", value: nil, table: nil) == "Changes")
    }
}

@Suite struct ForgeTests {
    @Test func recognisesServers() {
        let nested = ForgeRepository(address: "git@gitlab.com:grupo/sub/repo.git", custom: [])
        #expect(nested?.kind == .gitLab && nested?.path == "grupo/sub/repo")
        #expect(ForgeRepository(address: "https://bitbucket.org/o/r.git", custom: [])?.kind == .bitbucket)
        #expect(ForgeRepository(address: "https://github.com/a/b/c", custom: []) == nil)
        let own = [ForgeHost(host: "Git.Example.com", kind: .gitHub)]
        let enterprise = ForgeRepository(address: "ssh://git@git.example.com:2222/o/r.git", custom: own)
        #expect(enterprise?.kind == .gitHub && enterprise?.host == "git.example.com")
        let client = GitHubClient(repository: enterprise!, token: "t")
        #expect(client.http.base == "https://git.example.com/api/v3/repos/o/r/")
    }

    /// The token goes to the server in Settings, and to no other that shares its name.
    @Test func recognisesServersWithAPort() throws {
        let own = [ForgeHost(host: ForgeHost.name(in: "https://Git.example.com:8443/grupo"), kind: .gitLab)]
        for address in ["https://git.example.com:8443/o/r.git", "git@git.example.com:o/r.git", "ssh://git@git.example.com:2222/o/r.git"] {
            let found = try #require(ForgeRepository(address: address, custom: own), "\(address)")
            #expect(found.host == "git.example.com:8443" && found.webURL.absoluteString == "https://git.example.com:8443/o/r")
            #expect(GitLabClient(repository: found, token: "t").http.base.hasPrefix("https://git.example.com:8443/api/v4/"))
        }
        for address in ["https://git.example.com/o/r.git", "https://git.example.com:9000/o/r.git"] {
            #expect(ForgeRepository(address: address, custom: own) == nil, "\(address)")
        }
        #expect(ForgeRepository(address: "https://github.com:8443/o/r.git", custom: []) == nil)
        #expect(ForgeRepository(address: "https://git.example.com:8443/o/r.git", custom: [ForgeHost(host: "git.example.com", kind: .gitLab)]) == nil)
    }

    @Test func choosesBitbucketCredentials() throws {
        let repository = try #require(ForgeRepository(address: "https://bitbucket.org/o/r", custom: []))
        #expect(BitbucketClient(repository: repository, token: "abc").http.headers["Authorization"] == "Bearer abc")
        #expect(BitbucketClient(repository: repository, token: "a@e.com:t").http.headers["Authorization"] == "Basic YUBlLmNvbTp0")
        #expect(BitbucketClient(repository: repository, token: nil).http.headers["Authorization"] == nil)
    }
}

@MainActor @Suite final class WorkflowTests {
    let folder: URL
    let client: GitClient

    init() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("votkraken-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await GitRunner.run(["init", "-b", "main"], in: folder)
        for (key, value) in [("user.name", "Ana"), ("user.email", "ana@example.com"), ("commit.gpgsign", "false"), ("tag.gpgsign", "false")] {
            try await GitRunner.run(["config", key, value], in: folder)
        }
        client = try await GitClient.open(folder)
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    @discardableResult
    private func commit(_ text: String, _ path: String, _ message: String) async throws -> String {
        try Data(text.utf8).write(to: folder.appendingPathComponent(path))
        try await client.run("add", "-A")
        try await client.commit(message: message, amend: false)
        return try await client.resolve("HEAD")
    }

    private func subjects(_ ref: String = "HEAD") async throws -> [String] {
        try await client.run("log", "--format=%s", ref).trimmedString.components(separatedBy: "\n")
    }

    @Test func predictsConflictsWithoutTouchingAnything() async throws {
        let base = try await commit("1\n", "a.txt", "base")
        try await client.run("switch", "-c", "rama")
        let clean = try await commit("x\n", "b.txt", "limpio")
        let clash = try await commit("rama\n", "a.txt", "choca")
        try await client.run("switch", "main")
        try await commit("main\n", "a.txt", "en main")
        let head = try await client.resolve("HEAD")
        let commits = try await client.commitsToRebase("rama", onto: "main")
        #expect(commits.map(\.hash) == [clean, clash])
        let conflict = try await client.firstConflict(picking: commits, onto: "main")
        #expect(conflict?.commit.hash == clash && conflict?.files == ["a.txt"])
        #expect(try await client.firstConflict(picking: [commits[0]], onto: "main") == nil)
        #expect(try await client.firstConflict(picking: commits, onto: base) == nil)
        #expect(try await client.resolve("HEAD") == head)
        #expect(try await client.status().isClean)

        // The store asks instead of leaving a half-done cherry-pick.
        let store = RepositoryStore(client: client)
        await store.refresh()
        await store.cherryPick(clash)
        #expect(store.confirmation != nil && store.operation == nil)
        store.confirmation = nil
        await store.cherryPick(clean)
        #expect(store.confirmation == nil && store.errorMessage == nil)
        #expect(try await subjects().first == "limpio")
    }

    @Test func movesAndJoinsCommits() async throws {
        try await commit("0", "a.txt", "base")
        let one = try await commit("1", "1.txt", "uno")
        try await commit("2", "2.txt", "dos")
        let three = try await commit("3", "3.txt", "tres")
        let store = RepositoryStore(client: client)
        await store.refresh()
        await store.complete(CommitDrop(source: three, target: one), .below)
        #expect(store.errorMessage == nil)
        #expect(try await subjects() == ["dos", "uno", "tres", "base"])
        let hashes = store.commits.filter { !$0.isWIP }.map(\.hash)
        await store.complete(CommitDrop(source: hashes[0], target: hashes[2]), .squash)
        #expect(store.errorMessage == nil)
        #expect(try await subjects() == ["uno", "tres", "base"])
        let joined = try await client.detail(store.commits[1].hash)
        #expect(Set(joined.files.map(\.path)) == ["2.txt", "3.txt"])
        #expect(joined.message.contains("tres") && joined.message.contains("dos"))
    }

    @Test func foldsMergesInTheStore() async throws {
        try await commit("0", "a.txt", "base")
        try await client.run("switch", "-c", "rama")
        let hidden = try await commit("1", "1.txt", "dentro")
        try await client.run("switch", "main")
        try await client.run("merge", "--no-ff", "--no-edit", "rama")
        let store = RepositoryStore(client: client)
        await store.refresh()
        #expect(store.graph.rows.count == 3)
        await store.setFoldsAllMerges(true)
        #expect(store.graph.rows.count == 2 && store.foldedCounts.values.first == 1)
        await store.showInGraph(hidden) // Opens the merge that hides it.
        #expect(store.graph.rows.count == 3 && store.selection == .commit(hidden))
    }

    @Test func conflictsOpenInsteadOfAnError() async throws {
        try await commit("0", "a.txt", "base")
        try await client.run("switch", "-c", "rama")
        try await commit("1", "a.txt", "rama")
        try await client.run("switch", "main")
        try await commit("2", "a.txt", "main")
        let store = RepositoryStore(client: client)
        await store.refresh()
        await store.merge("rama")
        #expect(store.errorMessage == nil && store.operation == .merge)
        #expect(store.workspace == .changes && store.selectedFile?.file.path == "a.txt")

        // The marks must not get into a commit unnoticed, not even the second time.
        for _ in 0..<2 {
            store.confirmation = nil
            await store.stage(store.status.unstaged)
            #expect(store.confirmation != nil && store.status.hasConflicts)
        }
        try Data("resuelto\n".utf8).write(to: client.root.appendingPathComponent("a.txt"))
        store.confirmation = nil
        await store.stage(store.status.unstaged)
        #expect(store.confirmation == nil && !store.status.hasConflicts)
        store.commitMessage = ""
    }

    @Test func explainsWhyACommitCannotMove() async throws {
        try await commit("0", "a.txt", "base")
        let mine = try await commit("1", "b.txt", "mío")
        try await client.run("switch", "-c", "otra", "HEAD~1")
        let other = try await commit("2", "c.txt", "ajeno")
        try await client.run("switch", "main")
        let store = RepositoryStore(client: client)
        await store.refresh()
        await store.complete(CommitDrop(source: other, target: mine), .above)
        #expect(store.takeError() != nil)
        #expect(try await subjects() == ["mío", "base"])
    }

    @Test func thePalettePrefersWordsThatStartLikeTheQuery() {
        #expect(CommandPalette.startsWords("Ir a Codemap", "ir a"))
        #expect(!CommandPalette.startsWords("Abrir en la terminal", "ir a"))
        #expect(CommandPalette.startsWords("Checkout origin/función", "funcion check"))
    }

    @Test func offersToFinishAfterMergingAPullRequest() async throws {
        try await commit("0", "a.txt", "base")
        let server = client.root.appendingPathComponent("servidor.git")
        try Data("servidor.git\n".utf8).write(to: client.root.appendingPathComponent(".git/info/exclude"))
        try await client.run("init", "--bare", "-b", "main", server.path)
        try await client.run("remote", "add", "origin", server.path)
        try await client.run("push", "-u", "origin", "main")
        try await client.run("switch", "-c", "rama")
        let head = try await commit("1", "b.txt", "cambio")
        // The server squashes: main gets a commit that is not the branch's.
        try await client.run("switch", "-c", "squash", "main")
        try await commit("1", "b.txt", "cambio (#1)")
        try await client.run("push", "origin", "squash:main")
        try await client.run("switch", "rama")
        try await client.run("branch", "-D", "squash")
        try await client.fetch()

        let json = #"{"number":1,"title":"x","html_url":"https://github.com/o/r/pull/1","updated_at":"2026-12-01T10:00:00Z","labels":[],"head":{"ref":"rama","sha":"\#(head)"},"base":{"ref":"main","sha":"def"}}"#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        let pull = try decoder.decode(PullRequest.self, from: Data(json.utf8))
        let store = RepositoryStore(client: client)
        await store.refresh()
        store.offerCleanup(after: pull, merged: "otro") // The branch has commits that were not merged.
        #expect(store.confirmation == nil)
        store.offerCleanup(after: pull, merged: head)
        await (try #require(store.confirmation)).action()
        #expect(store.errorMessage == nil)
        #expect(store.status.branch == "main" && store.references.branches.map(\.name) == ["main"])
        #expect(try await subjects().first == "cambio (#1)")
    }

    @Test func theSelectionLeavesARemovedCommit() async throws {
        let first = try await commit("0", "a.txt", "base")
        let gone = try await commit("1", "b.txt", "sobra")
        let store = RepositoryStore(client: client)
        await store.refresh()
        await store.select(.commit(gone))
        try await client.run("reset", "--hard", first)
        await store.refresh()
        #expect(store.selection == .commit(first) && store.detail?.commit.hash == first)
    }

    @Test func squashingLeavesTheCommitReadyToWrite() async throws {
        try await commit("0", "a.txt", "base")
        try await client.run("switch", "-c", "rama")
        try await commit("1", "a.txt", "único cambio")
        try await client.run("switch", "main")
        let store = RepositoryStore(client: client)
        store.commitMessage = ""
        // Git refuses to touch a file with changes: nothing was merged, so there is nothing to propose.
        try Data("local".utf8).write(to: client.root.appendingPathComponent("a.txt"))
        await store.refresh()
        await store.merge("rama", mode: .squash)
        #expect(store.takeError() != nil)
        #expect(store.commitMessage.isEmpty && store.workspace == .graph)

        try await client.run("checkout", "--", "a.txt")
        await store.refresh()
        await store.merge("rama", mode: .squash)
        #expect(store.errorMessage == nil)
        #expect(store.commitMessage == "único cambio" && store.workspace == .changes && store.status.staged.count == 1)
        #expect(store.selection == .wip)
        store.commitMessage = ""
    }

    @Test func followsAFragment() async throws {
        try await commit("a\nb\nc\n", "a.txt", "crea")
        try await commit("nueva\na\nb\nc\n", "a.txt", "otra línea")
        let last = try await commit("nueva\na\nB\nc\n", "a.txt", "cambia b")
        let versions = try await client.fragmentHistory("a.txt", lines: 3...3, at: last)
        #expect(versions.map(\.commit.subject) == ["cambia b", "crea"])
        #expect(versions[0].diff.additions == 1 && versions[0].diff.deletions == 1)
    }

    @Test func gitFlowFromStartToFinish() async throws {
        try await commit("0", "a.txt", "base")
        #expect(await client.gitFlow() == nil)
        let config = GitFlowConfig()
        try await client.setUpGitFlow(config, branches: ["main"])
        #expect(await client.gitFlow() == config)
        try await client.startFlow(.feature, name: "login", config: config)
        try await commit("1", "1.txt", "login")
        try await client.finishFlow("feature/login", config: config, deletingBranch: true)
        #expect(try await client.status().branch == "develop")
        #expect(try await subjects("main") == ["base"])
        try await client.startFlow(.release, name: "1.0", config: config)
        try await commit("2", "2.txt", "versión")
        // A conflict in the second merge must not repeat the first one or the tag.
        try await client.run("switch", "develop")
        try await commit("otro", "2.txt", "choca")
        await #expect(throws: GitError.self) { try await client.finishFlow("release/1.0", config: config, deletingBranch: true) }
        #expect(try await client.status().hasConflicts)
        try Data("resuelto".utf8).write(to: folder.appendingPathComponent("2.txt"))
        try await client.run("add", "-A")
        try await client.run("commit", "--no-edit")
        try await client.finishFlow("release/1.0", config: config, deletingBranch: true)
        #expect(try await client.run("tag").trimmedString == "1.0")
        #expect(try await client.run("branch", "--format=%(refname:short)").trimmedString == "develop\nmain")
        #expect(try await client.run("rev-list", "--merges", "--count", "main").trimmedString == "2")
    }

    @Test func stacksBranchesAndMovesThemTogether() async throws {
        try await commit("0", "a.txt", "base")
        try await client.run("switch", "-c", "uno")
        try await commit("1", "1.txt", "primera")
        try await client.run("switch", "-c", "dos")
        try await commit("2", "2.txt", "segunda")
        try await commit("3", "3.txt", "segunda, más")
        let references = try await client.references(remotes: [])
        let stack = try await client.stack(from: "HEAD", base: "main", branches: references.branches)
        #expect(stack.map(\.0.name) == ["uno", "dos"] && stack.map(\.1) == ["primera", "segunda, más"])

        let bare = folder.deletingLastPathComponent().appendingPathComponent(folder.lastPathComponent + "-remoto")
        defer { try? FileManager.default.removeItem(at: bare) }
        try await GitRunner.run(["init", "--bare", bare.path], in: folder)
        try await client.run("remote", "add", "origin", bare.path)
        try await client.pushStack(["uno", "dos"], to: "origin")
        #expect(try await client.references(remotes: ["origin"]).remoteBranches.map(\.name).sorted() == ["dos", "uno"])
    }

    @Test func changesScreenOpensTheNextFile() async throws {
        try await commit("0", "a.txt", "base")
        for name in ["1.txt", "2.txt", "3.txt"] { try Data(name.utf8).write(to: folder.appendingPathComponent(name)) }
        let store = RepositoryStore(client: client)
        await store.refresh()
        await store.setWorkspace(.changes)
        #expect(store.selection == .wip && store.selectedFile?.file.path == "1.txt")
        await store.stage([store.status.unstaged[0]])
        #expect(store.selectedFile?.file.path == "2.txt")
        await store.stage(store.status.unstaged)
        #expect(store.selectedFile == nil)
        store.commitMessage = "todo"
        await store.commit()
        // Without changes it stays on its screen instead of jumping to the graph.
        #expect(store.workspace == .changes && store.selection == .wip)
        await store.select(.commit(try #require(store.status.headHash)))
        #expect(store.workspace == .graph)
    }

    @Test func savesCodemapGuides() async throws {
        try await commit("0", "a.txt", "base")
        var guides = CodemapGuides()
        guides.tours = [CodemapTour(name: "Inicio", steps: [.init(path: "a.txt", text: "Hola")])]
        let directory = try await client.gitDirectory()
        #expect(CodemapGuides.load(directory) == CodemapGuides())
        try guides.save(in: directory)
        #expect(CodemapGuides.load(directory) == guides)
    }
}

@Suite struct GlobalGitFilesTests {
    @Test func findsAndCreatesTheFiles() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("votkraken-home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        func files(_ excludes: String? = nil, _ environment: [String: String] = [:]) -> GlobalGitFiles {
            GlobalGitFiles(excludesFile: excludes, environment: environment, home: home)
        }
        #expect(files().config.path == home.path + "/.gitconfig")
        #expect(files().ignore.path == home.path + "/.config/git/ignore")
        #expect(files("").ignore == files().ignore)
        #expect(files("/x/ignore").ignore.path == "/x/ignore")
        #expect(files(nil, ["XDG_CONFIG_HOME": "/xdg"]).ignore.path == "/xdg/git/ignore")
        #expect(files(nil, ["GIT_CONFIG_GLOBAL": "/x/config"]).config.path == "/x/config")

        // git only writes to the modern path when it is the only one that exists.
        let modern = home.appendingPathComponent(".config/git/config")
        try GlobalGitFiles.createIfMissing(modern)
        #expect(files().config.path == modern.path)
        try Data("[user]".utf8).write(to: modern)
        try GlobalGitFiles.createIfMissing(modern)
        #expect(try String(contentsOf: modern, encoding: .utf8) == "[user]")
        try GlobalGitFiles.createIfMissing(home.appendingPathComponent(".gitconfig"))
        #expect(files().config.path == home.path + "/.gitconfig")
    }
}
