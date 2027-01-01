import Foundation
import Testing
@testable import VOTkraken

struct GitCredentialHelperTests {
    @Test func answersOnlyForKnownServers() {
        func answer(_ operation: String?, _ input: String) -> String { GitCredentialHelper.answer(to: operation, input) { "secreto de \($0)" } }
        #expect(answer("get", "protocol=https\nhost=github.com\n") == "username=x-access-token\npassword=secreto de github.com\n")
        #expect(answer("get", "protocol=https\nhost=gitlab.com\n") == "username=oauth2\npassword=secreto de gitlab.com\n")
        #expect(answer("get", "protocol=https\nhost=github.com.evil.com\n").isEmpty)
        #expect(answer("get", "protocol=http\nhost=github.com\n").isEmpty)
        #expect(answer("store", "protocol=https\nhost=github.com\n").isEmpty)
        #expect(GitCredentialHelper.answer(to: "get", "protocol=https\nhost=github.com\n") { _ in nil }.isEmpty)
    }

    @Test func lendsTypedTokensToo() {
        let servers: [(host: String, kind: ForgeKind)] = ForgeHost.known + [("git.example.com:8443", .gitHub), ("lab.example.com", .gitLab)]
        func answer(_ host: String, _ token: String) -> String {
            GitCredentialHelper.answer(to: "get", "protocol=https\nhost=\(host)\nusername=ana\n", servers: servers) { _ in token }
        }
        // Of a person, with the email in front, and of a repository.
        #expect(answer("bitbucket.org", "a@example.com:se:creto") == "username=x-bitbucket-api-token-auth\npassword=se:creto\n")
        #expect(answer("bitbucket.org", "secreto") == "username=x-token-auth\npassword=secreto\n")
        #expect(answer("git.example.com:8443", "secreto") == "username=x-access-token\npassword=secreto\n")
        #expect(answer("lab.example.com", "secreto") == "username=oauth2\npassword=secreto\n")
        // Another port is another server.
        #expect(answer("git.example.com", "secreto").isEmpty)
        #expect(answer("github.com", "secreto\nhost=otro.com").isEmpty && answer("github.com", "").isEmpty)
    }

    /// Bitbucket puts the name of the user in the addresses it gives; the one of the token has to win.
    @Test func theUserOfTheAnswerReplacesTheOneInTheAddress() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("vot \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appendingPathComponent("ayudante")
        try Data("#!/bin/sh\necho username=x-token-auth; echo password=clave\n".utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        let output = try await GitRunner.run(GitCredentialHelper.options(program: program.path, host: "bitbucket.org") + ["credential", "fill"], in: folder,
                                             input: Data("url=https://ana@bitbucket.org/o/r.git\n\n".utf8)).trimmedString
        #expect(output.contains("username=x-token-auth") && output.contains("password=clave"))
    }

    /// Git runs a program with a difficult path and uses its answer, ignoring the user's other helpers.
    @Test func gitUnderstandsTheOptions() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("l'app \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appendingPathComponent("ayudante")
        try Data("#!/bin/sh\n[ \"$1 $2\" = '--git-credential get' ] && echo username=ana && echo password=clave\n".utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        let output = try await GitRunner.run(GitCredentialHelper.options(program: program.path, host: "gitlab.com") + ["credential", "fill"], in: folder,
                                             input: Data("protocol=https\nhost=gitlab.com\n\n".utf8)).trimmedString
        #expect(output.contains("username=ana") && output.contains("password=clave"))
    }

    /// Otherwise the app would take its own answer for the user's, and every other push would go without credentials.
    @Test func looksForTheUsersCredentialsWithoutItsOwn() async {
        let options = GitCredentialHelper.options(program: "/usr/bin/false", host: "example.com")
        let before = GitCredentialHelper.known.withLock { known in defer { known = options }; return known }
        defer { GitCredentialHelper.known.withLock { $0 = before } }
        let folder = FileManager.default.temporaryDirectory
        #expect(await GitCredentialHelper.options(for: ["credential", "fill"], in: folder).isEmpty)
    }

    /// The app itself, called as git does, answers and leaves without opening a window.
    @Test(.timeLimit(.minutes(1))) func theAppAnswersAndLeaves() async throws {
        let output = try await GitRunner.run([GitCredentialHelper.flag, "get"], in: FileManager.default.temporaryDirectory,
                                             input: Data("protocol=https\nhost=example.com\n\n".utf8), tool: Bundle.main.executableURL)
        #expect(output.isEmpty)
    }
}

/// Answers in order and never reaches the server.
private final class LoginStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answers: [String] = []
    nonisolated(unsafe) static var bodies: [String] = []
    nonisolated(unsafe) static var addresses: [String] = []
    nonisolated(unsafe) static var authorizations: [String?] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body += buffer[..<count] }
        }
        Self.bodies.append(String(decoding: body, as: UTF8.self))
        Self.addresses.append(request.url!.absoluteString)
        Self.authorizations.append(request.value(forHTTPHeaderField: "Authorization"))
        let answer = Self.answers.isEmpty ? "{}" : Self.answers.removeFirst()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    static func session(_ answers: String...) -> URLSession {
        (self.answers, bodies, addresses, authorizations) = (answers, [], [], [])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LoginStub.self]
        return URLSession(configuration: configuration)
    }
}

