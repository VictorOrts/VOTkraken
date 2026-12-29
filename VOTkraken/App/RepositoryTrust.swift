import AppKit

/// Asks before opening a repository that brings its own programs, and again when it brings others.
@MainActor
struct RepositoryTrust {
    static let key = "trustedRepositories"
    /// The fingerprints of what was accepted in each one.
    static let programsKey = "trustedPrograms"
    var defaults = UserDefaults.standard
    /// `isKnown` when it was already accepted, with other programs.
    var ask: @MainActor (_ folder: URL, _ programs: [String], _ isKnown: Bool) -> Bool = Self.askInAlert

    /// Those used before the app asked are already the user's.
    func start(with known: [String]) {
        guard defaults.stringArray(forKey: Self.key) == nil else { return }
        defaults.set(Set(known.map(Self.name)).sorted(), forKey: Self.key)
    }

    /// `isOurs` when the app has just cloned or created it.
    func allows(_ client: GitClient, isOurs: Bool = false) async throws -> Bool {
        let places = try await places(of: client), programs = try await client.ownPrograms()
        let new = isOurs ? [] : unknown(programs, at: places)
        guard new.isEmpty || ask(client.root, new.map(\.title), places.contains(where: trusted.contains)) else { return false }
        accept(programs, at: places)
        return true
    }

    /// Without asking: for what the app reads by itself.
    func alreadyAllows(_ path: String) async -> Bool {
        guard trusted.contains(Self.name(path)) else { return false }
        // Nothing there can run, and the user should know that it is missing.
        guard FileManager.default.fileExists(atPath: path) else { return true }
        let client = GitClient(root: URL(fileURLWithPath: path, isDirectory: true))
        guard let places = try? await places(of: client), let programs = try? await client.ownPrograms(),
              unknown(programs, at: places).isEmpty else { return false }
        accept(programs, at: places)
        return true
    }

    /// For what the user asks the app to install. Whatever else has changed meanwhile will still be asked about.
    func acceptingNew(in client: GitClient, _ work: () async -> Void) async {
        let before = try? await client.ownPrograms()
        await work()
        guard let before, let after = try? await client.ownPrograms(), let places = try? await places(of: client) else { return }
        accept(after.filter { !before.contains($0) }, at: places)
    }

    private var trusted: Set<String> { Set(defaults.stringArray(forKey: Self.key) ?? []) }
    private var accepted: [String: [String]] { defaults.dictionary(forKey: Self.programsKey) as? [String: [String]] ?? [:] }

    /// Its worktrees share the settings and the hooks.
    private func places(of client: GitClient) async throws -> [String] {
        [Self.name(client.root.path), Self.name(try await client.commonDirectory().path)]
    }

    private func unknown(_ programs: [OwnProgram], at places: [String]) -> [OwnProgram] {
        let accepted = accepted, lists = places.compactMap { accepted[$0] }
        // Accepted by a version of the app that did not keep what it had.
        if lists.isEmpty, places.contains(where: trusted.contains) { return [] }
        let known = Set(lists.joined())
        return programs.filter { !known.contains($0.fingerprint) }
    }

    private func accept(_ programs: [OwnProgram], at places: [String]) {
        var all = accepted
        for place in places { all[place] = Set(all[place] ?? []).union(programs.map(\.fingerprint)).sorted() }
        if all != accepted { defaults.set(all, forKey: Self.programsKey) }
        let folders = trusted.union(places)
        if folders != trusted { defaults.set(folders.sorted(), forKey: Self.key) }
    }

    private static func name(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }

    private static func askInAlert(_ folder: URL, _ programs: [String], _ isKnown: Bool) -> Bool {
        let alert = NSAlert(), shown = 8
        alert.alertStyle = .warning
        alert.messageText = tr("¿Confías en «\(folder.lastPathComponent)»?")
        let list = programs.prefix(shown).joined(separator: "\n") + (programs.count > shown ? "\n…" : "")
        let reason = isKnown
            ? tr("Este repositorio trae programas o ajustes que no tenía cuando lo aceptaste, y git los usa en tu Mac incluso solo con abrirlo. Pueden ejecutar código o dejar tus credenciales al descubierto. Ábrelo únicamente si sabes de dónde vienen.")
            : tr("Este repositorio trae programas o ajustes propios, y git los usa en tu Mac incluso solo con abrirlo. Pueden ejecutar código o dejar tus credenciales al descubierto. Ábrelo únicamente si sabes de dónde viene.")
        alert.informativeText = reason + "\n\n" + list
        // The first one answers to Return.
        alert.addButton(withTitle: tr("No abrir"))
        alert.addButton(withTitle: tr("Confiar y abrir"))
        return alert.runModal() == .alertSecondButtonReturn
    }
}
