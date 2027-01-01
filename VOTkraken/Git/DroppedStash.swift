import Foundation

/// A stash deleted from the app. A reference of its own keeps git from removing it for some days.
struct DroppedStash: Identifiable, Hashable, Sendable {
    static let prefix = "refs/votkraken/stash/"
    let hash: String
    let message: String
    let date: Date
    var ref: String { "\(Self.prefix)\(Int(date.timeIntervalSince1970))-\(hash)" }
    var id: String { ref }

    init(hash: String, message: String, date: Date) { (self.hash, self.message, self.date) = (hash, message, date) }

    /// `nil` when the app did not write it.
    init?(ref: String, hash: String, message: String) {
        guard let parts = ref.dropping(prefix: Self.prefix)?.split(separator: "-"), parts.count == 2, parts[1] == hash,
              let seconds = Int(parts[0]) else { return nil }
        self.init(hash: hash, message: message, date: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }
}

extension GitClient {
    func keep(_ stash: Stash, date: Date = .now) async throws -> DroppedStash {
        let kept = DroppedStash(hash: stash.hash, message: stash.message, date: Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down)))
        _ = try await run("update-ref", kept.ref, kept.hash)
        return kept
    }

    func forget(_ stash: DroppedStash) async throws { _ = try await run("update-ref", "-d", stash.ref, stash.hash) }

    /// Newest first. Lets go of those that are too old.
    func droppedStashes(now: Date = .now) async throws -> [DroppedStash] {
        let lines = try await run("for-each-ref", "--format=%(refname)%00%(objectname)%00%(contents:subject)", DroppedStash.prefix).fields(separatedBy: 0x0a)
        var found: [DroppedStash] = []
        for line in lines {
            let fields = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 3, let stash = DroppedStash(ref: fields[0], hash: fields[1], message: fields[2]) else { continue }
            if now.timeIntervalSince(stash.date) > Double(DiscardedChanges.days) * 24 * 3600 { try await forget(stash) } else { found.append(stash) }
        }
        return found.sorted { $0.date > $1.date }
    }

    /// Goes back to the top of the list of stashes.
    func recover(_ stash: DroppedStash) async throws {
        _ = try await run("stash", "store", "-m", stash.message, stash.hash)
        try await forget(stash)
    }
}
