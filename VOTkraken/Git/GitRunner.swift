import Foundation

struct GitError: LocalizedError {
    let command: String
    let message: String
    var errorDescription: String? { message }
}

/// Runs the system `git` executable. Never touches a terminal, so credentials
/// must come from a credential helper (see `GitCredentialHelper`) or the SSH agent.
enum GitRunner {
    static let executablePathKey = "gitExecutablePath"

    /// Looked up every time: git may be installed while the app is open.
    static var defaultExecutablePath: String {
        let candidates = ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/git"
    }

    /// The path from Settings when it is usable, otherwise the first git found.
    static var executable: URL {
        if let custom = UserDefaults.standard.string(forKey: executablePathKey),
           FileManager.default.isExecutableFile(atPath: custom) {
            return URL(fileURLWithPath: custom)
        }
        return URL(fileURLWithPath: defaultExecutablePath)
    }

    // `tool` runs another program with the same handling of pipes, cancellation and errors.

    /// Neutralises user configuration that would change machine-readable output.
    private static let baseArguments = [
        "-c", "color.ui=false",
        "-c", "core.quotePath=false",
        "-c", "log.showSignature=false",
        // Without it the first commit has no files.
        "-c", "log.showRoot=true",
    ]

    static let remembersResolutionsKey = "remembersResolutions"

    /// Git keeps how each conflict was resolved and writes it again when the same one comes back. Until the user chooses, git's own settings decide.
    static func resolutionArguments(_ defaults: UserDefaults = .standard) -> [String] {
        guard defaults.object(forKey: remembersResolutionsKey) != nil else { return [] }
        return ["-c", "rerere.enabled=\(defaults.bool(forKey: remembersResolutionsKey))"]
    }

    private static let environment: [String: String] = {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        env["LC_ALL"] = "en_US.UTF-8"
        env["LANGUAGE"] = "en"
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["GIT_EDITOR"] = "true"
        env["GIT_PAGER"] = "cat"
        // Inherited when launched from a git hook; would redirect every command.
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"] { env[key] = nil }
        return env
    }()

    /// Each program takes several of the 256 files an app may have open.
    private static let gate = Gate(16)

    /// Commands that report progress may last long or wait for the user, so they never hold up the others.
    /// With `outputLimit`, stops the program there and returns what it had written.
    @discardableResult
    static func run(
        _ arguments: [String],
        in directory: URL,
        input: Data? = nil,
        acceptedCodes: Set<Int32> = [0],
        extraEnvironment: [String: String] = [:],
        outputLimit: Int? = nil,
        onProgress: (@Sendable (String) -> Void)? = nil,
        tool: URL? = nil
    ) async throws -> Data {
        let credentials = tool == nil ? await GitCredentialHelper.options(for: arguments, in: directory) : []
        if onProgress == nil { try await gate.enter() }
        defer { if onProgress == nil { gate.leave() } }

        let process = Process()
        process.executableURL = tool ?? executable
        // File names may contain glob characters. Only for commands that take paths: git exports this
        // option to its children, and `stash --include-untracked` relies on pathspec magic internally.
        let takesPaths = arguments.contains("--") || arguments.contains("--pathspec-file-nul") && arguments.first != "stash"
        process.arguments = tool == nil ? baseArguments + resolutionArguments() + credentials + (takesPaths ? ["--literal-pathspecs"] : []) + arguments : arguments
        process.currentDirectoryURL = directory
        process.environment = environment.merging(extraEnvironment) { $1 }

        let run = ProcessRun(process, input: input, outputLimit: outputLimit, onErrorOutput: onProgress.map { report in
            { @Sendable chunk in if let line = lastLine(chunk) { report(line) } }
        })
        let result = try await run.result()
        if let outputLimit, result.output.count >= outputLimit { return result.output.prefix(outputLimit) }
        guard acceptedCodes.contains(result.status) else {
            let details = [result.errors, result.output]
                .map(withoutProgress)
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            throw GitError(
                command: (tool?.lastPathComponent ?? "git") + " " + arguments.joined(separator: " "),
                message: details.isEmpty ? tr("git terminó con código \(result.status)") : details
            )
        }
        return result.output
    }

    private static func lastLine(_ chunk: Data) -> String? {
        String(decoding: chunk, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .last { !$0.allSatisfy(\.isWhitespace) }
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// Progress meters rewrite their line with "\r"; keep them out of error messages.
    private static func withoutProgress(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .filter { $0.firstMatch(of: /:\s+\d+% \(\d+\/\d+\)/) == nil }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension Data {
    /// Splits on a raw byte. `String.split` works on graphemes and would treat "\r\n" as one character.
    func fields(separatedBy byte: UInt8) -> [String] {
        split(separator: byte, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }

    var trimmedString: String {
        String(decoding: self, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
