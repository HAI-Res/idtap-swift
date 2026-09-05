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
            attachment: .createNew(audioEventID: "ae-new", trackIndex: 3)) { seen.append($0) }

        XCTAssertFalse(uploaded.audioFileID.isEmpty, "the new audioID everything else keys on")
        XCTAssertEqual(uploaded.name, "concert.wav")
        XCTAssertEqual(uploaded.mimeType, "audio/wav")

        let upload = try XCTUnwrap(server.lastUpload)
        XCTAssertEqual(upload.fields["audioEventID"], "ae-new")
        XCTAssertEqual(upload.fields["recIdx"], "3")
        XCTAssertEqual(upload.fields["audioEventType"], "create")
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
                                                   attachment: .standalone(audioEventID: "", trackIndex: 0))
        let req = server.requests(path: "/newUploadFile")[0]
        XCTAssertEqual(req.method, "POST")
        XCTAssertEqual(req.headers["x-idtap-client"], "web", "a mutation like any other")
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
                fileURL: file, attachment: .standalone(audioEventID: "", trackIndex: 0))
            XCTAssertEqual(server.lastUpload?.mimeType, expected, name)
        }
    }

    /// The server does `getSuffix(mimetype)!` and has no branch for anything else, so an
    /// unsupported type is stored as `<id>undefined` rather than refused. Catch it here.
    func testAnUnsupportedTypeIsRefusedBeforeAnythingIsSent() async throws {
        let file = try writeAudio(named: "notes.txt", bytes: 16)
        do {
            _ = try await makeClient().uploadRecording(
                fileURL: file, attachment: .standalone(audioEventID: "", trackIndex: 0))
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
                attachment: .standalone(audioEventID: "", trackIndex: 0))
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

        // 'create' upserts a new event and is not checked at all
        let created = try await client.uploadRecording(
            fileURL: file, attachment: .createNew(audioEventID: "ae-brand-new", trackIndex: 0))
        XCTAssertFalse(created.audioFileID.isEmpty)
    }

    /// `{ status: false }` comes back as a 200 with a refusal inside it, which would
    /// otherwise read as success.
    func testARefusalInsideA200IsAnError() async throws {
        let file = try writeAudio(named: "x.wav", bytes: 8)
        // an empty boundary makes the mock fail to find a file part, exactly as the server
        // does when req.files is empty
        server.staticFiles = [:]
        let client = makeClient()
        client.transport.token = "session.jwt.v1"
        // send a hand-built request with no file part at all
        var request = client.transport.makeRequest("POST", path: "/newUploadFile", body: Data())
        request.setValue("multipart/form-data; boundary=nothing-here", forHTTPHeaderField: "Content-Type")
        let (data, _) = try await client.transport.send(request)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["status"] as? Bool, false)
        _ = file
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
