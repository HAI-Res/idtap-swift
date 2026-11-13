import XCTest
@testable import IDTAPAPI

/// The recordings catalogue. The fixture is in the shape of the
/// `/getAllAudioRecordingMetadata` projection (server.ts:562-580), including the legacy
/// `performers` array that predates the `musicians` dictionary.
enum RecordingFixtures {
    static let metadata = """
    [
      {
        "_id": "63445c9edc8b9023a0974789",
        "title": "Raag Yaman, alap–jor–jhala",
        "duration": 1543.21,
        "musicians": {
          "Nikhil Banerjee": { "instrument": "Sitar", "role": "Soloist", "gharana": "Maihar" },
          "Anindo Chatterjee": { "instrument": "Tabla", "role": "Accompanist", "gharana": "Farukhabad" }
        },
        "raags": { "Yaman": { "start": 0, "end": 1543.21 } },
        "year": 1982,
        "parentID": "63445c00dc8b9023a0974700",
        "parentTitle": "Live at Amsterdam",
        "parentTrackNumber": "2",
        "fileNumber": 17,
        "saEstimate": 146.83,
        "saVerified": true,
        "octOffset": 0,
        "fundamental": 146.83,
        "userID": "507f1f77bcf86cd799439011",
        "explicitPermissions": { "edit": [], "view": [], "publicView": false }
      },
      {
        "_id": "63445c9edc8b9023a097478a",
        "title": "Raag Bhairavi",
        "duration": 900,
        "musicians": {
          "Ali Akbar Khan": { "instrument": "Sarod", "role": "Soloist", "gharana": "Maihar" }
        },
        "raags": { "Bhairavi": { "start": 0, "end": 900 }, "Kafi": { "start": 400, "end": 900 } },
        "year": "1970",
        "saEstimate": 138.59,
        "saVerified": false,
        "userID": "62f9c1a0b8d4e51234567890",
        "explicitPermissions": { "edit": ["507f1f77bcf86cd799439011"], "view": [], "publicView": false }
      },
      {
        "_id": "5c9edc8b9023a0974789eeee",
        "performers": ["Unknown Artist"],
        "parentTitle": "An old upload",
        "parentTrackNumber": 4,
        "userID": "62f9c1a0b8d4e51234567890",
        "explicitPermissions": { "publicView": true }
      }
    ]
    """
}

final class RecordingsTests: XCTestCase {
    var server: MockServer!
    var store: MemoryTokenStore!
    var cacheRoot: URL!

    override func setUpWithError() throws {
        server = MockServer()
        try server.start()
        server.recordingMetadataJSON = RecordingFixtures.metadata
        store = MemoryTokenStore()
        store.setToken("session.jwt.v1", for: server.baseURL.absoluteString)
        cacheRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("idtap-recordings-tests/\(UUID().uuidString)", isDirectory: true)
    }
    override func tearDownWithError() throws {
        server.stop()
        try? FileManager.default.removeItem(at: cacheRoot)
    }

    func makeClient() -> IDTAPClient {
        IDTAPClient(baseURL: server.baseURL, tokenStore: store, cache: MediaCache(root: cacheRoot))
    }

    func testMapsTheRecordingProjection() async throws {
        let list = try await makeClient().audioRecordings()
        XCTAssertEqual(list.count, 3)

        let first = list[0]
        XCTAssertEqual(first.id, "63445c9edc8b9023a0974789", "_id is the audioID everything keys on")
        XCTAssertEqual(first.title, "Raag Yaman, alap–jor–jhala")
        XCTAssertEqual(first.duration ?? 0, 1543.21, accuracy: 1e-6)
        XCTAssertEqual(first.raagNames, ["Yaman"])
        XCTAssertEqual(first.year, 1982)
        XCTAssertEqual(first.parentTitle, "Live at Amsterdam")
        XCTAssertEqual(first.parentTrackNumber, "2")
        XCTAssertEqual(first.fileNumber, 17)
        XCTAssertEqual(first.saEstimate ?? 0, 146.83, accuracy: 1e-6)
        XCTAssertTrue(first.saVerified)
    }

