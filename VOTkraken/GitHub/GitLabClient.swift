import Foundation

struct GitLabClient: Forge {
    let repository: ForgeRepository
    let http: ForgeHTTP
    // GitLab has no "request changes" in its API and rebases apart from merging.
    let features = ForgeFeatures(verdicts: [.comment, .approve], mergeMethods: [.merge, .squash])
    private let root: String

    init(repository: ForgeRepository, token: String?, session: URLSession = .shared,
         freshToken: (@Sendable () async throws -> String?)? = nil) {
        self.repository = repository
        root = "https://\(repository.host)/api/v4/"
        let project = Self.id(of: repository)
        // Unlike PRIVATE-TOKEN, it takes both the tokens typed by hand and those of signing in.
        let headers = token.flatMap { $0.isEmpty ? nil : ["Authorization": "Bearer \($0)"] } ?? [:]
        http = ForgeHTTP(kind: .gitLab, base: "\(root)projects/\(project)/", headers: headers, session: session, freshToken: freshToken)
    }

    /// The path works as an identifier, in a single piece.
    private static func id(of repository: ForgeRepository) -> String { repository.path.replacingOccurrences(of: "/", with: "%2F") }

    private struct User: Decodable {
        let id: Int
        let username: String
        var shared: PullRequest.User { .init(login: username, id: id) }
    }

    private struct MergeRequest: Decodable {
        struct Refs: Decodable { let baseSha, headSha, startSha: String }
        let iid: Int
        let title: String
        let description: String?
        let draft: Bool?
        let webUrl: URL
        let updatedAt: Date
        let author: User?
        let sourceBranch, targetBranch, state: String
        let sha: String?
        let labels: [String]
        let assignees, reviewers: [User]?
        let diffRefs: Refs?
        let detailedMergeStatus: String?
        let hasConflicts: Bool?
        let sourceProjectId, targetProjectId: Int?

        var shared: PullRequest {
            // Only used to tell forks apart; GitLab does not send the name of the project.
            let isFork = sourceProjectId != nil && sourceProjectId != targetProjectId
            return PullRequest(number: iid, title: title, body: description, draft: draft, htmlUrl: webUrl, updatedAt: updatedAt,
                               user: author?.shared, head: .init(ref: sourceBranch, sha: sha ?? "", label: isFork ? "fork" : nil),
                               base: .init(ref: targetBranch, sha: diffRefs?.baseSha ?? ""), labels: labels.map(PullRequest.Label.init),
                               state: state == "opened" ? "open" : state, assignees: assignees?.map(\.shared),
                               requestedReviewers: reviewers?.map(\.shared))
        }
    }

    private struct GitLabIssue: Decodable {
        let iid: Int
        let title: String
        let description: String?
        let webUrl: URL
        let updatedAt: Date
        let author: User?
        let labels: [String]
        let assignees: [User]?
        let userNotesCount: Int
        let state: String

        var shared: Issue {
            Issue(number: iid, title: title, body: description, htmlUrl: webUrl, updatedAt: updatedAt, user: author?.shared,
                  labels: labels.map(PullRequest.Label.init), assignees: assignees?.map(\.shared), comments: userNotesCount,
                  state: state == "opened" ? "open" : state)
        }
    }

    func currentUser() async throws -> String {
        let user: User = try await http.get(root + "user")
        return user.username
    }

    func ownRepositories() async throws -> [OwnRepository] {
        struct Item: Decodable {
            let pathWithNamespace, httpUrlToRepo: String
            let description, visibility: String?
            let lastActivityAt: Date?
        }
        let items: [Item] = try await http.getAll(root + "projects", [("membership", "true"), ("simple", "true"), ("order_by", "last_activity_at")])
        return items.map {
            OwnRepository(host: repository.host, fullName: $0.pathWithNamespace, cloneUrl: $0.httpUrlToRepo, description: $0.description,
                          isPrivate: $0.visibility != "public", updated: $0.lastActivityAt)
        }
    }

    // MARK: Lists

    private static let pageSize = 50
    private static let issuesPage = 25

