import AppKit
import Observation

/// Repositories the user keeps together.
struct RepositoryGroup: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var paths: [String] = []
}

/// What the start window says about a repository that is not open.
enum RepositorySummary: Equatable, Sendable {
    case missing
    /// The branch, or the short hash of the commit when there is none.
    case ready(head: String, hasChanges: Bool, ahead: Int = 0, behind: Int = 0)

    static func read(_ path: String) async -> RepositorySummary? {
        guard FileManager.default.fileExists(atPath: path) else { return .missing }
        guard let status = try? await GitClient(root: URL(fileURLWithPath: path, isDirectory: true)).quickStatus() else { return nil }
        return .ready(head: status.branch ?? status.headHash.map { String($0.prefix(7)) } ?? "", hasChanges: !status.isClean,
                      ahead: status.ahead, behind: status.behind)
    }
}

/// Open repositories (tabs) and the list of recent ones.
@MainActor @Observable
final class AppModel {
    private(set) var repositories: [RepositoryStore] = []
    private(set) var recents: [String]
    private(set) var summaries: [String: RepositorySummary] = [:]
    /// Those asking their remotes for news, and why the last time failed in the others.
    private(set) var fetching: Set<String> = []
    private(set) var fetchFailures: [String: String] = [:]
    /// When each one was last opened. Those from before the app kept it have none.
    private(set) var lastOpened: [String: Date]
    var selectedID: URL?
    private(set) var isGitMissing = !GitSetup.isReady()
    var isCloning = false
    struct Initializing: Identifiable {
        let new: NewRepository
        let existing: NewRepository.Existing
        var id: URL { new.id }
    }
    var initializing: Initializing?
    var isWorking = false
    private(set) var cloneProgress: String?
    private var cloneTask: Task<URL, Error>?
    var errorMessage: String?

    var groups: [RepositoryGroup] {
        didSet { defaults.set(try? JSONEncoder().encode(groups), forKey: Self.groupsKey) }
    }

    private static let groupsKey = "repositoryGroups"
    private var closed: [URL] = []
    /// Closed while git was still working.
    private var finishing: [RepositoryStore] = []
    private var opening: [URL: Task<Bool, any Error>] = [:]
    private let defaults: UserDefaults
    private let trust: RepositoryTrust
    /// What git is doing in any tab, even a closed one, to warn before quitting.
    var workInProgress: String? {
        if isWorking { return tr("Clonar repositorio") }
        return (repositories + finishing).lazy.compactMap { store in store.workInProgress.map { "\($0) (\(store.name))" } }.first
    }

    var canReopen: Bool { !closed.isEmpty }

