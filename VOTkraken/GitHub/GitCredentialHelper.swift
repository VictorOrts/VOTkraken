import Foundation
import Synchronization

/// Lets git use the session of the app for github.com or gitlab.com when the Mac has no other credentials for it.
/// Git asks this same program, which reads the keychain: the token is never in arguments, variables or files.
/// Like `gh auth token`, it answers to any program of the same user. That is not a barrier it could hold: such a program
/// can also choose which git the app runs.
enum GitCredentialHelper {
    static let flag = "--git-credential"
    private static let commands: Set<String> = ["fetch", "pull", "push", "clone", "submodule", "lfs"]

    /// What git reads from a credential helper. Only for servers where the app signs in, over HTTPS, and only to `get`: git's other requests are ignored.
    static func answer(to operation: String?, _ input: String, token: (String) -> String?) -> String {
        let fields = input.split(separator: "\n")
        guard operation == "get", fields.contains("protocol=https"), let service = ForgeLogin.Service.all.first(where: { fields.contains("host=\($0.host)") }),
              let token = token(service.host) else { return "" }
        return "username=\(service.gitUser)\npassword=\(token)\n"
    }

    /// Runs instead of the app when git calls. Returns false when this is a normal launch.
    static func runIfAsked() -> Bool {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: flag) else { return false }
        let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
        let operation = arguments.dropFirst(index + 1).first
        FileHandle.standardOutput.write(Data(answer(to: operation, input) { TokenStore.read($0) }.utf8))
        return true
    }

    /// Options for git before a command that may need the network. Empty when the user's own credentials work, which go first.
    static func options(for arguments: [String], in directory: URL) async -> [String] {
        // `look` asks for the user's own credentials: with these options, the app would answer and pass for them.
        if arguments.first == "credential" { return [] }
        // Any command may ask for missing contents in a repository downloaded on demand.
        guard let command = arguments.first, commands.contains(command) else { return known.withLock { $0 } }
        let found = await look(in: directory)
        known.withLock { $0 = found }
        return found
    }

    /// What the last command that used the network needed.
    static let known = Mutex<[String]>([])

    /// For a repository downloaded on demand, before its first command that uses the network.
    static func prepare(in directory: URL) async {
        let found = await look(in: directory)
        known.withLock { $0 = found }
    }

    private static func look(in directory: URL) async -> [String] {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil,
              let program = Bundle.main.executablePath else { return [] }
        var found: [String] = []
        for host in ForgeLogin.Service.all.map(\.host) where TokenStore.exists(host) {
            let own = try? await GitRunner.run(["credential", "fill"], in: directory, input: Data("protocol=https\nhost=\(host)\n\n".utf8),
                                               extraEnvironment: ["GIT_ASKPASS": "", "GCM_INTERACTIVE": "never"])
            guard own == nil else { continue }
            // Renewed here, because each refresh token works only once and the helper runs apart.
            _ = try? await ForgeAccount.at(host)?.token()
            found += options(program: program, host: host)
        }
        return found
    }

    /// The empty one drops the other helpers, so that none of them keeps a copy of the token.
    static func options(program: String, host: String) -> [String] {
        let quoted = "'" + program.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return ["-c", "credential.https://\(host).helper=", "-c", "credential.https://\(host).helper=!\(quoted) \(flag)"]
    }
}
