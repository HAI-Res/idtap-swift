import XCTest
@testable import IDTAPAPI

/// End-to-end against `MockServer` on 127.0.0.1. Nothing here touches swara.studio.
final class ClientIntegrationTests: XCTestCase {
    var server: MockServer!
    var cacheRoot: URL!
    var store: MemoryTokenStore!

    override func setUpWithError() throws {
        server = MockServer()
        try server.start()
        cacheRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("idtap-api-tests/\(UUID().uuidString)", isDirectory: true)
        store = MemoryTokenStore()
    }

    override func tearDownWithError() throws {
        server.stop()
        try? FileManager.default.removeItem(at: cacheRoot)
    }

    func makeClient() -> IDTAPClient {
        IDTAPClient(baseURL: server.baseURL, tokenStore: store,
                    cache: MediaCache(root: cacheRoot), browser: FakeBrowser(server: server))
    }

    /// Plays the part of the system browser AND of the server's Google leg: it reads the
    /// port/state/challenge off the /auth/desktop URL, registers a one-time code, and
    /// redirects itself to the app's loopback.
    final class FakeBrowser: BrowserOpening, @unchecked Sendable {
        let server: MockServer
        var lastURL: URL?
        /// Hand back a code minted against the wrong challenge (a stolen-code replay).
        var corruptChallenge = false
        /// Skip the redirect entirely (user closed the tab).
        var silent = false
        init(server: MockServer) { self.server = server }

