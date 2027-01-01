import Foundation

enum ForgeKind: String, Codable, CaseIterable, Sendable {
    case gitHub = "GitHub", gitLab = "GitLab", bitbucket = "Bitbucket"
}

/// A self-hosted server, such as GitHub Enterprise.
struct ForgeHost: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var host: String
    var kind: ForgeKind

    static let defaultsKey = "forgeHosts"
    static let known: [(host: String, kind: ForgeKind)] = [
        ("github.com", .gitHub), ("gitlab.com", .gitLab), ("bitbucket.org", .bitbucket),
    ]
    static var custom: [ForgeHost] {
        UserDefaults.standard.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode([ForgeHost].self, from: $0) } ?? []
    }
    /// "https://git.example.com/group" is "git.example.com".
    static func name(in address: String) -> String {
        let rest = address.replacing(/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\//, with: "").trimmingCharacters(in: .whitespaces)
        // Halfway through typing "https://", there is no name yet.
        return rest.isEmpty || address.hasSuffix(":/") ? address : String(rest.prefix { $0 != "/" })
    }
    static func save(_ hosts: [ForgeHost]) { UserDefaults.standard.set(try? JSONEncoder().encode(hosts), forKey: defaultsKey) }
}

struct ForgeRepository: Hashable, Sendable {
    let kind: ForgeKind
    /// With its port, if it is not the usual one.
    let host: String
    /// "owner/name"; GitLab allows more levels.
    let path: String

    var owner: String { String(path.prefix { $0 != "/" }) }
    var webURL: URL { URL(string: "https://\(host)/\(path)")! }

    /// Services do not tell capital letters apart, and each remote may be written in its own way.
    func isSame(as other: ForgeRepository) -> Bool {
        kind == other.kind && host == other.host && path.lowercased() == other.path.lowercased()
    }

    /// Only for servers we know, so a token never goes anywhere else.
    init?(address: String, custom: [ForgeHost] = ForgeHost.custom) {
        guard let web = WebRemote(address: address)?.base, let name = web.host()?.lowercased() else { return nil }
        let server = web.port.map { "\(name):\($0)" } ?? name
        let path = web.path().split(separator: "/").joined(separator: "/")
        let own = custom.map { (host: $0.host.lowercased(), kind: $0.kind) }
        guard let (host, kind) = ForgeHost.known.first(where: { $0.host == server })
                ?? own.first(where: { $0.host == server || $0.host == server + ":443" })
                // An SSH address does not say the port of the web page, but the server in Settings does.
                ?? (address.contains(/^https?:/) ? nil : own.first { $0.host.prefix { $0 != ":" } == name }),
              path.wholeMatch(of: kind == .gitLab ? /[\w.-]+(?:\/[\w.-]+)+/ : /[\w.-]+\/[\w.-]+/) != nil else { return nil }
        (self.kind, self.host, self.path) = (kind, host, path)
    }
}

extension URL {
    /// Safe to open when others wrote it.
    var isWeb: Bool { ["http", "https"].contains(scheme?.lowercased()) }
}

/// What a service lets us do through its API.
struct ForgeFeatures: Sendable {
    var issues = true
    var labels = true
    var people = true
    var resolvesThreads = true
    var logs = true
    /// Closing a pull request can be undone.
    var reopensPullRequests = true
    var verdicts = ReviewVerdict.allCases
    var mergeMethods = MergeMethod.allCases
}

struct ItemQuery: Hashable, Sendable {
    var text = ""
    var includesClosed = false
    var page = 1
}

struct Page<Item: Sendable>: Sendable {
    var items: [Item]
    var hasMore: Bool
}

/// The first page of «open» and of «all», to show them at once while they are read again.
struct RecentPages<Item: Sendable> {
    private var pages: [ItemQuery: Page<Item>] = [:]
    /// Changes when what was read before is no longer valid.
    private(set) var generation = 0

    mutating func forget() {
        pages = [:]
        generation += 1
    }

    /// Searches are not kept: there would be no end to them.
    mutating func keep(_ page: Page<Item>, for query: ItemQuery, generation: Int) {
        guard query.text.isEmpty, query.page == 1, generation == self.generation else { return }
        pages[query] = page
    }

    func page(for query: ItemQuery) -> Page<Item>? { pages[query] }

