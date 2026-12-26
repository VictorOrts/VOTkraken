import Foundation

/// One of the user's repositories on any service, to clone it.
struct OwnRepository: Identifiable, Hashable, Sendable {
    let host: String
    let fullName: String
    let cloneUrl: String
    let description: String?
    let isPrivate: Bool
    let updated: Date?

    var id: String { cloneUrl }

    /// The latest changed first, whatever service they come from.
    static func matching(_ text: String, host: String?, in all: [OwnRepository]) -> [OwnRepository] {
        all.filter { (host == nil || $0.host == host) && (text.isEmpty || $0.fullName.localizedStandardContains(text)) }
            .sorted { ($0.updated ?? .distantPast, $1.fullName) > ($1.updated ?? .distantPast, $0.fullName) }
    }
}

extension ForgeRepository {
    /// Any path will do for what does not depend on a repository; the address makes sure that the server is a known one.
    static func server(_ host: String) -> ForgeRepository? { ForgeRepository(address: "https://\(host)/o/r") }

    /// With the saved token, renewed when it came from signing in.
    func signedInClient() -> any Forge {
        let credential = TokenStore.credential(host)
        guard credential?.refreshToken != nil, let account = ForgeAccount.at(host) else { return client(token: credential?.token) }
        return client(token: credential?.token, freshToken: { try await account.token() })
    }
}

extension ForgeHost {
    /// Servers with a session or a token, one's own included.
    static var signedIn: [(host: String, name: String)] {
        (known.map { ($0.host, $0.kind.rawValue) } + custom.map { ($0.host.lowercased(), $0.host.lowercased()) })
            .filter { TokenStore.exists($0.0) }
    }
}
