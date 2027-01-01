import Foundation
import Synchronization

/// Lets git use the session or the token that the app has for a server when the Mac has no other credentials for it.
/// Git asks this same program, which reads the keychain: the token is never in arguments, variables or files.
/// Like `gh auth token`, it answers to any program of the same user. That is not a barrier it could hold: such a program
/// can also choose which git the app runs.
enum GitCredentialHelper {
    static let flag = "--git-credential"
    private static let commands: Set<String> = ["fetch", "pull", "push", "clone", "submodule", "lfs"]

    /// The servers the app knows, with their port if it is not the usual one.
    private static var servers: [(host: String, kind: ForgeKind)] { ForgeHost.known + ForgeHost.custom.map { ($0.host.lowercased(), $0.kind) } }

    /// What git reads from a credential helper. Only for servers the app knows, over HTTPS, and only to `get`: git's other requests are ignored.
    static func answer(to operation: String?, _ input: String, servers: [(host: String, kind: ForgeKind)] = servers, token: (String) -> String?) -> String {
        let fields = input.split(separator: "\n")
        guard operation == "get", fields.contains("protocol=https"), let server = servers.first(where: { fields.contains("host=\($0.host)") }),
              let token = token(server.host), let (user, password) = login(token, server.kind) else { return "" }
        return "username=\(user)\npassword=\(password)\n"
    }

    /// The user is a fixed name: what counts is the token.
    private static func login(_ token: String, _ kind: ForgeKind) -> (user: String, password: String)? {
        // Another line would be another field for git.
        guard !token.isEmpty, !token.contains(where: \.isNewline) else { return nil }
        switch kind {
        case .gitHub: return (ForgeLogin.Service.gitHub.gitUser, token)
        case .gitLab: return (ForgeLogin.Service.gitLab.gitUser, token)
        case .bitbucket:
            // "me@example.com:token" is of a person; without the email, of a repository.
            guard let colon = token.firstIndex(of: ":") else { return ("x-token-auth", token) }
            return ("x-bitbucket-api-token-auth", String(token[token.index(after: colon)...]))
        }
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
        for host in servers.map(\.host) where TokenStore.exists(host) {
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