    func testMusiciansAreListedSoloistFirst() async throws {
        let list = try await makeClient().audioRecordings()
        XCTAssertEqual(list[0].musicians.map(\.name), ["Nikhil Banerjee", "Anindo Chatterjee"])
        XCTAssertEqual(list[0].soloist, "Nikhil Banerjee")
        XCTAssertEqual(list[0].soloInstrument, "Sitar")
        XCTAssertEqual(list[0].musicians[1].role, "Accompanist")
        XCTAssertEqual(list[0].musicians[1].gharana, "Farukhabad")
        XCTAssertFalse(list[0].musicians[1].isSoloist)
    }

    func testMultipleRaagsAreSorted() async throws {
        let list = try await makeClient().audioRecordings()
        XCTAssertEqual(list[1].raagNames, ["Bhairavi", "Kafi"], "dictionary order is not stable")
    }

    func testLegacyDocumentsStillList() async throws {
        let list = try await makeClient().audioRecordings()
        let old = list[2]
        XCTAssertEqual(old.title, "An old upload", "no title: fall back to the album's")
        XCTAssertEqual(old.musicians.map(\.name), ["Unknown Artist"], "legacy `performers` array")
        XCTAssertNil(old.soloist, "a performers entry carries no role")
        XCTAssertEqual(old.parentTrackNumber, "4", "trackNumber is a number in older documents")
        XCTAssertNil(old.duration)
        XCTAssertFalse(old.saVerified)
        XCTAssertEqual(old.year, nil)
    }

    func testPermissionsAreComputedForUs() async throws {
        let client = makeClient()
        let list = try await client.audioRecordings()
        XCTAssertEqual(client.currentUser?.uid, TranscriptionFixtures.me)
        XCTAssertTrue(list[0].canEdit, "we own it")
        XCTAssertTrue(list[1].canEdit, "explicitPermissions.edit contains us")
        XCTAssertTrue(list[2].canView, "publicView")
        XCTAssertFalse(list[2].canEdit)
    }

    func testARecordingWeCannotSeeIsMarkedUnviewable() async throws {
        // The route is unfiltered, so the list contains things /getAudioRecording will 403.
        server.meDocument["_id"] = TranscriptionFixtures.other
        let list = try await makeClient().audioRecordings()
        XCTAssertFalse(list[0].canView, "someone else's private recording is listed but not openable")
        XCTAssertTrue(list[1].canEdit, "but this one is theirs")
    }

    func testRawRecordingMetadataPassthrough() async throws {
        let raw = try await makeClient().audioRecordingsJSON()
        let array = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [[String: Any]])
        XCTAssertEqual(array.count, 3)
        // fields the summary deliberately drops are still there for whoever wants them
        XCTAssertNotNil((array[0]["raags"] as? [String: Any])?["Yaman"])
    }

    func testTranscriptionsOfARecording() async throws {
        let audioID = "63445c9edc8b9023a0974789"
        server.transcriptionsOfAudioFile[audioID] = TranscriptionFixtures.projection
        let client = makeClient()
        let list = try await client.transcriptionsOfRecording(audioID: audioID)

        XCTAssertEqual(list.count, 4)
        XCTAssertTrue(list[0].canEdit)
        XCTAssertFalse(list[2].canEdit)

        let req = server.requests(path: "/getAllTranscriptionsOfAudioFile")[0]
        XCTAssertEqual(req.query["audioID"], audioID,
                       "a plain string — this route reads req.query directly, no JSON.parse")
        XCTAssertEqual(req.cookieSID, "session.jwt.v1")
        XCTAssertEqual(req.headers["x-idtap-client"], Transport.clientHeader)
    }

    func testARecordingWithNoTranscriptionsIsAnEmptyList() async throws {
        let list = try await makeClient().transcriptionsOfRecording(audioID: "nothing-here")
        XCTAssertTrue(list.isEmpty)
    }
}
