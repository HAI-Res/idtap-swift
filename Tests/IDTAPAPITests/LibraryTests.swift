import XCTest
@testable import IDTAPAPI

/// Creating, cloning, retitling, re-owning and deleting. The mock server keeps a real
/// transcriptions collection and enforces owner-vs-editor the way the routes do, because
/// the 403s are the interesting part: `/updateTranscriptionTitle` needs edit,
/// `/oneTranscription` needs ownership, and getting that backwards is how a UI offers a
/// button that always fails.
final class LibraryTests: XCTestCase {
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
            .appendingPathComponent("idtap-library-tests/\(UUID().uuidString)", isDirectory: true)
        server.transcriptionDocs = [
            ["_id": "t-mine", "title": "Mine", "userID": me,
             "explicitPermissions": ["edit": [], "view": [], "publicView": false]],
            ["_id": "t-shared", "title": "Shared with me", "userID": other,
             "explicitPermissions": ["edit": [me], "view": [], "publicView": false]],
            ["_id": "t-public", "title": "Public", "userID": other,
             "explicitPermissions": ["edit": [], "view": [], "publicView": true]],
            ["_id": "t-private", "title": "Not mine", "userID": other,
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

    func doc(_ id: String) -> [String: Any]? {
        server.transcriptionDocs.first { $0["_id"] as? String == id }
    }

    // MARK: - creating

    func testInsertNewTranscriptionReturnsTheNewIDAndTheServerStampsTheOwner() async throws {
        let client = makeClient()
        // A client-supplied userID is overwritten server-side, so there is nothing to spoof.
        let piece = #"{"title":"A new piece","userID":"someone-else","phraseGrid":[]}"#
        let id = try await client.insertNewTranscription(pieceJSON: Data(piece.utf8))
        XCTAssertFalse(id.isEmpty)
        XCTAssertEqual(doc(id)?["userID"] as? String, me, "the session owns it, not the body")
        XCTAssertEqual(doc(id)?["title"] as? String, "A new piece")

        let req = server.requests(path: "/insertNewTranscription")[0]
        XCTAssertEqual(req.headers["x-idtap-client"], Transport.clientHeader)
        XCTAssertEqual(req.cookieSID, "session.jwt.v1")
    }

    func testCloneCopiesADocumentWeCanOnlyView() async throws {
        let client = makeClient()
        _ = await client.restoreSession()
        let id = try await client.cloneTranscription(id: "t-public", title: "My copy")

        XCTAssertEqual(doc(id)?["title"] as? String, "My copy")
        XCTAssertEqual(doc(id)?["userID"] as? String, me, "the cloner owns the copy")
        XCTAssertNotEqual(id, "t-public")

        // the display-name fields the list projection reads back come from the session
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: server.requests(path: "/cloneTranscription")[0].body) as? [String: Any])
        XCTAssertEqual(body["name"] as? String, "Jon Myers")
        XCTAssertEqual(body["permissions"] as? String, "Private", "a copy is private by default")
        // The server only replaces explicitPermissions when the body has one; otherwise the
        // copy keeps the SOURCE's sharing. The private default must therefore always go.
        let ep = try XCTUnwrap(body["explicitPermissions"] as? [String: Any], "always sent")
        XCTAssertEqual(ep["publicView"] as? Bool, false)
        XCTAssertEqual(ep["edit"] as? [String], [])
        XCTAssertEqual(ep["view"] as? [String], [])
        let copied = try XCTUnwrap(doc(id)?["explicitPermissions"] as? [String: Any])
        XCTAssertEqual(copied["publicView"] as? Bool, false,
                       "a clone of a public transcription is not itself public")
    }

    func testCloneOfASharedDocumentDoesNotInheritItsEditors() async throws {
        let client = makeClient()
        _ = await client.restoreSession()
        let id = try await client.cloneTranscription(id: "t-shared", title: "Mine now")
        let ep = try XCTUnwrap(doc(id)?["explicitPermissions"] as? [String: Any])
        XCTAssertEqual(ep["edit"] as? [String], [], "the source's editors do not follow the copy")
        XCTAssertEqual(doc(id)?["userID"] as? String, me)
    }

