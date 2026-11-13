import XCTest
@testable import IDTAPAPI

/// Audio events: the concert or album a recording belongs to. The fixture is in the shape
/// of the `/getAllAudioEventMetadata` documents — `"event type"` with the space, `recordings`
/// as an OBJECT keyed by track index, each track's `musicians` / `raags` as objects keyed by
/// name, and `audioFileId` (not `_id`) on the nested copy. The mock server keeps real
/// collections and enforces owner-vs-editor the way the routes do, so the 403s and the
/// track renumbering are asserted, not assumed.
enum AudioEventFixtures {
    static let me = TranscriptionFixtures.me
    static let other = TranscriptionFixtures.other

    static let metadata = """
    [
      {
        "_id": "64a1000000000000000000a1",
        "name": "Live at Amsterdam",
        "event type": "Concert",
        "userID": "\(me)",
        "permissions": "Public",
        "explicitPermissions": { "edit": [], "view": [], "publicView": true },
        "recordings": {
          "0": {
            "audioFileId": "63445c9edc8b9023a0974789",
            "title": "Raag Yaman, alap–jor–jhala",
            "duration": 1543.21,
            "musicians": {
              "Nikhil Banerjee": { "instrument": "Sitar", "role": "Soloist", "gharana": "Maihar" },
              "Anindo Chatterjee": { "instrument": "Tabla", "role": "Accompanist", "gharana": "Farukhabad" }
            },
            "raags": { "Yaman": { "start": 0, "end": 1543.21 } },
            "saEstimate": 146.83,
            "saVerified": true,
            "octOffset": 0,
            "date": { "year": 1982, "month": "March", "day": "5" },
            "location": { "continent": "Europe", "country": "Netherlands", "city": "Amsterdam" }
          },
          "1": {
            "audioFileId": "63445c9edc8b9023a097478a",
            "title": "Raag Bhairavi",
            "duration": 900,
            "musicians": { "Nikhil Banerjee": { "instrument": "Sitar", "role": "Soloist" } },
            "raags": { "Bhairavi": {}, "Kafi": {} },
            "saEstimate": 146.83,
            "saVerified": false,
            "date": { "year": "1982" },
            "location": {}
          },
          "10": {
            "audioFileId": "63445c9edc8b9023a0974790",
            "title": "Encore",
            "musicians": {},
            "raags": {},
            "date": {},
            "location": {}
          },
          "2": {
            "date": {}, "location": {}, "musicians": {}, "raags": {}, "octOffset": 0,
            "explicitPermissions": { "publicView": true, "edit": [], "view": [] }
          }
        }
      },
      {
        "_id": "64a1000000000000000000b2",
        "name": "Shared session",
        "userID": "\(other)",
        "permissions": "Private",
        "explicitPermissions": { "edit": ["\(me)"], "view": [], "publicView": false },
        "recordings": {
          "0": { "audioFileId": "63445c9edc8b9023a09747b0", "title": "Track one",
                 "musicians": {}, "raags": {} }
        }
      },
      {
        "_id": "64a1000000000000000000c3",
        "name": "Not mine",
        "event type": "Album",
        "userID": "\(other)",
        "explicitPermissions": { "edit": [], "view": [], "publicView": false },
        "recordings": {
          "0": { "audioFileId": "63445c9edc8b9023a09747c0", "musicians": {}, "raags": {} }
        }
      },
      {
        "_id": "64a1000000000000000000d4",
        "userID": "\(other)",
        "permissions": "Public"
      }
    ]
    """

    static var documents: [[String: Any]] {
        try! JSONSerialization.jsonObject(with: Data(metadata.utf8)) as! [[String: Any]]
    }
}

final class AudioEventsTests: XCTestCase {
    var server: MockServer!
    var store: MemoryTokenStore!
    var cacheRoot: URL!
    let me = AudioEventFixtures.me
    let other = AudioEventFixtures.other

    let mine = "64a1000000000000000000a1"
    let shared = "64a1000000000000000000b2"
    let theirs = "64a1000000000000000000c3"
    let untitled = "64a1000000000000000000d4"

