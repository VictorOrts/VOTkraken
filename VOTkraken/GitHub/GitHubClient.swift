import Foundation

struct GitHubClient: Forge {
    let repository: ForgeRepository
    let http: ForgeHTTP
    let features = ForgeFeatures()
    private let root: String
    private let graphQL: String
    private let hasToken: Bool

    init(repository: ForgeRepository, token: String?, session: URLSession = .shared,
         freshToken: (@Sendable () async throws -> String?)? = nil) {
        self.repository = repository
        // GitHub Enterprise serves the same API under its own address.
        let isPublic = repository.host == "github.com"
        root = isPublic ? "https://api.github.com/" : "https://\(repository.host)/api/v3/"
        graphQL = isPublic ? "https://api.github.com/graphql" : "https://\(repository.host)/api/graphql"
        hasToken = token?.isEmpty == false
        var headers = ["Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28"]
        if let token, !token.isEmpty { headers["Authorization"] = "Bearer \(token)" }
        http = ForgeHTTP(kind: .gitHub, base: "\(root)repos/\(repository.path)/", headers: headers, session: session, freshToken: freshToken)
    }

    func currentUser() async throws -> String {
        let user: PullRequest.User = try await http.get(root + "user")
        return user.login
    }

    func ownRepositories() async throws -> [OwnRepository] {
        struct Item: Decodable {
            let fullName, cloneUrl: String
            let description: String?
            let `private`: Bool
            let pushedAt: Date?
        }
        let items: [Item] = try await http.getAll(root + "user/repos", [("sort", "pushed")])
        return items.map {
            OwnRepository(host: repository.host, fullName: $0.fullName, cloneUrl: $0.cloneUrl, description: $0.description,
                          isPrivate: $0.private, updated: $0.pushedAt)
        }
    }

    // MARK: Lists

    private static let pageSize = 50
    /// Fewer arrive sooner, and the rest load when scrolling.
    private static let issuesPage = 25

    func pullRequests(_ query: ItemQuery) async throws -> Page<PullRequest> {
        guard !query.text.isEmpty else {
            let items: [PullRequest] = try await http.get("pulls", listing(query, size: Self.pageSize))
            return Page(items: items, hasMore: items.count == Self.pageSize)
        }
        // Search returns issues, without branches, so each result is loaded apart.
        let found = try await search(query, kind: "pr", size: 20)
        let http = http
        let pulls = try await withThrowingTaskGroup(of: PullRequest.self) { group in
            for issue in found.items { group.addTask { try await http.get("pulls/\(issue.number)") } }
            var pulls: [Int: PullRequest] = [:]
            for try await pull in group { pulls[pull.number] = pull }
            return pulls
        }
        return Page(items: found.items.compactMap { pulls[$0.number] }, hasMore: found.hasMore)
    }

    func issues(_ query: ItemQuery) async throws -> Page<Issue> {
        guard query.text.isEmpty else { return try await search(query, kind: "issue", size: Self.issuesPage) }
        let all: [Issue] = try await http.get("issues", listing(query, size: Self.issuesPage))
        return Page(items: all.filter { $0.pullRequest == nil }, hasMore: all.count == Self.issuesPage)
    }

    private func listing(_ query: ItemQuery, size: Int) -> [(String, String)] {
        [("state", query.includesClosed ? "all" : "open"), ("per_page", "\(size)"), ("page", "\(query.page)"),
         ("sort", "updated"), ("direction", "desc")]
    }

    private func search(_ query: ItemQuery, kind: String, size: Int) async throws -> Page<Issue> {
        struct Response: Decodable { let totalCount: Int; let items: [Issue] }
        let filter = "repo:\(repository.path) is:\(kind)" + (query.includesClosed ? "" : " is:open")
        let response: Response = try await http.get(root + "search/issues", [
            ("q", "\(filter) \(query.text)"), ("per_page", "\(size)"), ("page", "\(query.page)"), ("sort", "updated"),
        ])
        return Page(items: response.items, hasMore: response.totalCount > query.page * size)
    }

    // MARK: Checks

    func checks(for pull: PullRequest) async throws -> [CheckRun] {
        // Without a token there are few requests per hour, and this doubles them.
        async let statuses = hasToken ? statuses(at: pull.head.sha) : []
        return try await runs(at: pull.head.sha) + statuses
    }

