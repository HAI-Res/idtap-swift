import XCTest
@testable import IDTAPAPI

/// User lookup, for a share sheet and for filling in `updateTranscriptionOwner`.
final class UsersTests: XCTestCase {
    var server: MockServer!
    var store: MemoryTokenStore!
    var cacheRoot: URL!
    let me = TranscriptionFixtures.me
    let other = TranscriptionFixtures.other

    override func setUpWithError() throws {
        server = MockServer()
        try server.start()
        store = MemoryTokenStore()
        store.setToken("session.jwt.v1", for: server.baseURL.absoluteString)
        cacheRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("idtap-users-tests/\(UUID().uuidString)", isDirectory: true)
        server.userDocs = [
            ["_id": other, "name": "Jane Doe", "email": "jane@example.com",
             "given_name": "Jane", "family_name": "Doe", "picture": "https://example.com/j.png",
             "sub": "google-2", "waiverAgreed": true],
            ["_id": me, "name": "Jon Myers", "email": "jon@example.com",
             "given_name": "Jon", "family_name": "Myers", "sub": "google-sub"],
            // a record with no `name`, only the split fields
            ["_id": "62f9c1a0b8d4e5123456789f", "given_name": "Ali", "family_name": "Khan",
             "email": "ali@example.com"],
            // and one with nothing but an email
            ["_id": "62f9c1a0b8d4e5123456780a", "email": "anon@example.com"],
        ]
        server.transcriptionDocs = [
            ["_id": "t-mine", "title": "Mine", "userID": me,
             "explicitPermissions": ["edit": [], "view": [], "publicView": false]],
        ]
    }
    override func tearDownWithError() throws {
        server.stop()
        try? FileManager.default.removeItem(at: cacheRoot)
    }

    func makeClient() -> IDTAPClient {
        IDTAPClient(baseURL: server.baseURL, tokenStore: store, cache: MediaCache(root: cacheRoot))
    }

    func testListsUsersSortedByDisplayName() async throws {
        let users = try await makeClient().users()
        XCTAssertEqual(users.map(\.displayName), ["Ali Khan", "anon@example.com", "Jane Doe", "Jon Myers"])
        XCTAssertEqual(users.first(where: { $0.id == self.other })?.email, "jane@example.com")
        XCTAssertEqual(users.first(where: { $0.id == self.other })?.givenName, "Jane")
        XCTAssertEqual(users.first(where: { $0.id == self.other })?.pictureURL, "https://example.com/j.png")
    }

    func testDisplayNameNeverBlank() async throws {
        let users = try await makeClient().users()
        // no `name`, so the split fields are assembled
        XCTAssertEqual(users.first(where: { $0.id == "62f9c1a0b8d4e5123456789f" })?.name, "Ali Khan")
        // nothing but an email: a picker row still has something to show
        let anon = try XCTUnwrap(users.first(where: { $0.id == "62f9c1a0b8d4e5123456780a" }))
        XCTAssertEqual(anon.name, "")
        XCTAssertEqual(anon.displayName, "anon@example.com")
    }

    func testNameFromUserIDSendsAJSONLiteral() async throws {
        let name = try await makeClient().userName(id: other)
        XCTAssertEqual(name, "Jane Doe")
        // `JSON.parse(req.query.userID)` server-side, so the quotes must be on the wire —
        // unlike every other id-in-a-query route.
        XCTAssertEqual(server.requests(path: "/nameFromUserID")[0].query["userID"], "\"\(other)\"")
    }

    func testUnknownUserIs404() async throws {
        do {
            _ = try await makeClient().userName(id: "000000000000000000000000")
            XCTFail("expected 404")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 404)
        }
    }

    func testTransferFillsInTheOwnerNameFields() async throws {
        let client = makeClient()
        let everyone = try await client.users()
        let jane = try XCTUnwrap(everyone.first { $0.id == self.other })
        _ = try await client.transferTranscription("t-mine", to: jane, from: me)

        let body = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: server.requests(path: "/updateTranscriptionOwner")[0].body) as? [String: Any])
        XCTAssertEqual(body["userID"] as? String, other)
        XCTAssertEqual(body["originalOwnerID"] as? String, me)
        XCTAssertEqual(body["name"] as? String, "Jane Doe")
        XCTAssertEqual(body["given_name"] as? String, "Jane")
        XCTAssertEqual(body["family_name"] as? String, "Doe")
        XCTAssertEqual(server.transcriptionDocs[0]["userID"] as? String, other)
    }

    func testRawUsersPassthrough() async throws {
        let raw = try await makeClient().usersJSON()
        let array = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [[String: Any]])
        XCTAssertEqual(array.count, 4)
        // the route returns whole user documents; the summary deliberately keeps less
        XCTAssertEqual(array[0]["sub"] as? String, "google-2")
    }

    func testWorksSignedOut() async throws {
        // /allUsers requires no session at all on the real server
        store.setToken(nil, for: server.baseURL.absoluteString)
        let users = try await makeClient().users()
        XCTAssertEqual(users.count, 4)
    }
}
