import Foundation

/// Signs in to github.com with the device flow: the app shows a code and the user types it on GitHub's website.
/// It needs no client secret, so nothing in the app has to stay hidden.
struct GitHubLogin: Sendable {
    /// Public identifier of the OAuth app registered on GitHub. Empty hides the sign-in button.
    static let registeredClientID = "Ov23lipEka20W3vjjljp"

    struct DeviceCode: Decodable, Sendable, Equatable {
        let deviceCode: String
        let userCode: String
        let verificationUri: URL
        let expiresIn: Int
        let interval: Int
    }

    struct Failure: LocalizedError, Equatable {
        let code: String
        var details: String?
        var errorDescription: String? {
            switch code {
            case "expired_token": tr("El código ha caducado. Inicia sesión otra vez.")
            case "access_denied": tr("Has cancelado el inicio de sesión en GitHub.")
            case "device_flow_disabled": tr("La app OAuth no tiene activado «Enable Device Flow» en GitHub.")
            case "incorrect_client_credentials", "Not Found": tr("GitHub no reconoce el Client ID de la app.")
            default: tr("GitHub no pudo iniciar la sesión: \(details ?? code)")
            }
        }
    }

    var clientID = registeredClientID
    var session = URLSession.shared
    /// Tests skip the wait.
    var sleep: @Sendable (Int) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }

    func start() async throws -> DeviceCode {
        // `repo` covers private repositories, pull requests, issues and checks.
        let code: DeviceCode = try await post("device/code", ["scope": "repo"])
        guard code.verificationUri.scheme == "https", code.verificationUri.host() == "github.com" else {
            throw Failure(code: "verification_uri")
        }
        return code
    }

    /// Asks GitHub until the user accepts, cancels or lets the code expire.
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
        throw Failure(code: "expired_token")
    }

    func renew(_ refreshToken: String) async throws -> Credential {
        try await token(["grant_type": "refresh_token", "refresh_token": refreshToken])
    }

    private func token(_ fields: [String: String]) async throws -> Credential {
        struct Response: Decodable { let accessToken: String; let refreshToken: String?; let expiresIn: Int? }
        let response: Response = try await post("oauth/access_token", fields)
        return Credential(token: response.accessToken, refreshToken: response.refreshToken,
                          expires: response.expiresIn.map { Date.now.addingTimeInterval(TimeInterval($0)) })
    }

    private struct Problem: Decodable { let error: String; let errorDescription: String? }

    private func post<T: Decodable>(_ path: String, _ fields: [String: String]) async throws -> T {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        var request = URLRequest(url: URL(string: "https://github.com/login/\(path)")!, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(fields.merging(["client_id": clientID]) { $1 }
            .map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&").utf8)
        let (data, response) = try await session.data(for: request)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        // Errors arrive with status 200.
        if let problem = try? decoder.decode(Problem.self, from: data) {
            throw Failure(code: problem.error, details: problem.errorDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Failure(code: "HTTP \(status)") }
        return try decoder.decode(T.self, from: data)
    }
}

/// Renews a session before it expires. An actor, so that simultaneous requests share one renewal:
/// GitHub accepts each refresh token only once.
actor GitHubAccount {
    static let shared = GitHubAccount()

    private let login: GitHubLogin
    private let read: @Sendable () -> Credential?
    private let save: @Sendable (Credential) -> Void
    private var renewal: Task<Credential, any Error>?

    init(login: GitHubLogin = GitHubLogin(),
         read: @escaping @Sendable () -> Credential? = { TokenStore.credential("github.com") },
         save: @escaping @Sendable (Credential) -> Void = { TokenStore.save($0, for: "github.com") }) {
        (self.login, self.read, self.save) = (login, read, save)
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
            } catch is GitHubLogin.Failure {
                throw ForgeError(kind: .gitHub, status: 401, message: "")
            }
        }
        renewal = task
        defer { renewal = nil }
        return try await task.value.token
    }
}