    override func setUpWithError() throws {
        server = MockServer()
        try server.start()
        store = MemoryTokenStore()
        store.setToken("session.jwt.v1", for: server.baseURL.absoluteString)
        cacheRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("idtap-audio-event-tests/\(UUID().uuidString)", isDirectory: true)
        server.audioEventDocs = AudioEventFixtures.documents
        // the recordings' own documents, one per nested track that has a file
        server.recordingDocs = [
            ["_id": "63445c9edc8b9023a0974789", "title": "Raag Yaman, alap–jor–jhala", "userID": me,
             "parentID": mine, "parentTrackNumber": "0"],
            ["_id": "63445c9edc8b9023a097478a", "title": "Raag Bhairavi", "userID": me,
             "parentID": mine, "parentTrackNumber": "1"],
            ["_id": "63445c9edc8b9023a0974790", "title": "Encore", "userID": me,
             "parentID": mine, "parentTrackNumber": "10"],
            ["_id": "63445c9edc8b9023a09747b0", "title": "Track one", "userID": other,
             "parentID": shared, "parentTrackNumber": "0",
             "explicitPermissions": ["edit": [me], "view": [], "publicView": false]],
            // a recording I own inside an event I may not edit
            ["_id": "63445c9edc8b9023a09747c0", "title": "Theirs but mine", "userID": me,
             "parentID": theirs, "parentTrackNumber": "0"],
        ]
    }
    override func tearDownWithError() throws {
        server.stop()
        try? FileManager.default.removeItem(at: cacheRoot)
    }

    func makeClient() -> IDTAPClient {
        IDTAPClient(baseURL: server.baseURL, tokenStore: store, cache: MediaCache(root: cacheRoot))
    }

    func event(_ id: String) -> [String: Any]? { server.audioEventDocs.first { $0["_id"] as? String == id } }
    func recording(_ id: String) -> [String: Any]? { server.recordingDocs.first { $0["_id"] as? String == id } }
    func tracks(_ id: String) -> [String: [String: Any]] {
        (event(id)?["recordings"] as? [String: [String: Any]]) ?? [:]
    }
    func body(of path: String, index: Int = 0) throws -> [String: Any] {
        try XCTUnwrap(try JSONSerialization.jsonObject(with: server.requests(path: path)[index].body) as? [String: Any])
    }

    // MARK: - decoding

