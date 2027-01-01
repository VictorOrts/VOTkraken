import Foundation
import Testing
@testable import VOTkraken

@Suite struct CodemapTests {
    @Test func treemapKeepsAreasInsideTheRect() {
        let rect = CGRect(x: 10, y: 20, width: 600, height: 400)
        let weights = [6.0, 6, 4, 3, 2, 2, 1]
        let frames = Treemap.squarify(weights, in: rect)
        let total = weights.reduce(0, +)
        for (weight, frame) in zip(weights, frames) {
            #expect(abs(frame.width * frame.height - 240_000 * weight / total) < 1)
            #expect(rect.insetBy(dx: -0.01, dy: -0.01).contains(frame))
        }
        for (i, a) in frames.enumerated() {
            for b in frames[(i + 1)...] {
                let overlap = a.intersection(b)
                #expect(overlap.isNull || overlap.width * overlap.height < 0.01)
            }
        }
        #expect(Treemap.squarify([], in: rect).isEmpty)
        #expect(Treemap.squarify([1, 1], in: .zero).count == 2)
    }

    @Test func findsDependenciesInSeveralLanguages() async {
        let files = [
            "App/A.swift": "struct Uno { let dos: Dos }", "App/B.swift": "final class Dos {}\nenum Repetido {}",
            "App/C.swift": "enum Repetido {}\nlet x: Repetido", "App/D.swift": "let y = Repetido.self",
            "web/main.ts": "import { a } from './lib/util'\nimport React from 'react'", "web/lib/util.ts": "export const a = 1",
            "src/main.c": "#include \"tabla.h\"\n#include <stdio.h>", "include/tabla.h": "",
            "py/app/run.py": "from .core import x\nimport os", "py/app/core.py": "",
        ]
        let result = await DependencyAnalyzer.analyze(files.mapValues { Data($0.utf8) })
        #expect(result == ["App/A.swift": ["App/B.swift"], "web/main.ts": ["web/lib/util.ts"],
                           "src/main.c": ["include/tabla.h"], "py/app/run.py": ["py/app/core.py"]])
        let map = Codemap(sizes: files.mapValues(\.utf8.count), activity: ["App/A.swift": 3], dependencies: result)
        #expect(map.files["App/B.swift"]?.dependents == ["App/A.swift"])
        #expect(Set(map.tree(at: "").children.map(\.path)) == ["App", "web", "src", "include", "py"])
        #expect(Set(map.tree(at: "py").children.map(\.path)) == ["py/app"])
    }

    @Test func readsEveryKindOfImport() async {
        let found = await DependencyAnalyzer.analyze([
            "a.ts": Data("""
            // import x from './no'
            import x from './one'
            const y = require( "./two" ), z = await import('./three')
            const text = "important './no'"; reimport './no'
            """.utf8),
            "one.ts": Data(), "two.ts": Data(), "three.ts": Data(), "no.ts": Data(),
            "s.scss": Data("@use './colors.scss';\n@forward \"./sizes.scss\";".utf8), "colors.scss": Data(), "sizes.scss": Data(),
            "m.c": Data("  #  include \"m.h\"\n#include <stdio.h>\n//#include \"n.h\"".utf8), "m.h": Data(), "n.h": Data(),
            "p/main.py": Data("from .tools import cut\nimport p.other as o\n# import p.no\nimportant = 1\n    from .late import x\r\n".utf8),
            "p/tools.py": Data(), "p/other.py": Data(), "p/no.py": Data(), "p/late.py": Data(),
        ])
        #expect(found["a.ts"] == ["one.ts", "two.ts", "three.ts"])
        #expect(found["s.scss"] == ["colors.scss", "sizes.scss"])
        #expect(found["m.c"] == ["m.h"])
        #expect(found["p/main.py"] == ["p/tools.py", "p/other.py", "p/late.py"])
    }

    @Test func ignoresNamesThatOtherFilesCannotMean() async {
        let files = [
            // SwiftUI has a `Group` too: a nested or private one says nothing about who uses it.
            "Api.swift": "struct Api {\n    struct Group {}\n}\nprivate struct Row {}\n",
            "View.swift": "// Api in a comment\n/* Api */\nlet a = \"Api\"\nlet b = \"\"\"\nApi\n\"\"\"\nGroup { Row() }\n",
            "Text.swift": #"let c = "total: \(Api.count(of: "x"))""#,
            "After.swift": "let url = \"https://x\"\nlet api: Api",
        ]
        #expect(await DependencyAnalyzer.analyze(files.mapValues { Data($0.utf8) }) == ["Text.swift": ["Api.swift"], "After.swift": ["Api.swift"]])
    }

    @Test func resolvesAliasesAndCompiledNames() async {
        let files = [
            "web/src/app/page.tsx": "import { a } from '@/lib/a'\nimport b from '../b.js'\n// import c from './c'\nimport d from '@scope/d'",
            "web/src/lib/a.ts": "", "web/src/b.ts": "", "web/src/app/c.ts": "", "web/src/d.ts": "",
        ]
        #expect(await DependencyAnalyzer.analyze(files.mapValues { Data($0.utf8) }) == ["web/src/app/page.tsx": ["web/src/lib/a.ts", "web/src/b.ts"]])
    }

    @Test func followsAChangeThroughItsUsers() {
        let map = Codemap(sizes: ["A/a.swift": 1, "A/b.swift": 1, "B/c.swift": 1, "d.swift": 1, "README.md": 1], activity: [:],
                          dependencies: ["A/b.swift": ["A/a.swift"], "B/c.swift": ["A/b.swift"], "d.swift": ["B/c.swift"], "A/a.swift": ["d.swift"]])
        #expect(map.affected(by: "A/a.swift") == ["A/b.swift", "B/c.swift", "d.swift"]) // A cycle ends too.
        #expect(map.affected(by: "A") == ["B/c.swift", "d.swift"])
        let relations = map.relations(of: "A")
        #expect(relations.uses == ["d.swift"] && relations.usedBy == ["B/c.swift"])
        #expect(!map.tree(at: "", codeOnly: true).children.contains { $0.path == "README.md" })
    }
}

