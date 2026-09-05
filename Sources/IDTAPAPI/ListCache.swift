// The last transcription list, kept on disk so the iPad can browse offline.
//
// Only the list is cached, not the documents: a downloaded piece already has its media on
// disk, and the list is the one thing standing between the user and everything they have
// downloaded. Without it, an iPad with a full media cache and no network shows an empty
// library.
//
// Keyed by server AND user. `canEdit` is computed against whoever was signed in, so
// handing one account's cached list to another account would show edit affordances the
// server will refuse — and, worse, private titles the new account cannot see.

import Foundation

public struct CachedTranscriptionList: Codable, Sendable, Equatable {
    /// When the list was last fetched from the server, for a "last updated" line.
    public var fetchedAt: Date
    /// The uid the list was computed for; nil when it was fetched signed-out.
    public var userID: String?
    public var summaries: [TranscriptionSummary]

    public init(fetchedAt: Date, userID: String?, summaries: [TranscriptionSummary]) {
        self.fetchedAt = fetchedAt; self.userID = userID; self.summaries = summaries
    }
}

extension MediaCache {
    /// `_lists/` inside the media cache root. Audio IDs are 24-char hex, so the leading
    /// underscore cannot collide with a recording's directory.
    public var listDirectory: URL { root.appendingPathComponent("_lists", isDirectory: true) }

    /// One file per (server, user). The key is sanitised because it becomes a filename.
    public func listFile(server: URL, userID: String?) -> URL {
        let host = [server.host, server.port.map(String.init)].compactMap { $0 }.joined(separator: "_")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let key = "\(host.isEmpty ? "server" : host)-\(userID ?? "anonymous")"
            .unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        return listDirectory.appendingPathComponent(String(key) + ".json")
    }

    /// Explicit strategies rather than the defaults: this file outlives the build that
    /// wrote it, so its dates must not depend on Foundation's default encoding. Fractional
    /// seconds are kept — Mongo's `dateModified` carries milliseconds, and `.iso8601`
    /// silently truncates them, which turns a round trip into a lossy one.
    static func listEncoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode(IDTAPJSON.fractionalISO.string(from: date))
        }
        return e
    }
    static func listDecoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let s = try c.decode(String.self)
            guard let date = IDTAPJSON.fractionalISO.date(from: s) ?? IDTAPJSON.plainISO.date(from: s) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "unparsable date \(s)")
            }
            return date
        }
        return d
    }

    public func writeList(_ list: CachedTranscriptionList, server: URL, userID: String?) throws {
        try FileManager.default.createDirectory(at: listDirectory, withIntermediateDirectories: true)
        try MediaCache.listEncoder().encode(list).write(to: listFile(server: server, userID: userID),
                                                        options: .atomic)
    }

    public func readList(server: URL, userID: String?) -> CachedTranscriptionList? {
        let url = listFile(server: server, userID: userID)
        guard let data = try? Data(contentsOf: url) else { return nil }
        // A file from an older release whose shape has since changed is not an error worth
        // propagating — it just means there is nothing to show until the next fetch.
        return try? MediaCache.listDecoder().decode(CachedTranscriptionList.self, from: data)
    }

    public func removeList(server: URL, userID: String?) {
        try? FileManager.default.removeItem(at: listFile(server: server, userID: userID))
    }

    // --- the last signed-in user, so an offline cold launch knows whose list to read ---
    //
    // The cached list is keyed by uid. Without this, an iPad launched with no network has
    // a token, a full media cache and a list file it cannot find, because it does not know
    // who it is until /session/me answers.

    func userFile(server: URL) -> URL {
        listFile(server: server, userID: "_session").deletingPathExtension()
            .appendingPathExtension("user.json")
    }

    public func writeUser(_ user: SessionUser, server: URL) throws {
        try FileManager.default.createDirectory(at: listDirectory, withIntermediateDirectories: true)
        try MediaCache.listEncoder().encode(user).write(to: userFile(server: server), options: .atomic)
    }

    public func readUser(server: URL) -> SessionUser? {
        guard let data = try? Data(contentsOf: userFile(server: server)) else { return nil }
        return try? MediaCache.listDecoder().decode(SessionUser.self, from: data)
    }

    public func removeUser(server: URL) {
        try? FileManager.default.removeItem(at: userFile(server: server))
    }
}

extension IDTAPClient {
    /// The last list fetched for this server and the signed-in user, with its timestamp.
    /// Nil when nothing has been fetched, or when a different account is signed in.
    public func cachedTranscriptionList() -> CachedTranscriptionList? {
        cache.readList(server: baseURL, userID: currentUser?.uid)
    }

    /// The last list fetched for this server and the signed-in user. Nil when there is none.
    public func cachedTranscriptions() -> [TranscriptionSummary]? {
        cachedTranscriptionList()?.summaries
    }

    /// Whether a failed fetch may be answered from the cache. Transport failures yes —
    /// that is what the cache is for. An authentication failure NO: a signed-out or revoked
    /// user must not keep browsing a signed-in library.
    static func shouldFallBackToCache(after error: Error) -> Bool {
        switch error {
        case IDTAPAPIError.notSignedIn:
            return false
        case let IDTAPAPIError.http(status, _):
            return !(status == 401 || status == 403)
        default:
            return true
        }
    }

    /// `transcriptions()`, falling back to the cached copy when the server cannot be reached.
    public func transcriptionsAllowingCache() async throws -> [TranscriptionSummary] {
        do {
            return try await transcriptions()
        } catch {
            guard IDTAPClient.shouldFallBackToCache(after: error),
                  let cached = cachedTranscriptions() else { throw error }
            return cached
        }
    }

    public func clearCachedTranscriptions() {
        cache.removeList(server: baseURL, userID: currentUser?.uid)
    }
}
