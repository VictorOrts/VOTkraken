import Foundation
import Testing
@testable import VOTkraken

struct GitCredentialHelperTests {
    @Test func answersOnlyForGitHub() {
        func answer(_ operation: String?, _ input: String) -> String { GitCredentialHelper.answer(to: operation, input) { "secreto" } }
        #expect(answer("get", "protocol=https\nhost=github.com\n") == "username=x-access-token\npassword=secreto\n")
        #expect(answer("get", "protocol=https\nhost=github.com.evil.com\n").isEmpty)
        #expect(answer("get", "protocol=http\nhost=github.com\n").isEmpty)
        #expect(answer("store", "protocol=https\nhost=github.com\n").isEmpty)
        #expect(GitCredentialHelper.answer(to: "get", "protocol=https\nhost=github.com\n") { nil }.isEmpty)
    }

    /// Git runs a program with a difficult path and uses its answer, ignoring the user's other helpers.
    @Test func gitUnderstandsTheOptions() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("l'app \(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let program = folder.appendingPathComponent("ayudante")
        try Data("#!/bin/sh\n[ \"$1 $2\" = '--git-credential get' ] && echo username=ana && echo password=clave\n".utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        let output = try await GitRunner.run(GitCredentialHelper.options(program: program.path) + ["credential", "fill"], in: folder,
                                             input: Data("protocol=https\nhost=github.com\n\n".utf8)).trimmedString
        #expect(output.contains("username=ana") && output.contains("password=clave"))
    }

    /// The app itself, called as git does, answers and leaves without opening a window.
    @Test(.timeLimit(.minutes(1))) func theAppAnswersAndLeaves() async throws {
        let output = try await GitRunner.run([GitCredentialHelper.flag, "get"], in: FileManager.default.temporaryDirectory,
                                             input: Data("protocol=https\nhost=example.com\n\n".utf8), tool: Bundle.main.executableURL)
        #expect(output.isEmpty)
    }
}

/// Answers in order and never reaches GitHub.
private final class LoginStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answers: [String] = []
    nonisolated(unsafe) static var bodies: [String] = []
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
        Self.authorizations.append(request.value(forHTTPHeaderField: "Authorization"))
        let answer = Self.answers.isEmpty ? "{}" : Self.answers.removeFirst()
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    static func session(_ answers: String...) -> URLSession {
        (self.answers, bodies, authorizations) = (answers, [], [])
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

@Suite(.serialized) struct GitHubLoginTests {
    private let code = GitHubLogin.DeviceCode(deviceCode: "d", userCode: "WDJB-MJHT", verificationUri: URL(string: "https://github.com/login/device")!,
                                              expiresIn: 900, interval: 5)

    @Test func waitsUntilTheUserAccepts() async throws {
        let session = LoginStub.session(
            #"{"device_code":"d","user_code":"WDJB-MJHT","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}"#,
            #"{"error":"authorization_pending"}"#, #"{"error":"slow_down","interval":10}"#,
            #"{"access_token":"a","token_type":"bearer","scope":"repo","expires_in":28800,"refresh_token":"r","refresh_token_expires_in":1}"#)
        let waits = Box([Int]())
        let login = GitHubLogin(clientID: "id", session: session, sleep: { waits.value.append($0) })
        let received = try await login.start()
        #expect(received == code)
        let credential = try await login.wait(for: received)
        #expect(credential.token == "a" && credential.refreshToken == "r" && !credential.needsRenewal)
        #expect(waits.value == [5, 5, 10])
        #expect(Set(LoginStub.bodies[0].split(separator: "&")) == ["client_id=id", "scope=repo"])
        #expect(LoginStub.bodies[1].contains("grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code"))
    }

    @Test func stopsWhenTheUserCancelsOrTheCodeExpires() async {
        let denied = GitHubLogin(clientID: "id", session: LoginStub.session(#"{"error":"access_denied"}"#), sleep: { _ in })
        await #expect(throws: GitHubLogin.Failure(code: "access_denied")) { try await denied.wait(for: code) }
        let pending = #"{"error":"authorization_pending"}"#
        let slow = GitHubLogin(clientID: "id", session: LoginStub.session(pending, pending), sleep: { _ in })
        let short = GitHubLogin.DeviceCode(deviceCode: "d", userCode: "x", verificationUri: code.verificationUri, expiresIn: 10, interval: 5)
        await #expect(throws: GitHubLogin.Failure(code: "expired_token")) { try await slow.wait(for: short) }
    }

    @Test func rejectsAnotherAddress() async {
        let login = GitHubLogin(clientID: "id", session: LoginStub.session(
            #"{"device_code":"d","user_code":"x","verification_uri":"https://example.com/","expires_in":900,"interval":5}"#))
        await #expect(throws: GitHubLogin.Failure.self) { try await login.start() }
    }

    @Test func renewsOnceForSimultaneousRequests() async throws {
        let session = LoginStub.session(#"{"access_token":"new","expires_in":28800,"refresh_token":"r2"}"#)
        let stored = Box<Credential?>(Credential(token: "old", refreshToken: "r1", expires: .now))
        let account = GitHubAccount(login: GitHubLogin(clientID: "id", session: session), read: { stored.value }, save: { stored.value = $0 })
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
        let login = GitHubLogin(clientID: "id", session: LoginStub.session(#"{"error":"bad_refresh_token"}"#))
        let account = GitHubAccount(login: login, read: { stored.value }, save: { stored.value = $0 })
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