    /// The other list, if it has not been read yet.
    func missing(besides query: ItemQuery) -> ItemQuery? {
        let other = ItemQuery(includesClosed: !query.includesClosed)
        return query.text.isEmpty && query.page == 1 && pages[other] == nil ? other : nil
    }
}

/// `nil` leaves a value as it is.
struct ItemEdit: Equatable, Sendable {
    var labels: [String]?
    var assignees: [PullRequest.User]?
    var reviewers: [PullRequest.User]?
    var isOpen: Bool?
    var base: String?
}

enum ForgeItem: Sendable {
    case pullRequest(PullRequest)
    case issue(Issue)
}

protocol Forge: Sendable {
    var repository: ForgeRepository { get }
    var features: ForgeFeatures { get }

    func currentUser() async throws -> String
    /// Those the user can reach, not only in `repository`.
    func ownRepositories() async throws -> [OwnRepository]
    func pullRequests(_ query: ItemQuery) async throws -> Page<PullRequest>
    func checks(for pull: PullRequest) async throws -> [CheckRun]
    func log(of check: CheckRun) async throws -> String
    /// Empty where the service does not tell them.
    func steps(of check: CheckRun) async throws -> [CheckStep]
    /// Runs it again. Only for those with a `jobID`.
    func rerun(_ check: CheckRun) async throws
    /// `fork` is where the branch is, when it is not in `repository`.
    func createPullRequest(title: String, body: String, head: String, fork: ForgeRepository?, base: String, draft: Bool) async throws -> PullRequest
    /// Calls `published` for each comment already sent, so a retry does not repeat it.
    func submitReview(_ pull: PullRequest, commit: String, verdict: ReviewVerdict, body: String, comments: [ReviewComment],
                      published: @Sendable (UUID) async -> Void) async throws
    func conversation(_ number: Int) async throws -> Conversation
    func comment(on number: Int, body: String) async throws
    func reply(to comment: PublishedComment, in number: Int, body: String) async throws
    func setResolved(_ resolved: Bool, _ comment: PublishedComment, in number: Int) async throws
    func mergeState(_ number: Int) async throws -> MergeState
    func merge(_ number: Int, sha: String, method: MergeMethod) async throws

    func issues(_ query: ItemQuery) async throws -> Page<Issue>
    func createIssue(title: String, body: String) async throws -> Issue
    /// From the oldest to the newest.
    func comments(ofIssue number: Int) async throws -> [PublishedComment]
    func comment(onIssue number: Int, body: String) async throws
    func labels() async throws -> [String]
    func people() async throws -> [PullRequest.User]
    func edit(_ item: ForgeItem, _ edit: ItemEdit) async throws
}

extension Forge {
    func steps(of check: CheckRun) async throws -> [CheckStep] { [] }
    func rerun(_ check: CheckRun) async throws {}
}

extension ForgeRepository {
    /// `freshToken` gives the current token when the first one can expire: those of signing in.
    func client(token: String?, session: URLSession = .shared, freshToken: (@Sendable () async throws -> String?)? = nil) -> any Forge {
        switch kind {
        case .gitHub: GitHubClient(repository: self, token: token, session: session, freshToken: freshToken)
        case .gitLab: GitLabClient(repository: self, token: token, session: session, freshToken: freshToken)
        case .bitbucket: BitbucketClient(repository: self, token: token, session: session)
        }
    }
}

struct ForgeError: LocalizedError {
    let kind: ForgeKind
    let status: Int
    let message: String
    var errorDescription: String? {
        let name = kind.rawValue
        return switch status {
        case 401: tr("\(name) rechazó el token, o hace falta uno. Revísalo en Ajustes.")
        case 403, 429: tr("\(name) denegó la petición: \(message)")
        case 404: tr("\(name) no lo encuentra: puede que ya no exista o que tu cuenta no tenga acceso. Si el repositorio es privado, revisa el token en Ajustes.")
        case 0: tr("\(name) ha respondido algo que la app no entiende.")
        case 405, 409: tr("\(name) no permite hacerlo ahora: \(message)")
        default: tr("\(name) respondió \(status): \(message)")
        }
    }
}

/// JSON over HTTPS, shared by the three services.
struct ForgeHTTP: Sendable {
    let kind: ForgeKind
    /// Ends with a slash.
    let base: String
    let headers: [String: String]
    let session: URLSession
    var freshToken: (@Sendable () async throws -> String?)?

