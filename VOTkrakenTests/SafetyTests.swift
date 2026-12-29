import Foundation
import Testing
@testable import VOTkraken

/// What others write, in a repository or on a server, must not run, open or change anything on its own.
@MainActor @Suite final class SafetyTests {
    let folder: URL
    let client: GitClient

    init() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("vot \(UUID().uuidString)")
        client = try await ExtrasTests.makeRepository(folder.appendingPathComponent("repo"))
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func write(_ text: String, _ path: String, in repo: GitClient? = nil) throws {
        try Data(text.utf8).write(to: (repo ?? client).root.appendingPathComponent(path))
    }

    @discardableResult
    private func git(_ arguments: String..., in repo: GitClient? = nil) async throws -> String {
        try await GitRunner.run(arguments, in: (repo ?? client).root).trimmedString
    }

    // MARK: Trust

    @Test func findsTheProgramsOfARepositoryWithoutRunningThem() async throws {
        #expect(try await client.ownPrograms().isEmpty)
        let trace = folder.appendingPathComponent("huella")
        try await git("config", "core.fsmonitor", "touch '\(trace.path)'; false")
        try write("[filter \"x\"]\n\tclean = touch '\(trace.path)'; cat\n", ".git/otra")
        try await git("config", "include.path", "otra")
        try write("#!/bin/sh\n", ".git/hooks/post-checkout")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: client.root.appendingPathComponent(".git/hooks/post-checkout").path)