@Suite struct CodemapDiagramTests {
    private let map = Codemap(
        sizes: Dictionary(uniqueKeysWithValues: ["App/Main.swift", "App/Store.swift", "Git/Client.swift", "Git/Runner.swift",
                                                 "Git/Deep/Parser.swift", "Img/a.png", "README.md"].map { ($0, 100) }),
        activity: [:],
        dependencies: ["App/Main.swift": ["App/Store.swift"], "App/Store.swift": ["Git/Client.swift", "Git/Deep/Parser.swift"],
                       "Git/Client.swift": ["Git/Runner.swift", "Git/Deep/Parser.swift"],
                       "Git/Runner.swift": ["Git/Client.swift"]]) // A cycle.

    @Test func nestsNodesWithoutOverlapsInReadingOrder() {
        let root = map.tree(at: "")
        let expanded = CodemapDiagram.initialExpansion(root)
        #expect(expanded == ["App", "Git", "Git/Deep"]) // Img holds no code.
        let diagram = CodemapDiagram(map, root: root, expanded: expanded, notes: ["README.md": "Empieza por aquí"])
        let rects = Dictionary(uniqueKeysWithValues: diagram.nodes.map { ($0.path, $0.rect) })
        #expect(rects.count == 10 && rects["Img/a.png"] == nil)
        let bounds = CGRect(origin: .zero, size: diagram.size)
        for (path, rect) in rects {
            #expect(bounds.contains(rect), "\(path)")
            let parent = (path as NSString).deletingLastPathComponent
            if !parent.isEmpty { #expect(rects[parent]!.contains(rect), "\(path)") }
            for (other, frame) in rects where other != path && !other.hasPrefix(path + "/") && !path.hasPrefix(other + "/") {
                #expect(!rect.intersects(frame), "\(path) / \(other)")
            }
        }
        // Users are always to the left of what they use, except where a cycle goes back.
        for edge in diagram.overview.keys {
            let isBefore = rects[edge.source]!.maxX < rects[edge.target]!.minX
            #expect(isBefore != diagram.cycles.contains(edge), "\(edge)")
        }
        #expect(diagram.cycles.count == 1)
    }

    @Test func collapsedFoldersInheritTheArrowsOfTheirFiles() {
        let diagram = CodemapDiagram(map, root: map.tree(at: ""), expanded: ["App"], notes: [:])
        #expect(diagram.edges == [.init(source: "App/Main.swift", target: "App/Store.swift"),
                                  .init(source: "App/Store.swift", target: "Git")])
        // From afar, folders are joined with folders, and the count says how many files are behind.
        #expect(diagram.overview == [.init(source: "App/Main.swift", target: "App/Store.swift"): 1, .init(source: "App", target: "Git"): 2])
    }

    @Test func classifiesFiles() {
        let expected: [String: FileCategory] = [
            "App/Views/Main.swift": .interface, "App/Store.swift": .logic, "AppTests/StoreTests.swift": .tests,
            "web/util.test.ts": .tests, "A.xcassets/Contents.json": .assets, "package.json": .configuration,
            ".gitignore": .configuration, "README.md": .documents, "src/latest/x.py": .logic,
        ]
        for (path, category) in expected { #expect(FileCategory(path: path) == category, "\(path)") }
    }
}

