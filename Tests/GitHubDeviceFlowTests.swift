import XCTest
@testable import Cider

/// Answers requests from a queue of canned (status, JSON) replies and records the requests.
final class StubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var replies: [(Int, String)] = []
    nonisolated(unsafe) static var requests: [(url: URL, body: String)] = []

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody
        if body == nil, let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                data.append(buffer, count: n)
            }
            stream.close()
            body = data
        }
        Self.requests.append((url: request.url!, body: String(decoding: body ?? Data(), as: UTF8.self)))
        let (status, json) = Self.replies.isEmpty ? (500, "{}") : Self.replies.removeFirst()
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(json.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class GitHubDeviceFlowTests: XCTestCase {

    private func makeFlow() -> GitHubDeviceFlow {
        var flow = GitHubDeviceFlow(clientID: "Iv1.test", session: StubURLProtocol.session())
        flow.sleep = { _ in }
        return flow
    }

    override func setUp() {
        StubURLProtocol.replies = []
        StubURLProtocol.requests = []
    }

    private let codeJSON = """
    {"device_code":"dev123","user_code":"WDJB-MJHT","verification_uri":"https://github.com/login/device","expires_in":900,"interval":5}
    """

    func testStartReturnsUserCode() async throws {
        StubURLProtocol.replies = [(200, codeJSON)]
        let code = try await makeFlow().start()
        XCTAssertEqual(code.userCode, "WDJB-MJHT")
        XCTAssertEqual(code.verificationURI.absoluteString, "https://github.com/login/device")
        XCTAssertEqual(code.interval, 5)
        let request = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertEqual(request.url.absoluteString, "https://github.com/login/device/code")
        XCTAssertEqual(request.body, "client_id=Iv1.test&scope=repo")
    }

    func testPollsUntilTokenAndHandlesSlowDown() async throws {
        StubURLProtocol.replies = [
            (200, codeJSON),
            (200, #"{"error":"authorization_pending"}"#),
            (200, #"{"error":"slow_down","interval":10}"#),
            (200, #"{"access_token":"gho_abc","token_type":"bearer","scope":"repo"}"#),
        ]
        let recorder = SleepRecorder()
        var flow = makeFlow()
        flow.sleep = { await recorder.add($0) }
        let code = try await flow.start()
        let token = try await flow.waitForToken(code)
        XCTAssertEqual(token, "gho_abc")
        let sleeps = await recorder.values
        XCTAssertEqual(sleeps, [.seconds(5), .seconds(5), .seconds(10)])
        let poll = StubURLProtocol.requests[1]
        XCTAssertEqual(poll.url.path, "/login/oauth/access_token")
        XCTAssertTrue(poll.body.contains("device_code=dev123"))
        XCTAssertTrue(poll.body.contains("grant_type=urn%3Aietf%3Aparams%3Aoauth%3Agrant-type%3Adevice_code"))
    }

    func testDeniedAndExpired() async throws {
        let code = try JSONDecoder().decode(GitHubDeviceFlow.DeviceCode.self, from: Data(codeJSON.utf8))
        StubURLProtocol.replies = [(200, #"{"error":"access_denied"}"#)]
        do {
            _ = try await makeFlow().waitForToken(code)
            XCTFail("expected denial")
        } catch {
            XCTAssertEqual(error as? GitHubDeviceFlow.FlowError, .denied)
        }
        StubURLProtocol.replies = [(200, #"{"error":"expired_token"}"#)]
        do {
            _ = try await makeFlow().waitForToken(code)
            XCTFail("expected expiry")
        } catch {
            XCTAssertEqual(error as? GitHubDeviceFlow.FlowError, .expired)
        }
    }

    func testDeviceFlowDisabledMessage() async {
        StubURLProtocol.replies = [(400, #"{"error":"device_flow_disabled"}"#)]
        do {
            _ = try await makeFlow().start()
            XCTFail("expected error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Enable Device Flow"))
        }
    }

    func testUserAndNoreplyEmail() async throws {
        StubURLProtocol.replies = [(200, #"{"login":"octocat","id":583231,"name":null,"email":null}"#)]
        let user = try await makeFlow().user(token: "gho_abc")
        XCTAssertEqual(user.login, "octocat")
        XCTAssertEqual(user.noreplyEmail, "583231+octocat@users.noreply.github.com")
        XCTAssertEqual(StubURLProtocol.requests.first?.url.absoluteString, "https://api.github.com/user")
    }

    func testFormBodyEncoding() {
        let body = String(decoding: GitHubDeviceFlow.formBody(["b": "a b&c", "a": "x:y"]), as: UTF8.self)
        XCTAssertEqual(body, "a=x%3Ay&b=a%20b%26c")
    }

    func testGitHubTokenIsLimitedToGitHub() {
        // The Keychain isn't available to unsigned test builds, so pass the token directly.
        var args = GitService.withCredentials(["force": false], token: "gho_abc", tokenHost: "github.com")
        XCTAssertEqual(args["token"] as? String, "gho_abc")
        XCTAssertEqual(args["tokenHost"] as? String, "github.com")
        XCTAssertEqual(args["force"] as? Bool, false)
        args = GitService.withCredentials([:], token: "ghp_manual", tokenHost: nil)
        XCTAssertEqual(args["token"] as? String, "ghp_manual")
        XCTAssertNil(args["tokenHost"])
    }

    func testSignInRecordsHostAndManualTokenClearsIt() {
        let defaults = UserDefaults.standard
        let savedHost = defaults.string(forKey: GitCredentials.tokenHostKey)
        let savedLogin = defaults.string(forKey: GitCredentials.githubLoginKey)
        let savedToken = Keychain.get(GitCredentials.tokenAccount)
        defer {
            Keychain.set(savedToken, for: GitCredentials.tokenAccount)
            defaults.set(savedHost, forKey: GitCredentials.tokenHostKey)
            defaults.set(savedLogin, forKey: GitCredentials.githubLoginKey)
        }
        GitCredentials.setGitHubToken("gho_abc", login: "octocat")
        XCTAssertEqual(GitCredentials.tokenHost, "github.com")
        XCTAssertEqual(defaults.string(forKey: GitCredentials.githubLoginKey), "octocat")
        GitCredentials.setManualToken("ghp_manual")
        XCTAssertNil(GitCredentials.tokenHost)
        XCTAssertNil(defaults.string(forKey: GitCredentials.githubLoginKey))
    }
}

private actor SleepRecorder {
    var values: [Duration] = []
    func add(_ value: Duration) { values.append(value) }
}
