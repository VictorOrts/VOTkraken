import Foundation

/// Names with slashes shown as folders: branches or files.
struct PathNode: Identifiable, Hashable, Sendable {
    /// The full path.
    let id: String
    let name: String
    /// `nil` for a leaf.
    var children: [PathNode]?

    static func tree(_ paths: [String]) -> [PathNode] { build(paths.map { ($0, $0[...]) }, prefix: "") }

    private static func build(_ items: [(path: String, rest: Substring)], prefix: String) -> [PathNode] {
        var leaves: [PathNode] = [], folders: [Substring: [(path: String, rest: Substring)]] = [:]
        for item in items {
            if let slash = item.rest.firstIndex(of: "/") {
                folders[item.rest[..<slash], default: []].append((item.path, item.rest[item.rest.index(after: slash)...]))
            } else {
                leaves.append(PathNode(id: item.path, name: String(item.rest)))
            }
        }
        // The trailing slash keeps folder "a/" apart from a leaf "a".
        let nested = folders.map { name, items in
            PathNode(id: prefix + name + "/", name: String(name), children: build(items, prefix: prefix + name + "/"))
        }
        func sorted(_ nodes: [PathNode]) -> [PathNode] { nodes.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } }
        return sorted(nested) + sorted(leaves)
    }
}

/// The web page of a remote.
struct WebRemote: Equatable, Sendable {
    let base: URL

    /// The port only counts over HTTPS: the one of SSH says nothing about the web page.
    /// Accepts `https://host/a/b.git`, `ssh://git@host/a/b` and `git@host:a/b.git`.
    init?(address: String) {
        var host: String, path: Substring
        if let match = address.wholeMatch(of: /(https?|ssh|git):\/\/(?:[^@\/]*@)?([^\/:]+)(?::(\d+))?\/(.+)/) {
            (host, path) = (String(match.output.2), match.output.4)
            if match.output.1 == "https", let port = match.output.3, port != "443" { host += ":\(port)" }
        } else if let match = address.wholeMatch(of: /(?:[^@\/]+@)?([^\/:]+\.[^\/:]+):([^\/].*)/) {
            (host, path) = (String(match.output.1), match.output.2)
        } else {
            return nil
        }
        var clean = String(path)
        while clean.hasSuffix("/") { clean.removeLast() }
        if clean.hasSuffix(".git") { clean.removeLast(4) }
        guard let url = URL(string: "https://\(host)/\(clean)") else { return nil }
        base = url
    }

    private var isBitbucket: Bool { base.host()?.contains("bitbucket") == true }

    func commit(_ hash: String) -> URL { base.appending(path: isBitbucket ? "commits" : "commit").appending(path: hash) }
    func branch(_ name: String) -> URL { base.appending(path: isBitbucket ? "branch" : "tree").appending(path: name) }
}
