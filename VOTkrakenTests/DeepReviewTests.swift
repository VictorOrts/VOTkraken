import Foundation
import Testing
@testable import VOTkraken

/// Answers each request with the next text of its list, and keeps what was asked.
private final class ListServer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answers: [(status: Int, body: String)] = []
    nonisolated(unsafe) static var requests: [(url: String, body: Data)] = []

    static func session(_ answers: (Int, String)...) -> URLSession {
        (self.answers, requests) = (answers.map { ($0.0, $0.1) }, [])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ListServer.self]
        return URLSession(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body += buffer[..<count] }
        }
        Self.requests.append((request.url!.absoluteString, body))
        let answer = Self.answers.count > 1 ? Self.answers.removeFirst() : Self.answers.first ?? (200, "[]")
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// Failures found by reading everything again. Each test failed before its fix.
@MainActor @Suite(.serialized) final class DeepReviewTests {
    let folder: URL
    let client: GitClient

    init() async throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("vot repaso \(UUID().uuidString)")
        client = try await ExtrasTests.makeRepository(folder.appendingPathComponent("repo"))
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func write(_ text: String, _ path: String) throws {
        let url = client.root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ path: String) throws -> String { try String(contentsOf: client.root.appendingPathComponent(path), encoding: .utf8) }

    @discardableResult
    private func git(_ arguments: String...) async throws -> String { try await GitRunner.run(arguments, in: client.root).trimmedString }

    @discardableResult
    private func commit(_ message: String, _ files: [String: String]) async throws -> String {
        for (path, text) in files { try write(text, path) }
        try await git("add", "-A")
        try await git("commit", "-m", message)
        return try await git("rev-parse", "HEAD")
    }

    /// Pushes the current branch to a new empty repository.
    private func addRemote() async throws -> URL {
        let remote = folder.appendingPathComponent("remoto.git")
        try await GitRunner.run(["init", "--bare", "-b", "main", remote.path], in: folder)
        try await git("remote", "add", "origin", remote.path)
        try await git("push", "-u", "origin", "HEAD")
        return remote
    }

    private func store() async -> RepositoryStore {
        let store = RepositoryStore(client: client)
        await store.refresh()
        return store
    }

    // MARK: What a repository brings

    @Test func findsProgramsThatArchivesAndIncludesHide() {
        for (key, value) in [("tar.zip.command", "x"), ("include.path", "../otra"), ("includeif.onbranch:x.path", "../otra")] {
            #expect(GitClient.runsProgram(key, value), "\(key)")
        }
        #expect(!GitClient.runsProgram("tar.umask", "x"))
        for (key, value) in [("http.sslverify", "false"), ("http.https://github.com/.sslverify", "0"), ("http.sslverify", ""),
                             ("http.sslcainfo", "/tmp/x"), ("http.sslcapath", "/tmp/x"), ("http.savecookies", nil)] {
            #expect(GitClient.weakensConnections(key, value), "\(key)")
        }
        for (key, value) in [("http.sslverify", "true"), ("http.sslverify", nil), ("http.postbuffer", "1")] {
            #expect(!GitClient.weakensConnections(key, value), "\(key)")
        }
    }

    @Test func ignoresNamesThatGitWouldReadAsOptions() async throws {
        try await commit("uno", ["f": "1\n"])
        let hash = try await git("rev-parse", "HEAD")
        try write("\(hash)\n", ".git/refs/heads/--exec=true")
        try await git("config", "remote.--upload-pack=x.url", ".")
        try await git("remote", "add", "bueno", "/tmp/x")
        let store = await store()
        #expect(store.remotes.map(\.name) == ["bueno"])
        #expect(store.references.branches.map(\.name) == ["main"])
    }

    @Test func ignoringNeverWritesThroughALink() async throws {
        let outside = folder.appendingPathComponent("ajeno")
        try Data("mío\n".utf8).write(to: outside)
        let link = client.root.appendingPathComponent(".gitignore")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(throws: (any Error).self) { try client.ignore("*.log") }
        #expect(try String(contentsOf: outside, encoding: .utf8) == "mío\n")
        // Nor creates what a broken link points to.
        try FileManager.default.removeItem(at: outside)
        #expect(throws: (any Error).self) { try client.ignore("*.log") }
        #expect(!FileManager.default.fileExists(atPath: outside.path))
        try FileManager.default.removeItem(at: link)
        try client.ignore("*.log")
        try client.ignore("/a")
        #expect(try read(".gitignore") == "*.log\n/a\n")
    }