    private func listing(_ query: ItemQuery, size: Int = pageSize) -> [(String, String)] {
        [("state", query.includesClosed ? "all" : "opened"), ("order_by", "updated_at"), ("per_page", "\(size)"),
         ("page", "\(query.page)")] + (query.text.isEmpty ? [] : [("search", query.text)])
    }

    func pullRequests(_ query: ItemQuery) async throws -> Page<PullRequest> {
        let items: [MergeRequest] = try await http.get("merge_requests", listing(query))
        return Page(items: items.map(\.shared), hasMore: items.count == Self.pageSize)
    }

    func issues(_ query: ItemQuery) async throws -> Page<Issue> {
        let items: [GitLabIssue] = try await http.get("issues", listing(query, size: Self.issuesPage))
        return Page(items: items.map(\.shared), hasMore: items.count == Self.issuesPage)
    }

    // MARK: Checks

    func checks(for pull: PullRequest) async throws -> [CheckRun] {
        struct Status: Decodable { let id: Int; let name, status: String; let allowFailure: Bool?; let targetUrl: URL?; let startedAt, finishedAt: Date? }
        let statuses: [Status] = try await http.getAll("repository/commits/\(pull.head.sha)/statuses")
        return statuses.map { item in
            let state: CheckRun.State = switch item.status {
            case "success", "skipped", "manual": .passed
            case "failed", "canceled": item.allowFailure == true ? .passed : .failed
            default: .running
            }
            // Statuses sent by other systems have no log here. They bring their address; GitLab's own jobs come without it.
            let isJob = item.targetUrl?.path().contains("/-/jobs/") ?? true
            let job = isJob ? item.id : nil
            return CheckRun(name: item.name, state: state, url: item.targetUrl ?? repository.webURL.appending(path: "-/jobs/\(item.id)"),
                            logID: state == .running ? nil : job, jobID: job,
                            isQueued: state == .running && item.status != "running", started: item.startedAt, finished: item.finishedAt)
        }
    }

    func rerun(_ check: CheckRun) async throws {
        guard let id = check.jobID else { return }
        try await http.send("POST", "jobs/\(id)/retry")
    }

