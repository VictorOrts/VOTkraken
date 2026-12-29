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

    /// Only what surrounds each mark, so that a file of many megabytes takes no longer than a small one.
    private static func suspects(_ data: Data) -> String {
        data.withUnsafeBytes { bytes in
            var found: [Range<Int>] = []
            for mark in marks {
                var from = 0
                while from < bytes.count, let start = bytes.baseAddress,
                      let hit = memmem(start + from, bytes.count - from, mark, mark.count) {
                    let position = start.distance(to: UnsafeRawPointer(hit))
                    found.append(max(position - 64, 0)..<min(position + 200, bytes.count))
                    from = position + mark.count
                }
            }
            // Joined where they overlap, or a file full of marks would become much longer.
            var pieces: [Range<Int>] = []
            for range in found.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                if let last = pieces.last, range.lowerBound <= last.upperBound {
                    pieces[pieces.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
                } else {
                    pieces.append(range)
                }
            }
            return pieces.map { String(decoding: bytes[$0], as: UTF8.self) }.joined(separator: "\n")
        }
    }

    static func secret(in data: Data) -> String? {
        guard !data.prefix(8000).contains(0) else { return nil }
        let text = suspects(data)
        guard !text.isEmpty else { return nil }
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