    // MARK: Undo

    @Test func undoingKeepsCommitsMadeOutside() async throws {
        try await commit("uno", ["f": "1\n"])
        let store = await store()
        let outside = try await commit("de fuera", ["g": "1\n"])
        try write("2\n", "f")
        try await git("add", "f")
        store.commitMessage = "mío"
        await store.perform("Creando commit", undo: .soft) { try await $0.commit(message: "mío", amend: false) }
        await store.undo()
        #expect(try await git("rev-parse", "HEAD") == outside)
        store.commitMessage = ""
    }

    @Test func doesNotUndoWhatTheActionDidNotDo() async throws {
        try await commit("uno", ["f": "1\n"])
        let store = await store()
        let root = client.root
        await store.perform("Push") { _ in
            try Data("1\n".utf8).write(to: root.appendingPathComponent("g"))
            try await GitRunner.run(["add", "g"], in: root)
            try await GitRunner.run(["commit", "-m", "desde una terminal"], in: root)
        }
        #expect(store.undoStack.isEmpty)
    }

    @Test(arguments: [ResetMode.soft, .mixed]) func undoesAResetThatKeepsTheFiles(_ mode: ResetMode) async throws {
        let first = try await commit("uno", ["f": "1\n"])
        let last = try await commit("dos", ["f": "2\n", "nuevo": "x\n"])
        let store = await store()
        let commit = try #require(store.commits.first { $0.hash == first })
        await store.reset(to: commit, mode: mode)
        #expect(store.status.headHash == first && store.errorMessage == nil)
        try write("3\n", "f")
        await store.undo()
        #expect(store.errorMessage == nil && store.status.headHash == last)
        #expect(try read("f") == "3\n" && read("nuevo") == "x\n")
        #expect(store.status.staged.isEmpty && store.status.unstaged.map(\.path) == ["f"])
    }

    // MARK: Pushing and names

    @Test func forcePushOnlyTouchesItsBranch() async throws {
        try await commit("uno", ["f": "1\n"])
        let remote = try await addRemote()
        try await git("switch", "-c", "otra")
        try await commit("dos", ["f": "2\n"])
        try await git("push", "-u", "origin", "otra")
        let kept = try await git("rev-parse", "HEAD")
        try await git("commit", "--amend", "-m", "dos b")
        try await git("switch", "main")
        try await git("commit", "--amend", "-m", "uno b")
        try await git("config", "push.default", "matching")
        let store = await store()
        await store.confirmForcePush()
        await store.confirmation?.action()
        #expect(store.errorMessage == nil)
        #expect(try await GitRunner.run(["rev-parse", "otra"], in: remote).trimmedString == kept)
        #expect(try await GitRunner.run(["rev-parse", "main"], in: remote).trimmedString == git("rev-parse", "main"))
    }

    @Test func pushesABranchThatSharesItsNameWithATag() async throws {
        try await commit("uno", ["f": "1\n"])
        let remote = try await addRemote()
        try await git("switch", "-c", "v2")
        let tip = try await commit("dos", ["f": "2\n"])
        try await git("tag", "v2", "main")
        let store = await store()
        await store.push()
        #expect(store.errorMessage == nil)
        #expect(try await GitRunner.run(["rev-parse", "refs/heads/v2"], in: remote).trimmedString == tip)
        #expect(store.currentBranch?.upstream == "origin/v2")
        try await client.pushStack(["v2"], to: "origin")
        try await client.push(branch: "v2", settingUpstreamOn: "origin")
        // The same when merging it: git would take the tag.
        try await git("switch", "main")
        await store.refresh()
        await store.merge("v2", mode: .fastForward)
        #expect(try await git("rev-parse", "HEAD") == tip)
    }