    func log(of check: CheckRun) async throws -> String {
        guard let id = check.logID else { return "" }
        // The time of each line, where a plus sign continues the one before; colours, and markers of the sections that the web folds.
        return try await http.text("jobs/\(id)/trace")
            .replacing(/\n\d{4}-\d\d-\d\dT[\d:.]+Z \d\d[OE]\+/, with: "")
            .replacing(/(^|\n)\d{4}-\d\d-\d\dT[\d:.]+Z \d\d[OE][ ]/) { $0.output.1 }
            .replacing(/section_(?:start|end):\d+:[^\r\n]*\r/, with: "").replacing(/\x{1B}\[[\d;]*[A-Za-z]/, with: "")
    }

    // MARK: Merge requests

    func createPullRequest(title: String, body: String, head: String, fork: ForgeRepository?, base: String, draft: Bool) async throws -> PullRequest {
        struct Project: Decodable { let id: Int }
        struct Payload: Encodable { let title, description, sourceBranch, targetBranch: String; let targetProjectId: Int? }
        // GitLab takes it in the project of the branch, which says where it goes.
        var address = "merge_requests", target: Int?
        if let fork {
            let project: Project = try await http.get("\(root)projects/\(Self.id(of: repository))")
            target = project.id
            address = "\(root)projects/\(Self.id(of: fork))/merge_requests"
        }
        let created: MergeRequest = try await http.post(address, Payload(title: draft ? "Draft: \(title)" : title, description: body,
                                                                         sourceBranch: head, targetBranch: base, targetProjectId: target))
        return created.shared
    }

    func submitReview(_ pull: PullRequest, commit: String, verdict: ReviewVerdict, body: String, comments: [ReviewComment],
                      published: @Sendable (UUID) async -> Void) async throws {
        struct Position: Encodable {
            let positionType = "text"
            let baseSha, headSha, startSha, oldPath, newPath: String
            let oldLine, newLine: Int?
        }
        struct Payload: Encodable { let body: String; let position: Position }
        if !comments.isEmpty {
            let current: MergeRequest = try await http.get("merge_requests/\(pull.number)")
            guard let refs = current.diffRefs else { throw ForgeError(kind: .gitLab, status: 409, message: tr("el diff aún no está listo")) }
            for comment in comments {
                let isOld = comment.side == .LEFT
                try await http.send("POST", "merge_requests/\(pull.number)/discussions", Payload(body: comment.body, position: Position(
                    baseSha: refs.baseSha, headSha: refs.headSha, startSha: refs.startSha, oldPath: comment.oldPath ?? comment.path, newPath: comment.path,
                    oldLine: isOld ? comment.line : comment.otherLine, newLine: isOld ? comment.otherLine : comment.line)))
                await published(comment.id)
            }
        }
        if verdict == .approve {
            do {
                try await explainingRefusal(tr("no puedes aprobarla. Quizá es tuya o te falta permiso.")) {
                    try await http.send("POST", "merge_requests/\(pull.number)/approve", ["sha": commit])
                }
            } catch let error as ForgeError where error.status == 403 {
                // It also refuses a second approval, and then nothing is missing.
                guard await hasApproved(pull.number) else { throw error }
            }
        }
        if !body.isEmpty { try await comment(on: pull.number, body: body) }
    }

    func conversation(_ number: Int) async throws -> Conversation {
        struct Position: Decodable { let newPath, oldPath: String?; let newLine, oldLine: Int? }
        struct Note: Decodable {
            let id: Int
            let body: String
            let author: User?
            let createdAt: Date
            let system: Bool
            let resolvable, resolved: Bool?
            let position: Position?
        }
        struct Discussion: Decodable { let id: String; let notes: [Note] }
        async let reviews = reviews(number)
        let discussions: [Discussion] = try await http.getAll("merge_requests/\(number)/discussions")
        var result = await Conversation(reviews: reviews)
        for discussion in discussions {
            let notes = discussion.notes.filter { !$0.system }
            guard let first = notes.first else { continue }
            for note in notes {
                let position = first.position, isOld = position?.newLine == nil
                let comment = PublishedComment(
                    id: note.id, body: note.body, user: note.author?.shared, createdAt: note.createdAt,
                    path: position?.newPath ?? position?.oldPath, line: isOld ? position?.oldLine : position?.newLine,
                    side: isOld ? "LEFT" : "RIGHT", inReplyToId: note.id == first.id ? nil : first.id,
                    threadID: discussion.id, isResolved: first.resolvable == true ? first.resolved : nil)
                if position == nil { result.comments.append(comment) } else { result.lineComments.append(comment) }
            }
        }
        return result
    }

    func comment(on number: Int, body: String) async throws {
        try await http.send("POST", "merge_requests/\(number)/notes", ["body": body])
    }

    func reply(to comment: PublishedComment, in number: Int, body: String) async throws {
        try await http.send("POST", "merge_requests/\(number)/discussions/\(comment.threadID ?? "")/notes", ["body": body])
    }

    func setResolved(_ resolved: Bool, _ comment: PublishedComment, in number: Int) async throws {
        try await http.send("PUT", "merge_requests/\(number)/discussions/\(comment.threadID ?? "")", ["resolved": resolved])
    }

    func mergeState(_ number: Int) async throws -> MergeState {
        let current: MergeRequest = try await http.get("merge_requests/\(number)")
        // Without commits of its own, GitLab says that it has conflicts.
        let isEmpty = current.diffRefs.map { $0.baseSha == $0.headSha } ?? false
        let state: (Bool?, String) = switch current.detailedMergeStatus ?? "" {
        case _ where isEmpty: (false, "empty")
        case "mergeable": (true, "clean")
        case "checking", "unchecked", "preparing", "approvals_syncing": (nil, "unknown")
        case "conflict", "broken_status": (false, "dirty")
        case "draft_status": (true, "draft")
        // Older servers do not send it.
        case "": (current.hasConflicts != true, "unknown")
        case let reason: (current.hasConflicts != true, reason)
        }
        return MergeState(mergeable: state.0, mergeableState: state.1, merged: current.state == "merged", state: current.shared.state,
                          head: current.shared.head)
    }

    func merge(_ number: Int, sha: String, method: MergeMethod) async throws {
        struct Payload: Encodable { let sha: String; let squash: Bool }
        try await explainingRefusal(tr("tu cuenta no tiene permiso para fusionarla.")) {
            try await http.send("PUT", "merge_requests/\(number)/merge", Payload(sha: sha, squash: method == .squash))
        }
    }

    /// GitLab answers 401 both to a bad token and to someone without permission to merge or approve.
    private func explainingRefusal(_ reason: String, _ work: () async throws -> Void) async throws {
        do {
            try await work()
        } catch let error as ForgeError where error.status == 401 {
            guard (try? await currentUser()) != nil else { throw error }
            throw ForgeError(kind: .gitLab, status: 403, message: reason)
        }
    }

    private func hasApproved(_ number: Int) async -> Bool {
        guard let user = try? await currentUser() else { return false }
        return await reviews(number).contains { $0.state == "APPROVED" && $0.user?.login == user }
    }

    /// Approvals and requested changes, which are not comments. Reading the rest does not depend on them.
    private func reviews(_ number: Int) async -> [PublishedReview] {
        struct Approval: Decodable { let user: User; let approvedAt: Date? }
        struct Approvals: Decodable { let approvedBy: [Approval] }
        struct Reviewer: Decodable { let user: User; let state: String }
        async let approvals: Approvals? = try? http.get("merge_requests/\(number)/approvals")
        async let reviewers: [Reviewer]? = try? http.get("merge_requests/\(number)/reviewers")
        return await (approvals?.approvedBy ?? []).map {
            PublishedReview(id: $0.user.id, body: nil, user: $0.user.shared, state: "APPROVED", submittedAt: $0.approvedAt)
        } + (reviewers ?? []).filter { $0.state == "requested_changes" }.map {
            PublishedReview(id: -$0.user.id, body: nil, user: $0.user.shared, state: "CHANGES_REQUESTED", submittedAt: nil)
        }
    }

    // MARK: Issues and editing

    func createIssue(title: String, body: String) async throws -> Issue {
        let created: GitLabIssue = try await http.post("issues", ["title": title, "description": body])
        return created.shared
    }

    func comments(ofIssue number: Int) async throws -> [PublishedComment] {
        struct Note: Decodable {
            let id: Int
            let body: String
            let author: User?
            let createdAt: Date
            /// Written by GitLab itself: labels, assignments…
            let system: Bool
        }
        let notes: [Note] = try await http.getAll("issues/\(number)/notes", [("sort", "asc"), ("order_by", "created_at")])
        return notes.filter { !$0.system }.map {
            PublishedComment(id: $0.id, body: $0.body, user: $0.author?.shared, createdAt: $0.createdAt, path: nil, line: nil, side: nil, inReplyToId: nil)
        }
    }

    func comment(onIssue number: Int, body: String) async throws {
        try await http.send("POST", "issues/\(number)/notes", ["body": body])
    }

    func labels() async throws -> [String] {
        let labels: [PullRequest.Label] = try await http.getAll("labels")
        return labels.map(\.name)
    }

    func people() async throws -> [PullRequest.User] {
        let users: [User] = try await http.getAll("members/all")
        return users.map(\.shared)
    }

    func edit(_ item: ForgeItem, _ edit: ItemEdit) async throws {
        struct Payload: Encodable {
            let labels: String?
            let assigneeIds, reviewerIds: [Int]?
            let stateEvent, targetBranch: String?
        }
        // An empty list would be ignored; GitLab clears people with a zero.
        func ids(_ users: [PullRequest.User]?) -> [Int]? { users.map { $0.isEmpty ? [0] : $0.compactMap(\.id) } }
        let path = switch item {
        case .issue(let issue): "issues/\(issue.number)"
        case .pullRequest(let pull): "merge_requests/\(pull.number)"
        }
        try await http.send("PUT", path, Payload(
            labels: edit.labels?.joined(separator: ","), assigneeIds: ids(edit.assignees), reviewerIds: ids(edit.reviewers),
            stateEvent: edit.isOpen.map { $0 ? "reopen" : "close" }, targetBranch: edit.base))
    }
}