/// Answers requests locally so the tests never reach GitHub.
private final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [(URLRequest, Data)] = []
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
        Self.requests.append((request, body))
        let path = request.url!.path
        let (status, json): (Int, String) = switch path {
        case "/repos/o/r/pulls" where request.httpMethod == "POST": (422, """
            {"message":"Validation Failed","errors":[{"resource":"PullRequest","code":"custom","message":"No commits between main and rama"},
             {"resource":"PullRequest","field":"head","code":"invalid"},"otro"],"documentation_url":"https://docs.github.com"}
            """)
        case "/repos/o/r/pulls": (200, """
            [{"number":7,"title":"Mejora","body":null,"draft":true,"html_url":"https://github.com/o/r/pull/7",
              "updated_at":"2026-12-01T10:00:00Z","user":{"login":"ana"},"labels":[{"name":"bug","color":"f00"}],
              "head":{"ref":"rama","sha":"abc","repo":null},"base":{"ref":"main","sha":"def"}}]
            """)
        case "/repos/o/r/commits/abc/check-runs": (200, """
            {"total_count":3,"check_runs":[{"name":"a","status":"completed","conclusion":"success"},
             {"name":"b","status":"completed","conclusion":"timed_out"},{"name":"c","status":"queued","conclusion":null}]}
            """)
        case "/repos/o/r/pulls/7/reviews" where request.httpMethod == "GET": (200, """
            [{"id":3,"body":"","user":null,"state":"APPROVED","submitted_at":"2026-12-02T10:00:00Z"}]
            """)
        case "/repos/o/r/pulls/7/reviews": (200, #"{"id":1}"#)
        case "/repos/o/r/issues/7/comments" where request.httpMethod == "GET": (200, "[]")
        case "/repos/o/r/pulls/7/comments": (200, """
            [{"id":10,"body":"uno","user":{"login":"ana"},"created_at":"2026-12-02T10:00:00Z","path":"f","line":4,"side":"RIGHT"},
             {"id":11,"body":"dos","user":null,"created_at":"2026-12-02T11:00:00Z","path":"f","line":null,"side":"RIGHT","in_reply_to_id":10}]
            """)
        case "/repos/o/r/pulls/7/comments/10/replies", "/repos/o/r/issues/7/comments": (201, """
            {"id":12,"body":"x","user":null,"created_at":"2026-12-02T11:00:00Z"}
            """)
        case "/repos/o/r/issues/9/comments" where request.httpMethod == "GET": (200, """
            [{"id":20,"body":"**hola**","user":{"login":"ana"},"created_at":"2026-12-02T10:00:00Z"},
             {"id":21,"body":"`x` falla","user":null,"created_at":"2026-12-02T11:00:00Z"}]
            """)
        case "/repos/o/r/issues/9/comments": (201, #"{"id":22}"#)
        case "/api/v4/projects/o/r/issues/9/notes" where request.httpMethod == "GET": (200, """
            [{"id":1,"body":"added ~bug label","author":{"id":5,"username":"ana"},"created_at":"2026-12-02T10:00:00Z","system":true},
             {"id":2,"body":"hola","author":{"id":5,"username":"ana"},"created_at":"2026-12-02T11:00:00Z","system":false}]
            """)
        case "/api/v4/projects/o/r/issues/9/notes": (201, #"{"id":3}"#)
        case "/api/v4/projects/o/r/merge_requests/1", "/api/v4/projects/o/r/merge_requests/2": (200, """
            {"iid":1,"title":"x","description":null,"draft":false,"web_url":"https://gitlab.com/o/r/-/merge_requests/1",
             "updated_at":"2026-12-01T10:00:00Z","author":null,"source_branch":"rama","target_branch":"main","state":"opened","sha":"abc","labels":[],
             "diff_refs":{"base_sha":"\(path.hasSuffix("1") ? "abc" : "def")","head_sha":"abc","start_sha":"def"},
             "detailed_merge_status":"\(path.hasSuffix("1") ? "commits_status" : "conflict")","has_conflicts":true}
            """)
        case "/api/v4/projects/o/r/merge_requests/3/merge": (401, #"{"message":"401 Unauthorized"}"#)
        case "/api/v4/projects/o/r/merge_requests/4/approve", "/api/v4/projects/o/r/merge_requests/5/approve": (401, #"{"message":"401 Unauthorized"}"#)
        case "/api/v4/projects/o/r/merge_requests/4/notes", "/api/v4/projects/o/r/merge_requests/5/notes": (201, #"{"id":3}"#)
        case "/repos/o/r/pulls/8/reviews": (422, """
            {"message":"Unprocessable Entity","errors":["Review Can not approve your own pull request"],"status":"422"}
            """)
        case "/api/v4/user" where request.url?.host() == "gitlab.com": (200, #"{"id":5,"username":"ana"}"#)
        case "/api/v4/user": (401, #"{"message":"401 Unauthorized"}"#)
        case "/api/v4/projects/o/r/merge_requests/4/discussions": (200, "[]")
        case "/api/v4/projects/o/r/merge_requests/4/approvals": (200, #"{"approved_by":[{"user":{"id":5,"username":"ana"}}]}"#)
        case "/api/v4/projects/o/r/merge_requests/4/reviewers": (200, """
            [{"user":{"id":5,"username":"ana"},"state":"approved"},{"user":{"id":6,"username":"luis"},"state":"requested_changes"}]
            """)
        case "/2.0/repositories/o/r/pullrequests/4/comments": (200, #"{"values":[]}"#)
        case "/2.0/repositories/o/r/pullrequests/4": (200, """
            {"id":4,"title":"x","state":"DECLINED","draft":false,"links":{},"updated_on":"2026-12-01T10:00:00.123456+00:00",
             "source":{"branch":{"name":"rama"}},"destination":{"branch":{"name":"main"}},
             "participants":[{"user":{"nickname":"ana"},"approved":true,"state":"approved","participated_on":"2026-12-21T02:17:38.858071+00:00"},
              {"user":{"nickname":"luis"},"approved":false,"state":"changes_requested","participated_on":null},
              {"user":{"nickname":"eva"},"approved":false,"state":null,"participated_on":null}]}
            """)
        case "/repos/o/r/commits/antiguo/check-runs": (200, #"{"check_runs":[{"name":"build","status":"completed","conclusion":"success"}]}"#)
        case "/repos/o/r/commits/antiguo/status": (200, """
            {"state":"failure","statuses":[{"context":"jenkins","state":"error","target_url":null},{"context":"cla","state":"pending","target_url":""}]}
            """)
        case "/repos/o/raro/issues": (200, "<html></html>")
        case "/repos/o/r/pulls/7/merge": (200, #"{"merged":true,"sha":"x","message":"ok"}"#)
        case "/repos/o/r/commits/privado/check-runs": (403, #"{"message":"Resource not accessible by personal access token"}"#)
        case "/repos/o/r/actions/runs": (200, #"{"workflow_runs":[{"id":5}]}"#)
        case "/repos/o/r/actions/runs/5/jobs": (200, """
            {"jobs":[{"id":51,"name":"tests","status":"completed","conclusion":"failure"},{"id":52,"name":"lint","status":"in_progress","conclusion":null}]}
            """)
        case "/user/repos" where request.httpMethod == "GET": (200, """
            [{"id":1,"full_name":"ana/uno","clone_url":"https://github.com/ana/uno.git","description":null,"private":true,"pushed_at":"2026-12-02T10:00:00Z"}]
            """)
        case "/api/v4/projects" where request.httpMethod == "POST" && String(decoding: body, as: UTF8.self).contains("repetido"):
            (400, #"{"message":{"path":["has already been taken"],"name":["has already been taken"]}}"#)
        case "/api/v4/projects" where request.httpMethod == "POST": (201, """
            {"id":2,"path_with_namespace":"ana/dos","http_url_to_repo":"https://gitlab.com/ana/dos.git","visibility":"private"}
            """)
        case "/api/v4/projects": (200, """
            [{"id":1,"path_with_namespace":"grupo/sub/dos","http_url_to_repo":"https://gitlab.com/grupo/sub/dos.git","description":"x",
              "visibility":"internal","last_activity_at":"2026-12-03T10:00:00.123Z"}]
            """)
        case "/2.0/user/workspaces": (200, """
            {"values":[{"type":"workspace_access","administrator":true,"workspace":{"slug":"equipo"}},
                       {"type":"workspace_access","administrator":false,"workspace":{"slug":"vacio"}}]}
            """)
        case "/2.0/repositories/equipo": (200, """
            {"values":[{"full_name":"equipo/tres","description":"","is_private":false,"updated_on":"2026-12-01T10:00:00.123456+00:00"}]}
            """)
        case "/2.0/repositories/vacio": (200, #"{"values":[]}"#)
        case "/user/repos": (201, """
            {"id":2,"full_name":"ana/dos","clone_url":"https://github.com/ana/dos.git","description":"x","private":true}
            """)
        default: (404, #"{"message":"Not Found"}"#)
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct GitHubTests {
    private func client(_ name: String = "r", token: String? = "secreto") -> GitHubClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return GitHubClient(repository: ForgeRepository(address: "git@github.com:o/\(name).git", custom: [])!, token: token,
                            session: URLSession(configuration: configuration))
    }

    @Test func parsesRemoteAddresses() {
        for address in ["https://github.com/o/r.js.git", "https://github.com/o/r.js", "git@github.com:o/r.js.git",
                        "ssh://git@github.com/o/r.js.git", "https://user@github.com/o/r.js/"] {
            let repository = ForgeRepository(address: address, custom: [])
            #expect(repository?.kind == .gitHub && repository?.path == "o/r.js", "\(address)")
        }
        // The token must never be sent on behalf of another host.
        #expect(ForgeRepository(address: "https://git.example.com/o/r.git", custom: []) == nil)
        #expect(ForgeRepository(address: "https://github.com.evil.com/o/r", custom: []) == nil)
    }

    @Test func readsPullRequestsAndChecks() async throws {
        let pulls = try await client().pullRequests(ItemQuery()).items
        #expect(pulls.map(\.number) == [7])
        #expect(pulls[0].user?.login == "ana" && pulls[0].head.sha == "abc" && pulls[0].draft == true)
        #expect(try await client().checks(for: pulls[0]).map(\.state) == [.passed, .failed, .running])
        await #expect(throws: ForgeError.self) { try await client("otro").pullRequests(ItemQuery()) }
    }

    @Test func watchesTheCommitOfEachPullRequest() async throws {
        let now = try await ForgeWatch(client(), user: "ana")
        #expect(now.checks == [7: .failed] && now.heads == [7: "abc"] && now.unread.isEmpty)
        #expect(now.events(since: ForgeWatch(), repository: "o/r").map(\.body) == ["#7 Mejora"])
        #expect(try await ForgeWatch(client(), user: "luis").checks.isEmpty)
    }

    @Test func readsActionsWhenTheTokenCannotSeeChecks() async throws {
        let json = #"{"number":8,"title":"x","html_url":"https://github.com/o/r/pull/8","updated_at":"2026-12-01T10:00:00Z","user":null,"labels":[],"head":{"ref":"rama","sha":"privado"},"base":{"ref":"main","sha":"def"}}"#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        let checks = try await client().checks(for: decoder.decode(PullRequest.self, from: Data(json.utf8)))
        #expect(checks.map(\.name) == ["tests", "lint"] && checks.map(\.state) == [.failed, .running] && checks.map(\.logID) == [51, nil])
    }

    @Test func readsRepliesAndMerges() async throws {
        let conversation = try await client().conversation(7)
        #expect(conversation.lineComments.map(\.inReplyToId) == [nil, 10])
        #expect(conversation.lineComments[1].line == nil)
        #expect(conversation.reviews.map(\.state) == ["APPROVED"])
        try await client().reply(to: conversation.lineComments[0], in: 7, body: "vale")
        try await client().comment(on: 7, body: "hola")
        try await client().merge(7, sha: "abc", method: .squash)
        let (request, body) = try #require(StubProtocol.requests.last)
        #expect(request.httpMethod == "PUT")
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: String])
        #expect(json == ["sha": "abc", "merge_method": "squash"])
    }

    @Test func saysWhyGitHubRejectsAPullRequest() async throws {
        let error = await #expect(throws: ForgeError.self) {
            try await client().createPullRequest(title: "x", body: "", head: "rama", fork: nil, base: "main", draft: false)
        }
        #expect(error?.message == "Validation Failed: No commits between main and rama, head invalid, otro")
    }

    /// GitLab answers `has_conflicts` for both.
    @Test func tellsAnEmptyMergeRequestFromOneWithConflicts() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let gitLab = GitLabClient(repository: ForgeRepository(address: "git@gitlab.com:o/r.git", custom: [])!, token: "secreto",
                                  session: URLSession(configuration: configuration))
        for (number, reason) in [(1, "empty"), (2, "dirty")] {
            let state = try await gitLab.mergeState(number)
            #expect(state == MergeState(mergeable: false, mergeableState: reason, merged: false, state: "open", head: state.head))
        }
    }

    @Test func saysWhyItCannotBeMerged() {
        func bar(_ mergeable: Bool?, _ reason: String?, merged: Bool = false, state: String = "open") -> (MergeState.Tone, Bool) {
            let state = MergeState(mergeable: mergeable, mergeableState: reason, merged: merged, state: state)
            return (state.summary("X").tone, state.canMerge)
        }
        // A closed one is never ready nor in conflict, whatever the service says.
        for mergeable in [true, false, nil] { #expect(bar(mergeable, "clean", state: "closed") == (.neutral, false)) }
        #expect(bar(true, "not_open", state: "closed") == (.neutral, false))
        #expect(bar(nil, nil, merged: true, state: "closed") == (.good, false))
        #expect(bar(true, "clean") == (.good, true) && bar(true, nil) == (.good, true) && bar(true, "unstable") == (.warning, true))
        #expect(bar(true, "unchecked") == (.neutral, true) && bar(nil, "unknown") == (.neutral, false))
        #expect(bar(false, "dirty") == (.bad, false) && bar(false, "commits_status") == (.warning, false))
        // Reasons of GitLab, also those that the app does not know.
        let reasons = ["not_approved", "requested_changes", "discussions_not_resolved", "ci_must_pass", "ci_still_running", "need_rebase",
                       "merge_request_blocked", "blocked", "draft", "algo_nuevo"]
        for reason in reasons { #expect(bar(true, reason) == (.warning, false)) }
        let texts = reasons.map { MergeState(mergeable: true, mergeableState: $0, merged: false).summary("GitLab").text }
        #expect(Set(texts).count == reasons.count && texts.last?.contains("algo_nuevo") == true)
    }

    @Test func tellsLackOfPermissionFromABadToken() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        func gitLab(_ path: String) -> GitLabClient {
            GitLabClient(repository: ForgeRepository(address: "git@\(path).git", custom: [ForgeHost(host: "caducado.com", kind: .gitLab)])!,
                         token: "secreto", session: URLSession(configuration: configuration))
        }
        let denied = await #expect(throws: ForgeError.self) { try await gitLab("gitlab.com:o/r").merge(3, sha: "abc", method: .merge) }
        #expect(denied?.status == 403)
        let expired = await #expect(throws: ForgeError.self) { try await gitLab("caducado.com:o/r").merge(3, sha: "abc", method: .merge) }
        #expect(expired?.status == 401)
    }

    @Test func readsApprovalsOfEveryService() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: configuration)
        for address in ["git@gitlab.com:o/r.git", "git@bitbucket.org:o/r.git"] {
            let forge = ForgeRepository(address: address, custom: [])!.client(token: "secreto", session: session)
            let reviews = try await forge.conversation(4).reviews
            #expect(reviews.map(\.state) == ["APPROVED", "CHANGES_REQUESTED"] && reviews.map { $0.user?.login } == ["ana", "luis"])
        }
        let declined = try await ForgeRepository(address: "git@bitbucket.org:o/r.git", custom: [])!.client(token: "secreto", session: session).mergeState(4)
        #expect(declined.isClosed && !declined.canMerge)
    }

    @Test func readsTheOlderStatusesOfGitHub() async throws {
        let json = #"{"number":8,"title":"x","html_url":"https://github.com/o/r/pull/8","updated_at":"2026-12-01T10:00:00Z","user":null,"labels":[],"head":{"ref":"rama","sha":"antiguo"},"base":{"ref":"main","sha":"def"}}"#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        let checks = try await client().checks(for: decoder.decode(PullRequest.self, from: Data(json.utf8)))
        #expect(checks.map(\.name) == ["build", "jenkins", "cla"] && checks.map(\.state) == [.passed, .failed, .running])
    }

    @Test func explainsAnAnswerItCannotRead() async throws {
        let error = await #expect(throws: ForgeError.self) { try await client("raro").issues(ItemQuery()) }
        #expect(error?.status == 0)
    }

    @Test func readsAndWritesCommentsOfIssues() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let gitLab = GitLabClient(repository: ForgeRepository(address: "git@gitlab.com:o/r.git", custom: [])!, token: "secreto",
                                  session: URLSession(configuration: configuration))
        #expect(try await client().comments(ofIssue: 9).map(\.body) == ["**hola**", "`x` falla"])
        // What GitLab notes down by itself is not a comment.
        let notes = try await gitLab.comments(ofIssue: 9)
        #expect(notes.map(\.body) == ["hola"] && notes[0].user?.login == "ana")
        #expect(StubProtocol.requests.last?.0.url?.query()?.contains("sort=asc") == true)
        let forges: [(any Forge, String)] = [(client(), "/repos/o/r/issues/9/comments"), (gitLab, "/api/v4/projects/o/r/issues/9/notes")]
        for (forge, path) in forges {
            try await forge.comment(onIssue: 9, body: "vale")
            let (request, body) = try #require(StubProtocol.requests.last)
            #expect(request.httpMethod == "POST" && request.url?.path == path)
            #expect(try JSONSerialization.jsonObject(with: body) as? [String: String] == ["body": "vale"])
        }
    }

    @Test func createsRepositories() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let repositories = ForgeRepositories(.gitHub, session: URLSession(configuration: configuration)) { "secreto" }
        #expect(try await repositories.create("dos", description: "x", isPrivate: true) == "https://github.com/ana/dos.git")
        #expect(StubProtocol.requests.last?.0.value(forHTTPHeaderField: "Authorization") == "Bearer secreto")
        let body = try #require(StubProtocol.requests.last?.1)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: AnyHashable])
        #expect(json == ["name": "dos", "description": "x", "private": true])
        #expect(ForgeRepositories.validName(" Mi app ñ.js ", for: .gitHub) == "Mi-app--.js")
    }

    @Test func createsRepositoriesOnGitLab() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let repositories = ForgeRepositories(.gitLab, session: URLSession(configuration: configuration)) { "secreto" }
        for (isPrivate, visibility) in [(true, "private"), (false, "public")] {
            #expect(try await repositories.create("dos", description: "x", isPrivate: isPrivate) == "https://gitlab.com/ana/dos.git")
            let (request, body) = try #require(StubProtocol.requests.last)
            #expect(request.url?.absoluteString == "https://gitlab.com/api/v4/projects")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secreto")
            #expect(try JSONSerialization.jsonObject(with: body) as? [String: String]
                == ["name": "dos", "path": "dos", "description": "x", "visibility": visibility])
        }
        let error = await #expect(throws: ForgeError.self) { try await repositories.create("repetido", description: "", isPrivate: true) }
        #expect(error?.message == "name: has already been taken path: has already been taken")
        #expect(ForgeRepositories.validName(" Mi app ñ.js ", for: .gitLab) == "Mi-app-js")
        #expect(ForgeRepositories.validName("_.config-", for: .gitLab) == "config")
        #expect(ForgeRepositories.validName("ñ", for: .gitLab).isEmpty)
    }

    @Test func listsTheRepositoriesOfEachAccount() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: configuration)
        var all: [OwnRepository] = []
        for host in ["github.com", "gitlab.com", "bitbucket.org"] {
            all += try await #require(ForgeRepository.server(host)).client(token: "secreto", session: session).ownRepositories()
        }
        #expect(all.map(\.cloneUrl) == ["https://github.com/ana/uno.git", "https://gitlab.com/grupo/sub/dos.git", "https://bitbucket.org/equipo/tres.git"])
        #expect(all.map(\.isPrivate) == [true, true, false])
        let listing = StubProtocol.requests.last { $0.0.url?.path == "/2.0/repositories/equipo" }
        #expect(listing?.0.url?.query()?.contains("role=member") == true)
        // Together, the latest first; then by account and by name.
        #expect(OwnRepository.matching("", host: nil, in: all).map(\.fullName) == ["grupo/sub/dos", "ana/uno", "equipo/tres"])
        #expect(OwnRepository.matching("", host: "bitbucket.org", in: all).map(\.fullName) == ["equipo/tres"])
        #expect(OwnRepository.matching("DOS", host: nil, in: all).map(\.fullName) == ["grupo/sub/dos"])
        #expect(OwnRepository.matching("dos", host: "github.com", in: all).isEmpty)
    }

    @Test func issueBranchNamesAreValid() throws {
        let json = #"{"number":42,"title":"¿Falla el inicio de sesión? (iOS/macOS)","body":null,"html_url":"https://github.com/o/r/issues/42","updated_at":"2026-12-01T10:00:00Z","user":null,"labels":[],"assignees":[],"comments":0}"#
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        let issue = try decoder.decode(Issue.self, from: Data(json.utf8))
        #expect(issue.pullRequest == nil)
        #expect(issue.branchName == "issue-42-falla-el-inicio-de-sesion-ios")
    }

    @Test func submitsAReviewWithInlineComments() async throws {
        let comment = ReviewComment(path: "f.swift", line: 12, side: .RIGHT, body: "¿Y si es nil?")
        let pull = try await client().pullRequests(ItemQuery()).items[0]
        try await client().submitReview(pull, commit: "abc", verdict: .requestChanges, body: "Casi", comments: [comment]) { _ in }
        let (request, body) = try #require(StubProtocol.requests.last)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secreto")
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["commit_id"] as? String == "abc")
        #expect(json["event"] as? String == "REQUEST_CHANGES")
        let sent = try #require((json["comments"] as? [[String: Any]])?.first)
        #expect(sent["line"] as? Int == 12 && sent["side"] as? String == "RIGHT" && sent["id"] == nil)
    }

    private func pull(_ number: Int) -> PullRequest {
        PullRequest(number: number, title: "", body: nil, draft: false, htmlUrl: URL(string: "https://example.com")!, updatedAt: .now, user: nil,
                    head: .init(ref: "rama", sha: "abc"), base: .init(ref: "main", sha: "def"), labels: [], state: "open")
    }

    @Test func closesAndReopensPullRequests() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let session = URLSession(configuration: configuration)
        func forge(_ address: String) -> any Forge { ForgeRepository(address: address, custom: [])!.client(token: "secreto", session: session) }
        func send(_ isOpen: Bool, _ forge: any Forge) async throws -> [String] {
            try? await forge.edit(.pullRequest(pull(7)), ItemEdit(isOpen: isOpen))
            let (request, body) = try #require(StubProtocol.requests.last)
            let json = try? JSONSerialization.jsonObject(with: body) as? [String: String]
            return [request.httpMethod ?? "", request.url?.path ?? "", json?["state"] ?? json?["state_event"] ?? ""]
        }
        let gitHub = forge("git@github.com:o/r.git"), gitLab = forge("git@gitlab.com:o/r.git"), bitbucket = forge("git@bitbucket.org:o/r.git")
        #expect(try await send(false, gitHub) == ["PATCH", "/repos/o/r/issues/7", "closed"])
        #expect(try await send(true, gitHub) == ["PATCH", "/repos/o/r/issues/7", "open"])
        #expect(try await send(false, gitLab) == ["PUT", "/api/v4/projects/o/r/merge_requests/7", "close"])
        #expect(try await send(true, gitLab) == ["PUT", "/api/v4/projects/o/r/merge_requests/7", "reopen"])
        #expect(try await send(false, bitbucket) == ["POST", "/2.0/repositories/o/r/pullrequests/7/decline", ""])
        // There is no way back there.
        #expect(!bitbucket.features.reopensPullRequests && gitHub.features.reopensPullRequests)
        await #expect(throws: ForgeError.self) { try await bitbucket.edit(.pullRequest(pull(7)), ItemEdit(isOpen: true)) }
    }

    @Test func saysThatYouCannotReviewYourOwnPullRequest() async throws {
        let error = await #expect(throws: ForgeError.self) {
            try await client().submitReview(pull(8), commit: "abc", verdict: .approve, body: "", comments: []) { _ in }
        }
        #expect(error?.message == tr("no puedes aprobar tu propia pull request ni pedir cambios en ella."))
    }

    /// GitLab refuses to approve twice, with the same answer as for someone without permission.
    @Test func sendsTheSummaryWhenItWasAlreadyApproved() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let gitLab = GitLabClient(repository: ForgeRepository(address: "git@gitlab.com:o/r.git", custom: [])!, token: "secreto",
                                  session: URLSession(configuration: configuration))
        try await gitLab.submitReview(pull(4), commit: "abc", verdict: .approve, body: "Bien", comments: []) { _ in }
        #expect(StubProtocol.requests.last?.0.url?.path == "/api/v4/projects/o/r/merge_requests/4/notes")
        let error = await #expect(throws: ForgeError.self) {
            try await gitLab.submitReview(pull(5), commit: "abc", verdict: .approve, body: "Bien", comments: []) { _ in }
        }
        #expect(error?.status == 403 && StubProtocol.requests.last?.0.url?.path != "/api/v4/projects/o/r/merge_requests/5/notes")
    }
}