    /// Made from `origin/main`, it follows it. Pushing must not publish the work there.
    @Test func neverPushesToABranchWithAnotherName() async throws {
        let first = try await commit("uno", ["f": "1\n"])
        let remote = try await addRemote()
        try await git("switch", "-c", "tema", "--track", "origin/main")
        let tip = try await commit("dos", ["f": "2\n"])
        let store = await store()
        await store.push()
        #expect(store.takeError() != nil)
        await store.confirmForcePush()
        #expect(store.takeError() != nil && store.confirmation == nil)
        #expect(try await GitRunner.run(["for-each-ref", "--format=%(refname) %(objectname)"], in: remote).trimmedString == "refs/heads/main \(first)")
        // Unless the user has said so.
        try await git("config", "push.default", "upstream")
        await store.push()
        #expect(store.errorMessage == nil)
        #expect(try await GitRunner.run(["rev-parse", "main"], in: remote).trimmedString == tip)
    }

    @Test func pushesToTheForkWhenThereIsOne() async throws {
        let first = try await commit("uno", ["f": "1\n"])
        let remote = try await addRemote()
        let fork = folder.appendingPathComponent("fork.git")
        try await GitRunner.run(["clone", "--bare", remote.path, fork.path], in: folder)
        try await git("remote", "add", "mio", fork.path)
        try await git("fetch", "mio")
        try await git("config", "remote.pushDefault", "mio")
        let tip = try await commit("dos", ["f": "2\n"])
        let store = await store()
        await store.push()
        #expect(store.errorMessage == nil)
        #expect(try await GitRunner.run(["rev-parse", "main"], in: fork).trimmedString == tip)
        #expect(try await GitRunner.run(["rev-parse", "main"], in: remote).trimmedString == first)
        await store.confirmForcePush()
        #expect(store.confirmation?.title.contains("mio/main") == true)
    }

    @Test func rebasesOntoTheBranchAndNotTheTag() async throws {
        try await commit("uno", ["f": "1\n"])
        try await git("tag", "base")
        try await git("switch", "-c", "base")
        let tip = try await commit("dos", ["g": "1\n"])
        try await git("switch", "-c", "tema", "main")
        try await commit("tres", ["h": "1\n"])
        let store = await store()
        await store.rebase(onto: "base")
        #expect(try await git("rev-parse", "HEAD^") == tip)
        try await git("switch", "main")
        await store.refresh()
        await store.complete(BranchDrop(source: "tema", target: "base"), rebasing: true)
        #expect(store.errorMessage == nil && store.status.branch == "tema")
    }

