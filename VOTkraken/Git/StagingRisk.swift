import Foundation

/// Something the user may not want in the history.
struct StagingRisk: Hashable, Sendable {
    let path: String
    let reason: String
    /// Asked every time: the same file can come back with another conflict.
    var isConflict = false

    /// GitHub warns at 50 MB and rejects files over 100 MB.
    static let sizeLimit = 50_000_000

    static func forName(_ path: String) -> StagingRisk? {
        let name = (path as NSString).lastPathComponent.lowercased()
        if name.hasSuffix(".example") || name.hasSuffix(".sample") || name.hasSuffix(".template") { return nil }
        let isSensitive = name == ".env" || name.hasPrefix(".env.")
            || ["id_rsa", "id_ed25519", "id_ecdsa", ".netrc", "credentials.json", "secrets.json"].contains(name)
            || ["pem", "p12", "pfx", "key", "keystore", "jks"].contains((name as NSString).pathExtension)
        return isSensitive ? StagingRisk(path: path, reason: tr("suele contener credenciales")) : nil
    }

    /// Every pattern below contains one of these, and looking for bytes is far quicker than a regular expression.
    private static let marks = ["PRIVATE KEY-----", "AKIA", "ASIA", "ghp_", "gho_", "ghu_", "ghs_", "ghr_", "github_pat_", "glpat-",
                                "sk-", "xox", "AIza"].map { Array($0.utf8) }

    private static func hasMark(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            guard let start = bytes.baseAddress else { return false }
            return marks.contains { memmem(start, bytes.count, $0, $0.count) != nil }
        }
    }

    static func secret(in data: Data) -> String? {
        guard !data.prefix(8000).contains(0), hasMark(data) else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        if text.contains(/-----BEGIN [A-Z ]*PRIVATE KEY-----/) { return tr("contiene una clave privada") }
        if text.contains(/\b(?:AKIA|ASIA)[0-9A-Z]{16}\b/) { return tr("contiene una clave de AWS") }
        if text.contains(/\b(?:gh[pousr]_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9_]{40,}|glpat-[A-Za-z0-9_\-]{20})/) {
            return tr("contiene un token de GitHub o GitLab")
        }
        if text.contains(/\b(?:sk-[A-Za-z0-9_\-]{32,}|xox[abprs]-[A-Za-z0-9\-]{20,}|AIza[A-Za-z0-9_\-]{35})/) {
            return tr("contiene una clave de API")
        }
        return nil
    }

    /// Looks only at added lines.
    static func secrets(inPatch patch: Data) -> [StagingRisk] {
        var added: [String: Data] = [:], path = ""
        for line in patch.split(separator: 0x0a) {
            if line.starts(with: Data("+++ ".utf8)) {
                // Git puts a tab after the names with spaces.
                path = String(decoding: line.dropFirst(4).prefix { $0 != 0x09 }, as: UTF8.self)
                path = path.dropping(prefix: "b/") ?? path
            } else if line.first == UInt8(ascii: "+") {
                added[path, default: Data()] += line.dropFirst() + [0x0a]
            }
        }
        return added.sorted { $0.key < $1.key }.compactMap { path, data in
            secret(in: data).map { StagingRisk(path: path, reason: $0) }
        }
    }
}
