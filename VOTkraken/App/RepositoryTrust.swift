import AppKit

/// Asks once before opening a repository that brings its own programs.
@MainActor
struct RepositoryTrust {
    static let key = "trustedRepositories"
    var defaults = UserDefaults.standard
    var ask: @MainActor (_ folder: URL, _ programs: [String]) -> Bool = Self.askInAlert

    /// Those used before the app asked are already the user's.
    func start(with known: [String]) {
        guard defaults.stringArray(forKey: Self.key) == nil else { return }
        defaults.set(Set(known.map(Self.name)).sorted(), forKey: Self.key)
    }

    /// `isOurs` when the app has just cloned or created it.
    func allows(_ client: GitClient, isOurs: Bool = false) async throws -> Bool {
        let root = Self.name(client.root.path)
        if trusted.contains(root) { return true }
        // Its worktrees share the settings and the hooks.
        let shared = Self.name(try await client.commonDirectory().path)
        if !isOurs, !trusted.contains(shared) {
            let programs = try await client.ownPrograms()
            guard programs.isEmpty || ask(client.root, programs) else { return false }
        }
        defaults.set(trusted.union([root, shared]).sorted(), forKey: Self.key)
        return true
    }

    /// Without asking: for what the app reads by itself.
    func alreadyAllows(_ path: String) -> Bool { trusted.contains(Self.name(path)) }

    private var trusted: Set<String> { Set(defaults.stringArray(forKey: Self.key) ?? []) }

    private static func name(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }

    private static func askInAlert(_ folder: URL, _ programs: [String]) -> Bool {
        let alert = NSAlert(), shown = 8
        alert.alertStyle = .warning
        alert.messageText = tr("¿Confías en «\(folder.lastPathComponent)»?")
        let list = programs.prefix(shown).joined(separator: "\n") + (programs.count > shown ? "\n…" : "")
        alert.informativeText = tr("Este repositorio trae programas o ajustes propios, y git los usa en tu Mac incluso solo con abrirlo. Pueden ejecutar código o dejar tus credenciales al descubierto. Ábrelo únicamente si sabes de dónde viene.")
            + "\n\n" + list
        // The first one answers to Return.
        alert.addButton(withTitle: tr("No abrir"))
        alert.addButton(withTitle: tr("Confiar y abrir"))
        return alert.runModal() == .alertSecondButtonReturn
    }
}
