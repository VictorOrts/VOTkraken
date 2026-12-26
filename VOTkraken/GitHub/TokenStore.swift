import Foundation
import Security

/// Keeps one token per server in the login keychain, never in preferences.
enum TokenStore {
    private static func query(_ host: String) -> [String: Any] { [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.vot.VOTkraken.github",
        // The first versions only knew github.com.
        kSecAttrAccount as String: host == "github.com" ? "token" : host,
    ] }

    static func read(_ host: String) -> String? {
        var item: CFTypeRef?
        let search = query(host).merging([kSecReturnData as String: true]) { $1 }
        guard SecItemCopyMatching(search as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ token: String, for host: String) -> Bool {
        SecItemDelete(query(host) as CFDictionary)
        guard !token.isEmpty else { return true }
        let item = query(host).merging([kSecValueData as String: Data(token.utf8)]) { $1 }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
