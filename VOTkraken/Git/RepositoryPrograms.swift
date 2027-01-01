import CryptoKit
import Foundation

/// Something git could run, or a setting that leaves credentials within reach of others.
struct OwnProgram: Hashable, Sendable {
    /// As the user would read it.
    let title: String
    /// Changes with the whole value of the setting, or with the contents of the hook. It keeps no secret they may have.
    let fingerprint: String

    init(title: String, contents: Data) {
        self.title = title
        fingerprint = SHA256.hash(data: Data(title.utf8) + [0] + contents).map { String(format: "%02x", $0) }.joined()
    }
}

/// A repository can carry its own settings and hooks, and git runs the programs they name even for `git status`.
/// Others leave the user's credentials within reach of someone else.
/// Cloning never brings them, but a folder or a zip from someone else does.
extension GitClient {
    /// What git could run because this repository says so. Looking runs none of it.
    func ownPrograms() async throws -> [OwnProgram] {
        var found: [OwnProgram] = [], pending = [root], seen: Set<String> = []
        while let folder = pending.popLast() {
            guard seen.insert(folder.resolvingSymlinksInPath().path).inserted else { continue }
            let client = GitClient(root: folder)
            do {
                found += try await client.settingsWithPrograms()
                found += try await client.activeHooks()
                // Git also asks each submodule for its status, with the settings of the submodule.
                pending += try await client.submoduleFolders()
            } catch let error as GitError {
                // A broken submodule runs nothing, and must not keep the rest from opening.
                if folder == root { throw error }
            }
        }
        var unique: Set<OwnProgram> = []
        return found.filter { unique.insert($0).inserted }
    }

    private func settingsWithPrograms() async throws -> [OwnProgram] {
        let fields = try await GitRunner.run(["config", "--list", "--show-scope", "--includes", "-z"], in: root).fields(separatedBy: 0)
        return stride(from: 0, to: fields.count - 1, by: 2).compactMap { index in
            // The rest comes from the user's own files.
            guard ["local", "worktree"].contains(fields[index]) else { return nil }
            let parts = fields[index + 1].split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let key = String(parts[0]), value = parts.count > 1 ? String(parts[1]) : nil
            guard Self.runsProgram(key, value) || Self.weakensConnections(key, value) else { return nil }
            let line = (value ?? "").split(whereSeparator: \.isNewline).joined(separator: " ")
            return OwnProgram(title: "\(key) = \(line.count > 80 ? line.prefix(80) + "…" : line)", contents: Data((value ?? "").utf8))
        }
    }

    /// `nil` is a key without a value, which git reads as true.
    static func runsProgram(_ key: String, _ value: String?) -> Bool {
        guard let value, !value.isEmpty else { return false }
        let parts = key.lowercased().split(separator: ".", omittingEmptySubsequences: false)
        guard let section = parts.first, let name = parts.last, parts.count > 1 else { return false }
        switch (section, name) {
        case ("core", "fsmonitor"):
            // Yes or no is about git's own monitor.
            return !["true", "false", "yes", "no", "on", "off", "1", "0"].contains(value.lowercased())
        case ("credential", "helper"):
            // Those that keep them safe. Others, such as `store`, write the passwords in a file, unencrypted.
            return !["osxkeychain", "cache", "manager", "manager-core"].contains(value)
        case ("filter", "clean"), ("filter", "smudge"), ("filter", "process"):
            // What `git lfs install --local` writes.
            return value.wholeMatch(of: /git-lfs (clean|smudge|filter-process)( --skip)?( -- %f)?/) == nil
        case ("submodule", "update"):
            return value.hasPrefix("!")
        case ("protocol", "allow"):
            // Addresses such as `ext::sh -c …`, off unless a setting allows them.
            return value.lowercased() != "never" && (parts.count == 2 || parts.dropFirst().dropLast() == ["ext"])
        case ("core", "hookspath"), ("core", "sshcommand"), ("core", "askpass"), ("core", "editor"), ("core", "pager"),
             ("core", "gitproxy"), ("core", "alternaterefscommand"), ("sequence", "editor"), ("gc", "recentobjectshook"),
             ("diff", "external"), ("diff", "command"), ("diff", "textconv"), ("merge", "driver"),
             ("difftool", "cmd"), ("difftool", "path"), ("mergetool", "cmd"), ("mergetool", "path"),
             ("gpg", "program"), ("gpg", "defaultkeycommand"), ("trailer", "cmd"), ("trailer", "command"), ("hook", "command"),
             ("remote", "uploadpack"), ("remote", "receivepack"), ("remote", "vcs"), ("lfs", "standalonetransferagent"),
             ("tar", "command"),
             // Other files with settings. One may only apply later, on another branch, and bring any of these.
             ("include", "path"), ("includeif", "path"):
            return true
        case ("alias", _):
            // Git's own commands cannot be replaced, but the app also calls `git lfs`, which may not be installed.
            return value.hasPrefix("!") || parts[1] == "lfs"
        case ("lfs", _):
            return parts.count > 2 && ["customtransfer", "extension"].contains(parts[1])
        default:
            return false
        }
    }

    /// Settings that let someone in the middle read what is sent, tokens included, that write a file of their choice, or that
    /// say whose signatures are good, so that a commit could pass for anyone's.
    static func weakensConnections(_ key: String, _ value: String?) -> Bool {
        let parts = key.lowercased().split(separator: ".", omittingEmptySubsequences: false)
        if ["gpg.ssh.allowedsignersfile", "gpg.ssh.revocationfile"].contains(key.lowercased()) { return value?.isEmpty == false }
        guard parts.first == "http", let name = parts.last, parts.count > 1 else { return false }
        // Without a value, git reads yes; with an empty one, no.
        let isOn = value.map { ["true", "yes", "on"].contains($0.lowercased()) || (Int($0) ?? 0) != 0 } ?? true
        return switch name {
        case "sslverify", "proxysslverify": !isOn
        case "sslcainfo", "sslcapath", "proxysslcainfo": value?.isEmpty == false
        case "savecookies": isOn
        default: false
        }
    }

    private func activeHooks() async throws -> [OwnProgram] {
        let folder = try await commonDirectory().appendingPathComponent("hooks")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.sorted().filter {
            var isFolder: ObjCBool = false
            let path = folder.appendingPathComponent($0).path
            return !$0.hasSuffix(".sample") && FileManager.default.fileExists(atPath: path, isDirectory: &isFolder) && !isFolder.boolValue
                && FileManager.default.isExecutableFile(atPath: path)
        }.map { OwnProgram(title: "hooks/\($0)", contents: (try? Data(contentsOf: folder.appendingPathComponent($0))) ?? Data()) }
    }

    /// Only those already downloaded.
    private func submoduleFolders() async throws -> [URL] {
        try await GitRunner.run(["-c", "core.fsmonitor=false", "ls-files", "--stage", "-z"], in: root).fields(separatedBy: 0).compactMap {
            guard $0.hasPrefix("160000 "), let tab = $0.firstIndex(of: "\t") else { return nil }
            let folder = root.appendingPathComponent(String($0[$0.index(after: tab)...]), isDirectory: true)
            return FileManager.default.fileExists(atPath: folder.appendingPathComponent(".git").path) ? folder : nil
        }
    }
}