    /// A redirect to another server must not carry the token.
    private final class Redirects: NSObject, URLSessionTaskDelegate {
        let secrets: [String]
        init(_ secrets: [String]) { self.secrets = secrets }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard request.url?.scheme == "https" else { return nil }
            var request = request
            let first = task.originalRequest?.url
            if request.url?.host() != first?.host() || request.url?.port ?? 443 != first?.port ?? 443 {
                for name in secrets { request.setValue(nil, forHTTPHeaderField: name) }
            }
            return request
        }
    }

    func get<T: Decodable>(_ path: String, _ query: [(String, String)] = []) async throws -> T {
        try decode(await data(request(path, query)))
    }

    func text(_ path: String) async throws -> String { String(decoding: try await data(request(path, [])), as: UTF8.self) }

    /// Of a hundred each. Only stops a server that would never end.
    static let pageLimit = 50

    /// Follows numbered pages up to a sensible limit.
    func getAll<T: Decodable>(_ path: String, _ query: [(String, String)] = []) async throws -> [T] {
        var result: [T] = []
        for page in 1...Self.pageLimit {
            let items: [T] = try await get(path, query + [("per_page", "100"), ("page", "\(page)")])
            result += items
            if items.count < 100 { break }
        }
        return result
    }

    @discardableResult
    func send(_ method: String, _ path: String, _ payload: (some Encodable)? = String?.none) async throws -> Data {
        var request = request(path, [])
        request.httpMethod = method
        if let payload {
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            request.httpBody = try encoder.encode(payload)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return try await data(request)
    }

    func post<T: Decodable>(_ path: String, _ payload: some Encodable) async throws -> T {
        try decode(await send("POST", path, payload))
    }

    private func request(_ path: String, _ query: [(String, String)]) -> URLRequest {
        var url = URL(string: path.hasPrefix("https://") ? path : base + path)!
        if !query.isEmpty {
            url.append(queryItems: query.map { URLQueryItem(name: $0.0, value: $0.1) })
            // Servers read a plus sign as a space, and it is a valid character, so nobody encodes it.
            if let signs = url.query(percentEncoded: true), signs.contains("+"), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                parts.percentEncodedQuery = signs.replacingOccurrences(of: "+", with: "%2B")
                url = parts.url ?? url
            }
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    private func data(_ request: URLRequest) async throws -> Data {
        var request = request
        if let token = try await freshToken?() { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request, delegate: Redirects(["Authorization"]))
        } catch let error as URLError where error.code == .cancelled {
            // Not a failure to tell the user about.
            throw CancellationError()
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw ForgeError(kind: kind, status: status, message: Self.message(data) ?? tr("sin detalles"))
        }
        return data
    }

    /// The three services put it in different places.
    private static func message(_ data: Data) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        if let error = json["error"] as? [String: Any] { return error["message"] as? String }
        if let text = json["message"] as? String {
            // GitHub only says "Validation Failed" there; the reasons come apart, as text or as a field and a code.
            let reasons = (json["errors"] as? [Any] ?? []).compactMap { error -> String? in
                guard let error = error as? [String: Any] else { return error as? String }
                return error["message"] as? String ?? (error["code"] as? String).map { "\(error["field"] as? String ?? "") \($0)".trimmingCharacters(in: .whitespaces) }
            }
            return reasons.isEmpty ? text : text + ": " + reasons.joined(separator: ", ")
        }
        if let list = json["message"] as? [Any] { return list.map { "\($0)" }.joined(separator: " ") }
        // GitLab gives a list of problems for each field.
        return (json["message"] as? [String: Any])?.sorted { $0.key < $1.key }
            .map { "\($0): \(($1 as? [Any])?.map { "\($0)" }.joined(separator: ", ") ?? "\($1)")" }
            .joined(separator: " ") ?? json["error"] as? String
    }

    func decode<T: Decodable>(_ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            // With or without fractions of a second; Bitbucket sends six digits.
            let plain = text.replacing(/\.\d+/, with: "")
            guard let date = try? Date(plain, strategy: .iso8601) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Date: \(text)"))
            }
            return date
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch is DecodingError {
            throw ForgeError(kind: kind, status: 0, message: "")
        }
    }
}
