import Foundation

struct GitHubRepository: Hashable, Sendable {
    let owner: String
    let name: String

    /// Accepts the HTTPS, SSH and scp-like forms of a github.com address.
    init?(address: String) {
        guard let match = address.wholeMatch(
            of: /(?:https?:\/\/(?:[^@\/]+@)?|ssh:\/\/git@|git@)github\.com(?::22)?[\/:]([\w.-]+)\/([\w.-]+?)(?:\.git)?\/?/
        ) else { return nil }
        owner = String(match.output.1)
        name = String(match.output.2)
    }

    var webURL: URL { URL(string: "https://github.com/\(owner)/\(name)")! }
}

struct PullRequest: Identifiable, Hashable, Decodable, Sendable {
    struct User: Hashable, Decodable, Sendable { let login: String }
    struct Ref: Hashable, Decodable, Sendable { let ref: String; let sha: String }
    struct Label: Hashable, Decodable, Sendable { let name: String }

    let number: Int
    let title: String
    let body: String?
    let draft: Bool?
    let htmlUrl: URL
    let updatedAt: Date
    let user: User?
    let head: Ref
    let base: Ref
    let labels: [Label]
    var id: Int { number }
}

struct CheckRun: Hashable, Decodable, Sendable {
    let name: String
    let status: String
    let conclusion: String?

    enum State: Sendable { case passed, failed, running }
    var state: State {
        guard status == "completed" else { return .running }
        return ["success", "neutral", "skipped"].contains(conclusion ?? "") ? .passed : .failed
    }
}

struct ReviewComment: Identifiable, Hashable, Codable, Sendable {
    /// GitHub's names: LEFT is the old version of the file, RIGHT the new one.
    enum Side: String, Codable, Sendable { case LEFT, RIGHT }
    var id = UUID()
    let path: String
    let line: Int
    let side: Side
    var body: String
}

enum ReviewVerdict: String, CaseIterable, Sendable {
    case comment = "COMMENT", approve = "APPROVE", requestChanges = "REQUEST_CHANGES"
    var title: String {
        switch self {
        case .comment: "Comentar"
        case .approve: "Aprobar"
        case .requestChanges: "Pedir cambios"
        }
    }
}

struct GitHubError: LocalizedError {
    let status: Int
    let message: String
    var errorDescription: String? {
        switch status {
        case 401: "GitHub rechazó el token. Revísalo en Ajustes."
        case 403, 429: "GitHub denegó la petición: \(message)"
        case 404: "GitHub no encuentra el repositorio. Si es privado, añade un token en Ajustes."
        default: "GitHub respondió \(status): \(message)"
        }
    }
}

struct GitHubClient: Sendable {
    let repository: GitHubRepository
    let token: String?
    var session = URLSession.shared

    func pullRequests() async throws -> [PullRequest] {
        try await get("pulls", query: [URLQueryItem(name: "state", value: "open"), URLQueryItem(name: "per_page", value: "50"),
                                       URLQueryItem(name: "sort", value: "updated"), URLQueryItem(name: "direction", value: "desc")])
    }

    func checks(for sha: String) async throws -> [CheckRun] {
        struct Response: Decodable { let checkRuns: [CheckRun] }
        let response: Response = try await get("commits/\(sha)/check-runs", query: [URLQueryItem(name: "per_page", value: "100")])
        return response.checkRuns
    }

    func createPullRequest(title: String, body: String, head: String, base: String, draft: Bool) async throws -> PullRequest {
        struct Payload: Encodable { let title, body, head, base: String; let draft: Bool }
        return try await post("pulls", Payload(title: title, body: body, head: head, base: base, draft: draft))
    }

    func submitReview(_ number: Int, commit: String, verdict: ReviewVerdict, body: String,
                      comments: [ReviewComment]) async throws {
        struct Comment: Encodable { let path: String; let line: Int; let side: ReviewComment.Side; let body: String }
        struct Payload: Encodable { let commitId, event, body: String; let comments: [Comment] }
        struct Response: Decodable { let id: Int }
        let payload = Payload(commitId: commit, event: verdict.rawValue, body: body, comments: comments.map {
            Comment(path: $0.path, line: $0.line, side: $0.side, body: $0.body)
        })
        let _: Response = try await post("pulls/\(number)/reviews", payload)
    }

    // MARK: Transport

    private struct Failure: Decodable { let message: String }

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem]) async throws -> T {
        try await send(request(path, query: query))
    }

    private func post<T: Decodable>(_ path: String, _ payload: some Encodable) async throws -> T {
        var request = request(path)
        request.httpMethod = "POST"
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        request.httpBody = try encoder.encode(payload)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try await send(request)
    }

    private func request(_ path: String, query: [URLQueryItem] = []) -> URLRequest {
        var url = URL(string: "https://api.github.com/repos/\(repository.owner)/\(repository.name)/\(path)")!
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let token, !token.isEmpty { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        return request
    }

    private func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let message = (try? JSONDecoder().decode(Failure.self, from: data))?.message ?? "sin detalles"
            throw GitHubError(status: status, message: message)
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(T.self, from: data)
    }
}