        func open(_ url: URL) {
            lastURL = url
            guard !silent else { return }
            let q = Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems ?? []).map { ($0.name, $0.value ?? "") })
            guard let port = q["port"], let state = q["state"], let challenge = q["challenge"] else { return }
            let code = PKCE.base64URL(PKCE.randomBytes(32))
            server.pendingCodes[code] = corruptChallenge ? PKCE.challenge(for: "someone-elses-verifier") : challenge
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/callback?code=\(code)&state=\(state)")!)
            request.timeoutInterval = 10
            URLSession(configuration: .ephemeral).dataTask(with: request).resume()
        }
    }

    // MARK: - sign-in

    func testSignInEndToEnd() async throws {
        let client = makeClient()
        let user = try await client.signIn()
        XCTAssertEqual(user.uid, "507f1f77bcf86cd799439011")
        XCTAssertEqual(user.email, "jon@example.com")
        XCTAssertEqual(client.currentUser?.uid, user.uid)
        XCTAssertEqual(store.token(for: server.baseURL.absoluteString), "session.jwt.v1")

        // The browser URL must satisfy the server's validators before Google is involved.
        let opened = (client.browser as! FakeBrowser).lastURL!
        XCTAssertEqual(opened.path, "/auth/desktop")
        let q = Dictionary(uniqueKeysWithValues: URLComponents(url: opened, resolvingAgainstBaseURL: false)!
            .queryItems!.map { ($0.name, $0.value!) })
        XCTAssertTrue(PKCE.isValidState(q["state"]!))
        XCTAssertTrue(PKCE.isValidChallenge(q["challenge"]!))
        XCTAssertNotNil(UInt16(q["port"]!))

        let exchange = server.requests(path: "/session/desktop/exchange")
        XCTAssertEqual(exchange.count, 1)
        XCTAssertEqual(exchange[0].headers["content-type"], "application/json")
        let sent = try JSONSerialization.jsonObject(with: exchange[0].body) as! [String: String]
        XCTAssertEqual(PKCE.challenge(for: sent["code_verifier"]!), q["challenge"]!,
                       "the verifier we send must be the one the challenge was made from")
    }

    func testSignInFailsWhenCodeDoesNotMatchTheChallenge() async throws {
        let client = makeClient()
        (client.browser as! FakeBrowser).corruptChallenge = true
        do {
            _ = try await client.signIn()
            XCTFail("expected invalid_grant")
        } catch IDTAPAPIError.notSignedIn {
            // 401 from the exchange
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 401)
        }
        XCTAssertNil(store.token(for: server.baseURL.absoluteString))
        XCTAssertNil(client.currentUser)
    }

    func testSignInTimesOutWhenTheBrowserNeverComesBack() async throws {
        let client = makeClient()
        (client.browser as! FakeBrowser).silent = true
        client.signInTimeout = 0.3
        do {
            _ = try await client.signIn()
            XCTFail("expected a timeout")
        } catch let error as LoopbackError {
            XCTAssertEqual(error, .timedOut)
        }
    }

    // MARK: - session

    func testRestoreSessionAndSlidingCookieRotation() async throws {
        store.setToken("session.jwt.v1", for: server.baseURL.absoluteString)
        let client = makeClient()
        server.reissueToken = "session.jwt.v2"

        let user = await client.restoreSession()
        XCTAssertEqual(user?.uid, "507f1f77bcf86cd799439011", "/session/me returns a Mongo doc keyed by _id")
        XCTAssertEqual(store.token(for: server.baseURL.absoluteString), "session.jwt.v2",
                       "a sliding-session Set-Cookie must replace the stored token")

        // and the next request carries the new one
        server.clearRequests()
        _ = await client.restoreSession()
        XCTAssertEqual(server.requests(path: "/session/me").first?.cookieSID, "session.jwt.v2")
    }

    func testExpiredTokenClearsTheSession() async throws {
        store.setToken("session.jwt.v1", for: server.baseURL.absoluteString)
        server.sessionValid = false
        let client = makeClient()
        let user = await client.restoreSession()
        XCTAssertNil(user)
        XCTAssertNil(store.token(for: server.baseURL.absoluteString), "a 401 must not leave a dead token behind")
        XCTAssertFalse(client.isSignedIn)
    }

    func testSignOutClearsTheTokenAndSendsTheClientHeader() async throws {
        store.setToken("session.jwt.v1", for: server.baseURL.absoluteString)
        let client = makeClient()
        _ = await client.restoreSession()
        await client.signOut()
        let logout = server.requests(path: "/session/logout")
        XCTAssertEqual(logout.count, 1)
        XCTAssertEqual(logout[0].headers["x-idtap-client"], Transport.clientHeader, "logout is a mutation: 403 without it")
        XCTAssertNil(store.token(for: server.baseURL.absoluteString))
        XCTAssertNil(client.currentUser)
    }

    // MARK: - documents

    func testTranscriptionsSendsJSONLiteralQueryAndCookie() async throws {
        store.setToken("session.jwt.v1", for: server.baseURL.absoluteString)
        server.transcriptionsJSON = TranscriptionFixtures.projection
        let client = makeClient()
        _ = await client.restoreSession()

        let list = try await client.transcriptions()
        let req = server.requests(path: "/getAllTranscriptions").first!
        XCTAssertEqual(req.query["sortKey"], "\"title\"", "the server JSON.parses this value")
        XCTAssertEqual(req.query["sortDir"], "\"1\"",
                       "the STRING \"1\": the server compares the parsed value === '1'")
        XCTAssertEqual(req.query["newPermissions"], "true")
        XCTAssertEqual(req.cookieSID, "session.jwt.v1")
        XCTAssertEqual(req.headers["x-idtap-client"], Transport.clientHeader)
        XCTAssertEqual(list.count, 4)
        // The mock sorts the way server.ts:486 does; a numeric sortDir would come back
        // descending and this would fail. The document with no title sorts first, as a
        // missing key does in Mongo; the summary's "Untitled" is a display fallback.
        XCTAssertEqual(list.map(\.id), ["5c9edc8b9023a0974789ffff",     // (no title)
                                        "63445d13dc8b9023a09747c2",     // Public read-only
                                        "63445d13dc8b9023a09747a6",     // Raag Yaman — alap
                                        "63445d13dc8b9023a09747b1"],    // Shared for editing
                       "ascending by title, as asked")
    }

    func testTranscriptionsIdentifiesUsEvenWithoutAnExplicitRestore() async throws {
        store.setToken("session.jwt.v1", for: server.baseURL.absoluteString)
        server.transcriptionsJSON = TranscriptionFixtures.projection
        let client = makeClient()
        // deliberately no restoreSession(): canEdit must still be right
        let list = try await client.transcriptions()
        let mine = try XCTUnwrap(list.first { $0.id == "63445d13dc8b9023a09747a6" })
        XCTAssertTrue(mine.canEdit, "the document we own")
        XCTAssertEqual(client.currentUser?.uid, TranscriptionFixtures.me)
        XCTAssertEqual(server.requests(path: "/session/me").count, 1)
    }

    func testRawDocumentPassthrough() async throws {
        store.setToken("session.jwt.v1", for: server.baseURL.absoluteString)
        let client = makeClient()

        let piece = try await client.transcriptionJSON(id: "63445d13dc8b9023a09747a6")
        XCTAssertEqual(String(data: piece, encoding: .utf8), server.oneTranscriptionJSON)
        let posted = try JSONSerialization.jsonObject(with: server.requests(path: "/getOneTranscription")[0].body) as! [String: String]
        XCTAssertEqual(posted["_id"], "63445d13dc8b9023a09747a6")

        let rules = try await client.ragaRulesJSON(name: "Yaman")
        XCTAssertEqual(String(data: rules, encoding: .utf8), server.raagRuleJSON)
        XCTAssertEqual(server.requests(path: "/getRaagRule")[0].query["name"], "Yaman")

        let recording = try await client.audioRecordingJSON(id: "aud-1")
        XCTAssertEqual(String(data: recording, encoding: .utf8), server.audioRecordingJSON)
        XCTAssertEqual(server.requests(path: "/getAudioRecording")[0].query["_id"], "aud-1")
    }

    func testUnauthenticatedRequestSurfacesAsNotSignedIn() async throws {
        server.sessionValid = false
        let client = makeClient()
        store.setToken("stale", for: server.baseURL.absoluteString)
        do {
            _ = try await client.transport.get("/session/me")
            XCTFail("expected 401")
        } catch IDTAPAPIError.notSignedIn {
            // the UI routes this back to sign-in rather than showing a status code
        }
    }

    func testUpdateTranscriptionCarriesBothHeaders() async throws {
        store.setToken("session.jwt.v1", for: server.baseURL.absoluteString)
        let client = makeClient()
        _ = try await client.updateTranscription(pieceJSON: Data(#"{"_id":"abc","title":"edited"}"#.utf8))
        let req = server.requests(path: "/updateTranscription")[0]
        XCTAssertEqual(req.headers["x-idtap-client"], Transport.clientHeader)
        XCTAssertEqual(req.cookieSID, "session.jwt.v1")
    }

    func testClientHeaderIsTheContractVersion() {
        XCTAssertEqual(Transport.clientHeader, "swift/0.3.0")
    }

    /// PROP-8: a write-guard refusal is a typed error, made once and not retried.
    func testWriteGuardRefusalIsTypedAndNotRetried() async throws {
        store.setToken("session.jwt.v1", for: server.baseURL.absoluteString)
        server.writeGuardReasons = ["orthography", "tone"]
        let client = makeClient()
        do {
            _ = try await client.updateTranscription(pieceJSON: Data(#"{"_id":"abc"}"#.utf8))
            XCTFail("expected a write-guard refusal")
        } catch IDTAPAPIError.writeGuard(let reasons, let minContract) {
            XCTAssertEqual(reasons, ["orthography", "tone"])
            XCTAssertEqual(minContract, "0.3.0")
        }
        XCTAssertEqual(server.requests(path: "/updateTranscription").count, 1, "never retried")
    }

    func testOther409IsAnOrdinaryHTTPError() {
        XCTAssertNil(IDTAPAPIError.writeGuard(status: 409, body: Data(#"{"error":"conflict"}"#.utf8)))
        XCTAssertNil(IDTAPAPIError.writeGuard(status: 400, body: Data(#"{"error":"write-guard"}"#.utf8)))
    }
}
