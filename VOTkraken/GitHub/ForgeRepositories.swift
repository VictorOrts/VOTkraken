import Foundation

/// Creates repositories on github.com or gitlab.com, in the user's own account.
struct ForgeRepositories: Sendable {
    let kind: ForgeKind
    private let http: ForgeHTTP

    init(_ service: ForgeLogin.Service, session: URLSession = .shared, token: (@Sendable () async throws -> String?)? = nil) {
        kind = service.kind
        let isGitLab = kind == .gitLab, host = service.host
        http = ForgeHTTP(kind: kind, base: isGitLab ? "https://\(host)/api/v4/" : "https://api.\(host)/",
                         headers: isGitLab ? [:] : ["Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28"],
                         session: session, freshToken: token ?? { try await ForgeAccount.at(host)?.token() })
    }

    /// Returns the address to clone it.
    func create(_ name: String, description: String, isPrivate: Bool) async throws -> String {
        if kind == .gitLab {
            struct Payload: Encodable { let name, path, description, visibility: String }
            struct Project: Decodable { let httpUrlToRepo: String }
            let project: Project = try await http.post("projects", Payload(name: name, path: name, description: description,
                                                                           visibility: isPrivate ? "private" : "public"))
            return project.httpUrlToRepo
        }
        struct Payload: Encodable { let name, description: String; let `private`: Bool }
        struct Repository: Decodable { let cloneUrl: String }
        let repository: Repository = try await http.post("user/repos", Payload(name: name, description: description, private: isPrivate))
        return repository.cloneUrl
    }

    /// GitHub changes any other character for a hyphen. GitLab also rejects two symbols in a row, or one at either end.
    static func validName(_ text: String, for kind: ForgeKind) -> String {
        let name = String(text.trimmingCharacters(in: .whitespaces).map { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) ? $0 : "-" })
        guard kind == .gitLab else { return name }
        return name.replacing(/[-_.]{2,}/, with: "-").trimmingCharacters(in: CharacterSet(charactersIn: "-_."))
    }
}
