// IDTAPAPI — the swara.studio client.
//
// Contract with the integrator (docs/briefs/api.md): the client returns raw JSON `Data` for
// model documents so IDTAPCore can decode them; it returns typed summaries for lists. Media
// is downloaded once into a cache keyed by audio ID.
//
// It talks to the WEB routes, not `/api`. `/api/*` wants a Google ID token as Bearer
// (server.ts:301-319) — that is the Python client's door. The web routes identify the caller
// from the `sid` cookie, and the desktop exchange hands out exactly that cookie's JWT, so a
// native app is just a browser that keeps its own cookie jar. See Transport.

import Foundation

public struct TranscriptionSummary: Codable, Sendable, Identifiable, Equatable {
    public var id: String
    public var title: String
    public var audioID: String?
    public var instrumentation: [String]
    public var ragaName: String?
    public var userID: String?
    public var dateModified: Date?
    public var canEdit: Bool
    // Added by the API worker; all defaulted so existing call sites keep compiling.
    public var canView: Bool
    public var dateCreated: Date?
    public var durTot: Double?
    /// Owner's display name as the web table assembles it (given + family, else `name`).
    public var ownerName: String?
    public var soloist: String?
    public var soloInstrument: String?
    public var location: String?

    public init(id: String, title: String, audioID: String?, instrumentation: [String],
                ragaName: String?, userID: String?, dateModified: Date?, canEdit: Bool,
                canView: Bool = true, dateCreated: Date? = nil, durTot: Double? = nil,
                ownerName: String? = nil, soloist: String? = nil, soloInstrument: String? = nil,
                location: String? = nil) {
        self.id = id; self.title = title; self.audioID = audioID; self.instrumentation = instrumentation
        self.ragaName = ragaName; self.userID = userID; self.dateModified = dateModified; self.canEdit = canEdit
        self.canView = canView; self.dateCreated = dateCreated; self.durTot = durTot
        self.ownerName = ownerName; self.soloist = soloist; self.soloInstrument = soloInstrument
        self.location = location
    }
}

public struct SessionUser: Codable, Sendable, Equatable {
    public var uid: String
    public var email: String?
    public var name: String?
    /// Google subject id. Present on the exchange response and on the user document.
    public var sub: String?
    /// Only on the `/session/me` document. The library routes that stamp a display name onto
    /// a transcription (`cloneTranscription`, `updateTranscriptionOwner`) want all three
    /// name fields, because that is what the list projection reads back.
    public var givenName: String?
    public var familyName: String?

    public init(uid: String, email: String?, name: String?, sub: String? = nil,
                givenName: String? = nil, familyName: String? = nil) {
        self.uid = uid; self.email = email; self.name = name; self.sub = sub
        self.givenName = givenName; self.familyName = familyName
    }

    enum CodingKeys: String, CodingKey { case uid, _id, email, name, sub, given_name, family_name }

    /// Two shapes carry the same user: `/session/desktop/exchange` returns
    /// `{ sub, uid, email, name }`, `/session/me` returns the Mongo document with `_id`.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let uid = try? c.decodeIfPresent(String.self, forKey: .uid) {
            self.uid = uid
        } else if let id = try? c.decodeIfPresent(String.self, forKey: ._id) {
            self.uid = id
        } else {
            throw DecodingError.dataCorruptedError(forKey: .uid, in: c, debugDescription: "no uid/_id on user")
        }
        email = try? c.decodeIfPresent(String.self, forKey: .email)
        name = try? c.decodeIfPresent(String.self, forKey: .name)
        sub = try? c.decodeIfPresent(String.self, forKey: .sub)
        givenName = try? c.decodeIfPresent(String.self, forKey: .given_name)
        familyName = try? c.decodeIfPresent(String.self, forKey: .family_name)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(uid, forKey: .uid)
        try c.encodeIfPresent(email, forKey: .email)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(sub, forKey: .sub)
        try c.encodeIfPresent(givenName, forKey: .given_name)
        try c.encodeIfPresent(familyName, forKey: .family_name)
    }
}

