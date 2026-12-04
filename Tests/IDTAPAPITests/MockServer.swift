import Foundation
import Network
@testable import IDTAPAPI

/// A stand-in for swara.studio on 127.0.0.1.
///
/// It implements the handful of routes this package uses, with the server's actual quirks:
/// JSON-literal query values, the `sid` cookie as the only identity, the sliding
/// `Set-Cookie` re-issue, `X-IDTAP-Client` on mutations, and byte-range media. Every
/// request is recorded so tests can assert on what went over the wire — which is the whole
/// point, since "did we send the cookie" is not observable from the response.
///
/// The real server is never contacted by the test suite.
final class MockServer: @unchecked Sendable {
    struct RecordedRequest {
        var method: String
        var path: String
        var query: [String: String]
        var headers: [String: String]
        var body: Data
        var cookieSID: String? {
            guard let raw = headers["cookie"] else { return nil }
            return Transport.sidCookie(inSetCookie: raw)
        }
    }

    private let queue = DispatchQueue(label: "mock.server")
    private var listener: NWListener?
    private(set) var port: UInt16 = 0
    private let lock = NSLock()
    private var _requests: [RecordedRequest] = []

    var requests: [RecordedRequest] {
        lock.lock(); defer { lock.unlock() }
        return _requests
    }
    func requests(path: String) -> [RecordedRequest] { requests.filter { $0.path == path } }
    func clearRequests() { lock.lock(); _requests = []; lock.unlock() }

