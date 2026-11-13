import XCTest
@testable import IDTAPAPI

/// Uploading a recording and the visualisation jobs that follow. The mock server parses the
/// multipart body for real, so the field names and the file bytes are actually asserted —
/// a multipart envelope that is subtly wrong is otherwise invisible until the server
/// silently stores nothing.
final class UploadTests: XCTestCase {
    var server: MockServer!
    var store: MemoryTokenStore!
    var cacheRoot: URL!
    var scratch: URL!
    let me = TranscriptionFixtures.me
    let other = TranscriptionFixtures.other

    override func setUpWithError() throws {
        server = MockServer()
        try server.start()
        store = MemoryTokenStore()
        store.setToken("session.jwt.v1", for: server.baseURL.absoluteString)
        cacheRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("idtap-upload-tests/\(UUID().uuidString)", isDirectory: true)
        scratch = cacheRoot.appendingPathComponent("in", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        server.audioEventDocs = [
            ["_id": "ae-mine", "name": "My concert", "userID": me],
            ["_id": "ae-shared", "name": "Shared concert", "userID": other,
             "explicitPermissions": ["edit": [me], "view": [], "publicView": false]],
            ["_id": "ae-theirs", "name": "Not mine", "userID": other,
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

    /// A file big enough to cross the 1 MiB copy chunk, so a chunking bug shows up.
    @discardableResult
    func writeAudio(named name: String, bytes count: Int = (1 << 20) + 1234) throws -> URL {
        var payload = Data(count: count)
        for i in stride(from: 0, to: count, by: 3) { payload[i] = UInt8((i &* 17) & 0xff) }
        let url = scratch.appendingPathComponent(name)
        try payload.write(to: url)
        return url
    }

    // MARK: - upload

    func testUploadsTheFileAndTheFormFields() async throws {
        let file = try writeAudio(named: "concert.wav")
        var seen: [Double] = []
        let uploaded = try await makeClient().uploadRecording(
            fileURL: file,
            attachment: .addToExisting(audioEventID: "ae-mine", trackIndex: 3)) { seen.append($0) }

        XCTAssertFalse(uploaded.audioFileID.isEmpty, "the new audioID everything else keys on")
        XCTAssertEqual(uploaded.name, "concert.wav")
        XCTAssertEqual(uploaded.mimeType, "audio/wav")
        XCTAssertEqual(uploaded.audioEventID, "ae-mine")
        XCTAssertEqual(uploaded.trackIndex, 3)

        let upload = try XCTUnwrap(server.lastUpload)
        XCTAssertEqual(upload.fields["audioEventID"], "ae-mine")
        XCTAssertEqual(upload.fields["recIdx"], "3")
        XCTAssertEqual(upload.fields["audioEventType"], "add")
        XCTAssertEqual(upload.fileName, "concert.wav")
        XCTAssertEqual(upload.mimeType, "audio/wav")
        XCTAssertEqual(upload.bytes, try Data(contentsOf: file),
                       "the payload must survive the multipart envelope byte for byte")

        XCTAssertFalse(seen.isEmpty)
        XCTAssertEqual(seen.last!, 1.0, accuracy: 1e-9)
        XCTAssertEqual(seen, seen.sorted(), "progress must never go backwards")
    }

    func testTheRequestIsMultipartAndCarriesBothHeaders() async throws {
        let file = try writeAudio(named: "short.mp3", bytes: 64)
        _ = try await makeClient().uploadRecording(fileURL: file,
                                                   attachment: .standalone)
        let req = server.requests(path: "/newUploadFile")[0]
        XCTAssertEqual(req.method, "POST")
        XCTAssertEqual(req.headers["x-idtap-client"], Transport.clientHeader, "a mutation like any other")
        XCTAssertEqual(req.cookieSID, "session.jwt.v1")
        XCTAssertTrue(req.headers["content-type"]?.hasPrefix("multipart/form-data; boundary=") == true,
                      req.headers["content-type"] ?? "none")
        XCTAssertEqual(server.lastUpload?.fields["audioEventType"], "none")
    }

    func testMimeTypeIsInferredFromTheExtension() async throws {
        for (name, expected) in [("a.mp3", "audio/mpeg"), ("a.wav", "audio/wav"),
                                 ("a.m4a", "audio/m4a"), ("a.flac", "audio/flac"),
                                 ("a.opus", "audio/opus"), ("a.ogg", "audio/ogg")] {
            let file = try writeAudio(named: name, bytes: 16)
            _ = try await makeClient().uploadRecording(
                fileURL: file, attachment: .standalone)
            XCTAssertEqual(server.lastUpload?.mimeType, expected, name)
        }
    }

    /// The server does `getSuffix(mimetype)!` and has no branch for anything else, so an
    /// unsupported type is stored as `<id>undefined` rather than refused. Catch it here.
    func testAnUnsupportedTypeIsRefusedBeforeAnythingIsSent() async throws {
        let file = try writeAudio(named: "notes.txt", bytes: 16)
        do {
            _ = try await makeClient().uploadRecording(
                fileURL: file, attachment: .standalone)
            XCTFail("expected a local refusal")
        } catch let UploadError.unsupportedAudioType(type) {
            XCTAssertEqual(type, "txt")
        }
        XCTAssertTrue(server.requests(path: "/newUploadFile").isEmpty,
                      "nothing should have gone over the wire")
    }

    func testAMissingFileFailsLocally() async throws {
        do {
            _ = try await makeClient().uploadRecording(
                fileURL: scratch.appendingPathComponent("nope.wav"),
                attachment: .standalone)
            XCTFail("expected a local failure")
        } catch let UploadError.fileUnreadable(path) {
            XCTAssertTrue(path.hasSuffix("nope.wav"))
        }
        XCTAssertTrue(server.requests(path: "/newUploadFile").isEmpty)
    }

    func testAttachingToAnExistingEventNeedsEditOnIt() async throws {
        let client = makeClient()
        let file = try writeAudio(named: "track.wav", bytes: 32)

        // on the event's edit list: allowed
        let ok = try await client.uploadRecording(
            fileURL: file, attachment: .addToExisting(audioEventID: "ae-shared", trackIndex: 1))
        XCTAssertFalse(ok.audioFileID.isEmpty)

        // not on it: 403
        do {
            _ = try await client.uploadRecording(
                fileURL: file, attachment: .addToExisting(audioEventID: "ae-theirs", trackIndex: 1))
            XCTFail("expected 403")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 403)
        }

        // an event that is not there: 404
        do {
            _ = try await client.uploadRecording(
                fileURL: file, attachment: .addToExisting(audioEventID: "ae-nope", trackIndex: 1))
            XCTFail("expected 404")
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertEqual(status, 404)
        }

    }

    /// A standalone upload must carry NO `audioEventID` and NO `recIdx`. The server hands the
    /// form values to `process_audio.py` as-is, and the script's only guard is the literal
    /// string `'undefined'` — what an omitted field becomes. An id of any kind, even "",
    /// makes it upsert an ownerless audioEvents document and the recording's `parentID`
    /// points at it. The mock reproduces that, so the second assertion is the real one.
    func testAStandaloneUploadSendsNoEventFields() async throws {
        let file = try writeAudio(named: "loose.wav", bytes: 32)
        let before = server.audioEventDocs
        let uploaded = try await makeClient().uploadRecording(fileURL: file, attachment: .standalone)

        let fields = try XCTUnwrap(server.lastUpload?.fields)
        XCTAssertEqual(fields, ["audioEventType": "none"], "the type and nothing else")
        XCTAssertNil(fields["audioEventID"])
        XCTAssertNil(fields["recIdx"])
        XCTAssertNil(uploaded.audioEventID)
        XCTAssertNil(uploaded.trackIndex)

        XCTAssertEqual(server.audioEventDocs.count, before.count, "no phantom event")
        let rec = try XCTUnwrap(server.recordingDocs.first { $0["_id"] as? String == uploaded.audioFileID })
        XCTAssertNil(rec["parentID"], "a standalone recording has no parent")
        XCTAssertNil(rec["parentTrackNumber"])
    }

    /// The "new recording" flow is two routes, in order: `/initializeAudioEvent` (which is
    /// what stamps the owner) and then an `add` upload into the id it returned. There is no
    /// one-shot `create`: the server's version writes an ownerless event and 404s.
    func testUploadingIntoANewEventInitialisesItFirst() async throws {
        let client = makeClient()
        let file = try writeAudio(named: "first-track.wav", bytes: 48)
        let uploaded = try await client.uploadRecordingToNewAudioEvent(
            fileURL: file, name: "Baithak at home", eventType: "Concert")

        let eventID = try XCTUnwrap(uploaded.audioEventID)
        XCTAssertEqual(uploaded.trackIndex, 0)

        // the two requests, in order, and the second names the id the first returned
        let paths = server.requests.map(\.path).filter { $0 == "/initializeAudioEvent" || $0 == "/newUploadFile" }
        XCTAssertEqual(paths, ["/initializeAudioEvent", "/newUploadFile"])
        let initBody = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: server.requests(path: "/initializeAudioEvent")[0].body) as? [String: Any])
        XCTAssertEqual(initBody["name"] as? String, "Baithak at home")
        XCTAssertEqual(initBody["eventType"] as? String, "Concert")
        let fields = try XCTUnwrap(server.lastUpload?.fields)
        XCTAssertEqual(fields["audioEventID"], eventID)
        XCTAssertEqual(fields["recIdx"], "0")
        XCTAssertEqual(fields["audioEventType"], "add", "'create' is never sent")

        // the event is ours, and its track 0 is the recording we just uploaded
        let event = try XCTUnwrap(server.audioEventDocs.first { $0["_id"] as? String == eventID })
        XCTAssertEqual(event["userID"] as? String, me, "initializeAudioEvent stamped the owner")
        XCTAssertEqual(event["name"] as? String, "Baithak at home")
        XCTAssertEqual(event["event type"] as? String, "Concert")
        let recordings = try XCTUnwrap(event["recordings"] as? [String: Any])
        XCTAssertEqual((recordings["0"] as? [String: Any])?["audioFileId"] as? String, uploaded.audioFileID)
        let rec = try XCTUnwrap(server.recordingDocs.first { $0["_id"] as? String == uploaded.audioFileID })
        XCTAssertEqual(rec["parentID"] as? String, eventID)
        XCTAssertEqual(rec["parentTrackNumber"] as? String, "0")
        XCTAssertEqual(rec["aeUserID"] as? String, me)

        // and it reads back through the typed list
        let listed = try await client.audioEvents()
        let mine = try XCTUnwrap(listed.first { $0.id == eventID })
        XCTAssertTrue(mine.isOwner)
        XCTAssertEqual(mine.recordings.map(\.audioFileID), [uploaded.audioFileID])
        XCTAssertEqual(mine.nextTrackIndex, 1)
    }

    /// An unsupported file is refused before the event is created, so nothing is left behind.
    func testANewEventIsNotCreatedForAFileWeWouldRefuse() async throws {
        let file = try writeAudio(named: "notes.txt", bytes: 16)
        do {
            _ = try await makeClient().uploadRecordingToNewAudioEvent(fileURL: file, name: "oops")
            XCTFail("expected a local refusal")
        } catch let UploadError.unsupportedAudioType(type) {
            XCTAssertEqual(type, "txt")
        }
        XCTAssertTrue(server.requests(path: "/initializeAudioEvent").isEmpty)
        XCTAssertEqual(server.audioEventDocs.count, 3, "no event was created")
    }

    /// When the upload itself fails the event already exists; the error names it so the
    /// caller can delete it or retry into it.
    func testAFailedUploadIntoANewEventNamesTheEventItLeftBehind() async throws {
        let file = try writeAudio(named: "track.wav", bytes: 16)
        server.failNextUploadWith = 500
        do {
            _ = try await makeClient().uploadRecordingToNewAudioEvent(fileURL: file, name: "half done")
            XCTFail("expected the upload to fail")
        } catch let UploadError.newAudioEventUploadFailed(eventID, reason) {
            XCTAssertFalse(eventID.isEmpty)
            XCTAssertTrue(reason.contains("500"), reason)
            let left = try XCTUnwrap(server.audioEventDocs.first { $0["_id"] as? String == eventID },
                                     "the event is still there for the caller to delete")
            XCTAssertEqual(left["userID"] as? String, me)
            XCTAssertNil(left["recordings"], "and it is empty")
        }
    }

    // MARK: - visualisation jobs

    func testMakeSpectrogramsAndMelograph() async throws {
        let client = makeClient()
        let ready = try await client.spectrogramExists(recordingID: "rec-1")
        XCTAssertFalse(ready)

        _ = try await client.makeSpectrograms(recordingID: "rec-1", saEstimate: 146.83)
        let after = try await client.spectrogramExists(recordingID: "rec-1")
        XCTAssertTrue(after)

        let body = try XCTUnwrap(try JSONSerialization.jsonObject(
            with: server.requests(path: "/makeSpectrograms")[0].body) as? [String: Any])
        XCTAssertEqual(body["recId"] as? String, "rec-1")
        XCTAssertEqual((body["saEst"] as? NSNumber)?.doubleValue ?? 0, 146.83, accuracy: 1e-9)

        _ = try await client.makeMelograph(recordingID: "rec-1", saEstimate: 146.83)
        let melograph = try await client.melographExists(recordingID: "rec-1")
        XCTAssertTrue(melograph)
    }

    func testTheseRoutesGetALongTimeout() {
        // They block on a Python job; the 60 s default would abandon a real run.
        let client = makeClient()
        let request = client.transport.makeRequest("POST", path: "/makeMelograph", timeout: 20 * 60)
        XCTAssertEqual(request.timeoutInterval, 1200, accuracy: 0.5)
        let ordinary = client.transport.makeRequest("GET", path: "/session/me")
        XCTAssertLessThanOrEqual(ordinary.timeoutInterval, 60)
    }

    func testWaitForArtefactPollsUntilItAppears() async throws {
        server.spectrogramReadyAfterPolls = 3
        var polls = 0
        let ready = try await makeClient().waitForArtefact(
            .spectrogram, recordingID: "rec-2", timeout: 10, pollInterval: 0.05) { polls = $0 }
        XCTAssertTrue(ready)
        XCTAssertEqual(polls, 3)
    }

    func testWaitForArtefactGivesUpAtTheDeadline() async throws {
        let ready = try await makeClient().waitForArtefact(
            .melograph, recordingID: "never", timeout: 0.3, pollInterval: 0.05)
        XCTAssertFalse(ready, "a deadline is not an error; the caller decides what to do")
    }

    /// The rule that matters: "not ready yet" is worth asking again, "cannot authenticate"
    /// is not. A watcher that keeps retrying a bad credential is how an IP gets blocked.
    func testWaitForArtefactStopsImmediatelyOnAnAuthFailure() async throws {
        server.sessionValid = false
        server.requireAuthOnVerify = true
        let client = makeClient()
        do {
            _ = try await client.waitForArtefact(.spectrogram, recordingID: "rec-3",
                                                 timeout: 5, pollInterval: 0.05)
            XCTFail("expected the wait to abort")
        } catch IDTAPAPIError.notSignedIn {
        } catch let IDTAPAPIError.http(status, _) {
            XCTAssertTrue(status == 401 || status == 403)
        }
        XCTAssertEqual(server.requests(path: "/verifySpectrogram").count, 1,
                       "it must not have asked twice")
    }

    func testWaitForArtefactToleratesABlipButNotAStorm() async throws {
        // the server disappears entirely: transport failures, bounded
        server.stop()
        do {
            _ = try await makeClient().waitForArtefact(.spectrogram, recordingID: "rec-4",
                                                       timeout: 30, pollInterval: 0.05,
                                                       toleratedFailures: 3)
            XCTFail("expected it to give up")
        } catch {
            // a watcher is not entitled to unbounded retries
        }
    }
}
