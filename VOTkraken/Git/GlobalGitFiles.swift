import Foundation

/// The two files that apply to every repository of the user.
struct GlobalGitFiles: Equatable, Sendable {
    let config: URL
    let ignore: URL

    /// `excludesFile` is the value of `core.excludesFile`, with `~` already expanded by git.
    init(excludesFile: String?, environment: [String: String] = ProcessInfo.processInfo.environment,
         home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        func variable(_ name: String) -> URL? {
            environment[name].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        }
        let folder = (variable("XDG_CONFIG_HOME") ?? home.appendingPathComponent(".config")).appendingPathComponent("git")
        let classic = home.appendingPathComponent(".gitconfig"), modern = folder.appendingPathComponent("config")
        // The file `git config --global` writes to.
        let exists = { FileManager.default.fileExists(atPath: $0) }
        config = variable("GIT_CONFIG_GLOBAL") ?? (!exists(classic.path) && exists(modern.path) ? modern : classic)
        ignore = excludesFile.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, relativeTo: home).absoluteURL }
            ?? folder.appendingPathComponent("ignore")
    }

    static func load() async -> GlobalGitFiles {
        // Code 1 means that the option is not set.
        let value = try? await GitRunner.run(["config", "--global", "--includes", "--type=path", "--get", "core.excludesFile"],
                                             in: FileManager.default.temporaryDirectory, acceptedCodes: [0, 1])
        return GlobalGitFiles(excludesFile: value?.trimmedString)
    }

    /// Creates an empty file when there is none. Never touches an existing one.
    static func createIfMissing(_ url: URL) throws {
        guard !FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: url, options: .withoutOverwriting)
    }
}
