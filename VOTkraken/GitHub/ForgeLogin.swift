import Foundation

/// Signs in to github.com or gitlab.com with the device flow: the app shows a code and the user types it on the website.
/// It needs no client secret, so nothing in the app has to stay hidden.
struct ForgeLogin: Sendable {
    /// A server where this app is registered.
    struct Service: Sendable {
        let kind: ForgeKind
        let host: String
        /// Public identifier of the OAuth app registered there.
        let clientID: String
        let scope: String
        let codePath: String
        let tokenPath: String
        /// What git sends next to the token.
        let gitUser: String

        // `repo` covers private repositories, pull requests, issues and checks.
        static let gitHub = Service(kind: .gitHub, host: "github.com", clientID: "Ov23lipEka20W3vjjljp", scope: "repo",
                                    codePath: "login/device/code", tokenPath: "login/oauth/access_token", gitUser: "x-access-token")
        // `api` covers merge requests and issues; `write_repository`, git itself.
        static let gitLab = Service(kind: .gitLab, host: "gitlab.com",
                                    clientID: "177fb2ed6b0dc06ed49457d1140f480acccd9912fb5014e3bf3d025d1be7db44", scope: "api write_repository",
                                    codePath: "oauth/authorize_device", tokenPath: "oauth/token", gitUser: "oauth2")
        static let all = [gitHub, gitLab]

        static func at(_ host: String) -> Service? { all.first { $0.host == host } }
    }

    struct DeviceCode: Decodable, Sendable, Equatable {
        let deviceCode: String
        let userCode: String
        let verificationUri: URL
        let expiresIn: Int
        let interval: Int
    }

    struct Failure: LocalizedError, Equatable {
        var kind = ForgeKind.gitHub
        let code: String
        var details: String?
        var errorDescription: String? {
            let name = kind.rawValue
            return switch code {
            case "expired_token": tr("El código ha caducado. Inicia sesión otra vez.")
            case "access_denied": tr("Has cancelado el inicio de sesión en \(name).")
            case "device_flow_disabled": tr("La app OAuth no tiene activado «Enable Device Flow» en GitHub.")
            case "incorrect_client_credentials", "invalid_client", "Not Found": tr("\(name) no reconoce el Client ID de la app.")
            default: tr("\(name) no pudo iniciar la sesión: \(details ?? code)")
            }
        }
    }

    let service: Service
    var session = URLSession.shared
    /// Tests skip the wait.
    var sleep: @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    func start() async throws -> DeviceCode {
        let code: DeviceCode = try await post(service.codePath, ["scope": service.scope])
        guard code.verificationUri.scheme == "https", code.verificationUri.host() == service.host else {
            throw Failure(kind: service.kind, code: "verification_uri")
        }
        return code
    }

    /// Asks the server until the user accepts, cancels or lets the code expire.
    func wait(for code: DeviceCode) async throws -> Credential {
        var interval = max(code.interval, 1), waited = 0
        while waited < code.expiresIn {
            try await sleep(interval)
            waited += interval
            do {
                return try await token(["device_code": code.deviceCode, "grant_type": "urn:ietf:params:oauth:grant-type:device_code"])
            } catch let failure as Failure where failure.code == "authorization_pending" {
            } catch let failure as Failure where failure.code == "slow_down" {
                interval += 5
            } catch let error as URLError where error.code != .cancelled {
                // A network cut: the code is still valid.
            }
        }
        throw Failure(kind: service.kind, code: "expired_token")
    }

    func renew(_ refreshToken: String) async throws -> Credential {
        try await token(["grant_type": "refresh_token", "refresh_token": refreshToken])
    }

    private func token(_ fields: [String: String]) async throws -> Credential {
        struct Response: Decodable { let accessToken: String; let refreshToken: String?; let expiresIn: Int? }
        let response: Response = try await post(service.tokenPath, fields)
        return Credential(token: response.accessToken, refreshToken: response.refreshToken,
                          expires: response.expiresIn.map { Date.now.addingTimeInterval(TimeInterval($0)) })
    }

    private struct Problem: Decodable { let error: String; let errorDescription: String? }

    private func post<T: Decodable>(_ path: String, _ fields: [String: String]) async throws -> T {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        var request = URLRequest(url: URL(string: "https://\(service.host)/\(path)")!, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(fields.merging(["client_id": service.clientID]) { $1 }
            .map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&").utf8)
        let (data, response) = try await session.data(for: request)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        // GitHub sends errors with status 200; GitLab, with 400 or 401.
        if let problem = try? decoder.decode(Problem.self, from: data) {
            throw Failure(kind: service.kind, code: problem.error, details: problem.errorDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Failure(kind: service.kind, code: "HTTP \(status)") }
        return try decoder.decode(T.self, from: data)
    }
}

/// Renews a session before it expires. An actor, so that simultaneous requests share one renewal:
/// each refresh token works only once.
actor ForgeAccount {
    private static let all = Dictionary(uniqueKeysWithValues: ForgeLogin.Service.all.map { ($0.host, ForgeAccount(login: ForgeLogin(service: $0))) })

    /// The only one for that server, or `nil` where signing in is not possible.
    static func at(_ host: String) -> ForgeAccount? { all[host] }

    private let login: ForgeLogin
    private let read: @Sendable () -> Credential?
    private let save: @Sendable (Credential) -> Void
    private var renewal: Task<Credential, any Error>?

    init(login: ForgeLogin, read: @escaping @Sendable () -> Credential?, save: @escaping @Sendable (Credential) -> Void) {
        (self.login, self.read, self.save) = (login, read, save)
    }

    private init(login: ForgeLogin) {
        let host = login.service.host
        self.init(login: login, read: { TokenStore.credential(host) }, save: { TokenStore.save($0, for: host) })
    }

    func token() async throws -> String? {
        if let renewal { return try await renewal.value.token }
        guard let current = read() else { return nil }
        guard current.needsRenewal, let refreshToken = current.refreshToken else { return current.token }
        // Not a child task: cancelling one request must not lose the new refresh token.
        let task = Task { [login, read, save] in
            do {
                let new = try await login.renew(refreshToken)
                // The user may have signed out or changed the token in the meantime.
                if read() == current { save(new) }
                return new
            } catch let failure as ForgeLogin.Failure {
                // A server that is down says nothing about the session.
                let status = failure.code.dropping(prefix: "HTTP ").flatMap { Int($0) } ?? 401
                throw ForgeError(kind: login.service.kind, status: status >= 500 || status == 429 ? status : 401, message: tr("sin detalles"))
            }
        }
        renewal = task
        defer { renewal = nil }
        return try await task.value.token
    }
}
