import Foundation

struct GitError: LocalizedError {
    let command: String
    let message: String
    var errorDescription: String? { message }
}

/// Runs the system `git` executable. Never touches a terminal, so credentials
/// must come from a credential helper or the SSH agent.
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
    ]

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

    private final class Output: @unchecked Sendable {
        var data = Data()
    }

    /// Lets a cancelled task terminate the process, whichever of the two happens first.
    private final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        var isCancelled: Bool { lock.withLock { cancelled } }

        func start(_ process: Process) throws {
            try lock.withLock {
                if cancelled { throw CancellationError() }
                try process.run()
                self.process = process
            }
        }

        func cancel() {
            lock.withLock {
                cancelled = true
                // SIGTERM lets git remove its lock files and partial clones.
                if let process, process.isRunning { process.terminate() }
            }
        }
    }

    @discardableResult
    static func run(
        _ arguments: [String],
        in directory: URL,
        input: Data? = nil,
        acceptedCodes: Set<Int32> = [0],
        extraEnvironment: [String: String] = [:],
        onProgress: (@Sendable (String) -> Void)? = nil,
        tool: URL? = nil
    ) async throws -> Data {
        let cancellation = Cancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        try runBlocking(arguments, in: directory, input: input, acceptedCodes: acceptedCodes,
                                        extraEnvironment: extraEnvironment, onProgress: onProgress, tool: tool,
                                        cancellation: cancellation)
                    })
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private static func runBlocking(
        _ arguments: [String],
        in directory: URL,
        input: Data?,
        acceptedCodes: Set<Int32>,
        extraEnvironment: [String: String],
        onProgress: (@Sendable (String) -> Void)?,
        tool: URL?,
        cancellation: Cancellation
    ) throws -> Data {
        let process = Process()
        process.executableURL = tool ?? executable
        // File names may contain glob characters. Only for commands that take paths: git exports this
        // option to its children, and `stash --include-untracked` relies on pathspec magic internally.
        let pathOptions = arguments.contains("--") ? ["--literal-pathspecs"] : []
        process.arguments = tool == nil ? baseArguments + pathOptions + arguments : arguments
        process.currentDirectoryURL = directory
        process.environment = environment.merging(extraEnvironment) { $1 }

        let stdout = Pipe(), stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        let stdin = input.map { _ in Pipe() }
        process.standardInput = stdin ?? FileHandle.nullDevice

        try cancellation.start(process)

        // Drain every pipe concurrently: a full pipe buffer would deadlock git.
        let group = DispatchGroup()
        let errorOutput = Output()
        let errorHandle = stderr.fileHandleForReading
        DispatchQueue.global().async(group: group) {
            while case let chunk = errorHandle.availableData, !chunk.isEmpty {
                errorOutput.data += chunk
                if let onProgress, let line = lastLine(chunk) { onProgress(line) }
            }
        }
        if let input, let handle = stdin?.fileHandleForWriting {
            // If git exits early, get EPIPE instead of a SIGPIPE that kills the app.
            _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
            DispatchQueue.global().async(group: group) {
                try? handle.write(contentsOf: input)
                try? handle.close()
            }
        }
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        process.waitUntilExit()

        if cancellation.isCancelled { throw CancellationError() }
        guard acceptedCodes.contains(process.terminationStatus) else {
            let details = [errorOutput.data, output]
                .map(withoutProgress)
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            throw GitError(
                command: (tool?.lastPathComponent ?? "git") + " " + arguments.joined(separator: " "),
                message: details.isEmpty ? tr("git terminó con código \(process.terminationStatus)") : details
            )
        }
        return output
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
