import Foundation

enum GitParser {
    static let logFormat = "%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%s"
    static let refFormat = ["%(refname)", "%(objectname)", "%(*objectname)", "%(upstream:short)",
                            "%(upstream:track,nobracket)", "%(HEAD)", "%(symref)"].joined(separator: "%1f")

    /// Parses `git log -z --format=logFormat`.
    static func commits(_ data: Data) -> [Commit] {
        data.split(separator: 0).compactMap { record in
            let f = Data(record).fields(separatedBy: 0x1f)
            guard f.count >= 6 else { return nil }
            return Commit(
                hash: f[0],
                parents: f[1].split(separator: " ").map(String.init),
                author: f[2],
                email: f[3],
                date: Date(timeIntervalSince1970: TimeInterval(f[4]) ?? 0),
                subject: f[5...].joined(separator: " ")
            )
        }
    }

    /// Parses `git for-each-ref --format=refFormat`. Remote names may contain slashes, hence `remotes`.
    static func references(_ data: Data, remotes: [String]) -> References {
        var result = References()
        let remotesByLength = remotes.sorted { $0.count > $1.count }
        for line in data.split(separator: 0x0a) {
            let f = Data(line).fields(separatedBy: 0x1f)
            guard f.count == 7, f[6].isEmpty else { continue } // Skip symrefs such as origin/HEAD.
            let hash = f[2].isEmpty ? f[1] : f[2] // Annotated tags: use the target commit.
            if let name = f[0].dropping(prefix: "refs/heads/") {
                var ahead = 0, behind = 0
                for part in f[4].components(separatedBy: ", ") {
                    if let n = part.dropping(prefix: "ahead ") { ahead = Int(n) ?? 0 }
                    if let n = part.dropping(prefix: "behind ") { behind = Int(n) ?? 0 }
                }
                result.branches.append(Branch(
                    name: name, hash: hash, isCurrent: f[5] == "*",
                    upstream: f[3].isEmpty ? nil : f[3],
                    ahead: ahead, behind: behind, upstreamGone: f[4] == "gone"
                ))
            } else if let full = f[0].dropping(prefix: "refs/remotes/") {
                guard let remote = remotesByLength.first(where: { full.hasPrefix($0 + "/") }) else { continue }
                result.remoteBranches.append(RemoteBranch(
                    remote: remote, name: String(full.dropFirst(remote.count + 1)), hash: hash
                ))
            } else if let name = f[0].dropping(prefix: "refs/tags/") {
                result.tags.append(Tag(name: name, hash: hash))
            }
        }
        return result
    }

    /// Parses `git status --porcelain=v2 --branch -z`.
    static func status(_ data: Data) -> WorkingTreeStatus {
        var status = WorkingTreeStatus()
        var records = data.fields(separatedBy: 0)[...]
        while let record = records.popFirst() {
            if let oid = record.dropping(prefix: "# branch.oid ") {
                status.headHash = oid == "(initial)" ? nil : oid
            } else if let head = record.dropping(prefix: "# branch.head ") {
                status.branch = head == "(detached)" ? nil : head
            } else if let path = record.dropping(prefix: "? ") {
                status.unstaged.append(FileChange(path: path, kind: .untracked))
            } else if record.hasPrefix("u ") {
                let f = record.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
                guard f.count == 11 else { continue }
                status.unstaged.append(FileChange(path: String(f[10]), kind: .conflicted))
            } else if record.hasPrefix("1 ") || record.hasPrefix("2 ") {
                let isRename = record.hasPrefix("2 ")
                let pathIndex = isRename ? 9 : 8
                let f = record.split(separator: " ", maxSplits: pathIndex, omittingEmptySubsequences: false)
                let original = isRename ? records.popFirst() : nil
                guard f.count == pathIndex + 1, f[1].count == 2 else { continue }
                let path = String(f[pathIndex]), x = f[1].first!, y = f[1].last!
                func change(_ code: Character) -> FileChange {
                    let moved = code == "R" || code == "C"
                    return FileChange(path: path, originalPath: moved ? original : nil, kind: ChangeKind(code: code))
                }
                if x != "." { status.staged.append(change(x)) }
                if y != "." { status.unstaged.append(change(y)) }
            }
        }
        return status
    }

    /// Parses `--name-status -z` output.
    static func nameStatus(_ data: Data) -> [FileChange] {
        var fields = data.fields(separatedBy: 0)[...]
        var files: [FileChange] = []
        while let code = fields.popFirst() {
            guard let letter = code.first, let first = fields.popFirst() else { break }
            if letter == "R" || letter == "C" {
                guard let path = fields.popFirst() else { break }
                files.append(FileChange(path: path, originalPath: first, kind: ChangeKind(code: letter)))
            } else {
                files.append(FileChange(path: first, kind: ChangeKind(code: letter)))
            }
        }
        return files
    }

    /// Parses `git stash list -z --format=%H%x1f%gs`; the position is the stash index.
    static func stashes(_ data: Data) -> [Stash] {
        data.split(separator: 0).enumerated().compactMap { index, record in
            let f = Data(record).fields(separatedBy: 0x1f)
            guard f.count >= 2 else { return nil }
            return Stash(index: index, hash: f[0], message: f[1])
        }
    }
}

extension String {
    func dropping(prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}
