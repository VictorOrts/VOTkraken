import Foundation

/// How much of a repository to download.
struct CloneOptions: Hashable, Sendable {
    enum History: String, CaseIterable, Sendable {
        case full, onDemand, recent

        var title: String {
            switch self {
            case .full: tr("Todo")
            case .onDemand: tr("Archivos antiguos solo cuando hagan falta")
            case .recent: tr("Solo los últimos commits")
            }
        }

        var help: String {
            switch self {
            case .full: tr("Lo normal. Funciona entero sin conexión.")
            case .onDemand: tr("Descarga todos los commits, pero el contenido de los antiguos se pide al abrirlos. Necesita conexión.")
            case .recent: tr("Los 50 últimos commits de cada rama. Después puedes descargar el resto.")
            }
        }
    }

    var history = History.full
    /// Starts with the files of the root folder; the user chooses the rest.
    var choosesFolders = false

    var arguments: [String] {
        var result = choosesFolders ? ["--sparse"] : []
        switch history {
        // Without this, choosing folders would only save space on disk, not the download.
        case .full: if choosesFolders { result.append("--filter=blob:none") }
        case .onDemand: result.append("--filter=blob:none")
        case .recent: result += ["--depth=50", "--no-single-branch"]
        }
        return result
    }
}

struct PartialState: Equatable, Sendable {
    /// Older commits are missing.
    var isShallow = false
    /// Contents that were not downloaded are asked for when needed.
    var isOnDemand = false
    /// The chosen folders, or nothing when all of them are there.
    var folders: [String]?
}

extension GitClient {
    func partialState() async throws -> PartialState {
        func isOn(_ key: String) async -> Bool {
            (try? await GitRunner.run(["config", "--type=bool", "--get", key], in: root).trimmedString) == "true"
        }
        var state = PartialState()
        state.isShallow = try await GitRunner.run(["rev-parse", "--is-shallow-repository"], in: root).trimmedString == "true"
        state.isOnDemand = !((try? await GitRunner.run(["config", "--get-regexp", #"^remote\..*\.promisor$"#], in: root)) ?? Data()).isEmpty
        if await isOn("core.sparseCheckout") {
            state.folders = try await GitRunner.run(["sparse-checkout", "list"], in: root).fields(separatedBy: 0x0a).filter { !$0.isEmpty }.map(Self.unquoted)
        }
        return state
    }

    /// Git writes the names with quotes or backslashes as C strings.
    private static func unquoted(_ line: String) -> String {
        guard line.count > 1, line.hasPrefix("\""), line.hasSuffix("\"") else { return line }
        return String(line.dropFirst().dropLast()).replacing(#/\\(.)/#) { String($0.output.1) }
    }

    /// Folders of the current commit, two levels deep.
    func foldersToChoose() async throws -> [String] {
        func folders(_ parents: [String]) async throws -> [String] {
            try await GitRunner.run(["ls-tree", "-d", "-z", "--name-only", "HEAD"] + parents.map { $0 + "/" }, in: root)
                .fields(separatedBy: 0).filter { !$0.isEmpty }
        }
        let top = try await folders([])
        // In groups, because a command line has a maximum length.
        var all = top
        for start in stride(from: 0, to: top.count, by: 200) { all += try await folders(Array(top[start..<min(start + 200, top.count)])) }
        return all.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Git keeps the files with changes even if their folder is no longer chosen.
    func setFolders(_ folders: [String]?) async throws {
        guard let folders else {
            try await GitRunner.run(["sparse-checkout", "disable"], in: root, onProgress: onProgress)
            return
        }
        // Git reads each line as a C string when it starts with quotes.
        let lines = folders.map { $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") }.map { "\"\($0)\"\n" }
        try await GitRunner.run(["sparse-checkout", "set", "--cone", "--stdin"], in: root, input: Data(lines.joined().utf8), onProgress: onProgress)
    }

    func fetchWholeHistory() async throws {
        try await GitRunner.run(["fetch", "--progress", "--unshallow"], in: root, onProgress: onProgress)
    }
}
