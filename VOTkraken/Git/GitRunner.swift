import Foundation

struct GitError: LocalizedError {
    let command: String
    let message: String
    var errorDescription: String? { message }
}

/// Runs the system `git` executable. Never touches a terminal, so credentials
/// must come from a credential helper or the SSH agent.
enum GitRunner {
    static let executable: URL = {
        let candidates = ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git"]
        let path = candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
        return URL(fileURLWithPath: path ?? "/usr/bin/git")
    }()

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

    @discardableResult
    static func run(
        _ arguments: [String],
        in directory: URL,
        input: Data? = nil,
        acceptedCodes: Set<Int32> = [0]
    ) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    try runBlocking(arguments, in: directory, input: input, acceptedCodes: acceptedCodes)
                })
            }
        }
    }

    private static func runBlocking(
        _ arguments: [String],
        in directory: URL,
        input: Data?,
        acceptedCodes: Set<Int32>
    ) throws -> Data {
        let process = Process()
        process.executableURL = executable
        // File names may contain glob characters. Only for commands that take paths: git exports this
        // option to its children, and `stash --include-untracked` relies on pathspec magic internally.
        let pathOptions = arguments.contains("--") ? ["--literal-pathspecs"] : []
        process.arguments = baseArguments + pathOptions + arguments
        process.currentDirectoryURL = directory
        process.environment = environment

        let stdout = Pipe(), stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        let stdin = input.map { _ in Pipe() }
        process.standardInput = stdin ?? FileHandle.nullDevice

        try process.run()

        // Drain every pipe concurrently: a full pipe buffer would deadlock git.
        let group = DispatchGroup()
        let errorOutput = Output()
        let errorHandle = stderr.fileHandleForReading
        DispatchQueue.global().async(group: group) {
            errorOutput.data = errorHandle.readDataToEndOfFile()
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

        guard acceptedCodes.contains(process.terminationStatus) else {
            let details = [errorOutput.data, output]
                .map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            throw GitError(
                command: "git " + arguments.joined(separator: " "),
                message: details.isEmpty ? "git terminó con código \(process.terminationStatus)" : details
            )
        }
        return output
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
