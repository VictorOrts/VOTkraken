import Foundation

extension StringProtocol {
    /// Swift takes the ending of Windows as one character, so looking for `"\n"` alone never finds it.
    var textLines: [SubSequence] { split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" } }
}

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
            guard f.count == 7 else { continue }
            guard f[6].isEmpty else { // A symref is not one more branch.
                if f[0] == "refs/remotes/origin/HEAD" { result.remoteHead = f[6].dropping(prefix: "refs/remotes/") }
                continue
            }
            let hash = f[2].isEmpty ? f[1] : f[2] // Annotated tags: use the target commit.
            // Git refuses to create these, but a server can send them, and later they would be read as options.
            guard !["refs/heads/-", "refs/tags/-"].contains(where: f[0].hasPrefix) else { continue }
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
        result.tags = Tag.newestFirst(result.tags)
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
            } else if let counts = record.dropping(prefix: "# branch.ab ") {
                // "+1 -2"
                let numbers = counts.split(separator: " ").compactMap { Int($0) }
                if numbers.count == 2 { (status.ahead, status.behind) = (numbers[0], -numbers[1]) }
            } else if let path = record.dropping(prefix: "? ") {
                status.unstaged.append(FileChange(path: path, kind: .untracked))
            } else if record.hasPrefix("u ") {
                let f = record.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
                guard f.count == 11 else { continue }
                status.unstaged.append(FileChange(path: String(f[10]), kind: .conflicted,
                                                  conflictCode: String(f[1])))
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

    /// Parses `git log --name-status -z --format=%x1e<logFormat>`.
    static func fileHistory(_ data: Data) -> [FileHistoryEntry] {
        data.split(separator: 0x1e).compactMap { record in
            // <commit fields> NUL [LF] <status> NUL <path> NUL
            guard let end = record.firstIndex(of: 0),
                  let commit = commits(Data(record[..<end])).first else { return nil }
            let rest = record[record.index(after: end)...].drop { $0 == 0x0a || $0 == 0 }
            guard let file = nameStatus(Data(rest)).first else { return nil }
            return FileHistoryEntry(commit: commit, file: file)
        }
    }

    /// Parses `git blame --porcelain`. Commit headers appear only the first time a commit is seen.
    static func blame(_ data: Data) -> [BlameLine] {
        struct Info { var author = "", date = Date.distantPast, summary = "" }
        var infos: [String: Info] = [:]
        var lines: [BlameLine] = []
        var hash = "", number = 0
        for bytes in data.split(separator: 0x0a) {
            if bytes.first == 0x09 {
                var content = bytes.dropFirst()
                if content.last == 0x0d { content = content.dropLast() }
                let info = infos[hash] ?? Info()
                lines.append(BlameLine(number: number, hash: hash, author: info.author, date: info.date,
                                       summary: info.summary, text: String(decoding: content, as: UTF8.self)))
                continue
            }
            let text = String(decoding: bytes, as: UTF8.self)
            if let value = text.dropping(prefix: "author ") {
                infos[hash, default: Info()].author = value
            } else if let value = text.dropping(prefix: "author-time ") {
                infos[hash, default: Info()].date = Date(timeIntervalSince1970: TimeInterval(value) ?? 0)
            } else if let value = text.dropping(prefix: "summary ") {
                infos[hash, default: Info()].summary = value
            } else {
                let parts = text.split(separator: " ")
                if parts.count >= 3, parts[0].count >= 40, let final = Int(parts[2]) {
                    hash = String(parts[0])
                    number = final
                }
            }
        }
        return lines
    }

    /// Parses `git remote -v`, keeping the fetch address. Without the names that git would read as options.
    static func remotes(_ data: Data) -> [Remote] {
        data.fields(separatedBy: 0x0a).compactMap { line in
            // In a repository downloaded on demand, what it leaves out comes at the end: ` (fetch) [blob:none]`.
            guard !line.hasPrefix("-"), let tab = line.firstIndex(of: "\t"),
                  let match = line[line.index(after: tab)...].wholeMatch(of: /(.*) \(fetch\)(?: \[[^\]]*\])?/) else { return nil }
            return Remote(name: String(line[..<tab]), address: String(match.output.1))
        }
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

extension Data {
    /// Without the end of line that git adds. Folders may have spaces at the end.
    var firstLine: String {
        let line = last == 0x0a ? dropLast() : self
        return String(decoding: line, as: UTF8.self)
    }
}

extension String {
    func dropping(prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}