    // --- fixture state the tests set up ---
    var validToken = "session.jwt.v1"
    /// Set to hand out a rotated token on the next response (the sliding-session re-issue).
    var reissueToken: String?
    /// code → (verifier challenge, user JSON) for /session/desktop/exchange.
    var pendingCodes: [String: String] = [:]      // code → expected challenge
    var exchangeUser: [String: Any] = ["sub": "google-sub", "uid": "507f1f77bcf86cd799439011",
                                       "email": "jon@example.com", "name": "Jon Myers"]
    var meDocument: [String: Any] = ["_id": "507f1f77bcf86cd799439011", "sub": "google-sub",
                                     "email": "jon@example.com", "name": "Jon Myers"]
    var transcriptionsJSON = "[]"
    /// When set, `/updateTranscription` answers as the PROP-8 write guard does on a refusal.
    var writeGuardReasons: [String]?
    var oneTranscriptionJSON = #"{"_id":"abc","title":"one"}"#
    var raagRuleJSON = #"{"rules":{},"updatedDate":"2024-01-01T00:00:00.000Z"}"#
    var audioRecordingJSON = #"{"_id":"rec","duration":1234.5,"title":"a recording"}"#
    var recordingMetadataJSON = "[]"
    /// The transcriptions collection, as documents, so the library routes can be round
    /// trips: ownership and edit rights actually decide who gets a 403.
    var transcriptionDocs: [[String: Any]] = []
    var collectionDocs: [[String: Any]] = []
    /// Ids handed out by inserts, in order, so a test can predict them.
    var nextInsertedID = "000000000000000000000001"
    var userDocs: [[String: Any]] = []
    var musicianDocs: [[String: Any]] = []
    var gharanaDocs: [[String: Any]] = []
    var ragaNames: [String] = []
    var instrumentDocs: [[String: Any]] = []
    var eventTypeNames: [String] = []
    var performanceSectionNames: [String] = []
    /// The single location document: continent -> country -> [city].
    var locationDoc: [String: [String: [String]]] = [:]
    var recordingDocs: [[String: Any]] = []
    var audioEventDocs: [[String: Any]] = []
    /// Recording ids whose spectrogram / melograph exist on disk.
    var spectrogramsReady: Set<String> = []
    var melographsReady: Set<String> = []
    /// Report the spectrogram ready only from the Nth poll onward, so a wait loop can be
    /// tested without actually waiting.
    var spectrogramReadyAfterPolls: Int?
    private var verifySpectrogramPolls = 0
    /// The real /verifySpectrogram needs no session. Set this to make it demand one, to
    /// exercise a poll loop meeting an expired credential.
    var requireAuthOnVerify = false
    /// The last multipart upload, parsed.
    var lastUpload: (fields: [String: String], fileName: String?, mimeType: String?, bytes: Data)?
    /// Answer the next /newUploadFile with this status and nothing else, once — the server
    /// falling over in process_audio.py, from the client's side.
    var failNextUploadWith: Int?
    /// Keyed by the audioID the route is asked for.
    var transcriptionsOfAudioFile: [String: String] = [:]
    /// server path → bytes, for the static media routes.
    var staticFiles: [String: Data] = [:]
    /// Paths that should drop the connection mid-body exactly once, to exercise resume.
    var truncateOnce: Set<String> = []
    /// Paths that should answer 404.
    var missing: Set<String> = []
    /// When false, /session/me answers 401 (an expired or revoked token).
    var sessionValid = true
    /// The server's constant allow-list (authRoutes.ts ALLOWED_DESKTOP_REDIRECTS).
    var allowedRedirects: Set<String> = [NativeAuth.callbackURL]
    /// `users.savedSettings` and `users.defaultSettingsID`, with real state so the display
    /// settings round trips can be asserted rather than mocked one call at a time.
    var savedSettings: [[String: Any]] = []
    var defaultSettingsID: String?

    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }

    func start() throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        params.allowLocalEndpointReuse = true
        let listener = try NWListener(using: params)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            connection.start(queue: self.queue)
            serveOneRequest(on: connection, queue: self.queue) { head, body, respond in
                self.route(head: head, body: body, connection: connection, respond: respond)
            }
        }
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.start(queue: queue)
        _ = ready.wait(timeout: .now() + 5)
        port = listener.port?.rawValue ?? 0
    }

    func stop() { listener?.cancel(); listener = nil }

    // MARK: - helpers

    /// The uid the mock's session belongs to.
    var meUID: String { (meDocument["_id"] as? String) ?? "" }

    private func mintID() -> String {
        let id = nextInsertedID
        // increment the hex string so successive inserts differ
        if let n = UInt64(id.suffix(8), radix: 16) {
            nextInsertedID = String(id.prefix(16)) + String(format: "%08llx", n + 1)
        }
        return id
    }

    private func canView(_ doc: [String: Any]) -> Bool {
        if doc["userID"] as? String == meUID { return true }
        let ep = doc["explicitPermissions"] as? [String: Any]
        if ep?["publicView"] as? Bool == true { return true }
        if (ep?["edit"] as? [String])?.contains(meUID) == true { return true }
        if (ep?["view"] as? [String])?.contains(meUID) == true { return true }
        if let p = doc["permissions"] as? String { return p == "Public" || p == "Publicly Editable" }
        return false
    }

    /// The list route's `.collation({locale: 'en'}).sort(...)`: case-insensitive on the key,
    /// documents missing the key first (Mongo sorts null before everything), then reversed
    /// for descending. Enough to make the direction observable from a test.
    static func sorted(_ arrayJSON: String, by key: String, ascending: Bool) -> String {
        guard let docs = try? JSONSerialization.jsonObject(with: Data(arrayJSON.utf8)) as? [[String: Any]] else {
            return arrayJSON
        }
        let ordered = docs.sorted { a, b in
            let x = (a[key] as? String)?.lowercased(), y = (b[key] as? String)?.lowercased()
            switch (x, y) {
            case (nil, nil): return false
            case (nil, _): return true
            case (_, nil): return false
            case (let x?, let y?): return x < y
            }
        }
        let out = ascending ? ordered : ordered.reversed()
        return String(data: try! JSONSerialization.data(withJSONObject: out), encoding: .utf8)!
    }

    /// `$set` with a dotted Mongo path, which is how saveAudioMetadata addresses a nested
    /// track (`recordings.0.musicians`).
    static func applyDotted(_ doc: [String: Any], _ path: String, _ value: Any) -> [String: Any] {
        var doc = doc
        let parts = path.split(separator: ".").map(String.init)
        guard parts.count > 1 else { doc[path] = value; return doc }
        let head = doc[parts[0]] as? [String: Any] ?? [:]
        let rest = parts.dropFirst().joined(separator: ".")
        doc[parts[0]] = applyDotted(head, rest, value)
        return doc
    }

    /// Collections carry the OBJECT permissions shape, so edit lives at
    /// `permissions.edit`, not `explicitPermissions.edit`.
    func canEditCollection(_ doc: [String: Any]) -> Bool {
        if doc["userID"] as? String == meUID { return true }
        let perms = doc["permissions"] as? [String: Any]
        return (perms?["edit"] as? [String])?.contains(meUID) ?? false
    }

    // --- multipart, enough of it to assert on an upload ---

    static func boundary(in contentType: String) -> String? {
        guard let range = contentType.range(of: "boundary=") else { return nil }
        return String(contentType[range.upperBound...]).trimmingCharacters(in: .whitespaces)
    }

    struct MultipartFile { var fileName: String?; var mimeType: String?; var bytes: Data }

    static func parseMultipart(body: Data, boundary: String)
        -> (fields: [String: String], file: MultipartFile?)? {
        let delimiter = Data("--\(boundary)".utf8)
        var parts: [Data] = []
        var searchFrom = body.startIndex
        var previous: Int? = nil
        while let found = body.range(of: delimiter, in: searchFrom..<body.endIndex) {
            if let start = previous { parts.append(body.subdata(in: start..<found.lowerBound)) }
            previous = found.upperBound
            searchFrom = found.upperBound
        }
        guard !parts.isEmpty else { return nil }

        var fields: [String: String] = [:]
        var file: MultipartFile?
        for part in parts {
            guard let headEnd = part.range(of: Data("\r\n\r\n".utf8)) else { continue }
            guard let headers = String(data: part.subdata(in: part.startIndex..<headEnd.lowerBound),
                                       encoding: .utf8) else { continue }
            // strip the trailing CRLF that precedes the next boundary
            var payload = part.subdata(in: headEnd.upperBound..<part.endIndex)
            if payload.count >= 2 { payload = payload.dropLast(2) }

            let name = value(of: "name", in: headers)
            let fileName = value(of: "filename", in: headers)
            if let fileName {
                let mime = headers.split(whereSeparator: { $0 == "\r\n" || $0 == "\n" })
                    .first { $0.lowercased().hasPrefix("content-type:") }
                    .map { String($0.dropFirst("content-type:".count)).trimmingCharacters(in: .whitespaces) }
                file = MultipartFile(fileName: fileName, mimeType: mime, bytes: Data(payload))
            } else if let name {
                fields[name] = String(data: payload, encoding: .utf8) ?? ""
            }
        }
        return (fields, file)
    }

    private static func value(of key: String, in headers: String) -> String? {
        guard let range = headers.range(of: key + "=\"") else { return nil }
        let rest = headers[range.upperBound...]
        guard let end = rest.firstIndex(of: "\"") else { return nil }
        return String(rest[..<end])
    }

    private func canEditDoc(_ doc: [String: Any]) -> Bool {
        if doc["userID"] as? String == meUID { return true }
        if ((doc["explicitPermissions"] as? [String: Any])?["edit"] as? [String])?.contains(meUID) == true { return true }
        if let p = doc["permissions"] as? String { return p == "Publicly Editable" }
        return false
    }

    /// The shared shape of the four transcription-metadata mutations: find by an
    /// id field whose NAME differs per route, check 404 then 403, then apply.
    private func mutateTranscription(head: HTTPRequestHead, body: Data, idKey: String,
                                     ownerOnly: Bool, authed: Bool, extra: [String: String],
                                     respond: @escaping (Data) -> Void,
                                     apply: (inout [String: Any], [String: Any]) -> Void) {
        func json(_ status: Int, _ text: String) -> Data {
            HTTPResponseBuilder.json(status: status, Data(text.utf8), extraHeaders: extra)
        }
        guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
        guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let id = obj[idKey] as? String else { respond(json(400, "{}")); return }
        guard let idx = transcriptionDocs.firstIndex(where: { $0["_id"] as? String == id }) else {
            respond(json(404, #"{"error":"not found"}"#)); return
        }
        let allowed = ownerOnly ? (transcriptionDocs[idx]["userID"] as? String == meUID)
                                : canEditDoc(transcriptionDocs[idx])
        guard allowed else { respond(json(403, #"{"error":"forbidden"}"#)); return }
        var doc = transcriptionDocs[idx]
        apply(&doc, obj)
        transcriptionDocs[idx] = doc
        respond(json(200, #"{"acknowledged":true,"matchedCount":1,"modifiedCount":1}"#))
    }

    // MARK: - routing

    private func route(head: HTTPRequestHead, body: Data, connection: NWConnection,
                       respond: @escaping (Data) -> Void) {
        lock.lock()
        _requests.append(RecordedRequest(method: head.method, path: head.path, query: head.query,
                                         headers: head.headers, body: body))
        lock.unlock()

        let sid = head.headers["cookie"].flatMap { Transport.sidCookie(inSetCookie: $0) }
        let authed = sid == validToken && sessionValid

        // Sliding session: hand back a fresh cookie once, exactly as server.ts:213-222 does
        // past half the token's life.
        var extra: [String: String] = [:]
        if authed, let next = reissueToken {
            extra["Set-Cookie"] = "sid=\(next); Path=/; HttpOnly; SameSite=Lax; Expires=Wed, 09 Jun 2027 10:18:14 GMT"
            reissueToken = nil
            validToken = next
        }

        func json(_ status: Int, _ text: String) -> Data {
            HTTPResponseBuilder.json(status: status, Data(text.utf8), extraHeaders: extra)
        }

        // requireCsrfHeader (server.ts:246-252) on mutations.
        let isMutation = ["/updateTranscription", "/session/logout", "/saveDisplaySettings",
                          "/updateDisplaySettings", "/setDefaultSettings",
                          "/insertNewTranscription", "/cloneTranscription", "/oneTranscription",
                          "/updateTranscriptionTitle", "/updateTranscriptionPermissions",
                          "/updateTranscriptionOwner", "/updateVisibility",
                          "/deleteDisplaySettings", "/addTranscriptionToCollection",
                          "/removeTranscriptionFromCollection", "/createCollection",
                          "/updateCollection", "/deleteCollection", "/newUploadFile",
                          "/makeSpectrograms", "/makeMelograph",
                          "/addRecordingToCollection", "/removeRecordingFromCollection",
                          "/addAudioEventToCollection", "/removeAudioEventFromCollection",
                          "/initializeAudioEvent", "/cleanEmptyDoc", "/saveAudioMetadata",
                          "/updateAudioRecording", "/updateSaEstimate", "/deleteRecording",
                          "/deleteAudioEvent", "/addMusicianToDB", "/addGharanaToDB",
                          "/addCountryToDB", "/addCityToDB", "/addRaagToDB"].contains(head.path)
        // The 0.3.0 CSRF check: bare "web" (tabs from before the deploy) or <client>/<semver>.
        let client = head.headers["x-idtap-client"] ?? ""
        let clientOK = client == "web"
            || client.range(of: #"^(web|python|swift)/\d+\.\d+\.\d+$"#, options: .regularExpression) != nil
        if isMutation && !clientOK {
            respond(json(403, #"{"error":"missing client header"}"#)); return
        }

        switch (head.method, head.path) {
        case ("POST", "/session/desktop/exchange"):
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let code = obj["code"] as? String, let verifier = obj["code_verifier"] as? String else {
                respond(json(400, #"{"error":"invalid_request"}"#)); return
            }
            guard let expected = pendingCodes.removeValue(forKey: code),
                  PKCE.challenge(for: verifier) == expected else {
                respond(json(401, #"{"error":"invalid_grant"}"#)); return
            }
            let payload: [String: Any] = ["token": validToken, "user": exchangeUser]
            respond(json(200, String(data: try! JSONSerialization.data(withJSONObject: payload), encoding: .utf8)!))

        // The native (iPad) leg: /auth/desktop with an allow-listed custom-scheme redirect.
        // Mirrors idtap-platform PR #50; the browser + Google legs are played by the test's
        // FakeWebAuthenticator, so all this route has to do is validate its parameters.
        case ("GET", "/auth/desktop"):
            let state = head.query["state"] ?? ""
            let challenge = head.query["challenge"] ?? ""
            let redirect = head.query["redirect"]
            let hasPort = head.query["port"] != nil
            guard PKCE.isValidState(state), PKCE.isValidChallenge(challenge) else {
                respond(HTTPResponseBuilder.html(status: 400, "Invalid desktop login request.")); return
            }
            if let redirect {
                guard allowedRedirects.contains(redirect), !hasPort else {
                    respond(HTTPResponseBuilder.html(status: 400, "Invalid desktop login request.")); return
                }
            } else {
                guard let port = head.query["port"].flatMap(Int.init), (1024...65535).contains(port) else {
                    respond(HTTPResponseBuilder.html(status: 400, "Invalid desktop login request.")); return
                }
            }
            respond(HTTPResponseBuilder.response(status: 302, headers: ["Location": "https://accounts.google.com/o/oauth2/v2/auth"]))

        case ("GET", "/session/me"):
            guard authed else { respond(json(401, #"{"error":"not authenticated"}"#)); return }
            respond(json(200, String(data: try! JSONSerialization.data(withJSONObject: meDocument), encoding: .utf8)!))

        case ("POST", "/session/logout"):
            var h = extra
            h["Set-Cookie"] = "sid=; Path=/; Max-Age=0"
            respond(HTTPResponseBuilder.json(status: 200, Data(#"{"ok":true}"#.utf8), extraHeaders: h))

        case ("GET", "/getAllTranscriptions"):
            // The server JSON.parses these; a client that forgets the quotes gets a 500.
            guard let key = head.query["sortKey"], key.hasPrefix("\""), key.hasSuffix("\""),
                  let dir = head.query["sortDir"],
                  let parsedDir = try? JSONSerialization.jsonObject(with: Data(dir.utf8),
                                                                    options: .fragmentsAllowed) else {
                respond(json(500, #"{"error":"SyntaxError: Unexpected token in JSON"}"#)); return
            }
            // server.ts:486 — `sortDir === '1' ? 1 : -1` on the PARSED value. Only the JSON
            // string "1" sorts ascending; the number 1 (or anything else) comes back
            // descending, silently.
            let ascending = (parsedDir as? String) == "1"
            let sortKey = String(key.dropFirst().dropLast())
            respond(json(200, MockServer.sorted(transcriptionsJSON, by: sortKey, ascending: ascending)))

        case ("POST", "/getOneTranscription"):
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  obj["_id"] != nil else { respond(json(400, "{}")); return }
            respond(json(200, oneTranscriptionJSON))

        case ("GET", "/getAllAudioRecordingMetadata"):
            // Unfiltered on the real server: it projects the whole collection.
            respond(json(200, recordingMetadataJSON))

        case ("GET", "/getAllTranscriptionsOfAudioFile"):
            // Plain string, not a JSON literal — this route reads req.query directly.
            guard let audioID = head.query["audioID"] else { respond(json(400, "{}")); return }
            respond(json(200, transcriptionsOfAudioFile[audioID] ?? "[]"))

        case ("GET", "/getRaagRule"):
            respond(json(200, raagRuleJSON))

        case ("GET", "/getAudioRecording"):
            guard head.query["_id"] != nil else { respond(json(400, "{}")); return }
            respond(json(200, audioRecordingJSON))

        // --- display settings (server.ts:2188-2270) ---

        case ("GET", "/getSavedSettings"):
            // Signed out is []rather than a 401.
            guard authed else { respond(json(200, "[]")); return }
            respond(json(200, String(data: try! JSONSerialization.data(withJSONObject: savedSettings), encoding: .utf8)!))

        case ("POST", "/saveDisplaySettings"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let settings = obj["settings"] as? [String: Any] else {
                respond(json(400, "{}")); return
            }
            savedSettings.append(settings)
            respond(json(200, #"{"acknowledged":true,"modifiedCount":1}"#))

        case ("POST", "/updateDisplaySettings"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let uniqueId = obj["uniqueId"] as? String,
                  let settings = obj["settings"] as? [String: Any] else {
                respond(json(400, "{}")); return
            }
            guard let idx = savedSettings.firstIndex(where: { $0["uniqueId"] as? String == uniqueId }) else {
                // the server matches on the id; it does not create
                respond(HTTPResponseBuilder.response(status: 404, headers: extra,
                                                     body: Data("User or display settings not found".utf8)))
                return
            }
            savedSettings[idx] = settings
            respond(json(200, #"{"acknowledged":true,"matchedCount":1}"#))

        case ("GET", "/getDefaultSettings"):
            guard authed else { respond(json(200, "\"\(DisplaySettings.builtInDefaultID)\"")); return }
            respond(json(200, "\"\(defaultSettingsID ?? DisplaySettings.builtInDefaultID)\""))

        case ("POST", "/setDefaultSettings"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let id = obj["settingsID"] as? String else { respond(json(400, "{}")); return }
            defaultSettingsID = id
            respond(json(200, #"{"acknowledged":true,"modifiedCount":1}"#))

        // --- library management ---
        //
        // These carry real state, because the point of testing them is the 403/404 the
        // server gives back: ownership vs. edit rights is the whole difference between
        // /updateTranscriptionTitle and /oneTranscription.

        case ("POST", "/insertNewTranscription"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard var doc = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                respond(json(400, "{}")); return
            }
            let id = mintID()
            doc["_id"] = id
            doc["userID"] = meUID          // the server stamps the owner from the session
            transcriptionDocs.append(doc)
            respond(json(200, #"{"acknowledged":true,"insertedId":"\#(id)"}"#))

        case ("POST", "/cloneTranscription"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let source = obj["id"] as? String else { respond(json(400, "{}")); return }
            guard var copy = transcriptionDocs.first(where: { $0["_id"] as? String == source }) else {
                respond(HTTPResponseBuilder.response(status: 404, headers: extra,
                                                     body: Data("Transcription not found".utf8)))
                return
            }
            guard canView(copy) else { respond(json(403, #"{"error":"forbidden"}"#)); return }
            let newID = mintID()
            copy["_id"] = newID
            copy["userID"] = meUID          // the cloner owns the copy
            copy["title"] = obj["title"]
            copy["permissions"] = obj["permissions"]
            copy["name"] = obj["name"]
            copy["family_name"] = obj["family_name"]
            copy["given_name"] = obj["given_name"]
            if let ep = obj["explicitPermissions"] { copy["explicitPermissions"] = ep }
            transcriptionDocs.append(copy)
            respond(json(200, #"{"acknowledged":true,"insertedId":"\#(newID)"}"#))

        case ("DELETE", "/oneTranscription"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let id = obj["_id"] as? String else { respond(json(400, "{}")); return }
            guard let idx = transcriptionDocs.firstIndex(where: { $0["_id"] as? String == id }) else {
                respond(json(404, #"{"error":"not found"}"#)); return
            }
            // OWNER only — edit rights are not enough.
            guard transcriptionDocs[idx]["userID"] as? String == meUID else {
                respond(json(403, #"{"error":"forbidden"}"#)); return
            }
            transcriptionDocs.remove(at: idx)
            respond(json(200, #"{"acknowledged":true,"deletedCount":1}"#))

        case ("POST", "/updateTranscriptionTitle"):
            mutateTranscription(head: head, body: body, idKey: "id", ownerOnly: false,
                                authed: authed, extra: extra, respond: respond) { doc, obj in
                doc["title"] = obj["title"]
            }

        case ("POST", "/updateTranscriptionPermissions"):
            mutateTranscription(head: head, body: body, idKey: "id", ownerOnly: true,
                                authed: authed, extra: extra, respond: respond) { doc, obj in
                // the LEGACY string field
                doc["permissions"] = obj["permissions"]
            }

        case ("POST", "/updateVisibility"):
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  obj["artifactType"] as? String == "transcription" else {
                respond(json(400, "{}")); return
            }
            mutateTranscription(head: head, body: body, idKey: "_id", ownerOnly: true,
                                authed: authed, extra: extra, respond: respond) { doc, obj in
                doc["explicitPermissions"] = obj["explicitPermissions"]
            }

        case ("POST", "/updateTranscriptionOwner"):
            mutateTranscription(head: head, body: body, idKey: "transcriptionID", ownerOnly: true,
                                authed: authed, extra: extra, respond: respond) { doc, obj in
                doc["userID"] = obj["userID"]
                doc["name"] = obj["name"]
                doc["family_name"] = obj["family_name"]
                doc["given_name"] = obj["given_name"]
            }

        case ("DELETE", "/deleteDisplaySettings"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let uniqueId = obj["uniqueId"] as? String else { respond(json(400, "{}")); return }
            let before = savedSettings.count
            savedSettings.removeAll { $0["uniqueId"] as? String == uniqueId }
            respond(json(200, #"{"acknowledged":true,"modifiedCount":\#(before == savedSettings.count ? 0 : 1)}"#))

        // --- audio events ---

        case ("GET", "/getAllAudioEventMetadata"):
            let sorted = audioEventDocs.sorted { ($0["name"] as? String ?? "") < ($1["name"] as? String ?? "") }
            respond(json(200, String(data: try! JSONSerialization.data(withJSONObject: sorted), encoding: .utf8)!))

        case ("POST", "/initializeAudioEvent"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            let obj = (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
            let aeID = mintID()
            var doc: [String: Any] = [
                "_id": aeID, "userID": meUID, "permissions": "Public",
                "explicitPermissions": ["publicView": true, "edit": [String](), "view": [String]()],
            ]
            if let name = obj["name"] as? String { doc["name"] = name }
            if let type = obj["eventType"] as? String { doc["event type"] = type }
            audioEventDocs.append(doc)
            respond(json(200, #"{"acknowledged":true,"insertedId":"\#(aeID)"}"#))

        case ("DELETE", "/cleanEmptyDoc"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let aeID = obj["_id"] as? String else { respond(json(400, "{}")); return }
            guard let idx = audioEventDocs.firstIndex(where: { $0["_id"] as? String == aeID }) else {
                respond(HTTPResponseBuilder.response(status: 404, headers: extra,
                                                     body: Data("Audio event not found".utf8)))
                return
            }
            // The real route counts the document's keys with _id projected away and only
            // answers when it deletes — there is NO else branch (server.ts:1273-1288), so a
            // non-empty document leaves the request hanging. Reproduced deliberately: the
            // client's short timeout is the only thing standing between that and a spinner
            // that never stops.
            if audioEventDocs[idx].count - 1 <= 2 {
                audioEventDocs.remove(at: idx)
                respond(json(200, #"{"acknowledged":true,"deletedCount":1}"#))
            }
            // else: no response, on purpose

        case ("POST", "/saveAudioMetadata"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let aeID = obj["_id"] as? String,
                  let updates = obj["updates"] as? [String: Any],
                  let add = obj["addMusicians"] as? [[String: Any]] else {
                // the server reads addMusicians.length with no guard: a missing one is a 500
                respond(HTTPResponseBuilder.response(status: 500, headers: extra)); return
            }
            if let idx = audioEventDocs.firstIndex(where: { $0["_id"] as? String == aeID }) {
                guard canEditDoc(audioEventDocs[idx]) else {
                    respond(json(403, #"{"error":"forbidden"}"#)); return
                }
                for (k, v) in updates { audioEventDocs[idx] = MockServer.applyDotted(audioEventDocs[idx], k, v) }
            } else {
                // upsert: an id that is not there creates the document rather than 404ing
                var doc: [String: Any] = ["_id": aeID]
                for (k, v) in updates { doc = MockServer.applyDotted(doc, k, v) }
                audioEventDocs.append(doc)
            }
            musicianDocs.append(contentsOf: add)
            respond(json(200, #"{"acknowledged":true,"modifiedCount":1}"#))

        case ("POST", "/updateAudioRecording"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let recID = obj["_id"] as? String,
                  let updates = obj["updates"] as? [String: Any] else { respond(json(400, "{}")); return }
            guard let idx = recordingDocs.firstIndex(where: { $0["_id"] as? String == recID }) else {
                respond(json(404, #"{"error":"not found"}"#)); return
            }
            guard canEditDoc(recordingDocs[idx]) else { respond(json(403, #"{"error":"forbidden"}"#)); return }
            for (k, v) in updates { recordingDocs[idx][k] = v }
            recordingDocs[idx]["dateModified"] = "2026-01-01T00:00:00.000Z"
            // the nested copy inside the audio event, when the caller named it
            if let aeID = obj["ae_id"] as? String,
               let track = obj["parentTrackNum"],
               let aeIdx = audioEventDocs.firstIndex(where: { $0["_id"] as? String == aeID }) {
                let trackKey = "\(track)"
                var recordings = audioEventDocs[aeIdx]["recordings"] as? [String: Any] ?? [:]
                var nested = recordings[trackKey] as? [String: Any] ?? [:]
                for (k, v) in updates where k != "_id" { nested[k] = v }
                nested["audioFileId"] = recID
                recordings[trackKey] = nested
                audioEventDocs[aeIdx]["recordings"] = recordings
            }
            respond(json(200, #"{"acknowledged":true,"matchedCount":1,"modifiedCount":1}"#))

        case ("POST", "/updateSaEstimate"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let aeID = obj["aeID"] as? String, let recID = obj["recID"] as? String,
                  let track = obj["recIdx"] else { respond(json(400, "{}")); return }
            guard let aeIdx = audioEventDocs.firstIndex(where: { $0["_id"] as? String == aeID }) else {
                respond(json(404, #"{"error":"not found"}"#)); return
            }
            // EDIT on the AUDIO EVENT, not on the recording
            guard canEditDoc(audioEventDocs[aeIdx]) else { respond(json(403, #"{"error":"forbidden"}"#)); return }
            var recordings = audioEventDocs[aeIdx]["recordings"] as? [String: Any] ?? [:]
            var nested = recordings["\(track)"] as? [String: Any] ?? [:]
            nested["saEstimate"] = obj["saEstimate"]
            nested["saVerified"] = obj["verified"]
            nested["octOffset"] = obj["octOffset"]
            recordings["\(track)"] = nested
            audioEventDocs[aeIdx]["recordings"] = recordings
            if let rIdx = recordingDocs.firstIndex(where: { $0["_id"] as? String == recID }) {
                recordingDocs[rIdx]["saEstimate"] = obj["saEstimate"]
                recordingDocs[rIdx]["saVerified"] = obj["verified"]
                recordingDocs[rIdx]["octOffset"] = obj["octOffset"]
            }
            respond(json(200, #"{"acknowledged":true,"modifiedCount":1}"#))

        case ("DELETE", "/deleteRecording"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let recID = obj["_id"] as? String else { respond(json(400, "{}")); return }
            guard let idx = recordingDocs.firstIndex(where: { $0["_id"] as? String == recID }) else {
                respond(HTTPResponseBuilder.response(status: 404, headers: extra,
                                                     body: Data("Recording not found".utf8)))
                return
            }
            guard recordingDocs[idx]["userID"] as? String == meUID else {
                respond(json(403, #"{"error":"forbidden"}"#)); return
            }
            let parentID = recordingDocs[idx]["parentID"] as? String
            recordingDocs.remove(at: idx)
            // the server also drops it from its event and RENUMBERS the remaining tracks
            if let parentID, let aeIdx = audioEventDocs.firstIndex(where: { $0["_id"] as? String == parentID }) {
                let recordings = audioEventDocs[aeIdx]["recordings"] as? [String: Any] ?? [:]
                let kept = recordings.keys.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }
                    .compactMap { recordings[$0] as? [String: Any] }
                    .filter { $0["audioFileId"] as? String != recID }
                var renumbered: [String: Any] = [:]
                for (i, var rec) in kept.enumerated() {
                    rec["parentTrackNumber"] = i
                    renumbered["\(i)"] = rec
                }
                audioEventDocs[aeIdx]["recordings"] = renumbered
            }
            respond(json(200, #"{"acknowledged":true,"deletedCount":1}"#))

        case ("DELETE", "/deleteAudioEvent"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let aeID = obj["_id"] as? String else { respond(json(400, "{}")); return }
            guard let idx = audioEventDocs.firstIndex(where: { $0["_id"] as? String == aeID }) else {
                respond(HTTPResponseBuilder.response(status: 404, headers: extra,
                                                     body: Data("Audio event not found".utf8)))
                return
            }
            guard audioEventDocs[idx]["userID"] as? String == meUID else {
                respond(json(403, #"{"error":"forbidden"}"#)); return
            }
            // every recording in it goes too
            let recordings = audioEventDocs[idx]["recordings"] as? [String: Any] ?? [:]
            let doomed = Set(recordings.values.compactMap { ($0 as? [String: Any])?["audioFileId"] as? String })
            recordingDocs.removeAll { doomed.contains($0["_id"] as? String ?? "") }
            audioEventDocs.remove(at: idx)
            respond(json(200, #"{"acknowledged":true,"deletedCount":1}"#))

        // --- catalogues ---

        case ("GET", "/getAllMusicians"):
            respond(json(200, String(data: try! JSONSerialization.data(withJSONObject: musicianDocs), encoding: .utf8)!))

        case ("GET", "/getSortedMusicians"):
            let sorted = musicianDocs.sorted {
                ($0["Last Name"] as? String ?? "") < ($1["Last Name"] as? String ?? "")
            }
            if head.query["verbose"] == "true" {
                let projected = sorted.map { doc -> [String: Any] in
                    var out: [String: Any] = [:]
                    for key in ["Initial Name", "First Name", "Last Name", "Middle Name"] {
                        if let v = doc[key] { out[key] = v }
                    }
                    return out
                }
                respond(json(200, String(data: try! JSONSerialization.data(withJSONObject: projected), encoding: .utf8)!))
            } else {
                // a bare array of strings, a different shape from the verbose one
                let names = sorted.compactMap { $0["Initial Name"] as? String }
                respond(json(200, String(data: try! JSONSerialization.data(withJSONObject: names), encoding: .utf8)!))
            }

        case ("GET", "/getAllGharanas"):
            respond(json(200, String(data: try! JSONSerialization.data(withJSONObject: gharanaDocs), encoding: .utf8)!))

        case ("GET", "/getRagaNames"):
            respond(json(200, String(data: try! JSONSerialization.data(withJSONObject: ragaNames.sorted()), encoding: .utf8)!))

        case ("GET", "/getInstruments"):
            // `if (req.query.melody)` — any value at all turns the filter on
            let filtered = head.query["melody"] != nil
                ? instrumentDocs.filter { $0["kind"] as? String == "melody" }
                : instrumentDocs
            let names = filtered.compactMap { $0["name"] as? String }
            respond(json(200, String(data: try! JSONSerialization.data(withJSONObject: names), encoding: .utf8)!))

        case ("GET", "/getEventTypes"):
            respond(json(200, String(data: try! JSONSerialization.data(withJSONObject: eventTypeNames), encoding: .utf8)!))

        case ("GET", "/getPerformanceSections"):
            respond(json(200, String(data: try! JSONSerialization.data(withJSONObject: performanceSectionNames), encoding: .utf8)!))

        case ("GET", "/getLocationObject"):
            respond(json(200, String(data: try! JSONSerialization.data(withJSONObject: locationDoc), encoding: .utf8)!))

        case ("POST", "/addMusicianToDB"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                respond(json(400, "{}")); return
            }
            // the route rewrites camelCase body keys into the spaced document keys
            musicianDocs.append([
                "Initial Name": obj["initName"] ?? "", "Gharana": obj["gharana"] ?? "",
                "Full Name": obj["fullName"] ?? "", "Instrument": obj["instrument"] ?? "",
            ])
            respond(json(200, #"{"acknowledged":true,"insertedId":"\#(mintID())"}"#))

        case ("POST", "/addGharanaToDB"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                respond(json(400, "{}")); return
            }
            gharanaDocs.append(["name": obj["name"] ?? "", "members": obj["members"] ?? [String]()])
            respond(json(200, #"{"acknowledged":true,"insertedId":"\#(mintID())"}"#))

        case ("POST", "/addCountryToDB"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let country = obj["country"] as? String,
                  let continent = obj["continent"] as? String else { respond(json(400, "{}")); return }
            locationDoc[continent, default: [:]][country] = []
            respond(json(200, #"{"acknowledged":true,"modifiedCount":1}"#))

        case ("POST", "/addCityToDB"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let city = obj["city"] as? String, let country = obj["country"] as? String,
                  let continent = obj["continent"] as? String else { respond(json(400, "{}")); return }
            locationDoc[continent, default: [:]][country, default: []].append(city)
            respond(json(200, #"{"acknowledged":true,"modifiedCount":1}"#))

        case ("POST", "/addRaagToDB"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let name = obj["raag"] as? String else { respond(json(400, "{}")); return }
            ragaNames.append(name)
            respond(json(200, #"{"acknowledged":true,"insertedId":"\#(mintID())"}"#))

        // --- users ---

        case ("GET", "/allUsers"):
            // unfiltered and unauthenticated on the real server
            respond(json(200, String(data: try! JSONSerialization.data(withJSONObject: userDocs), encoding: .utf8)!))

        case ("GET", "/nameFromUserID"):
            // the id arrives JSON-encoded: JSON.parse(req.query.userID)
            guard let raw = head.query["userID"],
                  let id = try? JSONDecoder().decode(String.self, from: Data(raw.utf8)) else {
                respond(HTTPResponseBuilder.response(status: 500, headers: extra)); return
            }
            guard let user = userDocs.first(where: { $0["_id"] as? String == id }),
                  let name = user["name"] as? String else {
                respond(HTTPResponseBuilder.response(status: 404, headers: extra,
                                                     body: Data("User not found".utf8)))
                return
            }
            respond(json(200, "\"\(name)\""))

        // --- visualisation jobs ---

        case ("GET", "/verifySpectrogram"):
            if requireAuthOnVerify && !authed { respond(json(401, #"{"error":"not authenticated"}"#)); return }
            guard let id = head.query["id"] else { respond(json(200, "false")); return }
            verifySpectrogramPolls += 1
            if let after = spectrogramReadyAfterPolls, verifySpectrogramPolls >= after {
                spectrogramsReady.insert(id)
            }
            respond(json(200, spectrogramsReady.contains(id) ? "true" : "false"))

        case ("GET", "/verifyMelograph"):
            guard let id = head.query["id"] else { respond(json(200, "false")); return }
            respond(json(200, melographsReady.contains(id) ? "true" : "false"))

        case ("POST", "/makeSpectrograms"), ("POST", "/makeMelograph"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let recId = obj["recId"] as? String, obj["saEst"] is NSNumber else {
                respond(json(400, "{}")); return
            }
            // the real server answers only when the Python job closes
            if head.path == "/makeSpectrograms" { spectrogramsReady.insert(recId) }
            else { melographsReady.insert(recId) }
            respond(json(200, head.path == "/makeSpectrograms" ? "\"made the spectrograms\"" : "\"made the melograph\""))

        case ("POST", "/newUploadFile"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let contentType = head.headers["content-type"],
                  let boundary = MockServer.boundary(in: contentType),
                  let parsed = MockServer.parseMultipart(body: body, boundary: boundary),
                  let file = parsed.file else {
                respond(json(200, #"{"status":false,"message":"No file uploaded"}"#)); return
            }
            lastUpload = (fields: parsed.fields, fileName: file.fileName,
                          mimeType: file.mimeType, bytes: file.bytes)
            if let status = failNextUploadWith {
                failNextUploadWith = nil
                respond(HTTPResponseBuilder.response(status: status, headers: extra)); return
            }
            let recID = mintID()
            let eventType = parsed.fields["audioEventType"]
            let aeID = parsed.fields["audioEventID"]
            let recIdx = parsed.fields["recIdx"]
            var parentTitle: String?
            var aeUserID: String?
            if eventType == "add" || eventType == "create" {
                // server.ts:2057-2085. The nested track is written with $set on
                // `recordings.<recIdx>.*` — `recordings.undefined.*` if recIdx was omitted,
                // exactly as the real path string would read.
                let trackKey = recIdx ?? "undefined"
                let nested: [String: Any] = [
                    "audioFileId": recID, "date": [:] as [String: Any], "location": [:] as [String: Any],
                    "musicians": [:] as [String: Any], "raags": [:] as [String: Any], "octOffset": 0,
                    "dateModified": "2026-01-01T00:00:00.000Z",
                    "explicitPermissions": ["publicView": true, "edit": [String](), "view": [String]()],
                ]
                if let idx = audioEventDocs.firstIndex(where: { $0["_id"] as? String == aeID }) {
                    // 'add' attaches to an EXISTING event and needs edit on it; 'create' skips the check
                    if eventType == "add", !canEditDoc(audioEventDocs[idx]) {
                        respond(json(403, #"{"error":"forbidden"}"#)); return
                    }
                    var recordings = audioEventDocs[idx]["recordings"] as? [String: Any] ?? [:]
                    recordings[trackKey] = nested
                    audioEventDocs[idx]["recordings"] = recordings
                    parentTitle = audioEventDocs[idx]["name"] as? String
                    aeUserID = audioEventDocs[idx]["userID"] as? String
                } else if eventType == "add" {
                    respond(json(404, #"{"error":"audio event not found"}"#)); return
                } else {
                    // 'create' on an id that is not there: `upsert: true` INSERTS an event
                    // with only the nested track — the $set has no userID — and then
                    // `returnOriginal: false` (not a mongodb 5.x option) is ignored, so the
                    // pre-image comes back null and the route 404s after the write.
                    audioEventDocs.append(["_id": aeID ?? "", "recordings": [trackKey: nested]])
                    respond(HTTPResponseBuilder.response(status: 404, headers: extra,
                                                         body: Data("Audio event not found".utf8)))
                    return
                }
            }
            var recording: [String: Any] = [
                "_id": recID, "duration": 0, "saEstimate": 0, "saVerified": false, "octOffset": 0,
                "collections": [String](), "musicians": [:] as [String: Any], "title": "",
                "date": [:] as [String: Any], "location": [:] as [String: Any], "raags": [:] as [String: Any],
                "userID": meUID, "dateModified": "2026-01-01T00:00:00.000Z",
                "explicitPermissions": ["publicView": true, "edit": [String](), "view": [String]()],
            ]
            if let aeID { recording["parentID"] = aeID }
            if let recIdx { recording["parentTrackNumber"] = recIdx }
            if let parentTitle { recording["parentTitle"] = parentTitle }
            if let aeUserID { recording["aeUserID"] = aeUserID }
            recordingDocs.append(recording)
            // process_audio.py (python/process_audio.py:61) is handed the form values as
            // strings and skips the audioEvents upsert only for the literal 'undefined' —
            // which is what an OMITTED field becomes. Any id present on a 'none' upload
            // therefore upserts an ownerless event with a track in it. Reproduced so a test
            // can assert that a standalone upload leaves audioEventDocs alone.
            if eventType == "none", let aeID {
                let trackKey = recIdx ?? "undefined"
                let measured: [String: Any] = ["duration": 0, "saEstimate": 0, "saVerified": false]
                if let idx = audioEventDocs.firstIndex(where: { $0["_id"] as? String == aeID }) {
                    var recordings = audioEventDocs[idx]["recordings"] as? [String: Any] ?? [:]
                    var nested = recordings[trackKey] as? [String: Any] ?? [:]
                    for (k, v) in measured { nested[k] = v }
                    recordings[trackKey] = nested
                    audioEventDocs[idx]["recordings"] = recordings
                } else {
                    audioEventDocs.append(["_id": aeID, "recordings": [trackKey: measured]])
                }
            }
            let payload = "{\"name\":\"\(file.fileName ?? "")\",\"mimetype\":\"\(file.mimeType ?? "")\","
                + "\"size\":\(file.bytes.count),\"audioFileId\":\"\(recID)\"}"
            respond(json(200, "{\"status\":true,\"message\":\"File is uploaded\",\"data\":\(payload)}"))

        // --- collections: create / update / delete ---

        case ("POST", "/createCollection"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard var doc = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
                respond(json(400, "{}")); return
            }
            let colID = mintID()
            doc["_id"] = colID
            doc["userID"] = meUID                              // stamped from the session
            doc["userName"] = meDocument["name"] as? String ?? ""
            doc["dateCreated"] = "2026-01-01T00:00:00.000Z"
            doc["dateModified"] = "2026-01-01T00:00:00.000Z"
            collectionDocs.append(doc)
            respond(json(200, #"{"acknowledged":true,"insertedId":"\#(colID)"}"#))

        case ("POST", "/updateCollection"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard var updates = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let colID = updates["_id"] as? String else { respond(json(400, "{}")); return }
            guard let idx = collectionDocs.firstIndex(where: { $0["_id"] as? String == colID }) else {
                respond(json(404, #"{"error":"not found"}"#)); return
            }
            guard canEditCollection(collectionDocs[idx]) else {
                respond(json(403, #"{"error":"forbidden"}"#)); return
            }
            // the server deletes _id and userID, then $sets the rest
            updates.removeValue(forKey: "_id")
            updates.removeValue(forKey: "userID")
            for (k, v) in updates { collectionDocs[idx][k] = v }
            respond(json(200, #"{"acknowledged":true,"matchedCount":1,"modifiedCount":1}"#))

        case ("DELETE", "/deleteCollection"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let colID = obj["_id"] as? String else { respond(json(400, "{}")); return }
            guard let idx = collectionDocs.firstIndex(where: { $0["_id"] as? String == colID }) else {
                respond(json(404, #"{"error":"not found"}"#)); return
            }
            // OWNER only, unlike updateCollection
            guard collectionDocs[idx]["userID"] as? String == meUID else {
                respond(json(403, #"{"error":"forbidden"}"#)); return
            }
            collectionDocs.remove(at: idx)
            respond(json(200, #"{"acknowledged":true,"deletedCount":1}"#))

        case ("POST", "/addRecordingToCollection"), ("POST", "/removeRecordingFromCollection"),
             ("POST", "/addAudioEventToCollection"), ("POST", "/removeAudioEventFromCollection"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            let isRecording = head.path.contains("Recording")
            let memberKey = isRecording ? "recordingID" : "audioEventID"
            let listKey = isRecording ? "audioRecordings" : "audioEvents"
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let colID = obj["colID"] as? String,
                  let memberID = obj[memberKey] as? String else { respond(json(400, "{}")); return }
            guard let idx = collectionDocs.firstIndex(where: { $0["_id"] as? String == colID }) else {
                respond(json(404, #"{"error":"not found"}"#)); return
            }
            guard canEditCollection(collectionDocs[idx]) else {
                respond(json(403, #"{"error":"forbidden"}"#)); return
            }
            var members = collectionDocs[idx][listKey] as? [String] ?? []
            if head.path.hasPrefix("/add") { members.append(memberID) }
            else { members.removeAll { $0 == memberID } }
            collectionDocs[idx][listKey] = members
            respond(json(200, #"{"result":{"acknowledged":true},"result2":{"acknowledged":true}}"#))

        case ("GET", "/getAllCollections"):
            // unfiltered, signed in or not
            respond(json(200, String(data: try! JSONSerialization.data(withJSONObject: collectionDocs), encoding: .utf8)!))

        case ("GET", "/getEditableCollections"):
            guard authed else { respond(json(200, "[]")); return }
            let mine = collectionDocs.filter { doc in
                if doc["userID"] as? String == meUID { return true }
                let perms = doc["permissions"] as? [String: Any]
                return (perms?["edit"] as? [String])?.contains(meUID) ?? false
            }
            respond(json(200, String(data: try! JSONSerialization.data(withJSONObject: mine), encoding: .utf8)!))

        case ("POST", "/addTranscriptionToCollection"), ("POST", "/removeTranscriptionFromCollection"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            guard let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let colID = obj["colID"] as? String,
                  let tID = obj["transcriptionID"] as? String else { respond(json(400, "{}")); return }
            guard let idx = collectionDocs.firstIndex(where: { $0["_id"] as? String == colID }) else {
                respond(json(404, #"{"error":"not found"}"#)); return
            }
            // edit on the COLLECTION, not on the transcription
            let perms = collectionDocs[idx]["permissions"] as? [String: Any]
            let mayEdit = collectionDocs[idx]["userID"] as? String == meUID
                || ((perms?["edit"] as? [String])?.contains(meUID) ?? false)
            guard mayEdit else { respond(json(403, #"{"error":"forbidden"}"#)); return }
            var list = collectionDocs[idx]["transcriptions"] as? [String] ?? []
            if head.path == "/addTranscriptionToCollection" { list.append(tID) }
            else { list.removeAll { $0 == tID } }
            collectionDocs[idx]["transcriptions"] = list
            respond(json(200, #"{"result":{"acknowledged":true},"result2":{"acknowledged":true}}"#))

        case ("POST", "/updateTranscription"):
            guard authed else { respond(json(401, #"{"error":"authentication required"}"#)); return }
            if let reasons = writeGuardReasons {
                let body = try! JSONSerialization.data(withJSONObject: ["error": "write-guard", "reasons": reasons, "minContract": "0.3.0"])
                respond(json(409, String(data: body, encoding: .utf8)!)); return
            }
            respond(json(200, #"{"acknowledged":true,"modifiedCount":1}"#))

        case ("HEAD", _), ("GET", _):
            serveStatic(head: head, connection: connection, extra: extra, respond: respond)

        default:
            respond(HTTPResponseBuilder.response(status: 404, headers: extra))
        }
    }

    private func serveStatic(head: HTTPRequestHead, connection: NWConnection,
                             extra: [String: String], respond: @escaping (Data) -> Void) {
        guard !missing.contains(head.path), let bytes = staticFiles[head.path] else {
            respond(HTTPResponseBuilder.response(status: 404, headers: extra)); return
        }
        var headers = extra
        headers["Cache-Control"] = "no-store"
        headers["Accept-Ranges"] = "bytes"

        if head.method == "HEAD" {
            headers["Content-Length"] = String(bytes.count)
            respond(HTTPResponseBuilder.response(status: 200, headers: headers, body: Data()))
            return
        }

        var slice = bytes
        var status = 200
        if let range = head.headers["range"], range.hasPrefix("bytes=") {
            let from = Int(range.dropFirst("bytes=".count).split(separator: "-").first ?? "0") ?? 0
            guard from <= bytes.count else {
                respond(HTTPResponseBuilder.response(status: 416, headers: headers)); return
            }
            slice = bytes.subdata(in: from..<bytes.count)
            status = 206
            headers["Content-Range"] = "bytes \(from)-\(bytes.count - 1)/\(bytes.count)"
        }

        if truncateOnce.contains(head.path) {
            truncateOnce.remove(head.path)
            // Promise the full length, send half, hang up: the client must resume from
            // exactly where it stopped rather than starting over.
            headers["Content-Length"] = String(slice.count)
            let half = slice.prefix(max(1, slice.count / 2))
            let response = HTTPResponseBuilder.response(status: status, headers: headers, body: Data(half))
            // Hang up a moment after the half file, not with it. URLSession hands a data task its bytes
            // in batches, and when the connection is lost it drops what it has not handed over yet. A
            // half that arrives together with the hang-up can be lost whole, and then the client rightly
            // starts again from zero. A real connection drops after bytes have been arriving for a while.
            connection.send(content: response, completion: .contentProcessed { _ in
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { connection.forceCancel() }
            })
            return
        }

        respond(HTTPResponseBuilder.response(status: status, headers: headers, body: slice))
    }
}