    private static let recentsKey = "recentRepositories"
    private static let openKey = "openRepositories"
    private static let lastOpenedKey = "lastOpenedRepositories"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        trust = RepositoryTrust(defaults: defaults)
        recents = defaults.stringArray(forKey: Self.recentsKey) ?? []
        lastOpened = defaults.dictionary(forKey: Self.lastOpenedKey) as? [String: Date] ?? [:]
        groups = defaults.data(forKey: Self.groupsKey).flatMap { try? JSONDecoder().decode([RepositoryGroup].self, from: $0) } ?? []
        // The unit test host shares the user's preferences.
        guard defaults != .standard || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let known = recents + groups.flatMap(\.paths) + (defaults.stringArray(forKey: Self.openKey) ?? [])
        trust.start(with: known)
        Self.forgetDeleted(in: defaults, keeping: Set(known))
    }

    /// Removes what was kept for repositories that are no longer there nor in any list.
    static func forgetDeleted(in defaults: UserDefaults, keeping known: Set<String>) {
        for key in defaults.dictionaryRepresentation().keys {
            guard let path = ["draft:", "pins:", "visibility:"].lazy.compactMap({ key.dropping(prefix: $0) }).first,
                  !known.contains(path), !FileManager.default.fileExists(atPath: path) else { continue }
            // It may be on a disk that is not connected.
            let parts = path.split(separator: "/")
            if parts.first == "Volumes", parts.count > 1, !FileManager.default.fileExists(atPath: "/Volumes/\(parts[1])") { continue }
            defaults.removeObject(forKey: key)
        }
    }

    /// Creates the group if there is none with that name.
    func add(_ path: String, toGroup name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        if let index = groups.firstIndex(where: { $0.name == name }) {
            if !groups[index].paths.contains(path) { groups[index].paths.append(path) }
        } else {
            groups.append(RepositoryGroup(name: name, paths: [path]))
        }
    }

    func openAll(_ group: RepositoryGroup) async {
        for path in group.paths where FileManager.default.fileExists(atPath: path) { await open(URL(fileURLWithPath: path)) }
    }

    var selected: RepositoryStore? { repositories.first { $0.id == selectedID } }

    /// Carries on where the launch stopped once git is there.
    func checkGit() async {
        guard isGitMissing, GitSetup.isReady() else { return }
        isGitMissing = false
        await openLaunchRepository()
    }

    /// Supports `open VOTkraken.app --args -openRepo /path`.
    func openLaunchRepository() async {
        // The unit test host launches the whole app; leave the user's repositories alone.
        guard repositories.isEmpty, !isGitMissing,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        if let path = defaults.string(forKey: "openRepo") {
            await open(URL(fileURLWithPath: path))
            return
        }
        // Restore last session's tabs, skipping folders that no longer exist.
        for path in defaults.stringArray(forKey: Self.openKey) ?? []
        where FileManager.default.fileExists(atPath: path) {
            await open(URL(fileURLWithPath: path))
        }
    }

    /// `isOurs` when the app has just cloned or created it.
    func open(_ folder: URL, isOurs: Bool = false) async {
        do {
            let client = try await GitClient.open(folder)
            if !repositories.contains(where: { $0.id == client.root }) {
                // A second click while it opens waits for the first one, instead of opening it twice.
                let task = opening[client.root] ?? Task { try await add(client, isOurs: isOurs) }
                opening[client.root] = task
                defer { opening[client.root] = nil }
                guard try await task.value else { return }
            }
            selectedID = client.root
            let path = client.root.path
            lastOpened[path] = .now
            setRecents([path] + recents.filter { $0 != path })
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func add(_ client: GitClient, isOurs: Bool) async throws -> Bool {
        // Before anything else: even asking for the status may run what the repository says.
        guard try await trust.allows(client, isOurs: isOurs) else { return false }
        if try await client.partialState().isOnDemand { await GitCredentialHelper.prepare(in: client.root) }
        // Closed a moment ago and still working: two of them would get in each other's way.
        let store = finishing.first { $0.id == client.root && $0.isBusy } ?? RepositoryStore(client: client)
        finishing.removeAll { $0 === store || !$0.isBusy }
        repositories.append(store)
        saveOpenRepositories()
        return true
    }

    /// A folder, or a file inside the repository.
    func openFromOutside(_ url: URL) async {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { return }
        await open(isFolder.boolValue ? url : url.deletingLastPathComponent())
        NSApp.activate()
    }

    /// From an alert.
    func openPullRequest(_ number: Int, in folder: URL) async {
        NSApp.activate()
        await open(folder)
        guard let store = repositories.first(where: { $0.id.path == folder.path }) else { return }
        await store.openPullRequest(number)
    }

    func chooseRepository() {
        guard let folder = Self.chooseFolder(prompt: tr("Abrir")) else { return }
        Task { await open(folder) }
    }

    func initializeRepository() {
        guard let folder = Self.chooseFolder(prompt: tr("Elegir")) else { return }
        Task { await prepare(folder) }
    }

    /// Asks what to start with, unless there is nothing to initialise.
    func prepare(_ folder: URL) async {
        let existing = await NewRepository.existing(in: folder)
        guard !existing.isRepository else { return await open(folder) }
        var new = await NewRepository.suggestion(for: folder)
        if existing.readme { new.addsReadme = false }
        if existing.ignore { new.ignores = nil }
        initializing = Initializing(new: new, existing: existing)
    }

    func create(_ new: NewRepository) async {
        var failure: String?
        do { try await new.create() } catch { failure = error.localizedDescription }
        // Without a name or an email git makes the repository but not the commit: open it all the same.
        if await NewRepository.existing(in: new.folder).isRepository { await open(new.folder, isOurs: true) }
        if let failure { errorMessage = failure }
    }

    func clone(_ address: String, into parent: URL, name: String, options: CloneOptions = CloneOptions()) async -> Bool {
        isWorking = true
        // Copied from a web page, it often brings a space or a new line.
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let task = Task { [weak self] in
            try await GitClient.clone(address, into: parent, name: name, options: options) { line in
                Task { @MainActor in self?.cloneProgress = GitProgress.text(line) }
            }
        }
        cloneTask = task
        defer {
            isWorking = false
            cloneTask = nil
            cloneProgress = nil
        }
        do {
            await open(try await task.value, isOurs: true)
            if options.choosesFolders {
                // Two sheets cannot swap in the same update.
                Task { try? await Task.sleep(for: .milliseconds(600)); selected?.sheet = .partial }
            }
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
        defaults.set(repositories.map(\.id.path), forKey: Self.openKey)
    }

    func close(_ store: RepositoryStore) {
        guard let index = repositories.firstIndex(where: { $0.id == store.id }) else { return }
        repositories.remove(at: index)
        closed.append(store.id)
        store.stopWatching()
        store.cancelPendingMerge()
        finishing.removeAll { !$0.isBusy }
        if store.isBusy { finishing.append(store) }
        saveOpenRepositories()
        if selectedID == store.id {
            selectedID = repositories.isEmpty ? nil : repositories[min(index, repositories.count - 1)].id
        }
    }

    func reopenClosed() {
        guard let last = closed.popLast() else { return }
        Task { await open(last) }
    }

    /// Looks for news in every open repository. The first look only learns the current state.
    func watchForges(every minutes: Int) async {
        guard minutes > 0 else { return }
        var known: [URL: ForgeWatch] = [:]
        while !Task.isCancelled {
            for store in repositories {
                // A tab that has not been shown yet does not know its remotes.
                if !store.hasLoaded { await store.refresh(reportingErrors: false) }
                guard let forge = store.forge, let name = store.forgeRemote?.repository.path,
                      let user = try? await forge.currentUser(), let now = try? await ForgeWatch(forge, user: user, after: known[store.id]) else { continue }
                if let old = known[store.id] {
                    for event in now.events(since: old, repository: name) { await Notifier.send(event, folder: store.id) }
                }
                known[store.id] = now
            }
            try? await Task.sleep(for: .seconds(minutes * 60))
        }
    }

    func closeSelected() {
        if let selected { close(selected) }
    }

    func removeRecent(_ path: String) { setRecents(recents.filter { $0 != path }) }

    private func setRecents(_ paths: [String]) {
        recents = Array(paths.prefix(12))
        defaults.set(recents, forKey: Self.recentsKey)
        let known = Set(recents + groups.flatMap(\.paths))
        lastOpened = lastOpened.filter { known.contains($0.key) }
        defaults.set(lastOpened, forKey: Self.lastOpenedKey)
    }

    /// Asks the remotes of each one for new commits. The branches and the files of the user stay as they are.
    func fetchAll(_ paths: [String]) async {
        var pending = paths.filter { !fetching.contains($0) && FileManager.default.fileExists(atPath: $0) }[...]
        fetching.formUnion(pending)
        let trust = trust
        // With a tab of its own, two fetches at once would stumble over each other.
        let stores = Dictionary(repositories.map { ($0.id.path, $0) }) { first, _ in first }
        await withTaskGroup(of: (String, String?).self) { group in
            func next() {
                guard let path = pending.popFirst() else { return }
                let store = stores[path]
                group.addTask {
                    // As with the status: nothing runs in one the user has not accepted.
                    guard await trust.alreadyAllows(path) else { return (path, tr("Ábrelo antes una vez para confirmar que confías en él.")) }
                    do {
                        if let store { try await store.fetchQuietly() } else {
                            try await GitClient(root: URL(fileURLWithPath: path, isDirectory: true)).fetch()
                        }
                        return (path, nil)
                    } catch { return (path, error.localizedDescription) }
                }
            }
            for _ in 0..<4 { next() }
            for await (path, failure) in group {
                fetching.remove(path)
                fetchFailures[path] = failure
                if let summary = await trust.alreadyAllows(path) ? await RepositorySummary.read(path) : nil { summaries[path] = summary }
                next()
            }
        }
    }

    /// Reads a few at a time, and shows each one as soon as it is known.
    func readSummaries() async {
        var pending = Set(recents + groups.flatMap(\.paths)).sorted()[...]
        let trust = trust
        await withTaskGroup(of: (String, RepositorySummary?).self) { group in
            func next() {
                guard let path = pending.popFirst() else { return }
                group.addTask {
                    // Asking git for the status may run what the repository says, so never in one the user has not accepted.
                    (path, await trust.alreadyAllows(path) ? await RepositorySummary.read(path) : nil)
                }
            }
            for _ in 0..<4 { next() }
            for await (path, summary) in group {
                guard !Task.isCancelled else { return }
                if summaries[path] != summary { summaries[path] = summary }
                next()
            }
        }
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
