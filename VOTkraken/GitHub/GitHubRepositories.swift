import Foundation

/// The user's own repositories on github.com.
struct GitHubRepositories: Sendable {
    struct Repository: Decodable, Identifiable, Hashable, Sendable {
        let id: Int
        let fullName: String
        let cloneUrl: String
        let description: String?
        let isPrivate: Bool

        private enum CodingKeys: String, CodingKey { case id, fullName, cloneUrl, description, isPrivate = "private" }
    }

    static var isSignedIn: Bool { TokenStore.credential("github.com") != nil }

    private let http: ForgeHTTP

    init(session: URLSession = .shared, token: @escaping @Sendable () async throws -> String? = { try await GitHubAccount.shared.token() }) {
        http = ForgeHTTP(kind: .gitHub, base: "https://api.github.com/",
                         headers: ["Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28"],
                         session: session, freshToken: token)
    }

    /// Those the user can reach, the latest pushed first.
    func all() async throws -> [Repository] { try await http.getAll("user/repos", [("sort", "pushed")]) }

    func create(_ name: String, description: String, isPrivate: Bool) async throws -> Repository {
        struct Payload: Encodable { let name, description: String; let `private`: Bool }
        return try await http.post("user/repos", Payload(name: name, description: description, private: isPrivate))
    }

    /// GitHub changes any other character for a hyphen.
    static func validName(_ text: String) -> String {
        String(text.trimmingCharacters(in: .whitespaces).map { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) ? $0 : "-" })
    }
}