public struct MediaBundle: Sendable, Equatable {
    public var audioURL: URL            // local file, .opus (or .wav/.mp3 fallback)
    public var specDataURL: URL?        // spec_data.gz (gzip of uint8 matrix)
    public var specShapeURL: URL?       // spec_shape.json {"shape":[rows, cols]}
    public var melographURL: URL?       // melograph JSON
    /// The gunzipped spectrogram matrix, written next to the .gz so the canvas can mmap it.
    public var specBytesURL: URL?
    public init(audioURL: URL, specDataURL: URL?, specShapeURL: URL?, melographURL: URL?,
                specBytesURL: URL? = nil) {
        self.audioURL = audioURL; self.specDataURL = specDataURL; self.specShapeURL = specShapeURL
        self.melographURL = melographURL; self.specBytesURL = specBytesURL
    }
}

public protocol IDTAPClientProtocol: AnyObject {
    var baseURL: URL { get }
    var currentUser: SessionUser? { get }
    func signIn() async throws -> SessionUser
    func signOut() async
    func transcriptions() async throws -> [TranscriptionSummary]
    /// Raw transcription document JSON (the Piece wire shape, contract-conformant).
    func transcriptionJSON(id: String) async throws -> Data
    /// Raw raga rule set JSON for `name` (what the web editor grafts before Piece.fromJSON).
    func ragaRulesJSON(name: String) async throws -> Data
    /// Raw audioRecordings document JSON.
    func audioRecordingJSON(id: String) async throws -> Data
    func media(audioID: String, progress: ((Double) -> Void)?) async throws -> MediaBundle
}

/// Opens the sign-in page. Injected so tests can drive the whole flow without a browser.
public protocol BrowserOpening: AnyObject {
    func open(_ url: URL)
}

public final class IDTAPClient: IDTAPClientProtocol, @unchecked Sendable {
    public let baseURL: URL
    public private(set) var currentUser: SessionUser?
    public let transport: Transport
    public let cache: MediaCache
    /// Which audio file to fetch. `.opus` by default; the integrator switches this to `.mp3`
    /// if AVAudioFile turns out not to read the server's opus.
    public var preferredAudioFormat: AudioFormat = .opus
    /// How long to wait at the browser before giving up on a sign-in.
    public var signInTimeout: TimeInterval = LoopbackAuthListener.defaultTimeout
    public var browser: BrowserOpening
    /// Injected for the custom-scheme path; nil means the real ASWebAuthenticationSession.
    public var webAuthenticator: WebAuthenticating?

    public init(baseURL: URL = URL(string: "https://swara.studio")!,
                tokenStore: TokenStore? = nil,
                cache: MediaCache? = nil,
                browser: BrowserOpening? = nil,
                session: URLSession? = nil) {
        self.baseURL = baseURL
        self.transport = Transport(baseURL: baseURL,
                                   tokenStore: tokenStore ?? KeychainTokenStore(),
                                   session: session)
        self.cache = cache ?? MediaCache()
        self.browser = browser ?? SystemBrowser()
    }

    public var isSignedIn: Bool { transport.token?.isEmpty == false }

    // MARK: - session

    /// Ask the server who we are with the stored token. Call at launch: a stored token may
    /// have expired (7 days) or been revoked, and a stale `currentUser` would show a library
    /// the user can no longer read.
    @discardableResult
    public func restoreSession() async -> SessionUser? {
        guard isSignedIn else { currentUser = nil; return nil }
        do {
            let data = try await transport.get("/session/me")
            let user = try IDTAPJSON.decoder().decode(SessionUser.self, from: data)
            currentUser = user
            // Remembered so an offline cold launch knows whose cached list to read.
            try? cache.writeUser(user, server: baseURL)
            return user
        } catch IDTAPAPIError.notSignedIn {
            transport.token = nil
            currentUser = nil
            cache.removeUser(server: baseURL)
            return nil
        } catch {
            // Offline, with a token still in hand: fall back to who we were last time, so
            // the library can be browsed from the media cache. The server is still the
            // authority — the next successful /session/me overwrites this.
            currentUser = currentUser ?? cache.readUser(server: baseURL)
            return currentUser
        }
    }

    /// Which way the one-time code comes home. macOS gets the loopback listener (no server
    /// allow-list entry, no URL scheme to register); iOS cannot bind a port the system
    /// browser will reach, so it uses the custom-scheme redirect.
    public enum SignInTransport { case loopback, customScheme }

    public var signInTransport: SignInTransport = {
        #if os(iOS)
        return .customScheme
        #else
        return .loopback
        #endif
    }()