    func testMapsTheAudioEventDocument() async throws {
        let events = try await makeClient().audioEvents()
        XCTAssertEqual(events.count, 4)
        let live = try XCTUnwrap(events.first { $0.id == mine })

        XCTAssertEqual(live.name, "Live at Amsterdam")
        XCTAssertEqual(live.eventType, "Concert", "the document key is literally \"event type\"")
        XCTAssertEqual(live.userID, me)

        // tracks come from an object keyed by index and are sorted NUMERICALLY: 10 after 2
        XCTAssertEqual(live.recordings.map(\.trackIndex), [0, 1, 2, 10])
        XCTAssertEqual(live.trackCount, 4)
        XCTAssertEqual(live.nextTrackIndex, 11)

        let yaman = try XCTUnwrap(live.recording(atTrack: 0))
        XCTAssertEqual(yaman.audioFileID, "63445c9edc8b9023a0974789", "audioFileId, not _id")
        XCTAssertEqual(yaman.id, "63445c9edc8b9023a0974789")
        XCTAssertTrue(yaman.hasAudio)
        XCTAssertEqual(yaman.title, "Raag Yaman, alap–jor–jhala")
        XCTAssertEqual(yaman.duration ?? 0, 1543.21, accuracy: 1e-9)
        XCTAssertEqual(yaman.saEstimate ?? 0, 146.83, accuracy: 1e-9)
        XCTAssertTrue(yaman.saVerified)
        XCTAssertEqual(yaman.octOffset, 0)
        // musicians: object keyed by name, soloist first
        XCTAssertEqual(yaman.musicians.map(\.name), ["Nikhil Banerjee", "Anindo Chatterjee"])
        XCTAssertEqual(yaman.soloist?.instrument, "Sitar")
        XCTAssertEqual(yaman.musicians[1].gharana, "Farukhabad")
        XCTAssertEqual(yaman.raagNames, ["Yaman"])
        XCTAssertEqual(yaman.date, RecordingDate(year: 1982, month: "March", day: 5),
                       "a string day is still a day")
        XCTAssertEqual(yaman.location?.city, "Amsterdam")
        XCTAssertEqual(yaman.location?.displayString, "Amsterdam, Netherlands")

        let bhairavi = try XCTUnwrap(live.recording(atTrack: 1))
        XCTAssertEqual(bhairavi.raagNames, ["Bhairavi", "Kafi"], "raag names are the object's keys, sorted")
        XCTAssertEqual(bhairavi.date?.year, 1982, "a string year is still a year")
        XCTAssertNil(bhairavi.date?.month)
        XCTAssertNil(bhairavi.location, "{} means not filled in, not a location")
        XCTAssertFalse(bhairavi.saVerified)

        // track 2 is what initializeAudioEvent + newUploadFile leave before a file arrives
        let pending = try XCTUnwrap(live.recording(atTrack: 2))
        XCTAssertNil(pending.audioFileID)
        XCTAssertFalse(pending.hasAudio)
        XCTAssertEqual(pending.id, "track-2", "still Identifiable without a file")
        XCTAssertNil(pending.date)
        XCTAssertTrue(pending.musicians.isEmpty)
        XCTAssertNil(pending.title)

        let empty = try XCTUnwrap(events.first { $0.id == untitled })
        XCTAssertEqual(empty.name, "Untitled event")
        XCTAssertNil(empty.eventType)
        XCTAssertTrue(empty.recordings.isEmpty)
        XCTAssertEqual(empty.nextTrackIndex, 0)
    }

    func testPermissionsAreComputedAgainstUs() async throws {
        let client = makeClient()
        let events = try await client.audioEvents()
        XCTAssertEqual(client.currentUser?.uid, me, "identified itself without an explicit restore")
        func flags(_ id: String) -> (view: Bool, edit: Bool, owner: Bool) {
            let e = events.first { $0.id == id }!
            return (e.canView, e.canEdit, e.isOwner)
        }
        XCTAssertEqual(flags(mine).view, true); XCTAssertEqual(flags(mine).edit, true); XCTAssertEqual(flags(mine).owner, true)
        XCTAssertEqual(flags(shared).view, true); XCTAssertEqual(flags(shared).edit, true); XCTAssertEqual(flags(shared).owner, false)
        XCTAssertEqual(flags(theirs).view, false); XCTAssertEqual(flags(theirs).edit, false); XCTAssertEqual(flags(theirs).owner, false)
        // legacy "Public" string, no explicitPermissions
        XCTAssertEqual(flags(untitled).view, true); XCTAssertEqual(flags(untitled).edit, false)

        // the list route needs no session and applies no filter
        let req = server.requests(path: "/getAllAudioEventMetadata")[0]
        XCTAssertEqual(req.method, "GET")
    }

    // MARK: - the registration flow

    func testInitializeAudioEventReturnsAnOwnedEmptyEvent() async throws {
        let client = makeClient()
        let id = try await client.initializeAudioEvent(name: "New concert", eventType: "Concert")
        XCTAssertFalse(id.isEmpty)

        let req = server.requests(path: "/initializeAudioEvent")[0]
        XCTAssertEqual(req.headers["x-idtap-client"], Transport.clientHeader)
        XCTAssertEqual(req.cookieSID, "session.jwt.v1")
        let sent = try body(of: "/initializeAudioEvent")
        XCTAssertEqual(sent["name"] as? String, "New concert")
        XCTAssertEqual(sent["eventType"] as? String, "Concert")

        let doc = try XCTUnwrap(event(id))
        XCTAssertEqual(doc["userID"] as? String, me, "the server stamps the owner from the session")
        XCTAssertEqual(doc["permissions"] as? String, "Public")
        XCTAssertEqual((doc["explicitPermissions"] as? [String: Any])?["publicView"] as? Bool, true)
        XCTAssertEqual(doc["event type"] as? String, "Concert")

        // nothing is sent for what was not given: the server would store "" otherwise
        let bare = try await client.initializeAudioEvent()
        let bareBody = try body(of: "/initializeAudioEvent", index: 1)
        XCTAssertNil(bareBody["name"]); XCTAssertNil(bareBody["eventType"])
        XCTAssertNil(event(bare)?["name"])
    }

