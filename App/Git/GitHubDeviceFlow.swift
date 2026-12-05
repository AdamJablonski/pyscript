import Foundation

/// "Sign in with GitHub" using the OAuth device flow: the app shows a short code, the
/// user enters it at github.com/login/device, and the app receives a token.
/// https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/authorizing-oauth-apps#device-flow
///
/// It needs the client ID of a GitHub OAuth app with "Enable Device Flow" turned on. Client
/// IDs are public (there is no client secret in this flow). Cider ships without one: set
/// `GITHUB_CLIENT_ID` when building, or enter one in Settings → Git.
struct GitHubDeviceFlow: Sendable {
    struct DeviceCode: Decodable, Equatable, Sendable {
        let deviceCode: String
        let userCode: String
        let verificationURI: URL
        let expiresIn: Int
        let interval: Int

        enum CodingKeys: String, CodingKey {
            case deviceCode = "device_code", userCode = "user_code", verificationURI = "verification_uri"
            case expiresIn = "expires_in", interval
        }
    }

    struct User: Decodable, Equatable, Sendable {
        let login: String
        let id: Int
        let name: String?
        let email: String?

        /// GitHub's no-reply address, used as the commit email when the profile email is private.
        var noreplyEmail: String { "\(id)+\(login)@users.noreply.github.com" }
    }

    enum FlowError: LocalizedError, Equatable {
        case noClientID
        case expired
        case denied
        case server(String)

        var errorDescription: String? {
            switch self {
            case .noClientID:
                return "GitHub sign-in needs an OAuth app client ID (Settings → Git → Advanced)."
            case .expired:
                return "The code expired. Start again."
            case .denied:
                return "Sign-in was cancelled on GitHub."
            case .server(let message):
                return message
            }
        }
    }

    /// The token's scope: "repo" allows clone, pull and push of private repositories.
    static let scope = "repo"
    static let tokenHost = "github.com"
    static let clientIDDefaultsKey = "git.githubClientID"

    /// The client ID from Settings, else the one built into the app (Info.plist `CiderGitHubClientID`).
    static var configuredClientID: String? {
        let custom = UserDefaults.standard.string(forKey: clientIDDefaultsKey)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let custom, !custom.isEmpty { return custom }
        let built = (Bundle.main.object(forInfoDictionaryKey: "CiderGitHubClientID") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // An unexpanded "$(GITHUB_CLIENT_ID)" means it was not set at build time.
        guard let built, !built.isEmpty, !built.hasPrefix("$(") else { return nil }
        return built
    }

    let clientID: String
    var session: URLSession = .shared
    var base = URL(string: "https://github.com")!
    var api = URL(string: "https://api.github.com")!
    /// Waits between polls; replaced in tests.
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    /// Step 1: ask GitHub for a user code.
    func start() async throws -> DeviceCode {
        let data = try await post(base.appending(path: "login/device/code"),
                                  ["client_id": clientID, "scope": Self.scope])
        if let code = try? JSONDecoder().decode(DeviceCode.self, from: data) { return code }
        throw Self.error(from: data)
    }

    /// Step 2: poll until the user has entered the code. Returns the access token.
    func waitForToken(_ code: DeviceCode) async throws -> String {
        var interval = max(code.interval, 1)
        let deadline = ContinuousClock.now + .seconds(code.expiresIn)
        while ContinuousClock.now < deadline {
            try await sleep(.seconds(interval))
            try Task.checkCancellation()
            let data = try await post(base.appending(path: "login/oauth/access_token"), [
                "client_id": clientID,
                "device_code": code.deviceCode,
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            ])
            let reply = try JSONDecoder().decode(TokenReply.self, from: data)
            if let token = reply.accessToken, !token.isEmpty { return token }
            switch reply.error {
            case "authorization_pending":
                continue
            case "slow_down":
                interval = reply.interval ?? (interval + 5)
            case "expired_token":
                throw FlowError.expired
            case "access_denied":
                throw FlowError.denied
            default:
                throw FlowError.server(reply.errorDescription ?? reply.error ?? "GitHub sign-in failed.")
            }
        }
        throw FlowError.expired
    }

    /// The signed-in account, for the commit author and to show who is signed in.
    func user(token: String) async throws -> User {
        var request = URLRequest(url: api.appending(path: "user"))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Self.error(from: data) }
        return try JSONDecoder().decode(User.self, from: data)
    }

    // MARK: - Helpers

    private struct TokenReply: Decodable {
        let accessToken: String?
        let error: String?
        let errorDescription: String?
        let interval: Int?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token", error, errorDescription = "error_description", interval
        }
    }

    private func post(_ url: URL, _ form: [String: String]) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formBody(form)
        let (data, _) = try await session.data(for: request)
        return data
    }

    static func formBody(_ form: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let pairs = form.sorted { $0.key < $1.key }.map { key, value in
            "\(key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }
        return Data(pairs.joined(separator: "&").utf8)
    }

    static func error(from data: Data) -> FlowError {
        struct Reply: Decodable {
            let error: String?
            let error_description: String?
            let message: String?
        }
        let reply = try? JSONDecoder().decode(Reply.self, from: data)
        switch reply?.error {
        case "device_flow_disabled":
            return .server("Device flow is turned off for this OAuth app. Turn on \"Enable Device Flow\" in its GitHub settings.")
        case "incorrect_client_credentials":
            return .server("GitHub doesn't recognise the OAuth app client ID.")
        default:
            return .server(reply?.error_description ?? reply?.message ?? reply?.error ?? "GitHub sign-in failed.")
        }
    }
}