    public func signIn() async throws -> SessionUser {
        switch signInTransport {
        case .loopback:
            return try await signInUsingLoopback()
        case .customScheme:
            #if canImport(AuthenticationServices)
            // ASWebAuthenticationSession's presentation-context conformance is main-actor
            // isolated, so the default authenticator has to be built there.
            let authenticator: WebAuthenticating
            if let webAuthenticator { authenticator = webAuthenticator }
            else { authenticator = await MainActor.run { WebAuthenticationSessionAuthenticator() } }
            return try await signInUsingCustomScheme(using: authenticator)
            #else
            guard let webAuthenticator else { throw WebAuthError.unavailable }
            return try await signInUsingCustomScheme(using: webAuthenticator)
            #endif
        }
    }

    public func signInUsingLoopback() async throws -> SessionUser {
        let verifier = PKCE.codeVerifier()
        let challenge = PKCE.challenge(for: verifier)
        let state = PKCE.state()

        let listener = LoopbackAuthListener(expectedState: state)
        let port = try await listener.start()

        var comps = URLComponents(url: baseURL.appendingPathComponent("auth/desktop"),
                                  resolvingAgainstBaseURL: false)!
        comps.queryItems = [
            URLQueryItem(name: "port", value: String(port)),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "challenge", value: challenge),
        ]
        browser.open(comps.url!)

