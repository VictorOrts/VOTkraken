import Foundation
import Testing
@testable import VOTkraken

/// Answers slowly, like a real server. Closing the issue changes what it answers.
private final class SlowServer: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var queries: [String] = []
    nonisolated(unsafe) static var isClosed = false
    static let delay = 0.4

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let query = request.url!.query() ?? ""
        Self.queries.append(query)
        func issue(_ number: Int, _ state: String) -> String {
            """
            {"number":\(number),"title":"i","body":null,"html_url":"https://github.com/o/r/issues/\(number)",
             "updated_at":"2026-12-01T10:00:00Z","user":null,"labels":[],"assignees":[],"comments":0,"state":"\(state)"}
            """
        }
        let open = Self.isClosed ? [] : [issue(1, "open")]
        let items = query.contains("state=all") ? [issue(1, Self.isClosed ? "closed" : "open"), issue(2, "closed")] : open
        Thread.sleep(forTimeInterval: Self.delay)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("[\(items.joined(separator: ","))]".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor @Suite struct IssueListTests {
    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(25)) }
        #expect(condition())
    }

    @Test func changesListsWithoutWaiting() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SlowServer.self]
        let store = RepositoryStore(client: GitClient(root: FileManager.default.temporaryDirectory))
        store.testForge = GitHubClient(repository: ForgeRepository(address: "git@github.com:o/r.git", custom: [])!, token: nil,
                                       session: URLSession(configuration: configuration))
        let open = ItemQuery(), all = ItemQuery(includesClosed: true)

        await store.loadIssues()
        #expect(store.issues?.map(\.number) == [1] && !store.isLoadingIssues)
        #expect(SlowServer.queries.first?.contains("per_page=25") == true)
        // The other list is read on its own.
        try await wait { store.recentIssues.page(for: all) != nil }

        // Shown before the server answers, and read again meanwhile.
        let change = Task { await store.loadIssues(all) }
        try await wait { store.issues?.count == 2 }
        #expect(store.isLoadingIssues)
        await change.value
        #expect(!store.isLoadingIssues)

        // After a change, nothing old may come back.
        SlowServer.isClosed = true
        await store.loadIssues()
        #expect(store.issues?.map(\.isOpen) == [false, false])
        #expect(store.recentIssues.page(for: open)?.items.isEmpty != false)
        try await wait { store.recentIssues.page(for: open) != nil }
        #expect(store.recentIssues.page(for: open)?.items.isEmpty == true)
    }
}