    @Test func createsATagWhenGitSignsThem() async throws {
        let hash = try await commit("uno", ["f": "1\n"])
        try await git("config", "tag.gpgSign", "true")
        try await git("config", "gpg.program", "/usr/bin/false")
        // It gets as far as signing, which fails here on purpose, instead of asking for a message.
        await #expect { try await self.client.createTag("v1", at: hash) } throws: { error in
            !((error as? GitError)?.message ?? "").contains(/mensaje de tag\?|no tag message/)
        }
    }

    // MARK: Conflicts

    @Test func resolvesBothSidesOfADoubleRename() async throws {
        try await commit("uno", ["f": "1\n2\n3\n4\n5\n"])
        try await git("switch", "-c", "a")
        try await git("mv", "f", "a1")
        try await git("commit", "-m", "a1")
        try await git("switch", "main")
        try await git("mv", "f", "a2")
        try await git("commit", "-m", "a2")
        _ = try? await git("merge", "a")
        let files = try await client.status().unstaged.filter { $0.kind == .conflicted }
        #expect(Set(files.compactMap(\.conflictCode)) == ["AU", "UA", "DD"])
        // Keeping ours in every file: only the name of this branch is left.
        for file in files { try await client.resolve(file, using: .ours) }
        #expect(try await git("ls-files") == "a2")
        #expect(try await !client.status().hasConflicts)
    }

    @Test func aTitleUnderlinedWithSevenSignsIsNotASeparator() async throws {
        let text = "a\n<<<<<<< HEAD\nTítulo\n=======\nuno\n=======\notro\n>>>>>>> rama\nb\n"
        #expect(ConflictFile(Data(text.utf8)) == nil)
        // Even so, it still has conflicts to resolve before staging it.
        try await commit("uno", ["f": "1\n"])
        try write(text, "f")
        let risks = await client.stagingRisks([FileChange(path: "f", kind: .conflicted, conflictCode: "UU")])
        #expect(risks.contains { $0.isConflict })
    }

    // MARK: Rewriting

    @Test func addingToACommitLeavesOtherFixupsAlone() async throws {
        let first = try await commit("uno", ["f": "1\n"])
        let second = try await commit("dos", ["g": "1\n"])
        try await git("commit", "--allow-empty", "-m", "medio")
        try write("2\n", "g")
        try await git("add", "g")
        try await git("commit", "--fixup=\(second)")
        try write("2\n", "f")
        try await git("add", "f")
        try await client.addStaged(to: first)
        #expect(try await git("log", "--reverse", "--format=%s").components(separatedBy: "\n") == ["uno", "dos", "medio", "fixup! dos"])
        #expect(try await git("show", "HEAD~3:f") == "2")
        #expect(try await client.status().isClean)
    }

    @Test func aBranchWithWorkInItsMergeIsNotSquashed() async throws {
        try await commit("uno", ["f": "1\n"])
        try await git("switch", "-c", "tema")
        let work = try await commit("t", ["t": "t\n"])
        try await git("switch", "main")
        try await commit("m", ["m": "m\n"])
        try await git("switch", "tema")
        try await git("merge", "--no-commit", "main")
        try await commit("merge", ["solo aquí": "x\n"])
        try await git("switch", "main")
        try await git("cherry-pick", work)
        let references = try await client.references(remotes: [])
        #expect(try await client.staleBranches(mergedInto: "main", references: references).isEmpty)
    }

    @Test func aSuggestionKeepsTheEndingOfEveryOtherLine() throws {
        let comment = PublishedComment(id: 1, body: "```suggestion\nB\n```", user: nil, createdAt: .now, path: "f", line: 2, side: "RIGHT", inReplyToId: nil)
        let suggestion = try #require(Suggestion(comment))
        #expect(suggestion.apply(to: "a\r\nb\r\nc\nd\n", reviewed: "a\r\nb\r\nc\nd\n") == "a\r\nB\r\nc\nd\n")
        #expect(suggestion.apply(to: "a\nb\nc\r\n", reviewed: "a\nb\nc\r\n") == "a\nB\nc\r\n")
        #expect(suggestion.apply(to: "a\nb", reviewed: "a\nb") == "a\nB")
    }

    // MARK: Settings and tools

    @Test func savingTheNameDoesNotTouchTheSignature() async throws {
        try await git("config", "--unset", "commit.gpgsign")
        try await client.setIdentity(GitIdentity(name: "Ana", email: "", signsCommits: await client.identity(isLocal: false).signsCommits))
        #expect((try? await git("config", "--local", "--get", "commit.gpgsign")) == nil)
        try await git("config", "commit.gpgsign", "yes")
        #expect(await client.identity(isLocal: false).signsCommits)
    }

    @Test func comparesTheFirstCommitWithAnotherTool() async throws {
        let hash = try await commit("uno", ["f": "1\n"])
        let trace = folder.appendingPathComponent("huella")
        try await git("config", "difftool.prueba.cmd", "cat \"$REMOTE\" > '\(trace.path)'")
        try await client.openDiffTool(FileSelection(file: FileChange(path: "f", kind: .added), source: .commit(hash)), tool: "prueba")
        #expect(try String(contentsOf: trace, encoding: .utf8) == "1\n")
    }

    @Test func namesTheFileOfASecretWhateverThePrefixes() async throws {
        try await commit("uno", ["mi carpeta/f": "1\n"])
        try await git("config", "diff.noprefix", "true")
        try write("1\nAKIA" + "ABCDEFGHIJKLMNOP\n", "mi carpeta/f")
        #expect(await client.stagingRisks([FileChange(path: "mi carpeta/f", kind: .modified)]).map(\.path) == ["mi carpeta/f"])
        try await git("config", "diff.noprefix", "false")
        try await git("config", "diff.mnemonicPrefix", "true")
        #expect(await client.stagingRisks([FileChange(path: "mi carpeta/f", kind: .modified)]).map(\.path) == ["mi carpeta/f"])
    }

    @Test func opensAFolderWithASpaceAtTheEnd() async throws {
        let url = folder.appendingPathComponent("proyecto ")
        _ = try await ExtrasTests.makeRepository(url)
        #expect(try await GitClient.open(url).root.lastPathComponent == "proyecto ")
    }

    // MARK: State

    @Test func lockFilesOfAProjectAreFiles() {
        #expect(RepositoryWatcher.isRelevant("/r/Cargo.lock") && RepositoryWatcher.isRelevant("/r/a/yarn.lock"))
        #expect(!RepositoryWatcher.isRelevant("/r/.git/index.lock") && !RepositoryWatcher.isRelevant("/r/.git/refs/heads/a.lock"))
        #expect(!RepositoryWatcher.isRelevant("/r/.git/objects/ab/c") && RepositoryWatcher.isRelevant("/r/.git/index"))
    }

    @Test func forgetsTheFilterOfABranchThatIsGone() async throws {
        try await commit("uno", ["f": "1\n"])
        try await git("branch", "vieja")
        let store = await store()
        defer { UserDefaults.standard.removeObject(forKey: "visibility:" + client.root.path) }
        await store.toggleSolo("refs/heads/vieja")
        #expect(!store.isShown("refs/heads/main"))
        try await git("branch", "-D", "vieja")
        await store.refresh()
        #expect(store.isShown("refs/heads/main") && !store.visibility.isActive)
    }

    @Test func aSentCommentLeavesTheDraftItCameFrom() async throws {
        try await commit("uno", ["f": "1\n"])
        try await git("switch", "-c", "tema")
        try await commit("dos", ["f": "2\n"])
        try await git("switch", "-c", "otra")
        try await commit("tres", ["f": "3\n"])
        let store = await store()
        await store.startReview(base: "main", head: "tema")
        store.addComment("ya enviado", path: "f", line: 1, side: .RIGHT)
        let key = try #require(store.review?.key), id = try #require(store.draft.comments.first?.id)
        // The user opens another review while the first one is being sent.
        await store.startReview(base: "main", head: "otra")
        store.addComment("de la otra", path: "f", line: 1, side: .RIGHT)
        store.deleteComment(id, from: key)
        #expect(store.draft.comments.map(\.body) == ["de la otra"])
        await store.startReview(base: "main", head: "tema")
        #expect(store.draft.comments.isEmpty)
    }

    // MARK: Pull requests

    @Test func readsTheNameOfAServer() {
        for address in ["https://git.example.com/", "git.example.com", "http://git.example.com/group/x"] { #expect(ForgeHost.name(in: address) == "git.example.com") }
        // While it is being typed.
        for address in ["https:/", "https://"] { #expect(ForgeHost.name(in: address) == address) }
    }

    private func pull(_ base: String, _ head: String) -> PullRequest {
        PullRequest(number: 1, title: "t", body: nil, draft: nil, htmlUrl: URL(string: "https://github.com/o/r/pull/1")!, updatedAt: .now, user: nil,
                    head: .init(ref: "tema", sha: head), base: .init(ref: "main", sha: base), labels: [], state: "closed")
    }

    @Test func showsWhatAMergedPullRequestChanged() async throws {
        try await commit("uno", ["f": "1\n"])
        try await git("switch", "-c", "tema")
        let head = try await commit("dos", ["g": "1\n"])
        try await git("switch", "main")
        let before = try await commit("tres", ["h": "1\n"])
        try await git("merge", "--no-ff", "-m", "fusión", "tema")
        try await commit("cuatro", ["i": "1\n"])
        let store = await store()
        await store.startReview(base: "main", head: "tema", pullRequest: pull("", head))
        #expect(store.reviewFiles.map(\.path) == ["g"])
        // Fast-forward: only the service knows where it started.
        try await git("switch", "-c", "nueva")
        let tip = try await commit("cinco", ["j": "1\n"])
        try await git("switch", "main")
        try await git("merge", "--ff-only", "nueva")
        await store.startReview(base: "main", head: "nueva", pullRequest: pull(before, tip))
        #expect(store.reviewFiles.map(\.path).contains("j"))
    }

    @Test func searchesForSigns() async throws {
        let repository = try #require(ForgeRepository(address: "git@github.com:o/r.git", custom: []))
        let github = repository.client(token: nil, session: ListServer.session((200, #"{"total_count":0,"items":[]}"#)))
        _ = try await github.issues(ItemQuery(text: "c++ a&b"))
        #expect(ListServer.requests.first?.url.contains("c%2B%2B%20a%26b") == true, "\(ListServer.requests)")
    }

    private func issue(_ number: Int, isPull: Bool) -> String {
        """
        {"number":\(number),"title":"i","body":null,"html_url":"https://github.com/o/r/issues/\(number)","updated_at":"2026-12-01T10:00:00Z",
         "user":null,"labels":[],"assignees":[],"comments":0,"state":"open"\(isPull ? #","pull_request":{"url":"https://x"}"# : "")}
        """
    }

    @Test func looksForIssuesBehindThePullRequests() async throws {
        func page(_ numbers: ClosedRange<Int>, isPull: Bool) -> (Int, String) { (200, "[" + numbers.map { issue($0, isPull: isPull) }.joined(separator: ",") + "]") }
        let repository = try #require(ForgeRepository(address: "git@github.com:o/r.git", custom: []))
        let store = RepositoryStore(client: client)
        store.testForge = repository.client(token: nil, session: ListServer.session(page(1...25, isPull: true), page(26...50, isPull: true),
                                                                                    page(51...52, isPull: false)))
        await store.loadIssues()
        #expect(store.issues?.map(\.number) == [51, 52] && !store.hasMoreIssues && !store.isLoadingIssues)
    }

    @Test func gitLabKnowsTheOldNameOfAFile() async throws {
        let repository = try #require(ForgeRepository(address: "https://gitlab.com/o/r.git", custom: []))
        let request = """
            {"iid":1,"title":"t","description":null,"draft":false,"web_url":"https://gitlab.com/o/r/-/merge_requests/1","updated_at":"2026-12-01T10:00:00Z",
             "source_branch":"a","target_branch":"main","state":"opened","labels":[],"diff_refs":{"base_sha":"b","head_sha":"h","start_sha":"s"}}
            """
        let gitlab = repository.client(token: "x", session: ListServer.session((200, request), (201, "{}")))
        let comment = ReviewComment(path: "nuevo", line: 3, side: .LEFT, body: "x", oldPath: "viejo")
        try await gitlab.submitReview(pull("b", "h"), commit: "h", verdict: .comment, body: "", comments: [comment]) { _ in }
        let json = try #require(try JSONSerialization.jsonObject(with: ListServer.requests[1].body) as? [String: Any])
        let position = try #require(json["position"] as? [String: Any])
        #expect(position["old_path"] as? String == "viejo" && position["new_path"] as? String == "nuevo")

        // And puts them back in the file as it is called now.
        let discussions = """
            [{"id":"d","notes":[{"id":5,"body":"x","author":null,"created_at":"2026-12-01T10:00:00Z","system":false,"resolvable":true,"resolved":false,
              "position":{"new_path":"nuevo","old_path":"viejo","new_line":null,"old_line":3}}]}]
            """
        let reader = repository.client(token: "x", session: ListServer.session((200, discussions)))
        let found = try await reader.conversation(1).lineComments
        #expect(found.map(\.path) == ["nuevo"] && found.first?.side == "LEFT" && found.first?.line == 3)
    }

    @Test func aServerThatIsDownDoesNotCloseTheSession() async throws {
        let login = ForgeLogin(service: .gitHub, session: ListServer.session((503, "")))
        let account = ForgeAccount(login: login, read: { Credential(token: "a", refreshToken: "r", expires: .now) }, save: { _ in })
        await #expect { try await account.token() } throws: { ($0 as? ForgeError)?.status == 503 }
    }

    @Test func aCancelledRequestIsNotAnError() async throws {
        let repository = try #require(ForgeRepository(address: "git@github.com:o/r.git", custom: []))
        let github = repository.client(token: nil, session: ListServer.session((200, "[]")))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await github.issues(ItemQuery())
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
