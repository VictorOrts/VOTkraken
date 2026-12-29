import AppKit
import SwiftUI
import Testing
@testable import VOTkraken

/// A small GitHub whose checks can be moved on from the test.
private final class ChecksServer: URLProtocol, @unchecked Sendable {
    struct Run { var name: String; var status = "in_progress"; var conclusion: String? = nil }
    nonisolated(unsafe) static var runs: [Run] = []
    nonisolated(unsafe) static var head = "", mergeableState = "blocked"
    nonisolated(unsafe) static var isMerged = false, isDown = false, onlyTakes = false
    nonisolated(unsafe) static var sent: [(address: String, body: [String: String])] = []
    nonisolated(unsafe) static var asked: [String] = []

    static func start(_ head: String, _ runs: Run...) -> any Forge {
        (self.runs, self.head, mergeableState, isMerged, isDown, onlyTakes, sent) = (runs, head, "blocked", false, false, false, [])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChecksServer.self]
        return ForgeRepository(address: "git@github.com:o/r.git", custom: [])!.client(token: "x", session: URLSession(configuration: configuration))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let path = request.url!.path.replacingOccurrences(of: "/repos/o/r/", with: "")
        Self.asked.append(path)
        // GraphQL only reads here.
        if request.httpMethod != "GET", !path.hasSuffix("graphql") {
            var body = Data()
            if let stream = request.httpBodyStream {
                stream.open()
                var buffer = [UInt8](repeating: 0, count: 4096)
                while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body += buffer[..<count] }
            }
            Self.sent.append((path, (try? JSONSerialization.jsonObject(with: body) as? [String: String]) ?? [:]))
        }
        let pull = """
            {"number":7,"title":"Mejora","body":null,"html_url":"https://github.com/o/r/pull/7","updated_at":"2026-12-01T10:00:00Z","labels":[],
             "head":{"ref":"tema","sha":"\(Self.head)"},"base":{"ref":"main","sha":""},"state":"\(Self.isMerged ? "closed" : "open")",
             "merged":\(Self.isMerged),"mergeable":true,"mergeable_state":"\(Self.mergeableState)"}
            """
        let json: String
        switch path {
        case "pulls/7/merge": (json, Self.isMerged) = ("{}", true)
        case "pulls/7": json = pull
        case "pulls": json = "[\(pull)]"
        case _ where path.hasSuffix("/check-runs"):
            let runs = Self.runs.enumerated().map { index, run in
                """
                {"id":\(index + 50),"name":"\(run.name)","status":"\(run.status)","conclusion":\(run.conclusion.map { "\"\($0)\"" } ?? "null"),
                 "html_url":"https://github.com/o/r/runs/\(index)","app":{"slug":"github-actions"},
                 "started_at":"2026-12-01T10:00:00Z","completed_at":\(run.conclusion == nil ? "null" : #""2026-12-01T10:01:05Z""#)}
                """
            }
            json = #"{"check_runs":[\#(runs.joined(separator: ","))]}"#
        case _ where path.hasSuffix("/status"): json = #"{"statuses":[]}"#
        case _ where path.hasPrefix("actions/jobs/"):
            json = """
                {"steps":[{"name":"Preparar","status":"completed","conclusion":"success"},{"name":"Compilar y probar","status":"in_progress","conclusion":null},
                 {"name":"Limpiar","status":"queued","conclusion":null}]}
                """
        default: json = "[]"
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: Self.isDown || Self.onlyTakes && request.httpMethod == "GET" ? 503 : 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// A pull request with more conversations than fit in one answer.
private final class ThreadsServer: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        if let stream = request.httpBodyStream {
            stream.open()
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body += buffer[..<count] }
        }
        let isSecond = String(decoding: body, as: UTF8.self).contains(#""cursor":"sigue""#), path = request.url!.path
        let json = if path.hasSuffix("graphql") {
            #"{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":\#(!isSecond),"endCursor":"sigue"},"#
                + #""nodes":[{"id":"T\#(isSecond ? 2 : 1)","isResolved":\#(isSecond),"comments":{"nodes":[{"databaseId":\#(isSecond ? 2 : 1)}]}}]}}}}}"#
        } else if path.hasSuffix("pulls/7/comments") {
            "[" + [1, 2].map { #"{"id":\#($0),"body":"c","created_at":"2026-12-01T10:00:00Z","path":"f","line":1}"# }.joined(separator: ",") + "]"
        } else { "[]" }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor @Suite(.serialized) final class CheckTests {
    let folder: URL
    let client: GitClient
    let head: String

    init() async throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("vot checks \(UUID().uuidString)")
        client = try await ExtrasTests.makeRepository(folder.appendingPathComponent("repo"))
        try await GitRunner.run(["commit", "--allow-empty", "-m", "uno"], in: client.root)
        try await GitRunner.run(["switch", "-c", "tema"], in: client.root)
        try await GitRunner.run(["commit", "--allow-empty", "-m", "dos"], in: client.root)
        head = try await client.resolve("HEAD")
    }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func store(_ runs: ChecksServer.Run...) async throws -> RepositoryStore {
        let store = RepositoryStore(client: client)
        let forge = ChecksServer.start(head)
        ChecksServer.runs = runs
        store.testForge = forge
        await store.refresh()
        let pull = try #require(try await forge.pullRequests(ItemQuery()).items.first)
        await store.startReview(base: "main", head: "tema", pullRequest: pull)
        await store.refreshPullRequest()
        return store
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
        #expect(condition())
    }

    @Test func readsEveryPageOfThreads() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ThreadsServer.self]
        let forge = ForgeRepository(address: "git@github.com:o/r.git", custom: [])!.client(token: "x", session: URLSession(configuration: configuration))
        let comments = try await forge.conversation(7).lineComments
        #expect(comments.map(\.threadID) == ["T1", "T2"] && comments.map(\.isResolved) == [false, true])
    }

    /// Or people would send it again.
    @Test func saysThatItWasSentWhenOnlyTheReadingFails() async throws {
        let store = try await store()
        ChecksServer.onlyTakes = true
        defer { ChecksServer.onlyTakes = false }
        #expect(await store.publishComment("Hola"))
        #expect(ChecksServer.sent.last?.body == ["body": "Hola"])
        #expect(store.takeError()?.hasPrefix(tr("Se ha enviado, pero no se pudo actualizar la conversación: \("")")) == true)
        await store.loadConversation()
        #expect(store.takeError()?.hasPrefix(tr("Se ha enviado, pero no se pudo actualizar la conversación: \("")")) == false)
    }

    @Test func tellsHowTheChecksGo() async throws {
        let store = try await store(.init(name: "lint", status: "completed", conclusion: "success"), .init(name: "tests"), .init(name: "docs", status: "queued"))
        let runs = store.reviewChecks
        #expect(runs.summary == .running && runs.finishedCount == 1 && runs.isRunning)
        #expect(runs.byUrgency.map(\.name) == ["tests", "docs", "lint"])
        #expect(runs[1].currentStep?.name == "Compilar y probar" && runs[1].steps.map(\.state) == [.passed, .running, nil])
        #expect(runs[1].started != nil && runs[1].finished == nil && runs[1].logID == nil && runs[1].jobID == 51)
        #expect(runs[2].isQueued && runs[2].steps.isEmpty && !runs[1].isQueued)
        #expect(duration(runs[0]).contains("1") && duration(runs[0]).contains("5"))
        // While they run there is something to wait for; a branch that has moved on has to be read first.
        #expect(store.canWaitToMerge && !store.hasNewCommits && store.mergeState?.canMerge == false)
        ChecksServer.head = String(repeating: "a", count: 40)
        await store.refreshPullRequest()
        #expect(store.hasNewCommits && !store.canWaitToMerge)
    }

    private func duration(_ run: CheckRun) -> String { CheckRow.duration(from: run.started!, to: run.finished!) }

    @Test func mergesWhenTheChecksPass() async throws {
        let store = try await store(.init(name: "tests"))
        let review = try #require(store.review)
        store.mergeWhenReady(review, .squash, every: .milliseconds(30))
        #expect(store.workInProgress?.contains("7") == true)
        try await Task.sleep(for: .milliseconds(200))
        #expect(ChecksServer.sent.isEmpty && store.pendingMerge != nil)
        // The user goes on with something else, and it still merges.
        store.endReview()
        try await Task.sleep(for: .milliseconds(100))
        ChecksServer.asked = []
        try await Task.sleep(for: .milliseconds(200))
        // Nobody sees the steps now, and each one would be a request more.
        #expect(ChecksServer.asked.contains { $0.hasSuffix("/check-runs") } && !ChecksServer.asked.contains { $0.hasPrefix("actions/jobs/") })
        ChecksServer.mergeableState = "clean"
        ChecksServer.runs = [.init(name: "tests", status: "completed", conclusion: "success")]
        try await wait { !ChecksServer.sent.isEmpty }
        #expect(ChecksServer.sent.map(\.address) == ["pulls/7/merge"])
        #expect(ChecksServer.sent.first?.body == ["sha": head, "merge_method": "squash"])
        try await wait { store.pendingMerge == nil && !store.isBusy && store.workInProgress == nil }
        #expect(store.errorMessage == nil && store.workspace == .review)
    }

    @Test(arguments: ["fallo", "commits", "caída", "cancelada"]) func doesNotMergeWhatItShouldNot(_ reason: String) async throws {
        let store = try await store(.init(name: "tests"))
        store.mergeWhenReady(try #require(store.review), .merge, every: .milliseconds(20))
        ChecksServer.mergeableState = "clean"
        switch reason {
        case "fallo": ChecksServer.runs = [.init(name: "tests", status: "completed", conclusion: "failure"), .init(name: "lint", status: "completed", conclusion: "success")]
        case "commits":
            ChecksServer.head = String(repeating: "a", count: 40)
            ChecksServer.runs = [.init(name: "tests", status: "completed", conclusion: "success")]
        case "caída": ChecksServer.isDown = true
        default:
            store.cancelPendingMerge()
            ChecksServer.runs = [.init(name: "tests", status: "completed", conclusion: "success")]
        }
        try await wait { store.pendingMerge == nil }
        try await Task.sleep(for: .milliseconds(150))
        #expect(ChecksServer.sent.isEmpty)
        #expect((store.errorMessage == nil) == (reason == "cancelada"))
        #expect(reason != "fallo" || store.errorMessage?.contains("tests") == true)
    }

    @Test func runsACheckAgain() async throws {
        let store = try await store(.init(name: "tests", status: "completed", conclusion: "failure"))
        let check = try #require(store.reviewChecks.first)
        #expect(check.jobID == 50 && check.logID == 50 && check.finished != nil)
        try await store.testForge?.rerun(check)
        #expect(ChecksServer.sent.map(\.address) == ["actions/jobs/50/rerun"])
        #expect(!store.canWaitToMerge)
    }

    // MARK: Tabs

    private func model() -> (AppModel, String) {
        let name = "votkraken.pruebas.\(UUID().uuidString)"
        return (AppModel(defaults: UserDefaults(suiteName: name)!), name)
    }

    @Test func opensEachRepositoryOnce() async throws {
        let (app, name) = model()
        defer { UserDefaults().removePersistentDomain(forName: name) }
        async let first: Void = app.open(client.root)
        async let second: Void = app.open(client.root)
        async let third: Void = app.open(client.root)
        _ = await (first, second, third)
        #expect(app.repositories.count == 1 && app.errorMessage == nil && app.selectedID == client.root)
    }

    @Test func aClosedTabStillCountsWhileGitWorks() async throws {
        let (app, name) = model()
        defer { UserDefaults().removePersistentDomain(forName: name) }
        await app.open(client.root)
        let store = try #require(app.repositories.first)
        let work = Task { await store.perform("Push") { _ in try await Task.sleep(for: .seconds(1)) } }
        try await wait { store.isBusy }
        app.close(store)
        #expect(app.repositories.isEmpty && app.workInProgress?.contains("Push") == true)
        await app.open(client.root)
        #expect(app.repositories.first === store)
        _ = await work.value
        #expect(app.workInProgress == nil)
    }
}