    /// Some services still use the older API, which does not appear among the checks. The token may not reach it.
    private func statuses(at sha: String) async -> [CheckRun] {
        struct Status: Decodable { let context, state: String; let targetUrl: String? }
        struct Response: Decodable { let statuses: [Status] }
        let response: Response? = try? await http.get("commits/\(sha)/status", [("per_page", "100")])
        return (response?.statuses ?? []).map {
            CheckRun(name: $0.context, state: $0.state == "success" ? .passed : $0.state == "pending" ? .running : .failed,
                     url: $0.targetUrl.flatMap { URL(string: $0) })
        }
    }

    private func runs(at sha: String) async throws -> [CheckRun] {
        struct App: Decodable { let slug: String? }
        struct Run: Decodable {
            let id: Int?
            let name, status: String
            let conclusion: String?
            let htmlUrl: URL?
            let app: App?
            let startedAt, completedAt: Date?
        }
        struct Response: Decodable { let checkRuns: [Run] }
        var found: [Run] = []
        do {
            // One that fails may be after the first hundred.
            for page in 1...10 {
                let response: Response = try await http.get("commits/\(sha)/check-runs", [("per_page", "100"), ("page", "\(page)")])
                found += response.checkRuns
                if response.checkRuns.count < 100 { break }
            }
        } catch let error as ForgeError where error.status == 403 || error.status == 404 {
            // Fine-grained tokens cannot be given access to checks, only to Actions.
            return try await actionsJobs(at: sha)
        }
        return found.map { run in
            let state = Self.state(run.status, run.conclusion)
            // In GitHub Actions, a check and its job share the number.
            let job = run.app?.slug == "github-actions" ? run.id : nil
            return CheckRun(name: run.name, state: state, url: run.htmlUrl, logID: state == .running ? nil : job, jobID: job,
                            isQueued: state == .running && run.status != "in_progress", started: run.startedAt, finished: run.completedAt)
        }
    }

    /// The checks that GitHub Actions runs; those of other services are missing.
    private func actionsJobs(at sha: String) async throws -> [CheckRun] {
        struct Runs: Decodable { struct Run: Decodable { let id: Int }; let workflowRuns: [Run] }
        struct Jobs: Decodable {
            struct Job: Decodable {
                let id: Int
                let name, status: String
                let conclusion: String?
                let htmlUrl: URL?
                let startedAt, completedAt: Date?
            }
            let jobs: [Job]
        }
        let runs: Runs = try await http.get("actions/runs", [("head_sha", sha), ("per_page", "20")])
        var checks: [CheckRun] = []
        for run in runs.workflowRuns {
            let found: Jobs = try await http.get("actions/runs/\(run.id)/jobs", [("per_page", "100")])
            checks += found.jobs.map { job in
                let state = Self.state(job.status, job.conclusion)
                return CheckRun(name: job.name, state: state, url: job.htmlUrl, logID: state == .running ? nil : job.id, jobID: job.id,
                                isQueued: state == .running && job.status != "in_progress", started: job.startedAt, finished: job.completedAt)
            }
        }
        return checks
    }

    private static func state(_ status: String, _ conclusion: String?) -> CheckRun.State {
        status != "completed" ? .running : ["success", "neutral", "skipped"].contains(conclusion ?? "") ? .passed : .failed
    }

    func steps(of check: CheckRun) async throws -> [CheckStep] {
        struct Step: Decodable { let name, status: String; let conclusion: String? }
        struct Job: Decodable { let steps: [Step]? }
        guard let id = check.jobID else { return [] }
        let job: Job = try await http.get("actions/jobs/\(id)")
        return (job.steps ?? []).map {
            CheckStep(name: $0.name, state: $0.status == "completed" || $0.status == "in_progress" ? Self.state($0.status, $0.conclusion) : nil)
        }
    }

    func rerun(_ check: CheckRun) async throws {
        guard let id = check.jobID else { return }
        try await http.send("POST", "actions/jobs/\(id)/rerun")
    }