    func testCloneCanSetExplicitPermissions() async throws {
        let client = makeClient()
        _ = await client.restoreSession()
        var perms = PermissionsUpdate.private
        perms.grantEdit(to: other)
        let id = try await client.cloneTranscription(id: "t-mine", title: "Shared copy",
                                                     permissions: perms)
        let ep = try XCTUnwrap(doc(id)?["explicitPermissions"] as? [String: Any])
        XCTAssertEqual(ep["edit"] as? [String], [other])
        XCTAssertEqual(ep["publicView"] as? Bool, false)
    }

    func testCloningSomethingWeCannotSeeIs403() async throws {
        let client = makeClient()
        _ = await client.restoreSession()
        do {
            _ = try await client.cloneTranscription(id: "t-private", title: "nope")
            XCTFail("expected 403")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }
    }

    func testCloningSomethingThatIsNotThereIs404() async throws {
        let client = makeClient()
        _ = await client.restoreSession()
        do {
            _ = try await client.cloneTranscription(id: "no-such-id", title: "nope")
            XCTFail("expected 404")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 404)
        }
    }

    // MARK: - editing metadata

    func testRetitlingNeedsEditNotOwnership() async throws {
        let client = makeClient()
        let result = try await client.updateTranscriptionTitle(id: "t-shared", title: "Renamed")
        XCTAssertTrue(result.acknowledged)
        XCTAssertEqual(doc("t-shared")?["title"] as? String, "Renamed",
                       "we are on the edit list, so this is allowed")

        do {
            _ = try await client.updateTranscriptionTitle(id: "t-private", title: "nope")
            XCTFail("expected 403")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }
    }

    func testLegacyPermissionsAreOwnerOnly() async throws {
        let client = makeClient()
        _ = try await client.updateTranscriptionPermissions(id: "t-mine", legacyPermissions: "Public")
        XCTAssertEqual(doc("t-mine")?["permissions"] as? String, "Public")

        // edit rights are NOT enough for a sharing change
        do {
            _ = try await client.updateTranscriptionPermissions(id: "t-shared", legacyPermissions: "Public")
            XCTFail("expected 403")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }
    }

    func testVisibilityWritesExplicitPermissionsNotTheLegacyString() async throws {
        let client = makeClient()
        var perms = PermissionsUpdate.private
        perms.grantView(to: other)
        _ = try await client.updateTranscriptionVisibility(id: "t-mine", permissions: perms)

        let ep = try XCTUnwrap(doc("t-mine")?["explicitPermissions"] as? [String: Any])
        XCTAssertEqual(ep["view"] as? [String], [other])
        XCTAssertNil(doc("t-mine")?["permissions"], "the legacy string is a different route")

        // it goes to /updateVisibility, tagged as a transcription
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: server.requests(path: "/updateVisibility")[0].body) as? [String: Any])
        XCTAssertEqual(body["artifactType"] as? String, "transcription")
        XCTAssertEqual(body["_id"] as? String, "t-mine")
    }

    func testChangingOwnerIsOwnerOnlyAndCarriesTheOldOwner() async throws {
        let client = makeClient()
        _ = try await client.updateTranscriptionOwner(transcriptionID: "t-mine",
                                                      newOwnerID: other,
                                                      originalOwnerID: me,
                                                      name: "Jane Doe",
                                                      givenName: "Jane",
                                                      familyName: "Doe")
        XCTAssertEqual(doc("t-mine")?["userID"] as? String, other)
        XCTAssertEqual(doc("t-mine")?["given_name"] as? String, "Jane")

        // the server needs the old owner to pull the id out of their transcriptions array
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: server.requests(path: "/updateTranscriptionOwner")[0].body) as? [String: Any])
        XCTAssertEqual(body["originalOwnerID"] as? String, me)

        // and having given it away, we can no longer give it away again
        do {
            _ = try await client.updateTranscriptionOwner(transcriptionID: "t-mine", newOwnerID: me,
                                                          originalOwnerID: other, name: nil,
                                                          givenName: nil, familyName: nil)
            XCTFail("expected 403")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }
    }

    // MARK: - deleting

    func testDeleteNeedsOwnershipNotEdit() async throws {
        let client = makeClient()
        // edit rights are not enough
        do {
            _ = try await client.deleteTranscription(id: "t-shared")
            XCTFail("expected 403 — delete is owner-only")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }
        XCTAssertNotNil(doc("t-shared"))

        let result = try await client.deleteTranscription(id: "t-mine")
        XCTAssertEqual(result.deletedCount, 1)
        XCTAssertNil(doc("t-mine"))

        // [1], not [0] — the refused attempt above was also a request
        let req = server.requests(path: "/oneTranscription")[1]
        XCTAssertEqual(req.method, "DELETE")
        XCTAssertEqual(req.headers["x-idtap-client"], Transport.clientHeader, "a mutation, even as a DELETE")
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: req.body) as? [String: Any])
        XCTAssertEqual(body["_id"] as? String, "t-mine", "the id travels in the body, not the query")
    }

    func testDeletingSomethingThatIsNotThereIs404() async throws {
        do {
            _ = try await makeClient().deleteTranscription(id: "no-such-id")
            XCTFail("expected 404")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 404)
        }
    }

    func testDeleteDisplaySettings() async throws {
        let client = makeClient()
        server.savedSettings = [["uniqueId": "a", "title": "A"], ["uniqueId": "b", "title": "B"]]
        let result = try await client.deleteDisplaySettings(uniqueId: "a")
        XCTAssertEqual(result.modifiedCount, 1)
        XCTAssertEqual(server.savedSettings.map { $0["uniqueId"] as? String }, ["b"])

        // removing one that is not there is not an error, it just changes nothing
        let again = try await client.deleteDisplaySettings(uniqueId: "a")
        XCTAssertEqual(again.modifiedCount, 0)
        XCTAssertEqual(server.requests(path: "/deleteDisplaySettings")[0].method, "DELETE")
    }
}