    func testInitializeNeedsASession() async throws {
        server.sessionValid = false
        do {
            _ = try await makeClient().initializeAudioEvent(name: "nope")
            XCTFail("expected 401")
        } catch IDTAPAPIError.notSignedIn {}
    }

    func testSaveAudioMetadataNeedsEditOnTheEvent() async throws {
        let client = makeClient()
        let updates = Data(#"{"name":"Renamed","recordings.0.title":"New title","recordings.0.raags":{"Yaman":{}}}"#.utf8)

        // on the edit list: allowed, and dotted paths land inside the nested track
        _ = try await client.saveAudioMetadata(id: shared, updates: updates)
        XCTAssertEqual(event(shared)?["name"] as? String, "Renamed")
        XCTAssertEqual(tracks(shared)["0"]?["title"] as? String, "New title")
        XCTAssertEqual(event(shared)?["userID"] as? String, other, "still theirs")

        // addMusicians is ALWAYS sent — the server reads .length on it with no guard
        let sent = try body(of: "/saveAudioMetadata")
        XCTAssertEqual(sent["_id"] as? String, shared)
        XCTAssertNotNil(sent["addMusicians"] as? [Any], "an empty array, never absent")
        XCTAssertEqual((sent["addMusicians"] as? [Any])?.count, 0)
        XCTAssertNotNil((sent["updates"] as? [String: Any])?["recordings.0.title"])

        // not on it: 403
        do {
            _ = try await client.saveAudioMetadata(id: theirs, updates: updates)
            XCTFail("expected 403")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }
        XCTAssertEqual(event(theirs)?["name"] as? String, "Not mine", "nothing changed")

        // a payload that is not an object is refused locally
        do {
            _ = try await client.saveAudioMetadata(id: mine, updates: Data("[1,2]".utf8))
            XCTFail("expected a local refusal")
        } catch IDTAPAPIError.decoding {}
    }

    func testSaveAudioMetadataInsertsNewMusiciansInTheSameCall() async throws {
        let draft = MusicianDraft(initialName: "Banerjee, Nikhil", fullName: "Nikhil Banerjee",
                                  gharana: "Maihar", instrument: "Sitar")
        _ = try await makeClient().saveAudioMetadata(id: mine, updates: Data("{}".utf8), addMusicians: [draft])
        let sent = try body(of: "/saveAudioMetadata")
        let added = try XCTUnwrap((sent["addMusicians"] as? [[String: Any]])?.first)
        XCTAssertEqual(added["Initial Name"] as? String, "Banerjee, Nikhil", "the document's spaced keys")
        XCTAssertEqual(added["Full Name"] as? String, "Nikhil Banerjee")
        XCTAssertEqual(added["Gharana"] as? String, "Maihar")
        XCTAssertEqual(added["Instrument"] as? String, "Sitar")
        XCTAssertEqual(server.musicianDocs.last?["Initial Name"] as? String, "Banerjee, Nikhil")
    }

    /// The route upserts. An id that is not there does not 404: it CREATES a document with
    /// nothing but the updates in it — no userID, no permissions, nobody can ever edit it
    /// again. Pinned here so the behaviour is not rediscovered the expensive way.
    func testSaveAudioMetadataOnAnUnknownIDUpsertsAnOwnerlessEvent() async throws {
        _ = try await makeClient().saveAudioMetadata(id: "64a1000000000000000000ee",
                                                     updates: Data(#"{"name":"Ghost"}"#.utf8))
        let ghost = try XCTUnwrap(event("64a1000000000000000000ee"))
        XCTAssertEqual(ghost["name"] as? String, "Ghost")
        XCTAssertNil(ghost["userID"], "no owner — this is why the client never invents ids")
    }

    func testUpdateAudioRecordingWritesBothCopiesOnlyWhenGivenTheTrack() async throws {
        let client = makeClient()
        let updates = Data(#"{"title":"Yaman (remastered)","saVerified":true}"#.utf8)

        // without the track: only the recording's own document
        _ = try await client.updateAudioRecording(id: "63445c9edc8b9023a0974789", updates: updates)
        XCTAssertEqual(recording("63445c9edc8b9023a0974789")?["title"] as? String, "Yaman (remastered)")
        XCTAssertEqual(tracks(mine)["0"]?["title"] as? String, "Raag Yaman, alap–jor–jhala", "nested copy untouched")
        let first = try body(of: "/updateAudioRecording")
        XCTAssertNil(first["ae_id"]); XCTAssertNil(first["parentTrackNum"])

        // with it: the nested copy too, at THAT index — never a defaulted 0
        _ = try await client.updateAudioRecording(
            id: "63445c9edc8b9023a0974790", updates: Data(#"{"title":"Encore (final)"}"#.utf8),
            track: AudioEventTrack(audioEventID: mine, trackIndex: 10))
        let second = try body(of: "/updateAudioRecording", index: 1)
        XCTAssertEqual(second["ae_id"] as? String, mine)
        XCTAssertEqual(second["parentTrackNum"] as? Int, 10)
        XCTAssertEqual(tracks(mine)["10"]?["title"] as? String, "Encore (final)")
        XCTAssertEqual(tracks(mine)["10"]?["audioFileId"] as? String, "63445c9edc8b9023a0974790")
        XCTAssertEqual(tracks(mine)["0"]?["title"] as? String, "Raag Yaman, alap–jor–jhala",
                       "track 0 was not overwritten")
    }

    func testUpdateAudioRecordingNeedsEditOnTheRecording() async throws {
        let client = makeClient()
        // on the recording's edit list: fine, even though the event is someone else's
        _ = try await client.updateAudioRecording(id: "63445c9edc8b9023a09747b0",
                                                  updates: Data(#"{"title":"ok"}"#.utf8))
        server.recordingDocs[3]["explicitPermissions"] = ["edit": [], "view": [], "publicView": false]
        do {
            _ = try await client.updateAudioRecording(id: "63445c9edc8b9023a09747b0",
                                                      updates: Data(#"{"title":"no"}"#.utf8))
            XCTFail("expected 403")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }
        do {
            _ = try await client.updateAudioRecording(id: "64a100000000000000000000",
                                                      updates: Data("{}".utf8))
            XCTFail("expected 404")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 404)
        }
    }

    /// Sa lives on the EVENT's permission, not the recording's: owning the recording is
    /// not enough if the event is somebody else's.
    func testUpdateSaEstimateNeedsEditOnTheEvent() async throws {
        let client = makeClient()
        _ = try await client.updateSaEstimate(audioEventID: mine, trackIndex: 1,
                                              recordingID: "63445c9edc8b9023a097478a",
                                              saEstimate: 138.59, verified: true, octaveOffset: -1)
        let sent = try body(of: "/updateSaEstimate")
        XCTAssertEqual(sent["aeID"] as? String, mine)
        XCTAssertEqual(sent["recIdx"] as? Int, 1)
        XCTAssertEqual(sent["recID"] as? String, "63445c9edc8b9023a097478a")
        XCTAssertEqual((sent["saEstimate"] as? NSNumber)?.doubleValue ?? 0, 138.59, accuracy: 1e-9)
        XCTAssertEqual(sent["verified"] as? Bool, true)
        XCTAssertEqual((sent["octOffset"] as? NSNumber)?.doubleValue, -1)
        XCTAssertEqual((tracks(mine)["1"]?["saEstimate"] as? NSNumber)?.doubleValue ?? 0, 138.59, accuracy: 1e-9)
        XCTAssertEqual(tracks(mine)["1"]?["saVerified"] as? Bool, true)
        XCTAssertEqual((recording("63445c9edc8b9023a097478a")?["saEstimate"] as? NSNumber)?.doubleValue ?? 0,
                       138.59, accuracy: 1e-9, "both copies")

        do {
            _ = try await client.updateSaEstimate(audioEventID: theirs, trackIndex: 0,
                                                  recordingID: "63445c9edc8b9023a09747c0",
                                                  saEstimate: 100, verified: false)
            XCTFail("expected 403: I own the recording but not the event")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }
    }

    // MARK: - deleting

    func testDeleteRecordingIsOwnerOnlyAndRenumbersTheEvent() async throws {
        let client = makeClient()
        // edit is not enough
        do {
            _ = try await client.deleteRecording(id: "63445c9edc8b9023a09747b0")
            XCTFail("expected 403")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }
        XCTAssertNotNil(recording("63445c9edc8b9023a09747b0"))

        let result = try await client.deleteRecording(id: "63445c9edc8b9023a097478a")   // track 1 of mine
        XCTAssertEqual(result.deletedCount, 1)
        XCTAssertNil(recording("63445c9edc8b9023a097478a"))
        let req = server.requests(path: "/deleteRecording")[1]
        XCTAssertEqual(req.method, "DELETE")
        XCTAssertEqual(req.headers["x-idtap-client"], Transport.clientHeader)
        XCTAssertEqual(try body(of: "/deleteRecording", index: 1)["_id"] as? String, "63445c9edc8b9023a097478a")

        // tracks 0, 2, 10 → 0, 1, 2: cached indices are stale after this
        let after = tracks(mine)
        XCTAssertEqual(after.keys.sorted { Int($0)! < Int($1)! }, ["0", "1", "2"])
        XCTAssertEqual(after["0"]?["audioFileId"] as? String, "63445c9edc8b9023a0974789")
        XCTAssertNil(after["1"]?["audioFileId"], "the never-uploaded track moved up")
        XCTAssertEqual(after["2"]?["audioFileId"] as? String, "63445c9edc8b9023a0974790")
        let events = try await client.audioEvents()
        XCTAssertEqual(events.first { $0.id == mine }?.recordings.map(\.trackIndex), [0, 1, 2])
    }

    func testDeleteAudioEventIsOwnerOnlyAndTakesItsRecordingsWithIt() async throws {
        let client = makeClient()
        do {
            _ = try await client.deleteAudioEvent(id: shared)
            XCTFail("expected 403")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }
        let result = try await client.deleteAudioEvent(id: mine)
        XCTAssertEqual(result.deletedCount, 1)
        XCTAssertNil(event(mine))
        XCTAssertNil(recording("63445c9edc8b9023a0974789"))
        XCTAssertNil(recording("63445c9edc8b9023a0974790"))
        XCTAssertNotNil(recording("63445c9edc8b9023a09747b0"), "another event's recording survives")
        do {
            _ = try await client.deleteAudioEvent(id: mine)
            XCTFail("expected 404")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 404)
        }
    }

    /// `/cleanEmptyDoc` only answers when it deletes. A freshly initialised event has
    /// userID + permissions + explicitPermissions — three keys — so it is never "empty" and
    /// the request hangs; the client reads its own short timeout as "nothing done".
    func testCleanEmptyAudioEventAnswersOnlyForATrulyEmptyDocument() async throws {
        let client = makeClient()
        let fresh = try await client.initializeAudioEvent()
        let cleaned = await client.cleanEmptyAudioEvent(id: fresh, timeout: 0.5)
        XCTAssertFalse(cleaned, "three keys is not empty by the server's count; the request timed out")
        XCTAssertNotNil(event(fresh), "and nothing was deleted")

        server.audioEventDocs.append(["_id": "64a1000000000000000000f0", "userID": me])
        let deleted = await client.cleanEmptyAudioEvent(id: "64a1000000000000000000f0", timeout: 0.5)
        XCTAssertTrue(deleted)
        XCTAssertNil(event("64a1000000000000000000f0"))

        let missing = await client.cleanEmptyAudioEvent(id: "64a1000000000000000000f1", timeout: 0.5)
        XCTAssertFalse(missing, "a 404 is not a deletion either")
    }
}