    func log(of check: CheckRun) async throws -> String {
        guard let id = check.logID else { return "" }
        // Every line starts with a timestamp that only adds noise.
        return try await http.text("actions/jobs/\(id)/logs").replacing(/(?m)^\x{FEFF}?\d{4}-\d\d-\d\dT[\d:.]+Z ?/, with: "")
    }

    // MARK: Pull requests

    func createPullRequest(title: String, body: String, head: String, fork: ForgeRepository?, base: String, draft: Bool) async throws -> PullRequest {
        struct Payload: Encodable { let title, body, head: String; let headRepo: String?; let base: String; let draft: Bool }
        // Two repositories of one owner need the name too.
        let name = fork.flatMap { $0.owner.lowercased() == repository.owner.lowercased() ? String($0.path.dropFirst($0.owner.count + 1)) : nil }
        return try await http.post("pulls", Payload(title: title, body: body, head: fork.map { "\($0.owner):\(head)" } ?? head, headRepo: name,
                                                    base: base, draft: draft))
    }

    func submitReview(_ pull: PullRequest, commit: String, verdict: ReviewVerdict, body: String, comments: [ReviewComment],
                      published: @Sendable (UUID) async -> Void) async throws {
        struct Comment: Encodable { let path: String; let line: Int; let side: ReviewComment.Side; let body: String }
        struct Payload: Encodable { let commitId, event, body: String; let comments: [Comment] }
        // All or nothing: one request carries every comment.
        do {
            try await http.send("POST", "pulls/\(pull.number)/reviews", Payload(
                commitId: commit, event: verdict.rawValue, body: body,
                comments: comments.map { Comment(path: $0.path, line: $0.line, side: $0.side, body: $0.body) }))
        } catch let error as ForgeError where error.status == 422 && error.message.contains("your own pull request") {
            throw ForgeError(kind: .gitHub, status: 403, message: tr("no puedes aprobar tu propia pull request ni pedir cambios en ella."))
        }
        for comment in comments { await published(comment.id) }
    }

    func conversation(_ number: Int) async throws -> Conversation {
        async let comments: [PublishedComment] = http.getAll("issues/\(number)/comments")
        async let lines: [PublishedComment] = http.getAll("pulls/\(number)/comments")
        async let reviews: [PublishedReview] = http.getAll("pulls/\(number)/reviews")
        // Threads only exist in GraphQL, which always needs a token. Without them the rest still works.
        async let threads = hasToken ? try? threads(number) : nil
        var result = try await Conversation(comments: comments, lineComments: lines, reviews: reviews)
        if let threads = await threads {
            for index in result.lineComments.indices {
                guard let thread = threads[result.lineComments[index].id] else { continue }
                result.lineComments[index].threadID = thread.id
                result.lineComments[index].isResolved = thread.isResolved
            }
        }
        return result
    }

    private struct Thread: Decodable, Sendable { let id: String; let isResolved: Bool }

    /// By the number of their first comment.
    private func threads(_ number: Int) async throws -> [Int: Thread] {
        struct Comment: Decodable { let databaseId: Int? }
        struct PageInfo: Decodable { let hasNextPage: Bool; let endCursor: String? }
        struct Nodes<T: Decodable>: Decodable { let nodes: [T]; let pageInfo: PageInfo? }
        struct Node: Decodable { let id: String; let isResolved: Bool; let comments: Nodes<Comment> }
        struct Pull: Decodable { let reviewThreads: Nodes<Node> }
        struct Repository: Decodable { let pullRequest: Pull }
        struct Response: Decodable { let repository: Repository }
        let name = String(repository.path.dropFirst(repository.owner.count + 1))
        var found: [Int: Thread] = [:], cursor: String?
        for _ in 0..<ForgeHTTP.pageLimit {
            let response: Response = try await query("""
                query($owner: String!, $name: String!, $number: Int!, $cursor: String) { repository(owner: $owner, name: $name) {
                  pullRequest(number: $number) { reviewThreads(first: 100, after: $cursor) {
                    pageInfo { hasNextPage endCursor } nodes { id isResolved comments(first: 1) { nodes { databaseId } } } } } } }
                """, Variables(owner: repository.owner, name: name, number: number, cursor: cursor))
            let threads = response.repository.pullRequest.reviewThreads
            for node in threads.nodes {
                if let id = node.comments.nodes.first?.databaseId { found[id] = Thread(id: node.id, isResolved: node.isResolved) }
            }
            guard let page = threads.pageInfo, page.hasNextPage, let next = page.endCursor else { break }
            cursor = next
        }
        return found
    }