/// Stands in for the keychain and the clock.
private final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

@Suite(.serialized) struct ForgeLoginTests {
    private let code = ForgeLogin.DeviceCode(deviceCode: "d", userCode: "WDJB-MJHT", verificationUri: URL(string: "https://github.com/login/device")!,
                                              expiresIn: 900, interval: 5)

    @Test func waitsUntilTheUserAccepts() async throws {
        let session = LoginStub.session(
            #"{"device_code":"d","user_code":"WDJB-MJHT","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#,
            #"{"error":"authorization_pending"}"#, #"{"error":"slow_down","interval":10}"#,
            #"{"access_token":"a","token_type":"bearer","scope":"repo","expires_in":28800,"refresh_token":"r","refresh_token_expires_in":1}"#)
        let waits = Box([Int]())
        let login = ForgeLogin(service: .gitHub, session: session, sleep: { waits.value.append($0) })
        let received = try await login.start()
        #expect(received == code)
        let credential = try await login.wait(for: received)
        #expect(credential.token == "a" && credential.refreshToken == "r" && !credential.needsRenewal)
        #expect(waits.value == [5, 5, 10])
        #expect(Set(LoginStub.bodies[0].split(separator: "&")) == ["client_id=\(ForgeLogin.Service.gitHub.clientID)", "scope=repo"])
        #expect(LoginStub.bodies[1].contains("grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code"))
    }

    @Test func signsInToGitLab() async throws {
        let session = LoginStub.session(
            #"{"device_code":"d","user_code":"0A44L90H","verification_uri":"https://gitlab.com/oauth/device","verification_uri_complete":"https://gitlab.com/oauth/device?user_code=0A44L90H","expires_in":300,"interval":5}"#,
            #"{"error":"authorization_pending","error_description":"Pending"}"#,
            #"{"access_token":"a","token_type":"Bearer","expires_in":7200,"refresh_token":"r","scope":"api write_repository","created_at":1}"#)
        let login = ForgeLogin(service: .gitLab, session: session, sleep: { _ in })
        let credential = try await login.wait(for: try await login.start())
        #expect(credential.token == "a" && credential.refreshToken == "r" && !credential.needsRenewal)
        #expect(LoginStub.addresses == ["https://gitlab.com/oauth/authorize_device", "https://gitlab.com/oauth/token", "https://gitlab.com/oauth/token"])
        #expect(LoginStub.bodies[0].contains("scope=api%20write_repository"))
    }

    @Test func gitLabRejectsTheAddressOfAnotherServer() async {
        let login = ForgeLogin(service: .gitLab, session: LoginStub.session(
            #"{"device_code":"d","user_code":"x","verification_uri":"https://github.com/login/device","expires_in":300,"interval":5}"#))
        await #expect(throws: ForgeLogin.Failure(kind: .gitLab, code: "verification_uri")) { try await login.start() }
    }

    @Test func gitLabTakesTypedAndFreshTokens() async throws {
        let repository = try #require(ForgeRepository(address: "https://gitlab.com/o/r.git", custom: []))
        let user = #"{"id":1,"username":"ana"}"#
        #expect(try await repository.client(token: "typed", session: LoginStub.session(user)).currentUser() == "ana")
        #expect(LoginStub.authorizations == ["Bearer typed"])
        _ = try await repository.client(token: "old", session: LoginStub.session(user), freshToken: { "new" }).currentUser()
        #expect(LoginStub.authorizations == ["Bearer new"])
    }

    /// GitLab sends no address for its own jobs, only for the statuses of other systems.
    @Test func gitLabJobsCanBeRepeatedAndRead() async throws {
        let repository = try #require(ForgeRepository(address: "https://gitlab.com/g/s/r.git", custom: []))
        let pull = PullRequest(number: 8, title: "", body: nil, draft: false, htmlUrl: repository.webURL, updatedAt: .now, user: nil,
                               head: .init(ref: "tema", sha: "abc"), base: .init(ref: "main", sha: "def"), labels: [], state: "open")
        let statuses = """
            [{"id":50,"name":"falla","status":"failed","allow_failure":false,"target_url":null,
              "started_at":"2026-12-29T11:05:29.220Z","finished_at":"2026-12-29T11:05:43.740Z"},
             {"id":51,"name":"externo","status":"failed","allow_failure":false,"target_url":"https://ci.example.com/7"}]
            """
        let checks = try await repository.client(token: "t", session: LoginStub.session(statuses)).checks(for: pull)
        #expect(checks.map(\.jobID) == [50, nil] && checks.map(\.logID) == [50, nil])
        #expect(checks.map { $0.url?.absoluteString } == ["https://gitlab.com/g/s/r/-/jobs/50", "https://ci.example.com/7"])
    }

    @Test func gitLabLogsHaveNeitherTimesNorMarks() async throws {
        let repository = try #require(ForgeRepository(address: "https://gitlab.com/o/r.git", custom: []))
        let time = "2026-12-29T11:05:42.838590Z 0"
        let trace = "\(time)1O \u{1B}[31mrojo\u{1B}[0m\n\(time)1E aviso\n\(time)0O section_end:1798542343:paso\r\u{1B}[0K\n"
            + "\(time)0O+section_start:1798542343:limpieza\r\u{1B}[0K\n\(time)0O+\u{1B}[0K\u{1B}[36;1mLimpiando\u{1B}[0;m\nsin hora\n"
        let check = CheckRun(name: "falla", state: .failed, url: nil, logID: 50, jobID: 50)
        let log = try await repository.client(token: "t", session: LoginStub.session(trace)).log(of: check)
        #expect(log == "rojo\naviso\nLimpiando\nsin hora\n")
    }

    @Test func stopsWhenTheUserCancelsOrTheCodeExpires() async {
        let denied = ForgeLogin(service: .gitHub, session: LoginStub.session(#"{"error":"access_denied"}"#), sleep: { _ in })
        await #expect(throws: ForgeLogin.Failure(code: "access_denied")) { try await denied.wait(for: code) }
        let pending = #"{"error":"authorization_pending"}"#
        let slow = ForgeLogin(service: .gitHub, session: LoginStub.session(pending, pending), sleep: { _ in })
        let short = ForgeLogin.DeviceCode(deviceCode: "d", userCode: "x", verificationUri: code.verificationUri, expiresIn: 10, interval: 5)
        await #expect(throws: ForgeLogin.Failure(code: "expired_token")) { try await slow.wait(for: short) }
    }

    @Test func rejectsAnotherAddress() async {
        let login = ForgeLogin(service: .gitHub, session: LoginStub.session(
            #"{"device_code":"d","user_code":"x","verification_uri":"https://example.com/","expires_in":900,"interval":5}"#))
        await #expect(throws: ForgeLogin.Failure.self) { try await login.start() }
    }

    @Test func renewsOnceForSimultaneousRequests() async throws {
        let session = LoginStub.session(#"{"access_token":"new","expires_in":28800,"refresh_token":"r2"}"#)
        let stored = Box<Credential?>(Credential(token: "old", refreshToken: "r1", expires: .now))
        let account = ForgeAccount(login: ForgeLogin(service: .gitHub, session: session), read: { stored.value }, save: { stored.value = $0 })
        try await withThrowingTaskGroup(of: String?.self) { group in
            for _ in 0..<5 { group.addTask { try await account.token() } }
            for try await token in group { #expect(token == "new") }
        }
        #expect(LoginStub.bodies.count == 1)
        #expect(stored.value?.refreshToken == "r2")
    }

    @Test func expiredSessionAsksToSignInAgain() async {
        let old = Credential(token: "old", refreshToken: "r1", expires: .now)
        let stored = Box<Credential?>(old)
        let login = ForgeLogin(service: .gitHub, session: LoginStub.session(#"{"error":"bad_refresh_token"}"#))
        let account = ForgeAccount(login: login, read: { stored.value }, save: { stored.value = $0 })
        await #expect { try await account.token() } throws: { ($0 as? ForgeError)?.status == 401 }
        #expect(stored.value == old)
    }

    @Test func requestsUseTheFreshToken() async throws {
        let repository = try #require(ForgeRepository(address: "https://github.com/o/r.git", custom: []))
        let client = repository.client(token: "old", session: LoginStub.session(#"{"login":"ana"}"#), freshToken: { "new" })
        #expect(try await client.currentUser() == "ana")
        #expect(LoginStub.authorizations == ["Bearer new"])
    }
}