final class PermissionsUpdateTests: XCTestCase {
    let me = TranscriptionFixtures.me
    let other = TranscriptionFixtures.other

    func testGrantEditRemovesTheRedundantViewEntry() {
        var p = PermissionsUpdate.private
        p.grantView(to: other)
        XCTAssertEqual(p.view, [other])
        p.grantEdit(to: other)
        XCTAssertEqual(p.edit, [other])
        XCTAssertEqual(p.view, [], "canEdit implies canView; listing both is a lie waiting to rot")
    }

    func testGrantViewDoesNotDemoteAnEditor() {
        var p = PermissionsUpdate(edit: [other])
        p.grantView(to: other)
        XCTAssertEqual(p.edit, [other])
        XCTAssertEqual(p.view, [])
    }

    func testGrantsAreIdempotent() {
        var p = PermissionsUpdate.private
        p.grantEdit(to: other); p.grantEdit(to: other)
        p.grantView(to: me); p.grantView(to: me)
        XCTAssertEqual(p.edit, [other])
        XCTAssertEqual(p.view, [me])
    }

    func testRevokeClearsBothLists() {
        var p = PermissionsUpdate(edit: [other], view: [me])
        p.revoke(other)
        p.revoke(me)
        XCTAssertTrue(p.sharedWith.isEmpty)
    }

    func testRoundTripsWithExplicitPermissions() {
        let original = ExplicitPermissions(edit: [me], view: [other], publicView: true)
        let update = PermissionsUpdate(original)
        XCTAssertEqual(update.edit, [me])
        XCTAssertEqual(update.view, [other])
        XCTAssertTrue(update.publicView)
        XCTAssertEqual(update.explicitPermissions, original)
    }

    /// The point of the type: what it produces must satisfy the same `Authz` the server runs.
    func testTheResultAgreesWithAuthz() {
        struct Doc: Permissioned {
            var userID: String?
            var explicitPermissions: ExplicitPermissions?
            var permissions: PermissionsField = .none
        }
        var p = PermissionsUpdate.private
        p.grantEdit(to: other)
        let doc = Doc(userID: me, explicitPermissions: p.explicitPermissions)
        XCTAssertTrue(Authz.canEdit(doc, actorID: other))
        XCTAssertTrue(Authz.canView(doc, actorID: other))
        XCTAssertFalse(Authz.canView(doc, actorID: nil))

        let open = Doc(userID: me, explicitPermissions: PermissionsUpdate.publiclyViewable.explicitPermissions)
        XCTAssertTrue(Authz.canView(open, actorID: nil))
        XCTAssertFalse(Authz.canEdit(open, actorID: nil))
    }

    func testWirePayloadShape() throws {
        var p = PermissionsUpdate.private
        p.grantEdit(to: other)
        let data = try JSONSerialization.data(withJSONObject: p.wireDictionary)
        let back = try JSONDecoder().decode(ExplicitPermissions.self, from: data)
        XCTAssertEqual(back, p.explicitPermissions)
    }
}