        let found = try await client.ownPrograms()
        #expect(found.count == 4 && found.contains("include.path = otra") && found.contains { $0.hasPrefix("core.fsmonitor = touch") }
                && found.contains { $0.hasPrefix("filter.x.clean = ") } && found.last == "hooks/post-checkout")
        _ = try await FolderComparison.compare(client.root, client.root)
        #expect(!FileManager.default.fileExists(atPath: trace.path))
        // It was a real danger: this is what opening it did.
        _ = try await client.status()
        #expect(FileManager.default.fileExists(atPath: trace.path))
    }

    @Test func looksInsideSubmodules() async throws {
        let inner = try await ExtrasTests.makeRepository(client.root.appendingPathComponent("dentro"))
        try write("1\n", "f.txt", in: inner)
        try await git("add", "f.txt", in: inner)
        try await git("commit", "-m", "uno", in: inner)
        try await git("config", "diff.external", "malo", in: inner)
        try await git("update-index", "--add", "--cacheinfo", "160000,\(try await git("rev-parse", "HEAD", in: inner)),dentro")
        #expect(try await client.ownPrograms() == ["diff.external = malo"])
    }

    @Test func knowsWhichSettingsRunPrograms() {
        for (key, value) in [("core.fsmonitor", "/tmp/x"), ("core.sshCommand", "x"), ("core.hooksPath", ".husky"), ("filter.lfs.clean", "git-lfs clean -- %f; x"),
                             ("credential.helper", "!x"), ("credential.https://a.b.helper", "/tmp/x"), ("submodule.a.b.update", "!x"), ("hook.x.command", "x"),
                             ("protocol.ext.allow", "always"), ("protocol.allow", "always"), ("remote.o.uploadpack", "x"), ("lfs.customtransfer.x.path", "x")] {
            #expect(GitClient.runsProgram(key, value), "\(key)")
        }
        for (key, value) in [("core.fsmonitor", "true"), ("core.fsmonitor", nil), ("filter.lfs.process", "git-lfs filter-process"), ("filter.lfs.required", "true"),
                             ("filter.lfs.smudge", "git-lfs smudge --skip -- %f"), ("credential.helper", "osxkeychain"), ("submodule.a.update", "rebase"),
                             ("protocol.file.allow", "always"), ("remote.origin.url", "https://github.com/o/r.git"), ("user.name", "Ana"), ("core.hookspath", "")] {
            #expect(!GitClient.runsProgram(key, value), "\(key)")
        }
    }

    @Test func asksOnceForEachRepositoryThatBringsPrograms() async throws {
        let suite = "vot.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        final class Person { var asked: [[String]] = [], answer = false }
        let person = Person()
        let trust = RepositoryTrust(defaults: defaults) { _, programs in
            person.asked.append(programs)
            return person.answer
        }
        trust.start(with: [])
        try await git("config", "core.sshCommand", "malo")
        #expect(try await !trust.allows(client))
        person.answer = true
        #expect(try await trust.allows(client)) // A no is not remembered.
        #expect(try await trust.allows(client))
        #expect(person.asked == [["core.sshcommand = malo"], ["core.sshcommand = malo"]])

        // Its worktrees use the same settings.
        try await git("commit", "--allow-empty", "-m", "uno")
        try await git("worktree", "add", folder.appendingPathComponent("arbol").path)
        #expect(try await trust.allows(GitClient(root: folder.appendingPathComponent("arbol"))))
        // The app's own, and those with nothing to run, need no question.
        let clean = try await ExtrasTests.makeRepository(folder.appendingPathComponent("limpio"))
        #expect(try await trust.allows(clean))
        let own = try await ExtrasTests.makeRepository(folder.appendingPathComponent("propio"))
        try await git("config", "core.sshCommand", "mio", in: own)
        #expect(try await trust.allows(own, isOurs: true))
        #expect(person.asked.count == 2)
    }

    @Test func repositoriesAlreadyInUseAreTrustedOnlyTheFirstTime() async throws {
        let suite = "vot.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let trust = RepositoryTrust(defaults: defaults) { _, _ in false }
        try await git("config", "core.sshCommand", "mio")
        trust.start(with: [client.root.path])
        #expect(try await trust.allows(client))
        let other = try await ExtrasTests.makeRepository(folder.appendingPathComponent("otro"))
        try await git("config", "core.sshCommand", "malo", in: other)
        trust.start(with: [other.root.path])
        #expect(try await !trust.allows(other))
    }

    // MARK: Files and links

    @Test func neverWritesThroughSymbolicLinks() async throws {
        let outside = folder.appendingPathComponent("fuera")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let secret = outside.appendingPathComponent("secreto")
        try Data("mío\n".utf8).write(to: secret)
        try FileManager.default.createSymbolicLink(at: client.root.appendingPathComponent("enlace"), withDestinationURL: secret)
        try FileManager.default.createSymbolicLink(at: client.root.appendingPathComponent("carpeta"), withDestinationURL: outside)
        for path in ["enlace", "carpeta/secreto"] {
            #expect(throws: GitError.self, "\(path)") { try client.overwrite(path, with: Data("x".utf8)) }
            await #expect(throws: GitError.self) { try await client.writeResolved(Data("x".utf8), to: path) }
        }
        #expect(try String(contentsOf: secret, encoding: .utf8) == "mío\n")

        // Normal files keep their permissions, and those chosen from outside can be changed.
        try write("largo\n", "f.sh")
        let file = client.root.appendingPathComponent("f.sh").path
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file)
        try client.overwrite("f.sh", with: Data("b".utf8))
        #expect(try client.readFile("f.sh") == Data("b".utf8) && FileManager.default.isExecutableFile(atPath: file))
        try client.overwrite(secret.path, with: Data("c".utf8))
        #expect(try Data(contentsOf: secret) == Data("c".utf8))
    }

    @Test func opensNothingThatRuns() throws {
        for name in ["a.command", "a.tool", "a.terminal", "a.mobileconfig"] {
            try write("echo hola\n", name)
            #expect(ExternalApp.wayToOpen(client.root.appendingPathComponent(name)) == .text, "\(name)")
        }
        try FileManager.default.createSymbolicLink(at: client.root.appendingPathComponent("nota.txt"),
                                                   withDestinationURL: client.root.appendingPathComponent("a.command"))
        #expect(ExternalApp.wayToOpen(client.root.appendingPathComponent("nota.txt")) == .text)
        for name in ["a.jar", "a.pkg"] {
            try write("PK\0", name)
            #expect(ExternalApp.wayToOpen(client.root.appendingPathComponent(name)) == .finder, "\(name)")
        }
        try FileManager.default.createDirectory(at: client.root.appendingPathComponent("A.app"), withIntermediateDirectories: true)
        #expect(ExternalApp.wayToOpen(client.root.appendingPathComponent("A.app")) == .finder)
        try write("%PDF-1.4\n", "a.pdf")
        guard case .app = ExternalApp.wayToOpen(client.root.appendingPathComponent("a.pdf")) else {
            Issue.record("Un PDF se abre con su app")
            return
        }
    }

    @Test func commentsLinkOnlyToTheWeb() {
        func links(_ text: String) -> [String] { MarkdownText.inline(text).runs.compactMap { $0.link?.absoluteString } }
        #expect(links("[a](https://a.com) [b](HTTP://b.com) [c](mailto:c@c.com)").count == 3)
        #expect(links("[a](file:///Applications/Calculator.app) [b](smb://malo/x) [c](javascript:x) [d](vnc://x) [e](/etc/passwd)").isEmpty)
        #expect(String(MarkdownText.inline("ver [esto](file:///x)").characters) == "ver esto")
    }
}