    private struct Variables: Encodable { var owner, name: String?; var number: Int?; var id, cursor: String? }

    private struct QueryPayload: Encodable { let query: String; let variables: Variables }
    private struct QueryFailure: Decodable { let message: String }
    private struct QueryResponse<T: Decodable>: Decodable { let data: T?; let errors: [QueryFailure]? }

    /// GraphQL answers 200 even when it fails.
    private func query<T: Decodable>(_ text: String, _ variables: Variables) async throws -> T {
        let response: QueryResponse<T> = try await http.post(graphQL, QueryPayload(query: text, variables: variables))
        guard let data = response.data, response.errors?.isEmpty != false else {
            throw ForgeError(kind: .gitHub, status: 200, message: response.errors?.first?.message ?? tr("sin detalles"))
        }
        return data
    }

    func setResolved(_ resolved: Bool, _ comment: PublishedComment, in number: Int) async throws {
        struct Ignored: Decodable {}
        guard let id = comment.threadID else { return }
        let action = resolved ? "resolveReviewThread" : "unresolveReviewThread"
        let _: Ignored = try await query("mutation($id: ID!) { \(action)(input: {threadId: $id}) { clientMutationId } }", Variables(id: id))
    }

    func comment(on number: Int, body: String) async throws {
        try await http.send("POST", "issues/\(number)/comments", ["body": body])
    }

    func reply(to comment: PublishedComment, in number: Int, body: String) async throws {
        try await http.send("POST", "pulls/\(number)/comments/\(comment.id)/replies", ["body": body])
    }

    func mergeState(_ number: Int) async throws -> MergeState { try await http.get("pulls/\(number)") }

    /// GitHub rejects the merge if the branch has moved past `sha`.
    func merge(_ number: Int, sha: String, method: MergeMethod) async throws {
        try await http.send("PUT", "pulls/\(number)/merge", ["sha": sha, "merge_method": method.rawValue])
    }

    // MARK: Issues and editing

    func createIssue(title: String, body: String) async throws -> Issue {
        try await http.post("issues", ["title": title, "body": body])
    }

    func comments(ofIssue number: Int) async throws -> [PublishedComment] { try await http.getAll("issues/\(number)/comments") }

    // Pull requests are issues too, so it is the same address.
    func comment(onIssue number: Int, body: String) async throws { try await comment(on: number, body: body) }

    func labels() async throws -> [String] {
        let labels: [PullRequest.Label] = try await http.getAll("labels")
        return labels.map(\.name)
    }

    func people() async throws -> [PullRequest.User] { try await http.getAll("assignees") }

    func edit(_ item: ForgeItem, _ edit: ItemEdit) async throws {
        // Labels, people and state of a pull request are edited through its issue.
        struct IssueEdit: Encodable { let labels, assignees: [String]?; let state: String? }
        let number: Int, reviewers: [String]
        switch item {
        case .issue(let issue): (number, reviewers) = (issue.number, [])
        case .pullRequest(let pull): (number, reviewers) = (pull.number, pull.requestedReviewers?.map(\.login) ?? [])
        }
        if edit.labels != nil || edit.assignees != nil || edit.isOpen != nil {
            try await http.send("PATCH", "issues/\(number)", IssueEdit(labels: edit.labels, assignees: edit.assignees?.map(\.login),
                                                                       state: edit.isOpen.map { $0 ? "open" : "closed" }))
        }
        if let wanted = edit.reviewers?.map(\.login) {
            let added = wanted.filter { !reviewers.contains($0) }, removed = reviewers.filter { !wanted.contains($0) }
            if !added.isEmpty { try await http.send("POST", "pulls/\(number)/requested_reviewers", ["reviewers": added]) }
            if !removed.isEmpty { try await http.send("DELETE", "pulls/\(number)/requested_reviewers", ["reviewers": removed]) }
        }
        if let base = edit.base { try await http.send("PATCH", "pulls/\(number)", ["base": base]) }
    }
}
