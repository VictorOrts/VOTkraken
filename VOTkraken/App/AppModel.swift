import AppKit
import Observation

/// Open repositories (tabs) and the list of recent ones.
@MainActor @Observable
final class AppModel {
    private(set) var repositories: [RepositoryStore] = []
    private(set) var recents: [String]
    var selectedID: URL?
    var isCloning = false
    var isWorking = false
    private(set) var cloneProgress: String?
    private var cloneTask: Task<URL, Error>?
    var errorMessage: String?

    private static let recentsKey = "recentRepositories"
    private static let openKey = "openRepositories"

    init() {
        recents = UserDefaults.standard.stringArray(forKey: Self.recentsKey) ?? []
    }

    var selected: RepositoryStore? { repositories.first { $0.id == selectedID } }

    /// Supports `open VOTkraken.app --args -openRepo /path`.
    func openLaunchRepository() async {
        // The unit test host launches the whole app; leave the user's repositories alone.
        guard repositories.isEmpty,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        if let path = UserDefaults.standard.string(forKey: "openRepo") {
            await open(URL(fileURLWithPath: path))
            return
        }
        // Restore last session's tabs, skipping folders that no longer exist.
        for path in UserDefaults.standard.stringArray(forKey: Self.openKey) ?? []
        where FileManager.default.fileExists(atPath: path) {
            await open(URL(fileURLWithPath: path))
        }
    }

    func open(_ folder: URL) async {
        do {
            let client = try await GitClient.open(folder)
            if !repositories.contains(where: { $0.id == client.root }) {
                repositories.append(RepositoryStore(client: client))
                saveOpenRepositories()
            }
            selectedID = client.root
            let path = client.root.path
            setRecents([path] + recents.filter { $0 != path })
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func chooseRepository() {
        guard let folder = Self.chooseFolder(prompt: "Abrir") else { return }
        Task { await open(folder) }
    }

    func initializeRepository() {
        guard let folder = Self.chooseFolder(prompt: "Inicializar") else { return }
        Task {
            do {
                try await GitClient.initialize(folder)
                await open(folder)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func clone(_ address: String, into parent: URL, name: String) async -> Bool {
        isWorking = true
        let task = Task { [weak self] in
            try await GitClient.clone(address, into: parent, name: name) { line in
                Task { @MainActor in self?.cloneProgress = line }
            }
        }
        cloneTask = task
        defer {
            isWorking = false
            cloneTask = nil
            cloneProgress = nil
        }
        do {
            await open(try await task.value)
            return true
        } catch is CancellationError {
            return false
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func cancelClone() { cloneTask?.cancel() }

    private func saveOpenRepositories() {
        UserDefaults.standard.set(repositories.map(\.id.path), forKey: Self.openKey)
    }

    func close(_ store: RepositoryStore) {
        guard let index = repositories.firstIndex(where: { $0.id == store.id }) else { return }
        repositories.remove(at: index)
        store.stopWatching()
        saveOpenRepositories()
        if selectedID == store.id {
            selectedID = repositories.isEmpty ? nil : repositories[min(index, repositories.count - 1)].id
        }
    }

    func closeSelected() {
        if let selected { close(selected) }
    }

    func removeRecent(_ path: String) { setRecents(recents.filter { $0 != path }) }

    private func setRecents(_ paths: [String]) {
        recents = Array(paths.prefix(12))
        UserDefaults.standard.set(recents, forKey: Self.recentsKey)
    }

    static func chooseFolder(prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }
}