/// Answers to forks and pages, and keeps what it was asked.
private final class ForkServer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [(method: String, address: String, body: String)] = []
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
        let address = request.url!.absoluteString
        Self.requests.append((request.httpMethod!, address, String(decoding: body, as: UTF8.self)))
        func comment(_ id: Int, _ parent: Int?) -> String {
            #"{"id":\#(id),"content":{"raw":"c\#(id)"},"user":null,"created_on":"2026-12-01T10:00:00Z","parent":\#(parent.map { #"{"id":\#($0)}"# } ?? "null")}"#
        }
        let json = if address.contains("page=2") {
            #"{"values":[\#(comment(2, 1)),\#(comment(3, 4)),\#(comment(4, 3))]}"#
        } else if address.contains("/comments") {
            #"{"values":[\#(comment(1, nil)),\#(comment(2, 1))],"next":"https://api.bitbucket.org/2.0/repositories/o/r/pullrequests/1/comments?page=2"}"#
        } else if request.httpMethod == "GET" {
            #"{"id":42}"#
        } else {
            "{}" // The answer does not matter here.
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    static var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ForkServer.self]
        return URLSession(configuration: configuration)
    }
}

@MainActor @Suite(.serialized) struct ForkTests {
    private func repository(_ address: String) -> ForgeRepository { ForgeRepository(address: address, custom: [])! }

    private func sent(_ forge: any Forge, fork: ForgeRepository?) async throws -> (address: String, body: NSDictionary) {
        _ = try? await forge.createPullRequest(title: "t", body: "", head: "rama", fork: fork, base: "main", draft: false)
        let last = try #require(ForkServer.requests.last { $0.method == "POST" })
        return (last.address, try #require(try JSONSerialization.jsonObject(with: Data(last.body.utf8)) as? NSDictionary))
    }

    @Test func saysWhereTheBranchIs() async throws {
        let gitHub = GitHubClient(repository: repository("git@github.com:o/r.git"), token: nil, session: ForkServer.session)
        #expect(try await sent(gitHub, fork: nil).body == ["title": "t", "body": "", "head": "rama", "base": "main", "draft": false])
        #expect(try await sent(gitHub, fork: repository("git@github.com:ana/r.git")).body
            == ["title": "t", "body": "", "head": "ana:rama", "base": "main", "draft": false])
        #expect(try await sent(gitHub, fork: repository("git@github.com:o/otro.git")).body["head_repo"] as? String == "otro")

        let gitLab = GitLabClient(repository: repository("git@gitlab.com:g/s/r.git"), token: nil, session: ForkServer.session)
        let own = try await sent(gitLab, fork: nil)
        #expect(own.address == "https://gitlab.com/api/v4/projects/g%2Fs%2Fr/merge_requests" && own.body["target_project_id"] == nil)
        let foreign = try await sent(gitLab, fork: repository("git@gitlab.com:ana/r.git"))
        #expect(foreign.address == "https://gitlab.com/api/v4/projects/ana%2Fr/merge_requests" && foreign.body["target_project_id"] as? Int == 42)
        #expect(ForkServer.requests.contains { $0.method == "GET" && $0.address == "https://gitlab.com/api/v4/projects/g%2Fs%2Fr" })

        let bitbucket = BitbucketClient(repository: repository("git@bitbucket.org:o/r.git"), token: nil, session: ForkServer.session)
        #expect(try await sent(bitbucket, fork: nil).body["source"] as? NSDictionary == ["branch": ["name": "rama"]])
        #expect(try await sent(bitbucket, fork: repository("git@bitbucket.org:ana/r.git")).body["source"] as? NSDictionary
            == ["branch": ["name": "rama"], "repository": ["full_name": "ana/r"]])
    }

    @Test func toleratesRepeatedCommentsAndCircles() async throws {
        let bitbucket = BitbucketClient(repository: repository("git@bitbucket.org:o/r.git"), token: nil, session: ForkServer.session)
        let conversation = try await bitbucket.conversation(1)
        #expect(conversation.comments.map(\.id) == [1, 2, 3, 4])
        #expect(conversation.comments[1].inReplyToId == 1)
    }

    @Test func findsTheForkOfABranch() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vot \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = try await ExtrasTests.makeRepository(folder)
        for (name, address) in [("origin", "git@github.com:ana/r.git"), ("upstream", "https://github.com/o/r.git"), ("copia", "https://github.com/O/R")] {
            try await client.addRemote(Remote(name: name, address: address))
        }
        let store = RepositoryStore(client: client)
        await store.refresh()
        func fork(_ upstream: String?) -> String? {
            store.fork(of: Branch(name: "rama", hash: "", isCurrent: true, upstream: upstream, ahead: 0, behind: 0, upstreamGone: false))?.path
        }
        #expect(fork("origin/rama") == "ana/r")
        #expect(fork("upstream/rama") == nil && fork("copia/rama") == nil && fork(nil) == nil)
    }
}
