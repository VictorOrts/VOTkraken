import AppKit

/// Finds out whether git can run, and installs it when it cannot.
enum GitSetup {
    /// Where the real git behind Apple's `/usr/bin/git` lives. The one in `/usr/bin` always exists,
    /// but without these it only opens a system dialog.
    static let appleTools = [
        "/var/db/xcode_select_link/usr/bin/git",
        "/Library/Developer/CommandLineTools/usr/bin/git",
        "/Applications/Xcode.app/Contents/Developer/usr/bin/git",
    ]

    static func isReady(git: String = GitRunner.executable.path,
                        isExecutable: (String) -> Bool = FileManager.default.isExecutableFile) -> Bool {
        git == "/usr/bin/git" ? appleTools.contains(where: isExecutable) : isExecutable(git)
    }

    static func homebrew(isExecutable: (String) -> Bool = FileManager.default.isExecutableFile) -> URL? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first(where: isExecutable).map { URL(fileURLWithPath: $0) }
    }

    /// Homebrew needs no password to install a formula.
    static func install(with homebrew: URL, onProgress: @escaping @Sendable (String) -> Void) async throws {
        // Homebrew reports on the standard output; the runner reads progress from the other one.
        try await GitRunner.run(["-c", "exec \"$0\" install git 1>&2", homebrew.path], in: FileManager.default.homeDirectoryForCurrentUser,
                                extraEnvironment: ["NONINTERACTIVE": "1", "HOMEBREW_NO_ENV_HINTS": "1"],
                                onProgress: onProgress, tool: URL(fileURLWithPath: "/bin/sh"))
    }

    /// The official installer asks for the Mac's password, so it runs in Terminal, where the user sees it.
    static let homebrewScript = """
    #!/bin/bash
    set -e
    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
    for brew in /opt/homebrew/bin/brew /usr/local/bin/brew; do
      if [ -x "$brew" ]; then "$brew" install git; break; fi
    done

    """

    @MainActor static func installHomebrewInTerminal() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("votkraken-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = folder.appendingPathComponent("Instalar Homebrew y git.command")
        try Data(homebrewScript.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        NSWorkspace.shared.open([file], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    /// Opens the system's own dialog.
    static func installAppleTools() async throws {
        try await GitRunner.run(["--install"], in: FileManager.default.homeDirectoryForCurrentUser, tool: URL(fileURLWithPath: "/usr/bin/xcode-select"))
    }
}
