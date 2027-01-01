import Foundation

/// What a file had before the app took it out of the working tree.
struct DiscardedChange: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    /// Relative to the root of the repository.
    let path: String
    var date = Date.now
    let size: Int

    var fileName: String { (path as NSString).lastPathComponent }
}

/// Copies of what is not in any commit, so that discarding it is not the end. They live in the git directory, where
/// neither git nor the project looks, and go away by themselves.
struct DiscardedChanges: Sendable {
    static let days = 30
    /// Bigger files are not kept.
    static let sizeLimit = 50_000_000
    /// For all the copies together.
    static let totalLimit = 200_000_000

    let root: URL
    let folder: URL

    init(root: URL, gitDirectory: URL) {
        self.root = root
        folder = gitDirectory.appendingPathComponent("votkraken-discarded", isDirectory: true)
    }

    /// The size of a file that can be kept: neither links nor files that are too big.
    static func size(of file: URL) -> Int? {
        guard let details = try? FileManager.default.attributesOfItem(atPath: file.path),
              details[.type] as? FileAttributeType == .typeRegular, let size = details[.size] as? Int, size <= sizeLimit else { return nil }
        return size
    }

    /// Inside the repository and outside `.git`. The list may come in a folder made by someone else, and recovering must not
    /// write a hook nor a file of the user.
    static func isSafe(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        return !path.hasPrefix("/") && !parts.contains { ["", ".", ".."].contains($0) || $0.lowercased() == ".git" }
    }

    /// Returns `nil` for what cannot be kept. Fails when it could but the copy was not made.
    func keep(_ path: String) throws -> DiscardedChange? {
        let path = path.dropping(prefix: root.path + "/") ?? path
        let file = root.appendingPathComponent(path)
        guard Self.isSafe(path), let size = Self.size(of: file) else { return nil }
        let change = DiscardedChange(path: path, size: size)
        let copy = contents(of: change)
        do {
            // Only for the user: what is thrown away may be a password.
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try FileManager.default.copyItem(at: file, to: copy)
            try SavedFile.save(change, to: note(of: change))
        } catch {
            forget(change)
            throw error
        }
        clean(keeping: change)
        return change
    }

    /// Newest first.
    func all() -> [DiscardedChange] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }.compactMap { name -> DiscardedChange? in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
                  let change = try? JSONDecoder().decode(DiscardedChange.self, from: data), name == note(of: change).lastPathComponent,
                  Self.isSafe(change.path), Self.size(of: contents(of: change)) != nil else { return nil }
            return change
        }
        .sorted { $0.date > $1.date }
    }

    /// With the name of the file, which says how to colour it.
    func contents(of change: DiscardedChange) -> URL {
        folder.appendingPathComponent(change.id.uuidString, isDirectory: true).appendingPathComponent(change.fileName)
    }

    func forget(_ change: DiscardedChange) {
        try? FileManager.default.removeItem(at: note(of: change))
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(change.id.uuidString))
    }

    private func note(of change: DiscardedChange) -> URL { folder.appendingPathComponent(change.id.uuidString + ".json") }

    /// Forgets the oldest ones, but never the one just made.
    func clean(keeping last: DiscardedChange? = nil, now: Date = .now) {
        var total = 0
        for change in all() {
            total += change.size
            let isOld = now.timeIntervalSince(change.date) > Double(Self.days) * 24 * 3600
            if change.id != last?.id, isOld || total > Self.totalLimit { forget(change) }
        }
    }
}

extension GitClient {
    func discardedChanges() async throws -> DiscardedChanges { DiscardedChanges(root: root, gitDirectory: try await gitDirectory()) }

    /// Writes a file that is not there. Never through a link that leads out of the repository.
    func create(_ path: String, with data: Data) throws {
        guard DiscardedChanges.isSafe(path) else { throw Self.linkError(path) }
        let file = url(path), folder = file.deletingLastPathComponent(), top = root.resolvingSymlinksInPath().path
        // The folders that are missing cannot be links.
        var existing = folder
        while !FileManager.default.fileExists(atPath: existing.path), existing.path.count > root.path.count { existing.deleteLastPathComponent() }
        let real = existing.resolvingSymlinksInPath().path
        guard real == top || real.hasPrefix(top + "/") else { throw Self.linkError(path) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: file, options: .withoutOverwriting)
    }
}
