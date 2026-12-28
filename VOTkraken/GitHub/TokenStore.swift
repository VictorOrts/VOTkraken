import Foundation
import Security

/// A token, and how to renew it when it came from signing in and expires.
struct Credential: Codable, Equatable, Sendable {
    var token: String
    var refreshToken: String?
    var expires: Date?

    /// With some margin, so it does not expire halfway through a request.
    var needsRenewal: Bool { expires.map { $0.timeIntervalSinceNow < 300 } ?? false }
}

/// Keeps one token per server in the login keychain, never in preferences.
enum TokenStore {
    private static func query(_ host: String) -> [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        // The interface tests have their own identifier, so they never see the user's tokens.
        kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "com.vot.VOTkraken") + ".github",
        // The first versions only knew github.com.
        kSecAttrAccount as String: host == "github.com" ? "token" : host,
    ] }

    static func read(_ host: String) -> String? { credential(host)?.token }

    /// Without reading it, so macOS never has to ask.
    static func exists(_ host: String) -> Bool { SecItemCopyMatching(query(host) as CFDictionary, nil) == errSecSuccess }

    static func credential(_ host: String) -> Credential? {
        var item: CFTypeRef?
        let search = query(host).merging([kSecReturnData as String: true]) { $1 }
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        // Tokens typed by hand are stored as they are.
        return (try? JSONDecoder().decode(Credential.self, from: data)) ?? String(data: data, encoding: .utf8).map { Credential(token: $0) }
    }

    @discardableResult
    static func save(_ credential: Credential, for host: String) -> Bool {
        guard credential.refreshToken != nil, let data = try? JSONEncoder().encode(credential) else { return save(credential.token, for: host) }
        return save(String(decoding: data, as: UTF8.self), for: host)
    }

    @discardableResult
    static func save(_ token: String, for host: String) -> Bool {
        guard !token.isEmpty else {
            return [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(query(host) as CFDictionary))
        }
        // Changed in place: deleting it first would lose the old one if the new one cannot be added.
        let value = [kSecValueData as String: Data(token.utf8)]
        let status = SecItemUpdate(query(host) as CFDictionary, value as CFDictionary)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        return SecItemAdd(query(host).merging(value) { $1 } as CFDictionary, nil) == errSecSuccess
    }
}
