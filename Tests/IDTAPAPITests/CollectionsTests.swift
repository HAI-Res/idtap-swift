import XCTest
@testable import IDTAPAPI

/// Collections. The two list routes answer different questions and the difference matters:
/// `/getAllCollections` is unfiltered (everything in the database, signed in or not),
/// `/getEditableCollections` is what an "add to collection" menu should offer.
final class CollectionsTests: XCTestCase {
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
            .appendingPathComponent("idtap-collections-tests/\(UUID().uuidString)", isDirectory: true)
        server.collectionDocs = [
            ["_id": "c-mine", "title": "Teaching set", "userID": me, "userName": "Jon Myers",
             "purpose": "Pedagogical", "description": "For the seminar",
             "color": "#3366ff", "dateCreated": "2024-01-05T10:00:00.000Z",
             "permissions": ["view": [], "edit": [], "publicView": false],
             "transcriptions": ["t-mine", "t-shared"], "audioRecordings": ["r-1"], "audioEvents": []],
            ["_id": "c-shared", "title": "Group research", "userID": other, "userName": "Jane Doe",
             "purpose": "Research",
             "permissions": ["view": [], "edit": [me], "publicView": false],
             "transcriptions": []],
            ["_id": "c-public", "title": "Open listening", "userID": other,
             "purpose": "Appreciative",
             "permissions": ["view": [], "edit": [], "publicView": true],
             "transcriptions": []],
            ["_id": "c-private", "title": "Someone else's", "userID": other,
             "permissions": ["view": [], "edit": [], "publicView": false]],
        ]
    }
    override func tearDownWithError() throws {
        server.stop()
        try? FileManager.default.removeItem(at: cacheRoot)
    }

    func makeClient() -> IDTAPClient {
        IDTAPClient(baseURL: server.baseURL, tokenStore: store, cache: MediaCache(root: cacheRoot))
    }

    func testListsEveryCollectionWithPermissionsResolved() async throws {
        let list = try await makeClient().collections()
        XCTAssertEqual(list.map(\.id), ["c-mine", "c-shared", "c-public", "c-private"],
                       "the route applies no permission clause at all")

        XCTAssertTrue(list[0].canEdit, "we own it")
        XCTAssertTrue(list[1].canEdit, "permissions.edit contains us")
        XCTAssertFalse(list[2].canEdit)
        XCTAssertTrue(list[2].canView, "publicView")
        XCTAssertFalse(list[3].canView, "someone else's private collection is listed but not ours")
        XCTAssertFalse(list[3].canEdit)
    }

    func testMapsTheCollectionDocument() async throws {
        let first = try await makeClient().collections()[0]
        XCTAssertEqual(first.title, "Teaching set")
        XCTAssertEqual(first.purpose, "Pedagogical")
        XCTAssertEqual(first.description, "For the seminar")
        XCTAssertEqual(first.ownerName, "Jon Myers")
        XCTAssertEqual(first.color, "#3366ff")
        XCTAssertNotNil(first.dateCreated)
        XCTAssertEqual(first.transcriptionIDs, ["t-mine", "t-shared"])
        XCTAssertEqual(first.transcriptionCount, 2)
        XCTAssertEqual(first.audioRecordingIDs, ["r-1"])
        XCTAssertTrue(first.audioEventIDs.isEmpty)
        XCTAssertTrue(first.contains(transcriptionID: "t-shared"))
        XCTAssertFalse(first.contains(transcriptionID: "t-public"))
    }

    func testEditableCollectionsIsWhatAnAddMenuShouldOffer() async throws {
        let editable = try await makeClient().editableCollections()
        XCTAssertEqual(editable.map(\.id), ["c-mine", "c-shared"])
        XCTAssertTrue(editable.allSatisfy(\.canEdit))
    }

    func testSignedOutGetsEverythingFromOneRouteAndNothingFromTheOther() async throws {
        store.setToken(nil, for: server.baseURL.absoluteString)
        let client = makeClient()
        let all = try await client.collections()
        XCTAssertEqual(all.count, 4, "/getAllCollections does not require a session")
        XCTAssertTrue(all.allSatisfy { !$0.canEdit })
        XCTAssertTrue(all[2].canView, "a public collection is still readable logged out")

        let editable = try await client.editableCollections()
        XCTAssertTrue(editable.isEmpty, "/getEditableCollections answers [] with no session")
    }

    func testCollectionsWithMissingFieldsStillList() async throws {
        server.collectionDocs = [["_id": "c-bare", "userID": other]]
        let list = try await makeClient().collections()
        XCTAssertEqual(list[0].title, "Untitled collection")
        XCTAssertTrue(list[0].transcriptionIDs.isEmpty)
        XCTAssertNil(list[0].purpose)
        XCTAssertFalse(list[0].publicView)
        XCTAssertFalse(list[0].canView)
    }

    func testAddAndRemoveATranscription() async throws {
        let client = makeClient()
        try await client.addTranscription("t-public", toCollection: "c-mine")
        XCTAssertEqual(server.collectionDocs[0]["transcriptions"] as? [String],
                       ["t-mine", "t-shared", "t-public"])

        let after = try await client.collections()[0]
        XCTAssertTrue(after.contains(transcriptionID: "t-public"))

        try await client.removeTranscription("t-mine", fromCollection: "c-mine")
        XCTAssertEqual(server.collectionDocs[0]["transcriptions"] as? [String], ["t-shared", "t-public"])

        let req = server.requests(path: "/addTranscriptionToCollection")[0]
        XCTAssertEqual(req.headers["x-idtap-client"], Transport.clientHeader)
        XCTAssertEqual(req.cookieSID, "session.jwt.v1")
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: req.body) as? [String: Any])
        XCTAssertEqual(body["colID"] as? String, "c-mine")
        XCTAssertEqual(body["transcriptionID"] as? String, "t-public")
    }

    func testAddingNeedsEditOnTheCollectionNotOnTheTranscription() async throws {
        let client = makeClient()
        // we own t-mine outright, but not this collection
        do {
            try await client.addTranscription("t-mine", toCollection: "c-private")
            XCTFail("expected 403")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }
        // being on the collection's edit list is enough, whoever owns the transcription
        try await client.addTranscription("t-private", toCollection: "c-shared")
        XCTAssertEqual(server.collectionDocs[1]["transcriptions"] as? [String], ["t-private"])
    }

    func testAddingToACollectionThatIsNotThereIs404() async throws {
        do {
            try await makeClient().addTranscription("t-mine", toCollection: "no-such-collection")
            XCTFail("expected 404")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 404)
        }
    }

    func testRawCollectionsPassthrough() async throws {
        let raw = try await makeClient().collectionsJSON()
        let array = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [[String: Any]])
        XCTAssertEqual(array.count, 4)
        XCTAssertNotNil(array[0]["permissions"])
    }

    // MARK: - create / update / delete

    func testCreateStampsTheOwnerAndReturnsTheNewID() async throws {
        let client = makeClient()
        let id = try await client.createCollection(CollectionDraft(
            title: "New set", purpose: "Research", description: "notes", color: "#112233"))
        XCTAssertFalse(id.isEmpty)

        let created = try XCTUnwrap(server.collectionDocs.first { $0["_id"] as? String == id })
        XCTAssertEqual(created["title"] as? String, "New set")
        XCTAssertEqual(created["userID"] as? String, me, "owner comes from the session")
        XCTAssertEqual(created["userName"] as? String, "Jon Myers")
        XCTAssertNotNil(created["dateCreated"])
        // the member arrays exist and are empty, rather than being absent
        XCTAssertEqual(created["transcriptions"] as? [String], [])
        XCTAssertEqual(created["audioRecordings"] as? [String], [])
        XCTAssertEqual(created["audioEvents"] as? [String], [])
        // and a new collection is private unless asked otherwise
        let perms = try XCTUnwrap(created["permissions"] as? [String: Any])
        XCTAssertEqual(perms["publicView"] as? Bool, false)

        let listed = try await client.collections()
        XCTAssertTrue(listed.contains { $0.id == id && $0.canEdit })
    }

    func testCreateCanShareImmediately() async throws {
        var perms = PermissionsUpdate.private
        perms.grantEdit(to: other)
        let id = try await makeClient().createCollection(
            CollectionDraft(title: "Shared from the start", permissions: perms))
        let created = try XCTUnwrap(server.collectionDocs.first { $0["_id"] as? String == id })
        XCTAssertEqual((created["permissions"] as? [String: Any])?["edit"] as? [String], [other])
    }

    func testUpdateOnlySendsTheFieldsThatWereSet() async throws {
        let client = makeClient()
        _ = try await client.updateCollection(id: "c-mine", changes: CollectionDraft(title: "Renamed"))

        XCTAssertEqual(server.collectionDocs[0]["title"] as? String, "Renamed")
        // the server $sets the whole body, so an unset field must not appear or it would
        // blank the stored value
        XCTAssertEqual(server.collectionDocs[0]["purpose"] as? String, "Pedagogical")
        XCTAssertEqual(server.collectionDocs[0]["description"] as? String, "For the seminar")
        XCTAssertEqual(server.collectionDocs[0]["transcriptions"] as? [String], ["t-mine", "t-shared"])

        let body = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: server.requests(path: "/updateCollection")[0].body) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["_id", "title"])
        XCTAssertNil(body["userID"], "owner reassignment is not expressible here")
    }

    func testUpdateNeedsEditAndDeleteNeedsOwnership() async throws {
        let client = makeClient()
        // on the edit list: may update
        _ = try await client.updateCollection(id: "c-shared", changes: CollectionDraft(title: "Renamed"))
        XCTAssertEqual(server.collectionDocs[1]["title"] as? String, "Renamed")

        // ...but not delete
        do {
            _ = try await client.deleteCollection(id: "c-shared")
            XCTFail("expected 403 — delete is owner-only")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }
        XCTAssertEqual(server.collectionDocs.count, 4)

        // not even edit rights on someone else's private one
        do {
            _ = try await client.updateCollection(id: "c-private", changes: CollectionDraft(title: "nope"))
            XCTFail("expected 403")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }
    }

    func testDeleteOurOwn() async throws {
        let client = makeClient()
        let result = try await client.deleteCollection(id: "c-mine")
        XCTAssertEqual(result.deletedCount, 1)
        XCTAssertFalse(server.collectionDocs.contains { $0["_id"] as? String == "c-mine" })
        XCTAssertEqual(server.requests(path: "/deleteCollection").last?.method, "DELETE")
    }

    func testDeletingSomethingThatIsNotThereIs404() async throws {
        do {
            _ = try await makeClient().deleteCollection(id: "no-such-collection")
            XCTFail("expected 404")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 404)
        }
    }

    // MARK: - recording and audio-event membership

    func testRecordingMembership() async throws {
        let client = makeClient()
        try await client.addRecording("r-2", toCollection: "c-mine")
        XCTAssertEqual(server.collectionDocs[0]["audioRecordings"] as? [String], ["r-1", "r-2"])
        try await client.removeRecording("r-1", fromCollection: "c-mine")
        XCTAssertEqual(server.collectionDocs[0]["audioRecordings"] as? [String], ["r-2"])

        let body = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: server.requests(path: "/addRecordingToCollection")[0].body) as? [String: Any])
        XCTAssertEqual(body["recordingID"] as? String, "r-2")
        XCTAssertEqual(body["colID"] as? String, "c-mine")
    }

    func testAudioEventMembership() async throws {
        let client = makeClient()
        try await client.addAudioEvent("ae-1", toCollection: "c-mine")
        XCTAssertEqual(server.collectionDocs[0]["audioEvents"] as? [String], ["ae-1"])
        try await client.removeAudioEvent("ae-1", fromCollection: "c-mine")
        XCTAssertEqual(server.collectionDocs[0]["audioEvents"] as? [String], [])
    }

    func testMembershipNeedsEditOnTheCollection() async throws {
        let client = makeClient()
        do {
            try await client.addRecording("r-2", toCollection: "c-private")
            XCTFail("expected 403")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }
        // being on the collection's edit list is enough
        try await client.addAudioEvent("ae-9", toCollection: "c-shared")
        XCTAssertEqual(server.collectionDocs[1]["audioEvents"] as? [String], ["ae-9"])
    }
}
