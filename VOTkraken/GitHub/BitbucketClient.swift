import Foundation

/// Bitbucket Cloud.
struct BitbucketClient: Forge {
    let repository: ForgeRepository
    let http: ForgeHTTP
    let features = ForgeFeatures(issues: false, labels: false, people: false, logs: false, reopensPullRequests: false)
    private let root = "https://api.bitbucket.org/2.0/"

    /// A token with an email in front, "me@example.com:token", belongs to a person; otherwise to the repository.
    init(repository: ForgeRepository, token: String?, session: URLSession = .shared) {
        self.repository = repository
        var headers: [String: String] = [:]
        if let token, !token.isEmpty {
            headers["Authorization"] = token.contains(":") ? "Basic " + Data(token.utf8).base64EncodedString() : "Bearer \(token)"
        }
        http = ForgeHTTP(kind: .bitbucket, base: "\(root)repositories/\(repository.path)/", headers: headers, session: session)
    }

    private struct List<T: Decodable>: Decodable { let values: [T]; let next: String? }
    private struct Link: Decodable { let href: URL }
    private struct Links: Decodable { let html: Link? }
    private struct User: Decodable {
        let displayName, nickname: String?
        var shared: PullRequest.User { .init(login: nickname ?? displayName ?? "?") }
    }
    private struct Content: Decodable { let raw: String }

    private struct Pull: Decodable {
        struct Name: Decodable { let name: String }
        struct Commit: Decodable { let hash: String }
        struct Repository: Decodable { let fullName: String }
        struct Side: Decodable { let branch: Name; let commit: Commit?; let repository: Repository? }
        let id: Int
        let title, state: String
        let description: String?
        let draft: Bool?
        let links: Links
        let updatedOn: Date
        let author: User?
        let source, destination: Side

        var shared: PullRequest {
            let origin = source.repository?.fullName
            let isFork = origin != destination.repository?.fullName
            return PullRequest(number: id, title: title, body: description, draft: draft,
                               htmlUrl: links.html?.href ?? URL(string: "https://bitbucket.org")!, updatedAt: updatedOn, user: author?.shared,
                               head: .init(ref: source.branch.name, sha: source.commit?.hash ?? ""),
                               base: .init(ref: destination.branch.name, sha: destination.commit?.hash ?? ""), labels: [],
                               state: state == "OPEN" ? "open" : state == "MERGED" ? "merged" : "closed",
                               sourceAddress: isFork ? origin.map { "https://bitbucket.org/\($0).git" } : nil)
        }
    }

    private func all<T: Decodable>(_ path: String, _ query: [(String, String)] = []) async throws -> [T] {
        var list: List<T> = try await http.get(path, query + [("pagelen", "100")]), result = list.values
        for _ in 0..<9 {
            // Never follow a link to another server: it would receive the token.
            guard let next = list.next, next.hasPrefix(root) else { break }
            list = try await http.get(next)
            result += list.values
        }
        return result
    }

    func currentUser() async throws -> String {
        let user: User = try await http.get(root + "user")
        return user.shared.login
    }

    /// Bitbucket has no single list: it goes workspace by workspace.
    func ownRepositories() async throws -> [OwnRepository] {
        struct Access: Decodable {
            struct Workspace: Decodable { let slug: String }
            let workspace: Workspace
        }
        struct Item: Decodable {
            let fullName: String
            let description: String?
            let isPrivate: Bool
            let updatedOn: Date?
        }
        var result: [OwnRepository] = []
        let accesses: [Access] = try await all(root + "user/workspaces")
        for access in accesses {
            let items: [Item] = try await all(root + "repositories/\(access.workspace.slug)", [("role", "member"), ("sort", "-updated_on")])
            result += items.map {
                OwnRepository(host: repository.host, fullName: $0.fullName, cloneUrl: "https://bitbucket.org/\($0.fullName).git",
                              description: $0.description, isPrivate: $0.isPrivate, updated: $0.updatedOn)
            }
        }
        return result
    }

    // MARK: Pull requests

