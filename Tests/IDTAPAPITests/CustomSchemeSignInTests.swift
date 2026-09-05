import XCTest
@testable import IDTAPAPI

/// The iPad path. `ASWebAuthenticationSession` cannot run in a test process, so the browser
/// and Google legs are played by a fake that does exactly what the server's
/// /auth/desktop → Google → /auth/callback chain does: check the request, mint a one-time
/// code bound to the app's challenge, and redirect to idtap://auth/callback.
final class CustomSchemeSignInTests: XCTestCase {
    var server: MockServer!
    var store: MemoryTokenStore!

    override func setUpWithError() throws {
        server = MockServer()
        try server.start()
        store = MemoryTokenStore()
    }
    override func tearDown() { server.stop() }

    final class FakeWebAuthenticator: WebAuthenticating, @unchecked Sendable {
        let server: MockServer
        var presentedURL: URL?
        var returnedState: String?      // override to simulate a foreign callback
        var omitCode = false
        var cancel = false
        init(server: MockServer) { self.server = server }

        func authenticate(url: URL, callbackScheme: String) async throws -> URL {
            presentedURL = url
            if cancel { throw WebAuthError.cancelledByUser }

            // The real session only returns URLs on this scheme; assert we asked for the
            // one the app actually registers.
            XCTAssertEqual(callbackScheme, "idtap")

            // Let the server validate the start of the flow exactly as it would in production.
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            let (_, response) = try await URLSession(configuration: {
                let c = URLSessionConfiguration.ephemeral
                return c
            }()).data(for: request)
            let status = (response as! HTTPURLResponse).statusCode
            guard status == 302 || status == 200 else { throw IDTAPAPIError.http(status, "auth/desktop rejected") }

            let q = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems ?? []).map { ($0.name, $0.value ?? "") })
            let code = PKCE.base64URL(PKCE.randomBytes(32))
            server.pendingCodes[code] = q["challenge"]!
            var callback = "\(NativeAuth.callbackURL)?state=\(returnedState ?? q["state"]!)"
            if !omitCode { callback += "&code=\(code)" }
            return URL(string: callback)!
        }
    }

    func makeClient(_ auth: FakeWebAuthenticator) -> IDTAPClient {
        let client = IDTAPClient(baseURL: server.baseURL, tokenStore: store,
                                 cache: MediaCache(root: URL(fileURLWithPath: NSTemporaryDirectory())
                                    .appendingPathComponent(UUID().uuidString)))
        client.signInTransport = .customScheme
        client.webAuthenticator = auth
        return client
    }

    func testSignsInThroughTheAllowListedRedirect() async throws {
        let auth = FakeWebAuthenticator(server: server)
        let client = makeClient(auth)
        let user = try await client.signIn()
        XCTAssertEqual(user.uid, "507f1f77bcf86cd799439011")
        XCTAssertEqual(store.token(for: server.baseURL.absoluteString), "session.jwt.v1")

        let presented = try XCTUnwrap(auth.presentedURL)
        XCTAssertEqual(presented.path, "/auth/desktop")
        let q = Dictionary(uniqueKeysWithValues: URLComponents(url: presented, resolvingAgainstBaseURL: false)!
            .queryItems!.map { ($0.name, $0.value!) })
        XCTAssertEqual(q["redirect"], "idtap://auth/callback", "must match the server's allow-list entry")
        XCTAssertNil(q["port"], "redirect and port are mutually exclusive server-side")
        XCTAssertTrue(PKCE.isValidState(q["state"]!))
        XCTAssertTrue(PKCE.isValidChallenge(q["challenge"]!))

        // and the exchange was PKCE-bound to that challenge
        let sent = try JSONSerialization.jsonObject(with: server.requests(path: "/session/desktop/exchange")[0].body) as! [String: String]
        XCTAssertEqual(PKCE.challenge(for: sent["code_verifier"]!), q["challenge"]!)
    }

    func testAForeignCallbackIsRejected() async throws {
        let auth = FakeWebAuthenticator(server: server)
        auth.returnedState = PKCE.state()   // some other app's sign-in, or a crafted deep link
        do {
            _ = try await makeClient(auth).signIn()
            XCTFail("expected a state mismatch")
        } catch let error as WebAuthError {
            XCTAssertEqual(error, .stateMismatch)
        }
        XCTAssertNil(store.token(for: server.baseURL.absoluteString))
    }

    func testACallbackWithoutACodeIsRejected() async throws {
        let auth = FakeWebAuthenticator(server: server)
        auth.omitCode = true
        do {
            _ = try await makeClient(auth).signIn()
            XCTFail("expected a missing code")
        } catch let error as WebAuthError {
            XCTAssertEqual(error, .noCode)
        }
    }

    func testUserCancellationPropagates() async throws {
        let auth = FakeWebAuthenticator(server: server)
        auth.cancel = true
        do {
            _ = try await makeClient(auth).signIn()
            XCTFail("expected cancellation")
        } catch let error as WebAuthError {
            XCTAssertEqual(error, .cancelledByUser)
        }
        XCTAssertNil(store.token(for: server.baseURL.absoluteString))
    }

    func testServerRejectsARedirectThatIsNotAllowListed() async throws {
        // What would happen if someone shipped a client asking for a different scheme.
        server.allowedRedirects = ["idtap://auth/callback"]
        var comps = URLComponents(url: server.baseURL.appendingPathComponent("auth/desktop"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [
            URLQueryItem(name: "redirect", value: "https://evil.example/cb"),
            URLQueryItem(name: "state", value: PKCE.state()),
            URLQueryItem(name: "challenge", value: PKCE.challenge(for: PKCE.codeVerifier())),
        ]
        let (_, response) = try await URLSession(configuration: .ephemeral).data(from: comps.url!)
        XCTAssertEqual((response as! HTTPURLResponse).statusCode, 400)
    }

    func testDefaultTransportMatchesThePlatform() {
        let client = IDTAPClient(baseURL: server.baseURL, tokenStore: store)
        #if os(iOS)
        XCTAssertEqual(client.signInTransport, .customScheme)
        #else
        XCTAssertEqual(client.signInTransport, .loopback)
        #endif
    }
}