        let callback = try await listener.waitForCallback(timeout: signInTimeout)
        do {
            let user = try await exchange(code: callback.code, verifier: verifier)
            callback.complete(success: true)
            return user
        } catch {
            callback.complete(success: false)
            throw error
        }
    }

    /// Swap the one-time code for the session JWT. Codes live 60 s and are single use, so
    /// there is nothing to retry here — a failure means starting the flow again.
    func exchange(code: String, verifier: String) async throws -> SessionUser {
        let body = try JSONSerialization.data(withJSONObject: ["code": code, "code_verifier": verifier])
        let data = try await transport.postJSON("/session/desktop/exchange", body: body)
        let decoded = try IDTAPJSON.decoder().decode(DesktopExchangeResponse.self, from: data)
        guard !decoded.token.isEmpty else { throw IDTAPAPIError.decoding("exchange returned no token") }
        transport.token = decoded.token
        if let user = decoded.user {
            currentUser = user
            return user
        }
        guard let user = await restoreSession() else { throw IDTAPAPIError.notSignedIn }
        return user
    }

    public func signOut() async {
        _ = try? await transport.sendExpectingOK(transport.makeRequest("POST", path: "/session/logout"))
        transport.token = nil
        currentUser = nil
        cache.removeUser(server: baseURL)
    }

    // MARK: - documents

    public func transcriptions() async throws -> [TranscriptionSummary] {
        // The server JSON.parses these three query values (server.ts:430-439), so they are
        // JSON literals, quotes and all. `sortDir` is the STRING "1": after the parse the
        // server compares `=== '1'` (server.ts:486), so the number 1 never matches and the
        // list comes back descending. The web sends JSON.stringify('1') for the same reason.
        let data = try await transport.get("/getAllTranscriptions", query: [
            URLQueryItem(name: "sortKey", value: JSONQuery.string("title")),
            URLQueryItem(name: "sortDir", value: JSONQuery.string("1")),
            URLQueryItem(name: "newPermissions", value: JSONQuery.bool(true)),
        ])
        let docs = try IDTAPJSON.decoder().decode([TranscriptionDocument].self, from: data)
        // canEdit is computed against *us*, so we need to know who we are. A caller that
        // restored a token but never asked /session/me would otherwise get a library where
        // nothing is editable.
        if currentUser == nil, isSignedIn { _ = await restoreSession() }
        let actor = currentUser?.uid
        let summaries = docs.map { $0.summary(actorID: actor) }
        // Persist for offline browsing. A failure here must not fail the fetch — the user
        // has their list, they just won't have it next time without a network.
        try? cache.writeList(CachedTranscriptionList(fetchedAt: Date(), userID: actor, summaries: summaries),
                             server: baseURL, userID: actor)
        return summaries
    }

    public func transcriptionJSON(id: String) async throws -> Data {
        let body = try JSONSerialization.data(withJSONObject: ["_id": id])
        return try await transport.postJSON("/getOneTranscription", body: body)
    }

    public func ragaRulesJSON(name: String) async throws -> Data {
        try await transport.get("/getRaagRule", query: [URLQueryItem(name: "name", value: name)])
    }

    public func audioRecordingJSON(id: String) async throws -> Data {
        try await transport.get("/getAudioRecording", query: [URLQueryItem(name: "_id", value: id)])
    }

    /// The server takes the whole Piece JSON with `_id` and requires both the session cookie
    /// and `X-IDTAP-Client` (server.ts:363). Throws `.writeGuard` when the PROP-8 write
    /// guard refuses the save; callers must not retry it.
    @discardableResult
    public func updateTranscription(pieceJSON: Data) async throws -> Data {
        try await transport.postJSON("/updateTranscription", body: pieceJSON)
    }

    // MARK: - media

    public func media(audioID: String, progress: ((Double) -> Void)? = nil) async throws -> MediaBundle {
        let dir = cache.directory(audioID: audioID)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Weighted so the progress bar tracks bytes, not files: audio dwarfs the rest.
        let items: [(path: String, name: String, weight: Double, required: Bool)] = [
            (preferredAudioFormat.path(audioID: audioID), preferredAudioFormat.fileName, 0.55, true),
            ("/spec_data/\(audioID)/spec_data.gz", "spec_data.gz", 0.35, false),
            ("/spec_data/\(audioID)/spec_shape.json", "spec_shape.json", 0.03, false),
            ("/melographs/\(audioID)/melograph.json", "melograph.json", 0.07, false),
        ]

        var done = 0.0
        var present: [String: URL] = [:]
        for item in items {
            let destination = dir.appendingPathComponent(item.name)
            do {
                try await fetchIfNeeded(path: item.path, to: destination) { fraction in
                    progress?(min(1.0, done + fraction * item.weight))
                }
                present[item.name] = destination
            } catch {
                if item.required { throw error }
                // Optional layers: a piece with no spectrogram or melograph still plays.
            }
            done += item.weight
            progress?(min(1.0, done))
        }

        guard let audioURL = present[preferredAudioFormat.fileName] else {
            throw IDTAPAPIError.http(404, "no \(preferredAudioFormat.rawValue) for \(audioID)")
        }

        // Gunzip once, at download time: the canvas wants raw bytes and the matrix is tens
        // of megabytes, so paying for it on every open would be visible.
        var specBytesURL: URL?
        if let gz = present["spec_data.gz"] {
            let out = dir.appendingPathComponent("spec_data.u8")
            if !cache.exists(out) || (cache.size(of: out) ?? 0) == 0 {
                let raw = try Gzip.inflate(try Data(contentsOf: gz, options: .mappedIfSafe))
                try raw.write(to: out, options: .atomic)
            }
            specBytesURL = out
        }
        progress?(1.0)

        return MediaBundle(audioURL: audioURL,
                           specDataURL: present["spec_data.gz"],
                           specShapeURL: present["spec_shape.json"],
                           melographURL: present["melograph.json"],
                           specBytesURL: specBytesURL)
    }

    /// Download unless a complete copy is already on disk. Completeness is size against a
    /// HEAD Content-Length: the server sends `no-store`, so there is no validator to trust.
    func fetchIfNeeded(path: String, to destination: URL, progress: ((Double) -> Void)? = nil) async throws {
        if cache.exists(destination) {
            let onDisk = cache.size(of: destination) ?? -1
            let remote = try? await transport.contentLength(path: path)
            if let remote, remote == onDisk {
                progress?(1.0)
                return
            }
            if remote == nil, onDisk > 0 {
                // HEAD unavailable (or offline) but we have something: prefer the cached copy
                // over failing. `evict(audioID:)` is the escape hatch.
                progress?(1.0)
                return
            }
            try? FileManager.default.removeItem(at: destination)
        }
        try await transport.download(path: path, to: destination, progress: progress)
    }
}

public enum IDTAPAPIError: Error {
    case notImplemented(String)
    case http(Int, String)
    case notSignedIn
    case decoding(String)
    /// The server's PROP-8 write guard refused a save (409 `{"error": "write-guard"}`): the
    /// stored piece holds syllable data a client below `minContract` would lose. Show it,
    /// keep the local edits, never retry.
    case writeGuard(reasons: [String], minContract: String?)

    /// The write-guard refusal in a response, if that is what it is.
    public static func writeGuard(status: Int, body: Data) -> IDTAPAPIError? {
        guard status == 409,
              let obj = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              obj["error"] as? String == "write-guard" else { return nil }
        return .writeGuard(reasons: obj["reasons"] as? [String] ?? [], minContract: obj["minContract"] as? String)
    }
}