    func pullRequests(_ query: ItemQuery) async throws -> Page<PullRequest> {
        let states = query.includesClosed ? ["OPEN", "MERGED", "DECLINED", "SUPERSEDED"] : ["OPEN"]
        var filter = "(" + states.map { "state = \"\($0)\"" }.joined(separator: " OR ") + ")"
        if !query.text.isEmpty {
            filter += " AND title ~ \"" + query.text.replacing(/["\\]/) { "\\" + $0.output } + "\""
        }
        let list: List<Pull> = try await http.get("pullrequests", [("q", filter), ("sort", "-updated_on"), ("pagelen", "50"), ("page", "\(query.page)")])
        return Page(items: list.values.map(\.shared), hasMore: list.next != nil)
    }

    func checks(for pull: PullRequest) async throws -> [CheckRun] {
        struct Status: Decodable { let key, state: String; let name: String?; let url: URL?; let createdOn, updatedOn: Date? }
        let statuses: [Status] = try await all("commit/\(pull.head.sha)/statuses")
        return statuses.map {
            let state: CheckRun.State = $0.state == "SUCCESSFUL" ? .passed : $0.state == "INPROGRESS" ? .running : .failed
            return CheckRun(name: $0.name ?? $0.key, state: state, url: $0.url, started: $0.createdOn, finished: state == .running ? nil : $0.updatedOn)
        }
    }

    func log(of check: CheckRun) async throws -> String { "" }

    func createPullRequest(title: String, body: String, head: String, fork: ForgeRepository?, base: String, draft: Bool) async throws -> PullRequest {
        struct Name: Encodable { let name: String }
        struct Repository: Encodable { let fullName: String }
        struct Side: Encodable { let branch: Name; var repository: Repository? }
        struct Payload: Encodable { let title, description: String; let source, destination: Side; let draft: Bool }
        let created: Pull = try await http.post("pullrequests", Payload(
            title: title, description: body, source: Side(branch: Name(name: head), repository: fork.map { Repository(fullName: $0.path) }), destination: Side(branch: Name(name: base)), draft: draft))
        return created.shared
    }

    private struct Raw: Encodable { let raw: String }

    func submitReview(_ pull: PullRequest, commit: String, verdict: ReviewVerdict, body: String, comments: [ReviewComment],
                      published: @Sendable (UUID) async -> Void) async throws {
        struct Inline: Encodable { let path: String; let from, to: Int? }
        struct Payload: Encodable { let content: Raw; let inline: Inline }
        for comment in comments {
            let isOld = comment.side == .LEFT
            try await http.send("POST", "pullrequests/\(pull.number)/comments", Payload(
                content: Raw(raw: comment.body),
                inline: Inline(path: comment.path, from: isOld ? comment.line : nil, to: isOld ? nil : comment.line)))
            await published(comment.id)
        }
        switch verdict {
        case .approve: try await http.send("POST", "pullrequests/\(pull.number)/approve")
        case .requestChanges: try await http.send("POST", "pullrequests/\(pull.number)/request-changes")
        case .comment: break
        }
        if !body.isEmpty { try await self.comment(on: pull.number, body: body) }
    }

    func conversation(_ number: Int) async throws -> Conversation {
        struct Inline: Decodable { let path: String; let from, to: Int? }
        struct Parent: Decodable { let id: Int }
        struct Resolution: Decodable {}
        struct Comment: Decodable {
            let id: Int
            let content: Content
            let user: User?
            let createdOn: Date
            let deleted: Bool?
            let inline: Inline?
            let parent: Parent?
            let resolution: Resolution?
        }
        async let reviews = reviews(number)
        // One written while the pages are read moves the rest, and the last of a page comes again in the next.
        var seen: Set<Int> = []
        let comments = try await (all("pullrequests/\(number)/comments") as [Comment]).filter { seen.insert($0.id).inserted }
        let parents = Dictionary(comments.map { ($0.id, $0.parent?.id) }) { first, _ in first }
        var result = await Conversation(reviews: reviews)
        for comment in comments where comment.deleted != true {
            // Replies can be nested; here every one hangs from the first comment.
            var first = comment.id, visited: Set<Int> = [comment.id]
            while let parent = parents[first] ?? nil, visited.insert(parent).inserted { first = parent }
            let isOld = comment.inline?.to == nil
            let shared = PublishedComment(
                id: comment.id, body: comment.content.raw, user: comment.user?.shared, createdAt: comment.createdOn,
                path: comment.inline?.path, line: isOld ? comment.inline?.from : comment.inline?.to, side: isOld ? "LEFT" : "RIGHT",
                inReplyToId: first == comment.id ? nil : first, threadID: "\(first)", isResolved: comment.resolution != nil)
            if comment.inline == nil { result.comments.append(shared) } else { result.lineComments.append(shared) }
        }
        return result
    }

    /// Approvals and requested changes, which are not comments. Reading the rest does not depend on them.
    private func reviews(_ number: Int) async -> [PublishedReview] {
        struct Participant: Decodable { let user: User?; let state: String?; let participatedOn: Date? }
        struct Detail: Decodable { let participants: [Participant] }
        let detail: Detail? = try? await http.get("pullrequests/\(number)")
        return (detail?.participants ?? []).enumerated().compactMap { index, item in
            let state: String? = switch item.state {
            case "approved": "APPROVED"
            case "changes_requested": "CHANGES_REQUESTED"
            default: nil
            }
            return state.map { PublishedReview(id: index, body: nil, user: item.user?.shared, state: $0, submittedAt: item.participatedOn) }
        }
    }

    func comment(on number: Int, body: String) async throws {
        try await http.send("POST", "pullrequests/\(number)/comments", ["content": Raw(raw: body)])
    }

    func reply(to comment: PublishedComment, in number: Int, body: String) async throws {
        struct Parent: Encodable { let id: Int }
        struct Payload: Encodable { let content: Raw; let parent: Parent }
        try await http.send("POST", "pullrequests/\(number)/comments", Payload(content: Raw(raw: body), parent: Parent(id: comment.id)))
    }

    func setResolved(_ resolved: Bool, _ comment: PublishedComment, in number: Int) async throws {
        try await http.send(resolved ? "POST" : "DELETE", "pullrequests/\(number)/comments/\(comment.id)/resolve")
    }

    /// Bitbucket does not say beforehand whether it can merge; it answers when asked to.
    func mergeState(_ number: Int) async throws -> MergeState {
        let pull: Pull = try await http.get("pullrequests/\(number)")
        return MergeState(mergeable: true, mergeableState: pull.draft == true ? "draft" : "unchecked", merged: pull.state == "MERGED", state: pull.shared.state,
                          head: pull.shared.head)
    }

    func merge(_ number: Int, sha: String, method: MergeMethod) async throws {
        // There is no guard against new commits in the request, so check right before.
        let pull: Pull = try await http.get("pullrequests/\(number)")
        guard let current = pull.source.commit?.hash, sha.hasPrefix(current) else {
            throw ForgeError(kind: .bitbucket, status: 409, message: tr("la rama tiene commits nuevos"))
        }
        let strategy = switch method {
        case .merge: "merge_commit"
        case .squash: "squash"
        case .rebase: "rebase_fast_forward"
        }
        try await http.send("POST", "pullrequests/\(number)/merge", ["merge_strategy": strategy])
    }

    // MARK: Not available

    private var unsupported: ForgeError { ForgeError(kind: .bitbucket, status: 501, message: tr("no disponible en Bitbucket")) }
    func issues(_ query: ItemQuery) async throws -> Page<Issue> { throw unsupported }
    func createIssue(title: String, body: String) async throws -> Issue { throw unsupported }
    func comments(ofIssue number: Int) async throws -> [PublishedComment] { throw unsupported }
    func comment(onIssue number: Int, body: String) async throws { throw unsupported }
    func labels() async throws -> [String] { [] }
    func people() async throws -> [PullRequest.User] { [] }

    func edit(_ item: ForgeItem, _ edit: ItemEdit) async throws {
        struct Name: Encodable { let name: String }
        struct Side: Encodable { let branch: Name }
        guard case .pullRequest(let pull) = item else { throw unsupported }
        if edit.isOpen == false {
            try await http.send("POST", "pullrequests/\(pull.number)/decline")
            return
        }
        guard let base = edit.base else { throw unsupported }
        // Bitbucket replaces the whole pull request, so the title goes along.
        struct Payload: Encodable { let title: String; let destination: Side }
        try await http.send("PUT", "pullrequests/\(pull.number)", Payload(title: pull.title, destination: Side(branch: Name(name: base))))
    }
}
